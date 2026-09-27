import SwiftUI
import UIKit

// MARK: - URL cache (shared disk + memory)

/// Central URL cache for remote photos (R2, user uploads, Street View, etc.).
///
/// Failure policy (2026-09-24, after lore heroes on the map spun and then gave
/// up). Three things combined into "no lore image loads":
///   1. Wikimedia now renders thumbnails only at fixed widths. 336 lore rows
///      carry a hand-built `/800px-` URL, which answers HTTP 400 for ever.
///      `normalized(_:)` snaps any width to the next allowed step.
///   2. Callers raced every load against a 3 s wall clock that also CANCELLED
///      the download, so a 1 MB Library of Congress scan on a phone connection
///      never finished and never reached the cache. Loads now run under
///      URLSession's idle timeout only, so a slow download that keeps moving
///      completes.
///   3. Failures had no retry. Now a transient failure (network, 408/429/5xx)
///      is retried once and not remembered at all. A definitive one (other
///      4xx, non-image body) is skipped for `definitiveCooldown`, then tried
///      again. Nothing is remembered for good.
enum RemoteImageCache {
    static let shared: URLCache = {
        let cache = URLCache(
            memoryCapacity: 40 * 1024 * 1024,
            diskCapacity: 150 * 1024 * 1024,
            diskPath: "jink_remote_images"
        )
        purgeIfStale(cache)
        return cache
    }()

    // MARK: One-time purge

    /// Bump to drop whatever the disk cache holds on the next launch.
    /// v2: the old session let URLSession store responses on its own, so an
    /// error body could sit in the cache under an image URL and be served back
    /// by `.returnCacheDataElseLoad` on every later load.
    private static let cacheVersion = 2
    private static let cacheVersionKey = "RemoteImageCache.version"

    private static func purgeIfStale(_ cache: URLCache) {
        let defaults = UserDefaults.standard
        guard defaults.integer(forKey: cacheVersionKey) < cacheVersion else { return }
        cache.removeAllCachedResponses()
        defaults.set(cacheVersion, forKey: cacheVersionKey)
    }

    // MARK: URL normalisation

    /// Thumbnail widths Wikimedia's CDN will render (https://w.wiki/GHai).
    /// Any other width is a 400 "Use thumbnail sizes listed".
    private static let wikimediaThumbSteps = [20, 40, 60, 120, 250, 330, 500, 960, 1280, 1920, 3840]

    /// Rewrites a Wikimedia thumbnail URL whose width is not an allowed step to
    /// the next step up. Asking for more than the original is fine: the CDN
    /// serves what it has. Every other URL passes through unchanged.
    static func normalized(_ url: URL) -> URL {
        guard let host = url.host?.lowercased(),
              host == "upload.wikimedia.org" || host == "thumb.wikimedia.org" else { return url }
        let raw = url.absoluteString
        guard raw.contains("/thumb/"), let slash = raw.lastIndex(of: "/") else { return url }
        let last = raw[raw.index(after: slash)...]
        guard let px = last.range(of: "px-") else { return url }
        let digits = last[last.startIndex..<px.lowerBound]
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber), let width = Int(digits),
              !wikimediaThumbSteps.contains(width) else { return url }
        let snapped = wikimediaThumbSteps.first(where: { $0 >= width }) ?? wikimediaThumbSteps[wikimediaThumbSteps.count - 1]
        let rebuilt = String(raw[...slash]) + String(snapped) + String(last[px.lowerBound...])
        return URL(string: rebuilt) ?? url
    }

    // MARK: Cache reads

    static func cachedUIImage(for url: URL) -> UIImage? {
        let req = URLRequest(url: normalized(url), cachePolicy: .returnCacheDataDontLoad, timeoutInterval: 30)
        guard let hit = shared.cachedResponse(for: req) else { return nil }
        return UIImage(data: hit.data)
    }

    // MARK: Network

    /// No `urlCache` on the session: responses are stored by hand, and only
    /// once they decode as an image. Letting URLSession store on its own is
    /// how an error page could end up cached under an image URL.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Idle timeout, not a wall clock: a large scan that keeps receiving
        // bytes is allowed to finish.
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 90
        // Wikimedia rate-limits generic clients harder; name ourselves, as
        // BuildingImageProvider's JSON lookups already do.
        config.httpAdditionalHeaders = ["User-Agent": "Jink/1.0 (iOS image loader)"]
        return URLSession(configuration: config)
    }()

    /// How long a definitive failure (404, 400, non-image body) is skipped
    /// before the next attempt. Transient failures are not remembered.
    static let definitiveCooldown: TimeInterval = 5 * 60
    private static var definitiveFailures: [URL: Date] = [:]

    private enum Outcome {
        case image(UIImage, Data, URLResponse)
        case transient
        case definitive
        case cancelled
    }

    /// Loads from cache or network; stores successful responses in `shared`.
    /// Returns nil on failure. See the failure policy above.
    static func loadImage(from original: URL) async -> UIImage? {
        let url = normalized(original)
        let key = URLRequest(url: url)
        if let hit = shared.cachedResponse(for: key), let img = UIImage(data: hit.data), img.size.width > 0 {
            return img
        }
        if let failedAt = definitiveFailures[url] {
            if Date().timeIntervalSince(failedAt) < definitiveCooldown { return nil }
            definitiveFailures[url] = nil
        }
        for attempt in 0..<2 {
            switch await fetch(url) {
            case let .image(img, data, response):
                shared.storeCachedResponse(CachedURLResponse(response: response, data: data), for: key)
                return img
            case .definitive:
                definitiveFailures[url] = Date()
                return nil
            case .cancelled:
                return nil
            case .transient:
                guard attempt == 0 else { return nil }
                try? await Task.sleep(nanoseconds: 800_000_000)
                if Task.isCancelled { return nil }
            }
        }
        return nil
    }

    private static func fetch(_ url: URL) async -> Outcome {
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else { return .transient }
            switch http.statusCode {
            case 200..<300:
                guard let img = UIImage(data: data), img.size.width > 0 else {
                    // A 200 that is not an image: a captive portal, or a host
                    // serving an HTML error page with a 200.
                    print("[RemoteImageCache] non-image 200 url=\(url.absoluteString)")
                    return .definitive
                }
                return .image(img, data, response)
            case 408, 425, 429, 500..<600:
                print("[RemoteImageCache] transient HTTP \(http.statusCode) url=\(url.absoluteString)")
                return .transient
            default:
                print("[RemoteImageCache] HTTP \(http.statusCode) url=\(url.absoluteString)")
                return .definitive
            }
        } catch let error as URLError {
            switch error.code {
            case .cancelled: return .cancelled
            case .badURL, .unsupportedURL, .fileDoesNotExist: return .definitive
            default:
                print("[RemoteImageCache] transient URLError \(error.code.rawValue) url=\(url.absoluteString)")
                return .transient
            }
        } catch {
            return Task.isCancelled ? .cancelled : .transient
        }
    }

    static func prefetch(url: URL) async {
        _ = await loadImage(from: url)
    }
}

// MARK: - Single URL

/// Remote image with disk+memory caching (replaces `AsyncImage` for hot paths).
///
/// Three states: loading (spinner), loaded, failed. Failed is quiet and a tap
/// retries. Reopening the view also retries, because a failure is remembered
/// for at most `RemoteImageCache.definitiveCooldown`.
struct CachedAsyncImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    /// Shape of the loading / failed placeholder. A `.fit` image with no fixed
    /// frame takes its height from the photo, and before it loads there is no
    /// photo to take it from, so the placeholder needs a shape of its own.
    var placeholderAspectRatio: CGFloat? = nil

    @State private var image: UIImage?
    /// URL the current `image` was loaded for. A stale image from a previous
    /// URL must not suppress the reload when the view is reused with a new URL.
    @State private var loadedKey: String?
    @State private var failed = false
    /// Bumped by a tap on the failed state to re-run the load task.
    @State private var attempt = 0

    init(url: URL?, contentMode: ContentMode = .fill, placeholderAspectRatio: CGFloat? = nil) {
        self.url = url
        self.contentMode = contentMode
        self.placeholderAspectRatio = placeholderAspectRatio
        let hit = url.flatMap { RemoteImageCache.cachedUIImage(for: $0) }
        _image = State(initialValue: hit)
        _loadedKey = State(initialValue: hit != nil ? url?.absoluteString : nil)
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if failed {
                Color(.systemGray6)
                    .overlay {
                        Image(systemName: "arrow.clockwise")
                            .font(.appCaption)
                            .foregroundStyle(.tertiary)
                    }
                    .aspectRatio(placeholderAspectRatio, contentMode: .fit)
                    .contentShape(Rectangle())
                    .onTapGesture { attempt += 1 }
                    .accessibilityLabel("Image unavailable. Tap to retry.")
            } else {
                Color(.systemGray6)
                    .overlay { ProgressView().scaleEffect(0.7) }
                    .aspectRatio(placeholderAspectRatio, contentMode: .fit)
            }
        }
        .task(id: "\(url?.absoluteString ?? "_nil_")#\(attempt)") {
            guard let url else { image = nil; loadedKey = nil; failed = false; return }
            let key = url.absoluteString
            // Skip only if the image we hold is actually for THIS url.
            if image != nil, loadedKey == key { return }
            if let cached = RemoteImageCache.cachedUIImage(for: url) {
                image = cached
                loadedKey = key
                failed = false
                return
            }
            image = nil
            failed = false
            let loaded = await RemoteImageCache.loadImage(from: url)
            // A cancelled task (the view went away) must not paint a failure.
            if Task.isCancelled { return }
            image = loaded
            loadedKey = key
            failed = loaded == nil
        }
    }
}

// MARK: - First successful URL in a list

struct CachedFirstAvailableImage<Placeholder: View>: View {
    let urls: [URL]
    var contentMode: ContentMode = .fill
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?
    @State private var isLoading: Bool
    /// URL-list key the current `image` was loaded for. See CachedAsyncImage.
    @State private var loadedKey: String?

    init(urls: [URL], contentMode: ContentMode = .fill, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.urls = urls
        self.contentMode = contentMode
        self.placeholder = placeholder
        let hit = urls.lazy.compactMap { RemoteImageCache.cachedUIImage(for: $0) }.first
        _image = State(initialValue: hit)
        _isLoading = State(initialValue: hit == nil)
        _loadedKey = State(initialValue: hit != nil ? urls.map(\.absoluteString).joined(separator: "|") : nil)
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if isLoading {
                Color(.systemGray6)
                    .overlay { ProgressView().scaleEffect(0.7) }
            } else {
                placeholder()
            }
        }
        .task(id: urls.map(\.absoluteString).joined(separator: "|")) {
            let key = urls.map(\.absoluteString).joined(separator: "|")
            // Skip only if the image we hold is actually for THIS url list.
            if image != nil, loadedKey == key { return }
            image = nil
            isLoading = true
            for url in urls {
                if let cached = RemoteImageCache.cachedUIImage(for: url) {
                    image = cached
                    isLoading = false
                    loadedKey = key
                    return
                }
            }
            // No wall-clock race here any more: it cancelled slow downloads
            // before they could reach the cache, so they failed on every open.
            var loaded: UIImage?
            for url in urls {
                if let img = await RemoteImageCache.loadImage(from: url) { loaded = img; break }
                if Task.isCancelled { return }
            }
            if Task.isCancelled { return }
            image = loaded
            isLoading = false
            loadedKey = key
        }
    }
}

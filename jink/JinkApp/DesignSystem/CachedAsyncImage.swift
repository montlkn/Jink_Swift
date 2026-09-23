import SwiftUI
import UIKit

// MARK: - URL cache (shared disk + memory)

/// Central URL cache for remote photos (R2, user uploads, Street View, etc.).
enum RemoteImageCache {
    static let shared: URLCache = {
        URLCache(
            memoryCapacity: 40 * 1024 * 1024,
            diskCapacity: 150 * 1024 * 1024,
            diskPath: "jink_remote_images"
        )
    }()

    /// Negative cache — URLs we've already seen 404 / fail. Skipped on re-fetch.
    private static var failed: Set<String> = []
    private static let failedQueue = DispatchQueue(label: "jink.remoteImageCache.failed")

    static func isKnownFailed(_ url: URL) -> Bool {
        failedQueue.sync { failed.contains(url.absoluteString) }
    }

    private static func markFailed(_ url: URL) {
        failedQueue.sync { _ = failed.insert(url.absoluteString) }
    }

    static func cachedUIImage(for url: URL) -> UIImage? {
        let req = URLRequest(url: url, cachePolicy: .returnCacheDataDontLoad, timeoutInterval: 30)
        guard let hit = shared.cachedResponse(for: req) else { return nil }
        return UIImage(data: hit.data)
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = shared
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }()

    /// Loads from cache or network; stores successful responses in `shared`.
    static func loadImage(from url: URL) async -> UIImage? {
        if isKnownFailed(url) { return nil }
        let req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 45)
        if let hit = shared.cachedResponse(for: req), let img = UIImage(data: hit.data), img.size.width > 0 {
            return img
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200 ..< 400).contains(http.statusCode) else {
                markFailed(url)
                return nil
            }
            guard let img = UIImage(data: data), img.size.width > 0 else {
                markFailed(url)
                return nil
            }
            shared.storeCachedResponse(CachedURLResponse(response: response, data: data), for: req)
            return img
        } catch {
            markFailed(url)
            return nil
        }
    }

    static func prefetch(url: URL) async {
        _ = await loadImage(from: url)
    }
}

// MARK: - Single URL

/// Remote image with disk+memory caching (replaces `AsyncImage` for hot paths).
struct CachedAsyncImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?
    /// URL the current `image` was loaded for — a stale image from a previous
    /// URL must not suppress the reload when the view is reused with a new URL.
    @State private var loadedKey: String?

    init(url: URL?, contentMode: ContentMode = .fill) {
        self.url = url
        self.contentMode = contentMode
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
            } else {
                Color(.systemGray6)
                    .overlay { ProgressView().scaleEffect(0.7) }
            }
        }
        .task(id: url?.absoluteString ?? "_nil_") {
            guard let url else { image = nil; loadedKey = nil; return }
            let key = url.absoluteString
            // Skip only if the image we hold is actually for THIS url.
            if image != nil, loadedKey == key { return }
            if let cached = RemoteImageCache.cachedUIImage(for: url) {
                image = cached
                loadedKey = key
                return
            }
            if RemoteImageCache.isKnownFailed(url) { return }
            let loaded = await withImageTimeout(seconds: 4) {
                await RemoteImageCache.loadImage(from: url)
            }
            if let loaded { image = loaded }
        }
    }
}

// MARK: - Timeout helper

private func withImageTimeout(seconds: Double, operation: @escaping @Sendable () async -> UIImage?) async -> UIImage? {
    await withTaskGroup(of: UIImage?.self) { group in
        group.addTask { await operation() }
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return nil
        }
        let result = await group.next() ?? nil
        group.cancelAll()
        return result
    }
}

// MARK: - First successful URL in a list

struct CachedFirstAvailableImage<Placeholder: View>: View {
    let urls: [URL]
    var contentMode: ContentMode = .fill
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?
    @State private var isLoading: Bool
    /// URL-list key the current `image` was loaded for — see CachedAsyncImage.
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
            for url in urls {
                if RemoteImageCache.isKnownFailed(url) { continue }
                let loaded = await withImageTimeout(seconds: 4) {
                    await RemoteImageCache.loadImage(from: url)
                }
                if let loaded {
                    image = loaded
                    return
                }
            }
            isLoading = false
            loadedKey = key
        }
    }
}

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

    static func cachedUIImage(for url: URL) -> UIImage? {
        let req = URLRequest(url: url, cachePolicy: .returnCacheDataDontLoad, timeoutInterval: 30)
        guard let hit = shared.cachedResponse(for: req) else { return nil }
        return UIImage(data: hit.data)
    }

    /// Loads from cache or network; stores successful responses in `shared`.
    static func loadImage(from url: URL) async -> UIImage? {
        let req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 45)
        if let hit = shared.cachedResponse(for: req), let img = UIImage(data: hit.data), img.size.width > 0 {
            return img
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200 ..< 400).contains(http.statusCode) else { return nil }
            guard let img = UIImage(data: data), img.size.width > 0 else { return nil }
            shared.storeCachedResponse(CachedURLResponse(response: response, data: data), for: req)
            return img
        } catch {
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
            guard let url else { image = nil; return }
            // Serve from cache immediately — no blank flash on cell reuse
            if let cached = RemoteImageCache.cachedUIImage(for: url) {
                image = cached
                return
            }
            // Only blank while loading if we don't already have an image
            // (prevents stale image from previous URL flickering)
            image = nil
            image = await RemoteImageCache.loadImage(from: url)
        }
    }
}

// MARK: - First successful URL in a list

struct CachedFirstAvailableImage<Placeholder: View>: View {
    let urls: [URL]
    var contentMode: ContentMode = .fill
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: urls.map(\.absoluteString).joined(separator: "|")) {
            // Check all cache layers first — serve instantly, no blank flash
            for url in urls {
                if let cached = RemoteImageCache.cachedUIImage(for: url) {
                    image = cached
                    return
                }
            }
            // Nothing in cache — blank while we fetch
            image = nil
            for url in urls {
                if let loaded = await RemoteImageCache.loadImage(from: url) {
                    image = loaded
                    return
                }
            }
        }
    }
}

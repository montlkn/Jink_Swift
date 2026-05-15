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

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = shared
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }()

    /// Loads from cache or network; stores successful responses in `shared`.
    static func loadImage(from url: URL) async -> UIImage? {
        let req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 45)
        if let hit = shared.cachedResponse(for: req), let img = UIImage(data: hit.data), img.size.width > 0 {
            return img
        }
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else { return nil }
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

    init(url: URL?, contentMode: ContentMode = .fill) {
        self.url = url
        self.contentMode = contentMode
        let hit = url.flatMap { RemoteImageCache.cachedUIImage(for: $0) }
        _image = State(initialValue: hit)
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
            guard let url else { image = nil; return }
            // Don't clear an image already pre-populated from the sync init cache check
            if image != nil { return }
            if let cached = RemoteImageCache.cachedUIImage(for: url) {
                image = cached
                return
            }
            image = await withImageTimeout(seconds: 3) {
                await RemoteImageCache.loadImage(from: url)
            }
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

    init(urls: [URL], contentMode: ContentMode = .fill, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.urls = urls
        self.contentMode = contentMode
        self.placeholder = placeholder
        let hit = urls.lazy.compactMap { RemoteImageCache.cachedUIImage(for: $0) }.first
        _image = State(initialValue: hit)
        _isLoading = State(initialValue: hit == nil)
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
            // Don't clear an image already pre-populated from the sync init cache check
            if image != nil { isLoading = false; return }
            isLoading = true
            for url in urls {
                if let cached = RemoteImageCache.cachedUIImage(for: url) {
                    image = cached
                    isLoading = false
                    return
                }
            }
            image = await withImageTimeout(seconds: 3) {
                for url in urls {
                    if let loaded = await RemoteImageCache.loadImage(from: url) { return loaded }
                }
                return nil
            }
            isLoading = false
        }
    }
}

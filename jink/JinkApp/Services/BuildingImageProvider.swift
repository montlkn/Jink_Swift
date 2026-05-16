import Foundation
import UIKit
import MapKit

// Top-down image source for buildings. Resolves once per BIN per session.
// Fallback chain: Apple Look Around → R2 0deg_40pitch → R2 0deg_0pitch → .unavailable.
// No Google Street View — that path is intentionally removed.

enum BuildingImage {
    case lookAround(MKLookAroundScene)
    case bytes(UIImage)
    case unavailable
}

actor BuildingImageProvider {
    static let shared = BuildingImageProvider()

    private var cache: [String: BuildingImage] = [:]
    private var inflight: [String: Task<BuildingImage, Never>] = [:]

    // Diagnostic counters (read via `stats()` from any context for verification).
    private var resolveCount = 0
    private var cacheHitCount = 0

    private init() {}

    func stats() -> (resolves: Int, hits: Int, entries: Int) {
        (resolveCount, cacheHitCount, cache.count)
    }

    func image(for bin: String, lat: Double?, lng: Double?) async -> BuildingImage {
        let key = Self.normalize(bin)
        guard !key.isEmpty else { return .unavailable }

        if let hit = cache[key] {
            cacheHitCount += 1
            return hit
        }
        if let task = inflight[key] {
            return await task.value
        }

        resolveCount += 1
        let task = Task<BuildingImage, Never> { [key, lat, lng] in
            await Self.resolve(bin: key, lat: lat, lng: lng)
        }
        inflight[key] = task
        let resolved = await task.value
        inflight[key] = nil
        cache[key] = resolved
        return resolved
    }

    nonisolated func prime(bin: String, lat: Double, lng: Double) {
        Task.detached(priority: .utility) {
            _ = await BuildingImageProvider.shared.image(for: bin, lat: lat, lng: lng)
        }
    }

    // MARK: - Resolution

    private static func resolve(bin: String, lat: Double?, lng: Double?) async -> BuildingImage {
        if let lat, let lng {
            let coord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
            let request = MKLookAroundSceneRequest(coordinate: coord)
            if let scene = try? await request.scene {
                return .lookAround(scene)
            }
        }
        let candidates = [
            "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(bin)/0deg_40pitch.jpg",
            "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(bin)/0deg_0pitch.jpg"
        ]
        for str in candidates {
            guard let url = URL(string: str) else { continue }
            if let img = await RemoteImageCache.loadImage(from: url) {
                return .bytes(img)
            }
        }
        return .unavailable
    }

    private static func normalize(_ bin: String) -> String {
        bin.replacingOccurrences(of: ".0", with: "").trimmingCharacters(in: .whitespaces)
    }
}

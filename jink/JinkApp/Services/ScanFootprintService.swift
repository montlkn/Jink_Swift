import Foundation
import CoreLocation
import Supabase

/// A building footprint from the static R2 tile set, ready for the AR
/// overlay and the local map picker.
struct FootprintBuilding: Identifiable {
    let bin: String
    let name: String?
    /// Roof height in metres when the footprint source knows it.
    let heightM: Double?
    let centroid: CLLocationCoordinate2D
    /// Outer ring(s) of the footprint polygon(s), simplified ~0.5m.
    let rings: [[CLLocationCoordinate2D]]

    var id: String { bin }
}

/// On-device footprint delivery: fetches pre-sliced building-footprint tiles
/// from R2 (static files, CDN-cached, no server on the critical path) and
/// caches them for instant reuse.
///
/// Tile contract — must stay in sync with
/// `nyc_scan/scripts/generate_footprint_tiles.py`:
///   cell  = 0.005° lat × 0.005° lng, key "{floor(lat/Δ)}_{floor(lng/Δ)}"
///   URL   = {base}/footprints/v1/{key}.json  (gzip, long Cache-Control)
///   entry = { b: bin, n?: name, h?: height_m, c: [lat,lng], r: [[[lat,lng]]] }
///
/// HTTP-level disk caching comes free from URLCache honouring the tiles'
/// 30-day Cache-Control; on top of that an in-memory layer makes repeat
/// queries during one session allocation-free.
actor ScanFootprintService {
    static let shared = ScanFootprintService()

    private static let cellDegrees = 0.005
    private static let baseURL = "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/footprints/v1"

    private var memoryCache: [String: [FootprintBuilding]] = [:]
    /// Cell keys whose coverage miss was already reported this session.
    private var reportedMissKeys: Set<String> = []

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        // Tiles are small (~10–300KB gz) but numerous; give URLCache room so
        // a whole neighbourhood survives app restarts.
        config.urlCache = URLCache(
            memoryCapacity: 8 * 1024 * 1024,
            diskCapacity: 128 * 1024 * 1024
        )
        config.requestCachePolicy = .useProtocolCachePolicy
        session = URLSession(configuration: config)
    }

    // MARK: - Public API

    /// All buildings in the 3×3 tile neighbourhood around `coordinate` —
    /// covers ≥400m in every direction, comfortably beyond the overlay's
    /// 150m label range. Cells fetch in parallel; failed cells are skipped
    /// (the overlay degrades to fewer candidates rather than erroring).
    func buildings(around coordinate: CLLocationCoordinate2D) async -> [FootprintBuilding] {
        let keys = Self.neighborhoodKeys(around: coordinate)
        return await withTaskGroup(of: [FootprintBuilding].self) { group in
            for key in keys {
                group.addTask { await self.tile(forKey: key) }
            }
            var all: [FootprintBuilding] = []
            for await tile in group { all.append(contentsOf: tile) }
            if all.isEmpty { reportCoverageMiss(at: coordinate) }
            return all
        }
    }

    /// A user standing somewhere with an entirely empty 3×3 neighbourhood is
    /// a real coverage hole (people don't scan from open water) — breadcrumb
    /// it so tile-generation gaps surface before users report "approx" labels.
    /// Fire-and-forget; write-only table, once per cell per session.
    private func reportCoverageMiss(at coordinate: CLLocationCoordinate2D) {
        let key = Self.cellKey(for: coordinate)
        guard !reportedMissKeys.contains(key) else { return }
        reportedMissKeys.insert(key)
        Task.detached(priority: .utility) {
            try? await SupabaseService.shared.buildingsClient
                .from("footprint_tile_misses")
                .insert([
                    "cell_key": AnyJSON.string(key),
                    "lat": AnyJSON.double(coordinate.latitude),
                    "lng": AnyJSON.double(coordinate.longitude)
                ])
                .execute()
        }
    }

    /// Warm the cache for the user's current area (call on scan-tab appear).
    nonisolated func prefetch(around coordinate: CLLocationCoordinate2D) {
        Task.detached(priority: .utility) {
            _ = await self.buildings(around: coordinate)
        }
    }

    // MARK: - Tiles

    static func cellKey(for coordinate: CLLocationCoordinate2D) -> String {
        let latIdx = Int(floor(coordinate.latitude / cellDegrees))
        let lngIdx = Int(floor(coordinate.longitude / cellDegrees))
        return "\(latIdx)_\(lngIdx)"
    }

    private static func neighborhoodKeys(around coordinate: CLLocationCoordinate2D) -> [String] {
        let latIdx = Int(floor(coordinate.latitude / cellDegrees))
        let lngIdx = Int(floor(coordinate.longitude / cellDegrees))
        var keys: [String] = []
        for dLat in -1...1 {
            for dLng in -1...1 {
                keys.append("\(latIdx + dLat)_\(lngIdx + dLng)")
            }
        }
        return keys
    }

    private func tile(forKey key: String) async -> [FootprintBuilding] {
        if let cached = memoryCache[key] { return cached }

        guard let url = URL(string: "\(Self.baseURL)/\(key).json") else { return [] }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                // 404 = water / outside coverage — cache empty so we don't re-hit.
                memoryCache[key] = []
                return []
            }
            let entries = try JSONDecoder().decode([TileEntry].self, from: data)
            let buildings = entries.compactMap { $0.building }
            memoryCache[key] = buildings
            return buildings
        } catch {
            print("[ScanFootprintService] tile \(key) failed: \(error)")
            return []
        }
    }

    // MARK: - Decoding

    private struct TileEntry: Decodable {
        let b: String
        let n: String?
        let h: Double?
        let c: [Double]
        let r: [[[Double]]]

        var building: FootprintBuilding? {
            guard c.count == 2 else { return nil }
            return FootprintBuilding(
                bin: b,
                name: n,
                heightM: h,
                centroid: CLLocationCoordinate2D(latitude: c[0], longitude: c[1]),
                rings: r.map { ring in
                    ring.compactMap { pt in
                        pt.count == 2
                            ? CLLocationCoordinate2D(latitude: pt[0], longitude: pt[1])
                            : nil
                    }
                }
            )
        }
    }
}

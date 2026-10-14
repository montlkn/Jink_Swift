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

// MARK: - Street address for any footprint

/// Street address for a footprint BIN, from NYC Planning's public geosearch.
///
/// The footprint tiles carry geometry only (`n` is empty on every entry), and
/// our own table names ~35k curated buildings out of ~1M footprints. So every
/// other building in the AR picker read "UNNAMED BUILDING", and a row of them
/// with the same Look Around photo looked like one building listed six times.
/// Geosearch's reverse lookup returns PAD addresses tagged with their BIN, so
/// the match is exact, never "the nearest address to this point".
actor BinAddressService {
    static let shared = BinAddressService()

    private var cache: [String: String] = [:]
    private var misses: Set<String> = []
    private var inflight: [String: Task<String?, Never>] = [:]

    func address(bin: String, near coordinate: CLLocationCoordinate2D) async -> String? {
        if let hit = cache[bin] { return hit }
        if misses.contains(bin) { return nil }
        if let running = inflight[bin] { return await running.value }
        let task = Task { await Self.lookup(bin: bin, near: coordinate) }
        inflight[bin] = task
        let result = await task.value
        inflight[bin] = nil
        if let result { cache[bin] = result } else { misses.insert(bin) }
        return result
    }

    private static func lookup(bin: String, near c: CLLocationCoordinate2D) async -> String? {
        var comps = URLComponents(string: "https://geosearch.planninglabs.nyc/v2/reverse")
        comps?.queryItems = [
            .init(name: "point.lat", value: String(c.latitude)),
            .init(name: "point.lon", value: String(c.longitude)),
            .init(name: "size", value: "20"),
        ]
        guard let url = comps?.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(Response.self, from: data)
        else { return nil }
        let matches = decoded.features
            .filter { $0.properties.addendum?.pad?.bin == bin }
            .compactMap { $0.properties.label.split(separator: ",").first.map(String.init) }
        guard let low = matches.min(by: { houseNumber($0) < houseNumber($1) }) else { return nil }
        // One building, several doors on the same street ("39-39" to "39-43
        // 47 AVENUE"): show the range. Showing only the lowest named a
        // neighbour's door for half the people standing in front of it.
        let street = streetPart(low)
        let sameStreet = matches.filter { streetPart($0) == street }
        if let high = sameStreet.max(by: { houseNumber($0) < houseNumber($1) }),
           houseNumber(high) != houseNumber(low) {
            return formatted("\(numberPart(low))–\(numberPart(high)) \(street)")
        }
        return formatted(low)
    }

    /// "39-43 47 AVENUE" -> 3943, so Queens hyphenated numbers sort right.
    /// Reading only up to the hyphen made 39-39 and 39-43 both "39".
    private static func houseNumber(_ s: String) -> Int {
        Int(numberPart(s).filter(\.isNumber)) ?? .max
    }

    private static func numberPart(_ s: String) -> String {
        String(s.split(separator: " ").first ?? "")
    }

    private static func streetPart(_ s: String) -> String {
        s.split(separator: " ").dropFirst().joined(separator: " ")
    }

    /// "23 WEST 39 STREET" → "23 West 39th Street". A number that follows a
    /// compass direction is a street number, so it takes an ordinal suffix.
    static func formatted(_ raw: String) -> String {
        let words = raw.split(separator: " ").map { String($0).capitalized }
        let directions: Set<String> = ["West", "East", "North", "South"]
        var out: [String] = []
        for (i, w) in words.enumerated() {
            if i > 0, directions.contains(words[i - 1]), let n = Int(w) {
                out.append(ordinal(n))
            } else {
                out.append(w)
            }
        }
        return out.joined(separator: " ")
    }

    private static func ordinal(_ n: Int) -> String {
        let suffix: String
        switch (n % 100, n % 10) {
        case (11...13, _): suffix = "th"
        case (_, 1): suffix = "st"
        case (_, 2): suffix = "nd"
        case (_, 3): suffix = "rd"
        default: suffix = "th"
        }
        return "\(n)\(suffix)"
    }

    private struct Response: Decodable {
        struct Feature: Decodable {
            struct Properties: Decodable {
                struct Addendum: Decodable {
                    struct Pad: Decodable { let bin: String? }
                    let pad: Pad?
                }
                let label: String
                let addendum: Addendum?
            }
            let properties: Properties
        }
        let features: [Feature]
    }
}

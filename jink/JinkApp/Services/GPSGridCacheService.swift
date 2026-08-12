import Foundation
import CoreLocation
import Supabase

struct NearbyResponse: Decodable, Sendable {
    let bin: String
}

@Observable
final class GPSGridCacheService {
    static let shared = GPSGridCacheService()
    private var cache: [String: Building] = [:]       // bin → Building
    private var cacheCenter: CLLocationCoordinate2D?
    private var lastRefresh: Date?

    // Disk persistence — last-seen constellation survives a hard close so the
    // map paints instantly on reopen instead of blank-then-pop. In-memory cache
    // is the source of truth; disk is a best-effort mirror, debounced on write.
    private static let persistFilename = "gps_grid_cache.json"
    private static let maxPersistedBuildings = 2000
    private var persistTask: Task<Void, Never>?

    private static var persistURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?.appendingPathComponent(persistFilename)
    }

    private init() {}

    /// Populate the in-memory cache from the last persisted snapshot. Call once
    /// at app launch (before MapView's .task) so `allBuildings` is non-empty on
    /// cold start. Best-effort — a missing or corrupt file is silently ignored.
    func loadFromDisk() {
        guard cache.isEmpty, let url = Self.persistURL,
              let data = try? Data(contentsOf: url),
              let buildings = try? JSONDecoder().decode([Building].self, from: data)
        else { return }
        for b in buildings {
            let binStr = b.bin.replacingOccurrences(of: ".0", with: "")
            cache[binStr] = b
        }
        print("[GPSGridCacheService] Loaded \(cache.count) buildings from disk")
    }

    /// Debounced write of the current cache to disk. Coalesces bursts of
    /// `mergeBuildings` calls into a single off-main write.
    private func schedulePersist() {
        persistTask?.cancel()
        let snapshot = Array(cache.values).suffix(Self.maxPersistedBuildings)
        persistTask = Task.detached(priority: .background) {
            try? await Task.sleep(nanoseconds: 1_500_000_000) // 1.5s debounce
            guard !Task.isCancelled, let url = Self.persistURL else { return }
            guard let data = try? JSONEncoder().encode(Array(snapshot)) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    func initialize(lat: Double, lng: Double) async {
        guard shouldRefresh(lat: lat, lng: lng) else { return }

        do {
            let fields = "bin, building_name, address, architect, year_built, style, storytelling, landmark, mat_prim, building_type, geocoded_lat, geocoded_lng, primary_aesthetic, secondary_aesthetic, normalized_profile, colloquial_names"
            var results: [Building] = []
            
            let params: [String: AnyJSON] = [
                "lat": .double(lat),
                "lng": .double(lng),
                "radius_km": .double(0.3),
                "max_results": .integer(200)
            ]
            
            do {
                // Try PostGIS RPC first
                let nearbyRows: [NearbyResponse] = try await SupabaseService.shared.buildingsClient
                    .rpc("nearby_buildings", params: params)
                    .execute()
                    .value
                
                let bins = nearbyRows.map { $0.bin }
                if !bins.isEmpty {
                    results = await BuildingQueryService.shared.buildings(bins: bins)
                }
            } catch {
                print("[GPSGridCacheService] RPC failed, falling back to bounding box: \(error.localizedDescription)")
                // This fallback used to return NOTHING, always. geocoded_lat and
                // geocoded_lng are TEXT columns, so `.gte`/`.lte` compared them
                // as strings — and for NYC's negative longitudes lexical order
                // is inverted, making `lng >= min AND lng <= max` unsatisfiable.
                // So every time the nearby_buildings RPC failed, the grid cache
                // silently loaded zero buildings while logging as though it had
                // recovered, starving both the map and the AR candidate list.
                results = await BuildingQueryService.shared.buildings(
                    minLat: lat - 0.002, maxLat: lat + 0.002,
                    minLng: lng - 0.002, maxLng: lng + 0.002,
                    limit: 200
                )
            }

            mergeBuildings(results)
            self.cacheCenter = CLLocationCoordinate2D(latitude: lat, longitude: lng)
            self.lastRefresh = Date()
            print("[GPSGridCacheService] Refreshed cache with \(results.count) buildings")
        } catch {
            print("[GPSGridCacheService] Error initializing cache: \(error.localizedDescription)")
        }
    }

    var allBuildings: [Building] { Array(cache.values) }

    /// Cached buildings within `radiusKm` of a coordinate.
    ///
    /// The cache accumulates every building fetched anywhere, across sessions
    /// (up to `maxPersistedBuildings`), so `allBuildings` is a citywide set with
    /// no relation to where the user is looking. Handing that straight to the
    /// map painted every previously-visited neighborhood over the current
    /// viewport for the moment before the RPC landed — the "100 pins appear,
    /// then settle to 20" churn. Callers rendering a viewport must use this.
    func buildings(near coordinate: CLLocationCoordinate2D, radiusKm: Double) -> [Building] {
        let center = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let radiusM = radiusKm * 1000
        // `.sorted` is not cosmetic. `cache` is a Dictionary, so `.values` comes
        // back in hash order, which changes on any rehash — and `mergeBuildings`
        // inserts on every fetch. That unordered array becomes `vm.buildings`
        // and feeds an order-sensitive per-cell cap in `computeMapItems`, which
        // takes the first N. Same region, same data, a different set of dots
        // every load: the "map re-picks itself while standing still" bug.
        return cache.values.filter { b in
            guard let lat = b.latitude, let lng = b.longitude else { return false }
            return center.distance(from: CLLocation(latitude: lat, longitude: lng)) <= radiusM
        }
        .sorted { $0.bin < $1.bin }
    }

    func findByBIN(_ bin: String?) -> Building? {
        guard let bin = bin, !bin.isEmpty, bin != "unknown" else { return nil }
        let binStr = bin.replacingOccurrences(of: ".0", with: "")
        return cache[binStr] ?? cache["\(binStr).0"]
    }

    func findByGPS(lat: Double, lng: Double, radiusM: Double = 30) -> Building? {
        let center = CLLocation(latitude: lat, longitude: lng)
        var closest: Building? = nil
        var minDistance: Double = radiusM

        for building in cache.values {
            guard let bLat = building.latitude, let bLng = building.longitude else { continue }
            let bLoc = CLLocation(latitude: bLat, longitude: bLng)
            let dist = center.distance(from: bLoc)
            if dist <= minDistance {
                minDistance = dist
                closest = building
            }
        }
        return closest
    }

    func shouldRefresh(lat: Double, lng: Double) -> Bool {
        // >100m moved OR >30min old
        if lastRefresh == nil || cacheCenter == nil { return true }
        
        if let refresh = lastRefresh, Date().timeIntervalSince(refresh) > 30 * 60 {
            return true
        }

        if let center = cacheCenter {
            let currentLoc = CLLocation(latitude: lat, longitude: lng)
            let centerLoc = CLLocation(latitude: center.latitude, longitude: center.longitude)
            if currentLoc.distance(from: centerLoc) > 100 {
                return true
            }
        }

        return false
    }

    func mergeBuildings(_ buildings: [Building]) {
        for building in buildings {
            let binStr = building.bin.replacingOccurrences(of: ".0", with: "")
            cache[binStr] = building
        }
        schedulePersist()
    }
}

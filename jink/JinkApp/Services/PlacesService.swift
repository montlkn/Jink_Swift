import Foundation
import Supabase

// MARK: - PlacesService
//
// Fetches the `places` layer (parks + cemeteries as named areas) from the
// BUILDINGS Supabase project via the `places_near` RPC. Mirrors
// `KitCanonService`'s shape: an `actor` so the RPC decode runs off the main
// thread, with a small LRU cache keyed by a quantised tile so pan-backs skip
// the network.
//
// The seed set is tiny (~43 rows citywide), so a single 6km fetch essentially
// covers any city-zoom viewport. We still key the cache by tile in case the
// set grows.
actor PlacesService {
    static let shared = PlacesService()
    private init() {}

    // MARK: Cache
    private struct CacheKey: Hashable {
        let latCell: Int
        let lngCell: Int
        let radiusBucket: Int
    }
    private var cache: [CacheKey: [Place]] = [:]
    private var cacheOrder: [CacheKey] = []
    private let cacheCapacity = 12
    /// ~1km grid — coarse, because the data set is sparse and city-scale.
    private static let cacheCellDeg = 0.01

    private func makeKey(lat: Double, lng: Double, radiusMeters: Int) -> CacheKey {
        CacheKey(
            latCell: Int((lat / Self.cacheCellDeg).rounded()),
            lngCell: Int((lng / Self.cacheCellDeg).rounded()),
            radiusBucket: radiusMeters / 1000
        )
    }

    private func store(_ places: [Place], for key: CacheKey) {
        if cache[key] == nil { cacheOrder.append(key) }
        cache[key] = places
        while cacheOrder.count > cacheCapacity {
            cache.removeValue(forKey: cacheOrder.removeFirst())
        }
    }

    func invalidateCache() {
        cache.removeAll()
        cacheOrder.removeAll()
    }

    /// Fetch parks + cemeteries near a coordinate, nearest first.
    /// Radius defaults wide (6km) so a city-zoom viewport is covered in one call.
    /// One place by id, for a search result tapped. nil when it can't be read.
    func place(id: String) async -> Place? {
        do {
            let rows: [Place] = try await SupabaseService.shared.buildingsClient
                .from("places")
                .select("id, name, kind, borough, acres, lat, lng, wikipedia")
                .eq("id", value: id)
                .limit(1)
                .execute()
                .value
            return rows.first
        } catch {
            print("[PlacesService] place(id:) failed: \(error)")
            return nil
        }
    }

    func fetchPlaces(
        near coord: (lat: Double, lng: Double),
        radiusMeters: Int = 6000
    ) async -> [Place] {
        let key = makeKey(lat: coord.lat, lng: coord.lng, radiusMeters: radiusMeters)
        if let hit = cache[key] {
            return hit
        }

        let params: [String: AnyJSON] = [
            "center_lat": .double(coord.lat),
            "center_lng": .double(coord.lng),
            "radius_m": .double(Double(radiusMeters))
        ]

        do {
            let response = try await SupabaseService.shared.buildingsClient
                .rpc("places_near", params: params)
                .execute()
            let places = try JSONDecoder().decode([Place].self, from: response.data)
            store(places, for: key)
            print("[PlacesService] fetched \(places.count) places near (\(coord.lat), \(coord.lng))")
            return places
        } catch {
            print("[PlacesService] ❌ places_near RPC failed: \(error)")
            return []
        }
    }
}

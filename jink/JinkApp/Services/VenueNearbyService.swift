import Foundation
import CoreLocation

/// Venues of a given kind near a point, from our own Foursquare corpus.
///
/// This replaces the MKLocalSearch path for the wheel, and the reason is the
/// building join. Every row in `venues` was geo-joined to its host building at
/// ingest, so `bin`, `building_year` and `building_style` arrive already
/// attached. The wheel used to approximate that on device by searching Apple
/// POIs and pairing each one with whatever canon building sat within 90m — a
/// guess at a join that already exists, computed correctly, server-side.
///
/// The owned rows also carry `fsq_id`, `website` and `tel`, none of which
/// MKLocalSearch returns, and the corpus is Foursquare Open Source Places
/// (Apache-2.0), so it is ours to store and query rather than rented per call.
///
/// What it does NOT carry is opening hours. The FSQ open dataset has identity
/// and contact details only, exactly like Apple's. Nothing here claims a place
/// is open.
actor VenueNearbyService {
    static let shared = VenueNearbyService()

    struct Venue: Decodable {
        let fsqId: String
        let name: String
        let category: String?
        let snippet: String?
        let lat: Double?
        let lng: Double?
        let bin: String?
        let bbl: String?
        let buildingYear: Int?
        let buildingStyle: String?
        let distM: Double?

        enum CodingKeys: String, CodingKey {
            case fsqId = "fsq_id", name, category, snippet, lat, lng
            case bin, bbl
            case buildingYear = "building_year"
            case buildingStyle = "building_style"
            case distM = "dist_m"
        }

        var coordinate: CLLocationCoordinate2D? {
            guard let lat, let lng else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lng)
        }
    }

    private var base: String {
        (Bundle.main.object(forInfoDictionaryKey: "SCAN_API_URL") as? String)
            .flatMap { $0.hasPrefix("$(") || $0.isEmpty ? nil : $0 }
            ?? "https://nycscanning-production.up.railway.app"
    }

    /// Empty on any failure, so the caller falls back to Apple exactly as the
    /// backend's own docstring intends. A route that loses its venues is worse
    /// than a route built from a second-choice source.
    func nearby(
        categories: [String],
        near coord: CLLocationCoordinate2D,
        radiusMeters: Double = 800,
        limit: Int = 30,
        requireBuilding: Bool = true
    ) async -> [Venue] {
        guard !categories.isEmpty else { return [] }
        var c = URLComponents(string: base + "/api/search/venues/nearby")
        c?.queryItems = [
            .init(name: "lat", value: String(coord.latitude)),
            .init(name: "lng", value: String(coord.longitude)),
            .init(name: "categories", value: categories.joined(separator: ",")),
            .init(name: "radius_m", value: String(Int(radiusMeters))),
            .init(name: "limit", value: String(limit)),
            // The provenance join is the whole point of preferring this source,
            // so a venue with no host building is not worth taking over an
            // Apple result that at least gets anchored on device.
            .init(name: "require_building", value: requireBuilding ? "true" : "false"),
        ]
        guard let url = c?.url else { return [] }

        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            return try JSONDecoder().decode([Venue].self, from: data)
        } catch {
            print("[VenueNearby] failed: \(error.localizedDescription)")
            return []
        }
    }
}

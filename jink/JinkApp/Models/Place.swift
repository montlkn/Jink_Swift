import Foundation
import CoreLocation

// MARK: - Place
//
// A named AREA on the map — a park or cemetery — as opposed to a building
// footprint. Backed by the `places` table on the BUILDINGS Supabase project
// and fetched via the `places_near` RPC. Distinct from `Building` because a
// place has no BIN/BBL, no aesthetic profile, and its lore is anchored on a
// Wikipedia article rather than the scan/narrative pipeline.
//
// v1 seed = flagship parks (NYC Parks Properties) + notable cemeteries (OSM).
// See supabase/migrations/20260719_places_layer_BUILDINGS_DB.sql.

struct Place: Identifiable, Decodable, Sendable, Hashable {
    let id: String
    let name: String
    let kind: Kind
    let borough: String?
    let acres: Double?
    let latitude: Double
    let longitude: Double
    /// Wikipedia article slug (e.g. "Green-Wood Cemetery") — the lore anchor.
    let wikipedia: String?
    /// Metres from the query center, when returned by `places_near`.
    let distanceMeters: Double?

    enum Kind: String, Decodable, Sendable {
        case park
        case cemetery
        /// A single notable structure (skybridge, folly, monument, …) rather
        /// than a park/cemetery area — the catch-all for map-worthy places
        /// that aren't a taxlot building and don't fit either area kind.
        case landmark

        var label: String {
            switch self {
            case .park:     return "PARK"
            case .cemetery: return "CEMETERY"
            case .landmark: return "LANDMARK"
            }
        }
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// The canonical Wikipedia URL for this place, if a slug is present.
    var wikipediaURL: URL? {
        guard let slug = wikipedia, !slug.isEmpty else { return nil }
        let path = slug.replacingOccurrences(of: " ", with: "_")
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "https://en.wikipedia.org/wiki/\(encoded)")
    }

    enum CodingKeys: String, CodingKey {
        case id, name, kind, borough, acres, wikipedia
        case latitude = "lat"
        case longitude = "lng"
        case distanceMeters = "distance_m"
    }
}

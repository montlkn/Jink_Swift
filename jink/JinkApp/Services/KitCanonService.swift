import Foundation
import Supabase

// MARK: - KitCanonService
// Calls the `kit_canon_near` Postgres function on the buildings Supabase
// project. Returns landmarks scored by the Jink-flavored composite (merit +
// surprise − search-interest), tagged with whether they're a Kit pick or a
// tourist-fame ghost. The MapView uses these tags to apply the three-tier
// visual treatment (picks, ghosts, default).
//
// At city zoom we pull a wide radius (~4km) so a Manhattan-scale view has
// enough buildings for both picks and ghosts to render coherently.

@MainActor
final class KitCanonService {
    static let shared = KitCanonService()
    private init() {}

    /// Result row from the kit_canon_near RPC.
    struct CanonRow: Decodable, Identifiable {
        let bin: String
        let bbl: String?
        let buildingName: String?
        let address: String?
        let style: String?
        let yearBuilt: String?
        let primaryAesthetic: String?
        let secondaryAesthetic: String?
        let geocodedLat: String?
        let geocodedLng: String?
        let heroImageUrl: String?
        let normalizedProfile: AestheticProfile?
        let landmark: String?
        let borough: String?
        let jinkScore: Double?
        let isPick: Bool
        let isGhost: Bool

        var id: String { bin }
        var latitude: Double? { geocodedLat.flatMap(Double.init) }
        var longitude: Double? { geocodedLng.flatMap(Double.init) }

        enum CodingKeys: String, CodingKey {
            case bin, bbl
            case buildingName = "building_name"
            case address, style
            case yearBuilt = "year_built"
            case primaryAesthetic = "primary_aesthetic"
            case secondaryAesthetic = "secondary_aesthetic"
            case geocodedLat = "geocoded_lat"
            case geocodedLng = "geocoded_lng"
            case heroImageUrl = "hero_image_url"
            case normalizedProfile = "normalized_profile"
            case landmark, borough
            case jinkScore = "jink_score"
            case isPick = "is_pick"
            case isGhost = "is_ghost"
        }

        /// Convert to the app's `Building` model. Lossy in one direction:
        /// `isPick` / `isGhost` are carried separately on the result struct.
        func toBuilding() -> Building? {
            guard let lat = latitude, let lng = longitude else { return nil }
            return Building(
                bin: bin,
                bbl: bbl,
                name: buildingName,
                address: address,
                architect: nil,
                yearBuilt: yearBuilt,
                style: style,
                description: nil,
                aestheticProfile: normalizedProfile,
                latitude: lat,
                longitude: lng,
                materials: nil,
                use: nil,
                landmark: landmark,
                historicDistrict: nil,
                borough: borough,
                primaryAesthetic: primaryAesthetic,
                secondaryAesthetic: secondaryAesthetic,
                heroImageUrl: heroImageUrl
            )
        }
    }

    struct CanonResult {
        let buildings: [Building]
        let picks: Set<String>   // BINs flagged is_pick
        let ghosts: Set<String>  // BINs flagged is_ghost
    }

    /// Fetch the Kit canon near a coordinate. Returns picks + ghosts + the
    /// rest mixed together; callers consult the picks/ghosts sets for
    /// visual treatment.
    func fetchCanon(
        near coord: (lat: Double, lng: Double),
        radiusMeters: Int = 4000,
        limit: Int = 200,
        userVector: [Double]? = nil
    ) async -> CanonResult? {
        var params: [String: AnyJSON] = [
            "in_lat": .double(coord.lat),
            "in_lng": .double(coord.lng),
            "in_radius_meters": .integer(radiusMeters),
            "in_limit": .integer(limit)
        ]

        // Pass the user's aesthetic vector if available so the RPC biases
        // picks by archetype cosine similarity.
        if let v = userVector, v.count == 9 {
            // Postgres `vector` literal: '[v1,v2,...]'
            let literal = "[" + v.map { String(format: "%.6f", $0) }.joined(separator: ",") + "]"
            params["in_user_vector"] = .string(literal)
            params["in_archetype_weight"] = .double(0.6)
        }

        do {
            let rows: [CanonRow] = try await SupabaseService.shared.buildingsClient
                .rpc("kit_canon_near", params: params)
                .execute()
                .value

            var picks = Set<String>()
            var ghosts = Set<String>()
            var buildings: [Building] = []
            buildings.reserveCapacity(rows.count)

            for row in rows {
                if let b = row.toBuilding() {
                    buildings.append(b)
                    if row.isPick { picks.insert(b.bin) }
                    if row.isGhost { ghosts.insert(b.bin) }
                }
            }

            print("[KitCanonService] fetched \(buildings.count) buildings: \(picks.count) picks, \(ghosts.count) ghosts")
            return CanonResult(buildings: buildings, picks: picks, ghosts: ghosts)
        } catch {
            print("[KitCanonService] kit_canon_near RPC failed: \(error)")
            return nil
        }
    }
}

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
    /// Per-pick component breakdown returned by `kit_canon_near`. Used to
    /// derive Kit's "why this" line in the detail sheet without an LLM call.
    /// Values are 0..100 norms from the buildings DB. Optional because the
    /// underlying columns can be null when the building hasn't been scored.
    struct ScoreComponents: Equatable, Sendable {
        let merit: Double      // architectural_merit_norm
        let surprise: Double   // contextual_surprise_norm
        let fame: Double       // fame_score (search_interest + pageview)

        /// Deterministic one-line reason in Kit's voice. No LLM. The rule
        /// table below is hand-tuned to keep the lines surprising rather
        /// than templated — same components shouldn't always land the same
        /// sentence. All thresholds are in the 0..100 norm space.
        ///
        /// Iteration target: roughly 8 distinct lines so a user browsing
        /// 10–20 picks sees variety, not a refrain. Add new conditions at
        /// the top — order matters; first match wins.
        var kitReadLine: String { kitReadLine(for: nil) }

        /// Building-aware variant. When `building` is provided we use the
        /// architect / year-built / borough to vary the line further, so a
        /// user browsing 20 picks doesn't keep seeing the same sentence. The
        /// BIN seeds a deterministic pick within each bucket so a given
        /// building always lands on the same line across sessions.
        func kitReadLine(for building: Building?) -> String {
            let highMerit = merit >= 70
            let midMerit  = merit >= 45
            let highSurprise = surprise >= 70
            let midSurprise  = surprise >= 45
            let lowFame   = fame < 25
            let highFame  = fame >= 60

            let architect = building?.architect?.trimmingCharacters(in: .whitespaces)
            let hasArchitect = (architect?.isEmpty == false) && architect != "Unknown" && architect != "0"
            let year: Int? = building?.yearBuilt.flatMap { raw in
                Int(raw.replacingOccurrences(of: ".0", with: ""))
            }.flatMap { y in (y > 1700 && y < 2100) ? y : nil }
            let prewar = year.map { $0 < 1945 }  == true
            let postwar = year.map { $0 >= 1945 && $0 < 1980 } == true
            let recent = year.map { $0 >= 1990 } == true

            // Deterministic seed per BIN so the same pick always lands on the
            // same variant. xorshift on the BIN's UTF-8 sum is plenty.
            let seed: Int = {
                guard let bin = building?.bin else { return 0 }
                return bin.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
            }()
            func pick(_ options: [String]) -> String {
                guard !options.isEmpty else { return "" }
                return options[abs(seed) % options.count]
            }

            // Most distinctive combos first.
            if highMerit && lowFame && highSurprise {
                return pick([
                    "An architect's building, hiding in plain sight.",
                    "Detailed where nobody's looking.",
                    "Designed with care. Lost in the block.",
                    hasArchitect ? "\(architect!)'s, but the city forgot." : "An architect's building, hiding in plain sight."
                ])
            }
            if highMerit && lowFame {
                return pick([
                    "An architect's building. Nobody photographs it.",
                    "More design here than the address suggests.",
                    hasArchitect ? "\(architect!), under-rated." : "An architect's building, under-rated.",
                    prewar ? "Pre-war craft. Easy to walk past." : "Easy to walk past. Don't."
                ])
            }
            if highSurprise && midMerit && lowFame {
                return pick([
                    "An odd duck on this block — and worth it.",
                    "Doesn't belong. That's the point.",
                    "The block's outlier. Look up.",
                    recent ? "New, and not deferential." : "An odd duck on this block — and worth it."
                ])
            }
            if highSurprise && lowFame {
                return pick([
                    "Out of place here. In a good way.",
                    "A pattern break.",
                    "Reads wrong at first. Read it again.",
                    postwar ? "Postwar weirdness, intact." : "Out of place here. In a good way."
                ])
            }
            if highMerit && highFame {
                return pick([
                    "Famous, and deservedly so.",
                    hasArchitect ? "\(architect!) at full power. Famous for a reason." : "Famous for a reason.",
                    "Headline building. Earn the headline.",
                    "A canonical one."
                ])
            }
            if highMerit {
                return pick([
                    hasArchitect ? "\(architect!). Pay attention." : "An architect's building.",
                    "Built with intent.",
                    prewar ? "Pre-war and it shows." : "Built with intent.",
                    "Worth the look-up."
                ])
            }
            if midSurprise && lowFame {
                return pick([
                    "A footnote everyone walks past.",
                    "Quiet anomaly.",
                    "Almost no one notices this one.",
                    "Tucked into the wrong block."
                ])
            }
            if midMerit {
                return pick([
                    "Quietly worth a look.",
                    "Not loud about it.",
                    hasArchitect ? "\(architect!). Modest, but solid." : "Modest, but solid.",
                    recent ? "Newer than it looks." : "Quietly worth a look."
                ])
            }
            // Fallback — generic but not hollow.
            return pick([
                "On Kit's list for this block.",
                "On the list.",
                "Worth a beat.",
                "Kit's picking this one."
            ])
        }
    }

    struct CanonRow: Decodable, Identifiable {
        let bin: String
        let bbl: String?
        let buildingName: String?
        let address: String?
        let architect: String?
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
        let meritScore: Double?
        let surpriseScore: Double?
        let fameScore: Double?
        let isPick: Bool
        let isGhost: Bool

        var id: String { bin }
        var latitude: Double? { geocodedLat.flatMap(Double.init) }
        var longitude: Double? { geocodedLng.flatMap(Double.init) }

        enum CodingKeys: String, CodingKey {
            case bin, bbl
            case buildingName = "building_name"
            case address, architect, style
            case yearBuilt = "year_built"
            case primaryAesthetic = "primary_aesthetic"
            case secondaryAesthetic = "secondary_aesthetic"
            case geocodedLat = "geocoded_lat"
            case geocodedLng = "geocoded_lng"
            case heroImageUrl = "hero_image_url"
            case normalizedProfile = "normalized_profile"
            case landmark, borough
            case jinkScore = "jink_score"
            case meritScore = "merit_score"
            case surpriseScore = "surprise_score"
            case fameScore = "fame_score"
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
                architect: architect,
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
        /// Per-BIN component scores so callers (e.g. detail sheet) can
        /// render Kit's "why this" line without re-querying.
        let components: [String: ScoreComponents]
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
            // Fetch raw bytes first so we can log the response shape on
            // decode failure. PostgREST's typed decode swallows a lot of
            // useful context (missing columns, type mismatches) inside a
            // generic DecodingError.
            let response = try await SupabaseService.shared.buildingsClient
                .rpc("kit_canon_near", params: params)
                .execute()
            #if DEBUG
            if let raw = String(data: response.data, encoding: .utf8) {
                let head = raw.prefix(400)
                print("[KitCanonService] raw response (first 400 chars): \(head)")
            }
            #endif
            let decoder = JSONDecoder()
            let rows: [CanonRow]
            do {
                rows = try decoder.decode([CanonRow].self, from: response.data)
            } catch {
                print("[KitCanonService] ❌ decode failure: \(error)")
                return nil
            }

            var picks = Set<String>()
            var ghosts = Set<String>()
            var buildings: [Building] = []
            var components: [String: ScoreComponents] = [:]
            buildings.reserveCapacity(rows.count)
            var rejectedNoCoord = 0
            var rawIsPickCount = 0
            var rawIsGhostCount = 0

            for row in rows {
                if row.isPick { rawIsPickCount += 1 }
                if row.isGhost { rawIsGhostCount += 1 }
                if let b = row.toBuilding() {
                    buildings.append(b)
                    if row.isPick { picks.insert(b.bin) }
                    if row.isGhost { ghosts.insert(b.bin) }
                    if let m = row.meritScore, let s = row.surpriseScore, let f = row.fameScore {
                        components[b.bin] = ScoreComponents(merit: m, surprise: s, fame: f)
                    }
                } else {
                    rejectedNoCoord += 1
                }
            }
            print("[KitCanonService] raw rows=\(rows.count) isPick=\(rawIsPickCount) isGhost=\(rawIsGhostCount) rejectedNoCoord=\(rejectedNoCoord)")

            // Defensive fallback: the RPC returned rows but no is_pick flags.
            // Most likely cause is a partial schema update (DB has the function
            // but the is_pick / is_ghost columns aren't being set as expected,
            // e.g. limit < 30 so the ROW_NUMBER cutoff never fires). Promote
            // the first 10 (already sorted DESC by final_jink_score) so the
            // map doesn't regress to "all defaults" when the RPC half-works.
            if picks.isEmpty && !buildings.isEmpty {
                let promoted = buildings.prefix(10).map(\.bin)
                picks = Set(promoted)
                print("[KitCanonService] WARN: RPC returned \(buildings.count) rows but 0 picks — promoting top 10 by jink_score as fallback")
            }

            print("[KitCanonService] fetched \(buildings.count) buildings: \(picks.count) picks, \(ghosts.count) ghosts, \(components.count) scored")
            return CanonResult(buildings: buildings, picks: picks, ghosts: ghosts, components: components)
        } catch {
            print("[KitCanonService] ❌ kit_canon_near RPC failed — map will render with no picks. Run supabase/buildings_kit_canon.sql. Error: \(error)")
            return nil
        }
    }
}

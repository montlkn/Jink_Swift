import Foundation
import CoreLocation
import Supabase
import MapKit

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10.0, Double(places))
        return (self * factor).rounded() / factor
    }
}

/// One parsed facet of the query, shown as a removable chip. `kind` keys the
/// removal back to the interpreter field; `label` is the display text.
struct SearchFacet: Identifiable, Equatable {
    enum Kind: String { case architect, style, material, year, place }
    let kind: Kind
    let label: String
    /// The term to strip from the query when the user taps ✕.
    let term: String
    var id: String { "\(kind.rawValue):\(term)" }
}

/// Which search track surfaced a result — drives the provenance badge.
enum ResultSource: String {
    case name, architect, style, semantic, lore, venue
    var badge: String { rawValue }
}

struct BuildingHint: Identifiable {
    let id: String  // bin
    let name: String
    let style: String?
    let lat: Double?
    let lng: Double?
}

/// Construction-era buckets for the map's year-built filter. Breakpoints
/// follow standard NYC architectural periods. `range == nil` means open-ended.
enum Era: String, CaseIterable, Hashable {
    case pre1900, prewar, midcentury, contemporary

    var label: String {
        switch self {
        case .pre1900:      return "pre-1900"
        case .prewar:       return "prewar"
        case .midcentury:   return "midcentury"
        case .contemporary: return "contemporary"
        }
    }

    var icon: String {
        switch self {
        case .pre1900:      return "building.columns"
        case .prewar:       return "building.2"
        case .midcentury:   return "building"
        case .contemporary: return "building.fill"
        }
    }

    /// Inclusive lower bound / exclusive upper bound, evaluated in `contains`.
    func contains(year: Int) -> Bool {
        switch self {
        case .pre1900:      return year < 1900
        case .prewar:       return year >= 1900 && year < 1945
        case .midcentury:   return year >= 1945 && year < 1975
        case .contemporary: return year >= 1975
        }
    }
}

@Observable
@MainActor
final class ExploreViewModel {
    var buildings: [Building] = []
    var searchResults: [Building] = []
    var searchSuggestions: [Building] = []
    var selectedBuilding: Building? = nil
    /// Tapping a venue (bar/POI) result opens its detail sheet. Set on tap; the
    /// host (MapView) presents `VenueDetailSheet`. Sheet-over-map presentation is
    /// always reliable, unlike the old silent recenter that failed under the
    /// search sheet.
    var selectedVenue: VenueHit? = nil
    var isLoading = false
    /// True between the instant S+D early paint and the interpreter-refined
    /// merge — drives the "refining…" shimmer so the list reads as alive, not
    /// stalled, while Grok-dependent tracks land.
    var isRefining = false
    /// How the query parsed, surfaced as removable chips above results so a long
    /// prose query reads as understood. nil = no structured facets detected.
    var searchFacets: [SearchFacet] = []
    /// Which track surfaced each result (clean-BIN keyed) — drives provenance
    /// badges. .name/.architect/.style = lexical, .semantic = meaning match.
    var resultProvenance: [String: ResultSource] = [:]
    var userAestheticVector: [String: Double] = [:]
    var loadCenter: CLLocationCoordinate2D?

    // Search cancellation
    private var currentSearchTask: Task<Void, Never>?
    private var currentSuggestionTask: Task<Void, Never>?
    private var currentToken: UUID = UUID()
    /// The most recent query string — used to re-search when a facet chip is removed.
    private(set) var lastQuery: String = ""

    // Client-side name index for instant suggestions
    private var hintIndex: [BuildingHint] = []
    private var hintIndexLoaded = false

    // Lore layer
    var loreItems: [LoreItem] = []
    /// Extant lore events only — never contains ghost-status rows. Ghost events
    /// live in `ghostLoreEvents` (separate bucket, separate cap) so they never
    /// compete with extant events for the shared 800-slot accumulation limit.
    var loreEvents: [LoreEvent] = []
    /// Demolished / unbuilt / transformed lore events — kept in a dedicated
    /// bucket so they are never evicted by pan-history displacement of extant
    /// events. Fills as the user pans while the lore layer is on, and survives
    /// Forgotten-City toggles so the ghost set is complete & stable each time.
    var ghostLoreEvents: [LoreEvent] = []
    var plaques: [PlaqueMark] = []
    var raEvents: [RAEvent] = []
    var showWikipedia = false
    var showLoreEvents = false
    var showPlaques = false
    var showResidentAdvisor = false
    var activeLoreCategories: Set<LoreEvent.Category> = Set(LoreEvent.Category.allCases)

    // Forgotten City / ghosts layer. A standalone top-level map layer (not a
    // sub-filter of lore): when on, demolished/unbuilt/transformed entries
    // render on the map regardless of whether `showLoreEvents` is on, and they
    // are NOT narrowed by `activeLoreCategories` — every ghost in view shows.
    var showGhosts = false

    // Map building filter — construction era. All-on means no filtering.
    var activeEras: Set<Era> = Set(Era.allCases)

    /// True when every era is selected (the no-op fast path).
    var allErasActive: Bool { activeEras.count == Era.allCases.count }

    /// Filter `buildings` by `activeEras`. Buildings whose year is missing or
    /// unparseable always pass — we never hide a building just because its
    /// construction date is unknown. When all eras are active, returns the
    /// input untouched.
    func filteredByEra(_ buildings: [Building]) -> [Building] {
        guard !allErasActive else { return buildings }
        return buildings.filter { b in
            guard let yStr = b.yearBuilt,
                  let year = Int(yStr.prefix(while: { $0.isNumber })),
                  year > 0 else { return true }
            return activeEras.contains { $0.contains(year: year) }
        }
    }

    var grokLiveText: String = ""
    var grokLiveStreaming: Bool = false
    var loreSearchResults: [LoreItem] = []
    // POI-only results when MapKit found venues but none matched a DB building
    var poiOnlyItems: [MKMapItem] = []
    // Semantic venue results (FSQ + building provenance) from the backend — the
    // "original midcentury bar" moat. Leads the carousel for POI/venue queries.
    var venueHits: [VenueHit] = []
    // RA (Resident Advisor) events matching the current search — tonight's real
    // nightlife, filtered from the cached RA feed by title/venue/artist. Distinct
    // from the browse-layer `raEvents` (which only fills when the RA layer is on).
    // Cleared on clearSearchState so browse behaviour is untouched.
    var searchedRAEvents: [RAEvent] = []

    // Cross-layer semantic search — a query also reaches lore events, plaques,
    // and community contributions (embedded server-side). These hold the matched
    // source-row ids per layer; the map LIGHTS UP + FILTERS the layer to just
    // these pins (no new card types). Empty when no search / no matches.
    var matchedLoreIds: Set<String> = []
    var matchedPlaqueIds: Set<String> = []
    var matchedContributionIds: Set<String> = []
    /// True while a search with layer matches is active — gates the filtered
    /// layer computeds so normal (browse) layer behavior is untouched.
    var layerSearchActive: Bool = false

    /// Hashable signature of the cross-layer search state. Bumps whenever the
    /// matched-layer sets or active flag change, so the map's reactive modifier
    /// recomputes the (filtered) lore pins even when the lore array itself is
    /// unchanged (matched rows already loaded).
    var layerSearchSignature: Int {
        var h = Hasher()
        h.combine(layerSearchActive)
        h.combine(matchedLoreIds)
        h.combine(matchedPlaqueIds)
        h.combine(matchedContributionIds)
        return h.finalize()
    }

    /// Lore events narrowed to the current search's matches. When a layer search
    /// is active, the map shows ONLY these; otherwise the full fetched set.
    var searchedLoreEvents: [LoreEvent] {
        guard layerSearchActive, !matchedLoreIds.isEmpty else { return [] }
        // Union both buckets so ghost events are searchable too.
        return (loreEvents + ghostLoreEvents).filter { matchedLoreIds.contains($0.id) }
    }
    var searchedPlaques: [PlaqueMark] {
        guard layerSearchActive, !matchedPlaqueIds.isEmpty else { return [] }
        return plaques.filter { matchedPlaqueIds.contains($0.id) }
    }

    var filteredLoreEvents: [LoreEvent] {
        // During an active cross-layer search, narrow to the matched lore — the
        // map lights up only the search hits, not the whole-area firehose.
        if layerSearchActive && !matchedLoreIds.isEmpty {
            return (loreEvents + ghostLoreEvents).filter { matchedLoreIds.contains($0.id) }
        }
        // Normal browse: lore and ghosts are independent layers, each gated on
        // its own flag. Extant lore (subject to the category filter) shows when
        // `showLoreEvents` is on; ghost events show when `showGhosts` is on and
        // are deliberately NOT narrowed by category — every ghost in view shows.
        // The two arrays are separate buckets with separate caps, so they never
        // displace each other.
        var out: [LoreEvent] = []
        if showLoreEvents {
            out += loreEvents.filter { activeLoreCategories.contains($0.category) }
        }
        if showGhosts {
            out += ghostLoreEvents
        }
        return out
    }

    /// Soft caps on accumulated lore-layer pins. Big enough to cover several
    /// pans worth of Manhattan before we start dropping the furthest from the
    /// current center. Without the caps, memory + annotation churn would grow
    /// unbounded as the user explores.
    private static let wikiAccumulationCap = 500
    private static let loreEventAccumulationCap = 800
    /// Separate cap for the ghost (Forgotten City) bucket so ghosts never compete
    /// with extant events for slots. Generous without bloating memory.
    private static let ghostEventAccumulationCap = 400
    private static let plaqueAccumulationCap = 600
    private static let raEventAccumulationCap = 300

    /// Cancellable handle for the in-flight layer fetch. We cancel-and-reissue
    /// on each call so a slow stale fetch from a previous viewport can't land
    /// AFTER a fresh one and overwrite it (the disappear/reappear bug).
    private var layerFetchTask: Task<Void, Never>?

    func loadLoreItems(near coord: CLLocationCoordinate2D, span: MKCoordinateSpan? = nil) async {
        guard showWikipedia || showLoreEvents || showGhosts || showPlaques || showResidentAdvisor else { return }

        // Cancel any in-flight fetch from a stale viewport. Without this, a
        // slow fetch from the prior pan can land AFTER a fresh one from the
        // current viewport and overwrite the visible set — mirrors the
        // pattern at MapView.swift::loadCommunityPosts.
        layerFetchTask?.cancel()
        let task = Task { @MainActor in
            await self._loadLoreItemsInner(near: coord, span: span)
        }
        layerFetchTask = task
        _ = await task.value
    }

    private func _loadLoreItemsInner(near coord: CLLocationCoordinate2D, span: MKCoordinateSpan?) async {

        // Viewport-proportional radius for the wiki firehose. At default city
        // zoom this lands ~1200m so the visible map actually fills with pins.
        // 350m used to be hard-coded — fine at block zoom, sparse otherwise.
        let wikiRadius: Int = {
            guard let span = span else { return 600 }
            let latM = span.latitudeDelta * 111_000
            let lngM = span.longitudeDelta * 85_000
            let halfDiag = (latM * latM + lngM * lngM).squareRoot() / 2.0
            return max(400, min(2500, Int(halfDiag)))
        }()

        async let wikipedia = LoreService.shared.fetchLoreItems(near: coord, radiusMeters: wikiRadius)
        async let events   = LoreService.shared.fetchLoreEvents(near: coord)
        async let plaquesFetch = LoreService.shared.fetchPlaques(near: coord)
        async let raFetch = RAService.shared.fetchEvents(near: coord)

        if showWikipedia {
            // MERGE, don't replace. A fresh fetch at a new pan should ADD new
            // pins on top of what's already on the map — replacing wipes pins
            // around the old center on every pan, causing the disappear/
            // reappear glitch. Dedup by id; cap to keep memory bounded.
            let fetched = await wikipedia
            var byId: [String: LoreItem] = Dictionary(
                uniqueKeysWithValues: loreItems.map { ($0.id, $0) }
            )
            for item in fetched { byId[item.id] = item }
            var merged = Array(byId.values)
            if merged.count > Self.wikiAccumulationCap {
                // Keep the items closest to the current center so we drop the
                // furthest-away (likely off-screen) pins first.
                merged.sort { a, b in
                    let da = haversineSq(a.coordinate, coord)
                    let db = haversineSq(b.coordinate, coord)
                    return da < db
                }
                merged = Array(merged.prefix(Self.wikiAccumulationCap))
            }
            loreItems = merged
        } else { _ = await wikipedia }

        // MERGE, don't replace — same reasoning as the wiki block above.
        // Each layer dedupes by id and prunes furthest-from-center beyond
        // its cap, so the visible set keeps growing as the user pans
        // instead of yanking on every fetch.
        // The lore-events RPC returns both extant and ghost rows in one call.
        // `lore` (extant) and `ghosts` are now independent top-level layers, so
        // we populate each bucket only when its own flag is on — the buckets are
        // separate accumulators with separate caps and never compete. Fetch once
        // when EITHER layer is on, then partition.
        if showLoreEvents || showGhosts {
            let fetched = await events
            if showLoreEvents {
                let fetchedExtant = fetched.filter { !$0.status.isGhost }
                loreEvents = mergeAndPrune(
                    existing: loreEvents, fetched: fetchedExtant,
                    id: \.id, coord: { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) },
                    center: coord, cap: Self.loreEventAccumulationCap
                )
            }
            if showGhosts {
                let fetchedGhosts = fetched.filter { $0.status.isGhost }
                ghostLoreEvents = mergeAndPrune(
                    existing: ghostLoreEvents, fetched: fetchedGhosts,
                    id: \.id, coord: { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) },
                    center: coord, cap: Self.ghostEventAccumulationCap
                )
            }
        } else { _ = await events }

        if showPlaques {
            let fetched = await plaquesFetch
            plaques = mergeAndPrune(
                existing: plaques, fetched: fetched,
                id: \.id, coord: { $0.coordinate },
                center: coord, cap: Self.plaqueAccumulationCap
            )
        } else { _ = await plaquesFetch }

        if showResidentAdvisor {
            let fetched = await raFetch
            // RA events have optional coordinates; treat missing as "far away"
            // so pruning drops them first.
            raEvents = mergeAndPrune(
                existing: raEvents, fetched: fetched,
                id: \.id,
                coord: { $0.coordinate ?? CLLocationCoordinate2D(latitude: 0, longitude: 0) },
                center: coord, cap: Self.raEventAccumulationCap
            )
        } else { _ = await raFetch }
    }

    /// Generic merge-and-prune for layer arrays. Dedupes incoming items by id
    /// into the existing set, then sorts by distance from `center` and keeps
    /// the closest `cap` items so off-screen pins drop first.
    private func mergeAndPrune<T>(
        existing: [T],
        fetched: [T],
        id: (T) -> String,
        coord: (T) -> CLLocationCoordinate2D,
        center: CLLocationCoordinate2D,
        cap: Int
    ) -> [T] {
        var byId: [String: T] = Dictionary(uniqueKeysWithValues: existing.map { (id($0), $0) })
        for item in fetched { byId[id(item)] = item }
        var merged = Array(byId.values)
        guard merged.count > cap else { return merged }
        merged.sort { haversineSq(coord($0), center) < haversineSq(coord($1), center) }
        return Array(merged.prefix(cap))
    }

    private func haversineSq(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let dx = (a.latitude - b.latitude) * 111_000
        let dy = (a.longitude - b.longitude) * 85_000
        return dx * dx + dy * dy
    }

    func load(near coordinate: CLLocationCoordinate2D, userId: String? = nil) async {
        isLoading = true
        defer { isLoading = false }
        loadCenter = coordinate
        searchResults = []

        // Pre-populate from in-memory cache for instant map render
        let cached = GPSGridCacheService.shared.allBuildings
        if !cached.isEmpty {
            buildings = cached
        }

        // Run profile fetch and building fetch in parallel
        async let profileFetch: Void = {
            if let uid = userId { await self.fetchUserProfile(userId: uid) }
        }()

        do {
            let params: [String: AnyJSON] = [
                "lat": .double(coordinate.latitude),
                "lng": .double(coordinate.longitude),
                "radius_km": .double(2.5),
                "max_results": .integer(400)
            ]
            
            struct BuildingRow: Decodable {
                let bin: String?
                let bbl: String?
                let building_name: String?
                let address: String?
                let style: String?
                let storytelling: String?
                let primary_aesthetic: String?
                let secondary_aesthetic: String?
                let geocoded_lat: String?
                let geocoded_lng: String?
                let architect: String?
                let year_built: String?
                let mat_prim: String?
                let building_type: String?
                let landmark: String?
                let historic_district: String?
                let borough: String?
                let hero_image_url: String?
                let normalized_profile: AnyValue?
            }
            
            let rows: [BuildingRow] = try await SupabaseService.shared.buildingsClient
                .rpc("nearby_buildings", params: params)
                .execute()
                .value
            
            let nearby = rows.compactMap { row -> Building? in
                guard let bLat = row.geocoded_lat.flatMap(Double.init),
                      let bLng = row.geocoded_lng.flatMap(Double.init) else { return nil }
                let name = (row.building_name != nil && row.building_name != "0" && !row.building_name!.isEmpty)
                    ? row.building_name! : row.address ?? "Building"
                return Building.placeholder(
                    bin: row.bin ?? "", bbl: row.bbl, name: name,
                    address: row.address ?? "", latitude: bLat, longitude: bLng,
                    primaryAesthetic: row.primary_aesthetic, secondaryAesthetic: row.secondary_aesthetic,
                    storytelling: row.storytelling, style: row.style, yearBuilt: row.year_built,
                    architect: row.architect, materials: row.mat_prim,
                    use: row.building_type, landmark: row.landmark,
                    historicDistrict: row.historic_district, borough: row.borough,
                    heroImageUrl: row.hero_image_url,
                    aestheticProfile: buildAestheticProfile(from: row.normalized_profile)
                )
            }
            
            // Collapse junk-named duplicate BIN rows into their real-named sibling (same BBL ≤150m, or
            // cross-BBL same address ≤150m corroborated by architect/year).
            let dedup = Building.dedupTwoPass(nearby)
            let uniqueBuildings = dedup.result
            for line in dedup.merges { print(line) }

            print("[ExploreViewModel]  fetched \(uniqueBuildings.count) unique buildings via RPC (from \(nearby.count) raw, \(dedup.merges.count) merges)")
            buildings = uniqueBuildings
            GPSGridCacheService.shared.mergeBuildings(uniqueBuildings)
            for b in uniqueBuildings { BuildingCacheService.shared.prime(b) }
        } catch {
            print("[ExploreViewModel]  nearby_buildings RPC failed: \(error)")
        }

        await profileFetch
    }

    /// One-shot nearest-building lookup for a coordinate, used when a dropped pin
    /// lands outside the loaded viewport (so the in-memory `buildings` set has no
    /// candidate). Reuses the `nearby_buildings` RPC, which returns rows ordered
    /// by ascending distance — the first decodable row is the nearest. Best-effort:
    /// returns nil on RPC failure or when nothing is within the tight radius.
    func nearestBuilding(lat: Double, lng: Double) async -> Building? {
        struct NearestRow: Decodable {
            let bin: String?
            let bbl: String?
            let building_name: String?
            let address: String?
            let style: String?
            let storytelling: String?
            let primary_aesthetic: String?
            let secondary_aesthetic: String?
            let geocoded_lat: String?
            let geocoded_lng: String?
            let architect: String?
            let year_built: String?
            let mat_prim: String?
            let building_type: String?
            let landmark: String?
            let historic_district: String?
            let borough: String?
            let hero_image_url: String?
        }
        let params: [String: AnyJSON] = [
            "lat": .double(lat),
            "lng": .double(lng),
            "radius_km": .double(0.15),
            "max_results": .integer(1)
        ]
        do {
            let rows: [NearestRow] = try await SupabaseService.shared.buildingsClient
                .rpc("nearby_buildings", params: params)
                .execute()
                .value
            guard let row = rows.first,
                  let bLat = row.geocoded_lat.flatMap(Double.init),
                  let bLng = row.geocoded_lng.flatMap(Double.init) else { return nil }
            let name = (row.building_name != nil && row.building_name != "0" && !row.building_name!.isEmpty)
                ? row.building_name! : row.address ?? "Building"
            return Building.placeholder(
                bin: row.bin ?? "", bbl: row.bbl, name: name,
                address: row.address ?? "", latitude: bLat, longitude: bLng,
                primaryAesthetic: row.primary_aesthetic, secondaryAesthetic: row.secondary_aesthetic,
                storytelling: row.storytelling, style: row.style, yearBuilt: row.year_built,
                architect: row.architect, materials: row.mat_prim,
                use: row.building_type, landmark: row.landmark,
                historicDistrict: row.historic_district, borough: row.borough,
                heroImageUrl: row.hero_image_url,
                aestheticProfile: nil
            )
        } catch {
            print("[ExploreViewModel] nearestBuilding RPC failed: \(error)")
            return nil
        }
    }

    enum AnyValue: Decodable {
        case string(String)
        case dictionary([String: Double])
        case fallback

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let dictValue = try? container.decode([String: Double].self) {
                self = .dictionary(dictValue)
            } else if let stringValue = try? container.decode(String.self) {
                self = .string(stringValue)
            } else {
                self = .fallback
            }
        }
    }

    private func fetchUserProfile(userId: String) async {
        do {
            struct AestheticRow: Decodable {
                let normalizedScores: AnyValue?
                enum CodingKeys: String, CodingKey { case normalizedScores = "normalized_scores" }
            }
            let rows: [AestheticRow] = try await SupabaseService.shared.client
                .from("user_aesthetic_profiles")
                .select("normalized_scores")
                .eq("user_id", value: userId)
                .execute()
                .value
            
            guard let val = rows.first?.normalizedScores else {
                return
            }

            var dict: [String: Double] = [:]
            switch val {
            case .string(let str):
                if let data = str.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Double] {
                    dict = parsed
                }
            case .dictionary(let d):
                dict = d
            case .fallback:
                break
            }

            var vec: [String: Double] = [:]
            for (key, val) in dict {
                let normalizedKey = key.lowercased()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: " ", with: "")
                    .replacingOccurrences(of: "_", with: "")
                
                vec[normalizedKey] = val > 1.0 ? val / 100.0 : val
            }
            userAestheticVector = vec
            print("[ExploreViewModel]  fetchUserProfile loaded vector: \(vec.count) keys")
        } catch {
            print("[ExploreViewModel]  fetchUserProfile failed: \(error)")
        }
    }

    func matchScore(for building: Building) -> Double {
        guard !userAestheticVector.isEmpty else { return 0 }
        let score = calculateScore(for: building, against: userAestheticVector)
        // Extremely generous power curve (pow ^ 0.25)
        return pow(score, 0.25)
    }

    // MARK: - Hint index (loaded once on first focus for instant suggestions)

    func loadHintIndex() async {
        guard !hintIndexLoaded else { return }
        hintIndexLoaded = true
        struct HintRow: Decodable {
            let bin: String?
            let building_name: String?
            let style_family: String?
            let geocoded_lat: String?
            let geocoded_lng: String?
        }
        guard let rows: [HintRow] = try? await SupabaseService.shared.buildingsClient
            .from("buildings_full_merge_scanning")
            .select("bin, building_name, style_family, geocoded_lat, geocoded_lng")
            .not("geocoded_lat", operator: .is, value: AnyJSON.null)
            .not("building_name", operator: .is, value: AnyJSON.null)
            .neq("building_name", value: "0")
            .neq("building_name", value: "")
            .limit(2000)
            .execute()
            .value else { return }
        hintIndex = rows.compactMap { row in
            guard let bin = row.bin, let name = row.building_name, !name.isEmpty else { return nil }
            return BuildingHint(
                id: bin,
                name: name,
                style: row.style_family,
                lat: row.geocoded_lat.flatMap(Double.init),
                lng: row.geocoded_lng.flatMap(Double.init)
            )
        }
        print("[ExploreViewModel] hint index loaded: \(hintIndex.count) entries")
    }

    // MARK: - Quick Search (instant client-side filter over hint index)

    func quickSearch(query: String) {
        currentSuggestionTask?.cancel()
        guard query.count >= 2 else { searchSuggestions = []; return }

        let q = query.lowercased()
        currentSuggestionTask = Task {
            guard !Task.isCancelled else { return }

            // If the index isn't loaded yet, fall back to a single lightweight DB call
            if hintIndex.isEmpty {
                guard let results: [Building] = try? await SupabaseService.shared.buildingsClient
                    .from("buildings_full_merge_scanning")
                    .select("bin, building_name, address, geocoded_lat, geocoded_lng, primary_aesthetic, style")
                    .ilike("building_name", value: "%\(query)%")
                    .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                    .limit(6)
                    .execute()
                    .value else { return }
                guard !Task.isCancelled else { return }
                searchSuggestions = results.dedupedByLot()
                return
            }

            // Client-side filter — no network, sub-frame latency
            var seen = Set<String>()
            var matches: [Building] = []
            for hint in hintIndex {
                guard hint.name.localizedCaseInsensitiveContains(q) else { continue }
                let key = hint.id.replacingOccurrences(of: ".0", with: "")
                guard seen.insert(key).inserted else { continue }
                guard let lat = hint.lat, let lng = hint.lng else { continue }
                matches.append(Building.placeholder(
                    bin: hint.id, bbl: nil, name: hint.name, address: "",
                    latitude: lat, longitude: lng,
                    primaryAesthetic: nil, secondaryAesthetic: nil,
                    storytelling: nil, style: hint.style, yearBuilt: nil,
                    architect: nil, materials: nil, use: nil,
                    landmark: nil, historicDistrict: nil, borough: nil,
                    heroImageUrl: nil, aestheticProfile: nil
                ))
                if matches.count == 6 { break }
            }
            guard !Task.isCancelled else { return }
            searchSuggestions = matches
        }
    }

    // MARK: - Batch photo fetch for search result carousel

    func batchFetchPhotos(bins: [String], userId: String) async -> [String: String] {
        guard !bins.isEmpty else { return [:] }
        let cleanBins = bins.map { $0.replacingOccurrences(of: ".0", with: "") }
        struct ScanRow: Decodable {
            let confirmedBin: String?
            let userPhotoUrl: String?
            enum CodingKeys: String, CodingKey {
                case confirmedBin = "confirmed_bin"
                case userPhotoUrl = "user_photo_url"
            }
        }
        guard let rows: [ScanRow] = try? await SupabaseService.shared.buildingsClient
            .from("scans")
            .select("confirmed_bin, user_photo_url")
            .eq("user_id", value: userId)
            .in("confirmed_bin", values: cleanBins)
            .not("user_photo_url", operator: .is, value: "null")
            .order("created_at", ascending: false)
            .limit(bins.count * 2)
            .execute()
            .value else { return [:] }
        var result: [String: String] = [:]
        for row in rows {
            guard let bin = row.confirmedBin, let url = row.userPhotoUrl, !url.isEmpty else { continue }
            if result[bin] == nil { result[bin] = url }
        }
        return result
    }

    // MARK: - Search

    /// Converts an aesthetic dict to a 9-element array in canonical DB column order.
    nonisolated private func orderedVector(_ v: [String: Double]) -> [Double] {
        let keys = ["classicist","romantic","stylist","modernist","industrialist",
                    "visionary","popCulturalist","vernacularist","austerist"]
        return keys.map { v[$0] ?? 0.0 }
    }

    /// Normalizes a street address for loose matching (lowercase, abbreviate, strip punctuation).
    private func normalizeAddr(_ s: String) -> String {
        s.lowercased()
         .replacingOccurrences(of: "street", with: "st")
         .replacingOccurrences(of: "avenue", with: "ave")
         .replacingOccurrences(of: "boulevard", with: "blvd")
         .components(separatedBy: .punctuationCharacters).joined()
         .components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func fetchByArchitecturalQuery(_ archQuery: String, fields: String, table: String) async -> [Building] {
        let terms = archQuery.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let orClauses = terms.flatMap { term -> [String] in
            let p = "%\(term)%"
            return ["architect.ilike.\(p)", "style.ilike.\(p)", "building_name.ilike.\(p)", "colloquial_names_text.ilike.\(p)"]
        }.joined(separator: ",")
        return (try? await SupabaseService.shared.buildingsClient
            .from(table).select(fields)
            .or(orClauses)
            .not("geocoded_lat", operator: .is, value: AnyJSON.null)
            .limit(40).execute().value) ?? []
    }

    func search(query: String, center: CLLocationCoordinate2D? = nil) async {
        guard !query.isEmpty else { return }

        // Cancel any in-flight search — prevents stale results overwriting fresh ones
        currentSearchTask?.cancel()
        let token = UUID()
        currentToken = token

        isLoading = true
        defer { if currentToken == token { isLoading = false } }
        poiOnlyItems = []
        venueHits = []
        matchedLoreIds = []
        matchedPlaqueIds = []
        matchedContributionIds = []
        layerSearchActive = false
        searchFacets = []
        resultProvenance = [:]

        let searchCenter = center ?? loadCenter ?? CLLocationCoordinate2D(latitude: 40.7128, longitude: -74.0060)
        let cleanQuery = query.trimmingCharacters(in: .whitespaces)
        let queryLower = cleanQuery.lowercased()
        lastQuery = cleanQuery
        // Building matched by the address exact-lane (set below), so the final
        // ranked merge can inject + pin it to the front — an address query must
        // beat semantic rank. nil when the query isn't a street address.
        var addrLeadBin: String? = nil
        var addrLeadBuilding: Building? = nil

        let fields = "bin, bbl, building_name, address, architect, year_built, style, storytelling, landmark, mat_prim, building_type, geocoded_lat, geocoded_lng, primary_aesthetic, secondary_aesthetic, normalized_profile, colloquial_names"
        let table = "buildings_full_merge_scanning"

        // Fast path — plain-name lookups ("morgan library", "chrysler building",
        // "grand central terminal") should snap, not wait on the semantic
        // interpreter. Tries an indexed ILIKE against building_name first; if
        // it returns ≥3 hits, render those immediately. The slower semantic
        // tracks below still run and replace if they produce a better answer
        // within their own time. Heuristic for "plain name": ≤5 tokens, no
        // sentence punctuation, no obvious style/material keyword.
        let looksLikePlainName: Bool = {
            let tokens = cleanQuery.split(whereSeparator: { $0.isWhitespace })
            guard tokens.count <= 5, !cleanQuery.contains("?"), !cleanQuery.contains(",") else { return false }
            let semanticKeywords = ["near", "with", "in ", "art deco", "modern", "gothic", "best", "rooftop", "where"]
            let l = cleanQuery.lowercased()
            return !semanticKeywords.contains(where: { l.contains($0) })
        }()
        if looksLikePlainName {
            let pName = "%\(cleanQuery)%"
            // Include `architect` in the fast-path OR so a bare architect/firm
            // name ("bjarke ingels", "renzo piano") snaps to that firm's
            // buildings via the indexed ILIKE. Previously architect was omitted
            // here, so an architect query fell through to the semantic track —
            // whose embeddings don't carry firm names well and returned loosely-
            // related junk (e.g. "bjarke ingels" → unrelated synagogues). The
            // architect-bearing rows are sorted to the FRONT so they lead the
            // result list ahead of any name/address coincidences.
            let fast: [Building] = (try? await SupabaseService.shared.buildingsClient
                .from(table).select(fields)
                .or("building_name.ilike.\(pName),address.ilike.\(pName),architect.ilike.\(pName),colloquial_names_text.ilike.\(pName)")
                .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                .limit(40).execute().value) ?? []
            if fast.count >= 3, currentToken == token {
                let ql = cleanQuery.lowercased()
                let ranked = fast.sorted { lhs, rhs in
                    let la = (lhs.architect ?? "").lowercased().contains(ql)
                    let ra = (rhs.architect ?? "").lowercased().contains(ql)
                    if la != ra { return la }   // architect matches lead
                    return false
                }
                let deduped = ranked.dedupedByLot()
                buildings = deduped
                searchResults = Array(deduped.prefix(20))
                for b in deduped { BuildingCacheService.shared.prime(b) }
                print("[ExploreViewModel] fast-path name search returned \(deduped.count) — slower tracks may refine")
                // Don't return — fall through so the semantic interpreter can
                // enrich (e.g. POI matching for "morgan library cafe").
            }
        }

        // Address exact-lane. A street address ("480 broadway", "35 e 76 st") is
        // NOT a building name, so the exact-name check downstream never fires and
        // semantic rank leads — that's how "480 broadway" surfaced "Roosevelt
        // Building at 841 Broadway" @ 64%. Detect a leading house number + street
        // token, ILIKE the address column, and pin the row whose address STARTS
        // with the query to the very front so the literal address always wins.
        let addrLead: Building? = await {
            let toks = cleanQuery.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard toks.count >= 2, let first = toks.first,
                  first.rangeOfCharacter(from: .decimalDigits) != nil,
                  Int(first.prefix(while: { $0.isNumber })) != nil
            else { return nil }
            let pAddr = "%\(cleanQuery)%"
            let rows: [Building] = (try? await SupabaseService.shared.buildingsClient
                .from(table).select(fields)
                .ilike("address", value: pAddr)
                .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                .limit(20).execute().value) ?? []
            let ql = cleanQuery.lowercased()
            // Prefer an address that begins with the typed house-number+street.
            return rows.first(where: { ($0.address ?? "").lowercased().hasPrefix(ql) })
                ?? rows.first(where: { ($0.address ?? "").lowercased().contains(ql) })
        }()
        if let addrLead, currentToken == token {
            addrLeadBin = addrLead.bin.replacingOccurrences(of: ".0", with: "")
            addrLeadBuilding = addrLead
            var front = [addrLead]
            front.append(contentsOf: searchResults.filter { $0.bin != addrLead.bin })
            searchResults = Array(front.prefix(20))
            BuildingCacheService.shared.prime(addrLead)
            print("[ExploreViewModel] address exact-lane pinned '\(addrLead.address ?? addrLead.bin)' to front")
        }

        // 1. Grok interpretation + raw ilike + semantic search fire simultaneously
        let p = "%\(cleanQuery)%"
        async let interpretFetch = SearchQueryInterpreter.interpret(cleanQuery)
        // Track S: semantic search (pgvector cosine over bge-small, server-side).
        // Ranks by MEANING, not substring luck. nil = backend down → tracks below
        // carry the search unchanged; [] = backend up, no hits → also harmless.
        // Scored variant: each hit carries its cosine so we can gate weak guesses
        // (below ~0.58 the embedding is loosely related — see semanticGate below).
        async let trackSScored: [(building: Building, score: Double)]? = SearchService.shared.searchScored(
            query: cleanQuery, center: searchCenter, limit: 40
        )
        async let trackD: [Building] = (try? await SupabaseService.shared.buildingsClient
            .from(table).select(fields)
            .or("building_name.ilike.\(p),address.ilike.\(p),architect.ilike.\(p),style.ilike.\(p),mat_prim.ilike.\(p),colloquial_names_text.ilike.\(p)")
            .not("geocoded_lat", operator: .is, value: AnyJSON.null)
            .limit(40).execute().value) ?? []

        // For obvious venue queries ("bar", "cafe"…) the cheap keyword classifier
        // already knows it's a POI search — so fire the semantic venue fetch NOW,
        // in parallel with the (slower) Grok interpretation, instead of waiting on
        // it. The year filter is refined once interpretation lands (below).
        let isKeywordPOI = SearchQueryInterpreter.needsGrokLiveCard(cleanQuery)
        async let earlyVenuesFetch: [VenueHit]? = isKeywordPOI
            ? SearchService.shared.searchVenues(query: cleanQuery, center: searchCenter, radiusMeters: 1500, limit: 20)
            : nil
        // Cross-layer search — fire in parallel; reaches lore/plaques/contributions.
        async let layerHitsFetch: [LayerHit]? = SearchService.shared.searchLayers(
            query: cleanQuery, center: searchCenter, radiusMeters: 4000, limit: 30
        )
        // RA (Resident Advisor) — tonight's real events. Fetch (cached, cheap) for
        // nightlife/event-flavoured queries so a "warehouse rave" or "techno
        // tonight" surfaces actual programming, not just architecture. Filtered
        // below by title/venue/artist against the query terms.
        let wantsEvents = isKeywordPOI || Self.looksLikeEventQuery(cleanQuery)
        async let raFetch: [RAEvent] = wantsEvents
            ? RAService.shared.fetchEvents(near: searchCenter)
            : []
        // Await once, unconditionally — Swift requires every `async let` be
        // consumed on all paths. The POI branch below reuses this value.
        let earlyVenues = await earlyVenuesFetch
        let layerHits = await layerHitsFetch
        let raAll = await raFetch
        // Match RA events on the query terms (drop the generic POI words that
        // match everything). An empty term list (bare "bar"/"club") yields no RA
        // matches — we don't dump the whole feed on a generic venue search.
        let raTerms = Self.eventMatchTerms(cleanQuery)
        searchedRAEvents = raTerms.isEmpty ? [] : raAll.filter { ev in
            let hay = ([ev.title, ev.venue.name] + ev.artists.map { $0.name })
                .joined(separator: " ").lowercased()
            return raTerms.contains { hay.contains($0) }
        }
        if !searchedRAEvents.isEmpty {
            print("[ExploreViewModel] RA search matched \(searchedRAEvents.count)/\(raAll.count) events for terms \(raTerms)")
        }

        // Decouple Grok from the critical path. Tracks S (semantic) and D
        // (ILIKE) need no interpretation, so await them FIRST and paint results
        // immediately — the user sees buildings without waiting on the Grok
        // interpreter (which 403s when xAI credits run out, and is slow on
        // mobile). The interpreter-dependent merge (Track A/B + structured
        // filters, below) then refines and replaces, token-guarded. A dead or
        // slow Grok now degrades gracefully instead of blanking/stalling search.
        let sScored = (await trackSScored ?? [])
        let sEarly = sScored.map { $0.building }
        let dEarly = await trackD
        // Cosine-score map (clean-BIN keyed) for the gate below.
        func cleanBinKey(_ s: String) -> String { s.replacingOccurrences(of: ".0", with: "") }
        var semanticScore: [String: Double] = [:]
        for hit in sScored { semanticScore[cleanBinKey(hit.building.bin)] = hit.score }
        // Below this cosine, a semantic hit is "loosely related" noise — the
        // audit showed "chrysler" returning RCA Building at ~0.69 and architect
        // queries bottoming at ~0.49. A sub-threshold semantic-ONLY hit must not
        // lead over an exact name/ILIKE match (gate applied in the merge below).
        let semanticGate = 0.58
        if currentToken == token, searchResults.isEmpty || !sEarly.isEmpty || !dEarly.isEmpty {
            // Early paint prefers ILIKE/name matches, then strong semantic hits;
            // weak semantic-only hits are held back so the instant first paint
            // isn't led by noise. (The full merge below re-applies the gate.)
            let dKeys = Set(dEarly.map { cleanBinKey($0.bin) })
            let strongS = sEarly.filter { (semanticScore[cleanBinKey($0.bin)] ?? 0) >= semanticGate || dKeys.contains(cleanBinKey($0.bin)) }
            var earlySeen = Set<String>()
            var early: [Building] = []
            for building in dEarly.dedupedByLot() + strongS.dedupedByLot() {
                if earlySeen.insert(building.dedupeKey).inserted { early.append(building) }
            }
            if !early.isEmpty {
                searchResults = Array(early.prefix(20))
                for bld in early { BuildingCacheService.shared.prime(bld) }
                print("[ExploreViewModel] early paint (D+strongS, pre-interpreter): \(early.count) [gate \(semanticGate)]")
                // Results are now on screen; the interpreter-dependent merge
                // below sharpens them — show the shimmer until it lands.
                isRefining = true
            }
        }

        let interpretation = await interpretFetch
        let aestheticVec = interpretation.aestheticVector

        // Reset the live card; it's populated AFTER results are known so the
        // writeup describes the cards actually shown (grounded, not a fresh
        // web search that names unrelated places).
        grokLiveText = ""
        grokLiveStreaming = false

        // Track A: architectural/style ilike on Grok-expanded terms
        async let trackA: [Building] = {
            guard let archQuery = interpretation.architecturalQuery, !archQuery.isEmpty else { return [] }
            return await self.fetchByArchitecturalQuery(archQuery, fields: fields, table: table)
        }()

        // Track B: style_family exact match — fast indexed column
        async let trackB: [Building] = {
            guard let sf = interpretation.styleFamily else { return [] }
            return (try? await SupabaseService.shared.buildingsClient
                .from(table).select(fields)
                .eq("style_family", value: sf)
                .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                .limit(60).execute().value) ?? []
        }()

        // Await all tracks and merge — arch results rank first.
        // trackS/trackD were already consumed above (early paint); reuse them.
        let (a, b) = await (trackA, trackB)
        let d = dEarly
            print("[ExploreViewModel] tracks: A=\(a.count) B=\(b.count) D=\(d.count)")
            // Dedup within each track first so the A-track winner locks its lot slot before B/D add siblings.
            // Semantic hits lead — they're ranked by meaning, so they're the
            // strongest signal when the backend is up. ILIKE tracks (A/B/D)
            // follow as refinement + fallback. sDedup is [] if backend down.
            let sDedup = sEarly.dedupedByLot()
            let aDedup = a.dedupedByLot()
            let bDedup = b.dedupedByLot()
            let dDedup = d.dedupedByLot()
            print("[ExploreViewModel] semantic track S=\(sDedup.count)")
            // Score-gate + ILIKE lead. Lexical tracks (D/A/B) match on real
            // tokens (name, architect, style) so they lead. Semantic hits then
            // fill in — but a semantic-ONLY hit below the cosine gate is dropped,
            // because below ~0.58 it's loosely-related noise that would otherwise
            // outrank the genuinely-correct name match (the "chrysler → RCA
            // Building" failure). Semantic hits a lexical track ALSO found, or
            // above the gate, are kept. Track ordering still favours semantic
            // among the kept hits (meaning-ranked), so strong concept queries
            // ("art deco lobbies") are unaffected.
            let lexicalKeys = Set((dDedup + aDedup + bDedup).map { cleanBinKey($0.bin) })
            let sKept = sDedup.filter { b in
                let k = cleanBinKey(b.bin)
                return lexicalKeys.contains(k) || (semanticScore[k] ?? 0) >= semanticGate
            }
            let sDropped = sDedup.count - sKept.count
            if sDropped > 0 { print("[ExploreViewModel] gate dropped \(sDropped) weak semantic-only hits (<\(semanticGate))") }
            // Lead order depends on semantic CONFIDENCE. When the top semantic
            // hit clears the gate, this is a concept query ("art deco lobbies")
            // and semantic — meaning-ranked — should lead, preserving the
            // backend's strength. When the top semantic hit is below the gate,
            // it's a proper-noun/architect query the embeddings handle poorly,
            // so the lexical tracks (exact name/architect) lead instead.
            let topSemantic = sDedup.first.map { semanticScore[cleanBinKey($0.bin)] ?? 0 } ?? 0
            let ordered: [Building] = topSemantic >= semanticGate
                ? sKept + dDedup + aDedup + bDedup
                : dDedup + aDedup + bDedup + sKept
            var results: [Building] = []
            var seenKeys = Set<String>()
            for building in ordered {
                if seenKeys.insert(building.dedupeKey).inserted { results.append(building) }
            }
            // Architect-name guard: when the raw query matches an architect/firm
            // name, hoist those exact-architect rows to the FRONT regardless of
            // which track produced them. The semantic track leads by default, but
            // its embeddings don't carry firm names well — so for a bare
            // architect query ("bjarke ingels") the genuinely-correct ILIKE rows
            // would otherwise sit behind loosely-related semantic junk. Stable
            // partition preserves each group's existing relevance order.
            let archMatchCount = results.filter { ($0.architect ?? "").lowercased().contains(queryLower) }.count
            if archMatchCount > 0 {
                let archHits = results.filter { ($0.architect ?? "").lowercased().contains(queryLower) }
                let rest = results.filter { !(($0.architect ?? "").lowercased().contains(queryLower)) }
                results = archHits + rest
                print("[ExploreViewModel] architect-name guard hoisted \(archHits.count) firm matches to front")
            }
            print("[ExploreViewModel] merged \(results.count) unique buildings")

            // 3. Apply structured filters (material, year, building type, style)
            let materials = interpretation.materialKeywords.map { $0.lowercased() }
            let buildingTypes = interpretation.buildingTypeKeywords.map { $0.lowercased() }
            // Parse comma-separated architecturalQuery into style terms for soft post-filter
            let styleTerms: [String] = interpretation.architecturalQuery
                .map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } } ?? []

            if !materials.isEmpty || interpretation.yearFrom != nil || interpretation.yearTo != nil || !buildingTypes.isEmpty {
                results = results.filter { bld in
                    // Material filter
                    if !materials.isEmpty {
                        let mat = (bld.materials ?? "").lowercased()
                        if !materials.contains(where: { mat.contains($0) }) { return false }
                    }
                    // Year filter
                    if let from = interpretation.yearFrom, let yearStr = bld.yearBuilt, let year = Int(yearStr.replacingOccurrences(of: ".0", with: "")) {
                        if year < from { return false }
                    }
                    if let to = interpretation.yearTo, let yearStr = bld.yearBuilt, let year = Int(yearStr.replacingOccurrences(of: ".0", with: "")) {
                        if year > to { return false }
                    }
                    // Building type filter
                    if !buildingTypes.isEmpty {
                        let bType = (bld.use ?? "").lowercased()
                        if !buildingTypes.contains(where: { bType.contains($0) || $0.contains(bType) }) { return false }
                    }
                    return true
                }
                print("[ExploreViewModel] After structured filters: \(results.count) buildings (mat=\(materials) year=\(interpretation.yearFrom?.description ?? "-")–\(interpretation.yearTo?.description ?? "-") type=\(buildingTypes))")
            }

            // Soft style filter — if style terms present and we have >10 results, prefer matches
            // Guard: don't apply if it would eliminate architectural ilike results (track A)
            if !styleTerms.isEmpty && results.count > 10 {
                let styleMatches = results.filter { b in
                    let bStyle = (b.style ?? "").lowercased()
                    let bArch = (b.architect ?? "").lowercased()
                    return styleTerms.contains(where: { bStyle.contains($0) || bArch.contains($0) })
                }
                if styleMatches.count >= a.count && !styleMatches.isEmpty { results = styleMatches }
            }

            // 3b. No-results citywide fallback — ilike without geo restriction
            if results.isEmpty {
                print("[ExploreViewModel] All tracks returned 0 — citywide ilike fallback")
                let p = "%\(cleanQuery)%"
                async let cwArch: [Building] = {
                    guard let archQuery = interpretation.architecturalQuery, !archQuery.isEmpty else { return [] }
                    return await self.fetchByArchitecturalQuery(archQuery, fields: fields, table: table)
                }()
                async let cwIlike: [Building] = (try? await SupabaseService.shared.buildingsClient
                    .from(table).select(fields)
                    .or("building_name.ilike.\(p),architect.ilike.\(p),style.ilike.\(p),colloquial_names_text.ilike.\(p)")
                    .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                    .limit(40).execute().value) ?? []
                let (cwa, cwi) = await (cwArch, cwIlike)
                results = (cwa + cwi).dedupedByLot()
                print("[ExploreViewModel] Citywide ilike fallback: \(results.count) buildings")
            }

            // 3c. Colloquial-name Grok fallback. Fires when every ilike track
            // has come up empty — likely a famous building the user knows
            // by nickname (NYT Tower, Jenga, Lipstick, Vessel) that isn't
            // covered by the curated colloquial_names column yet. Ask Grok
            // to translate the nickname into canonical architect + address
            // + name, then re-run the ilike against those terms. Best-
            // effort: if Grok returns nothing usable, results stay empty
            // and the regular zero-state UI shows.
            if results.isEmpty, let expansion = await expandColloquialName(query: cleanQuery) {
                print("[ExploreViewModel] Grok colloquial expansion → name=\(expansion.canonicalName ?? "-") arch=\(expansion.architect ?? "-") addr=\(expansion.address ?? "-")")
                // Match ONLY on name/address — never architect alone. Architect
                // match is far too weak (a firm has dozens of buildings) and was
                // the path that let "David Chipperfield Architects" pull an
                // unrelated 57th-St building when Grok mis-expanded the address.
                var orParts: [String] = []
                if let n = expansion.canonicalName, !n.isEmpty {
                    let p = "%\(n)%"
                    orParts.append("building_name.ilike.\(p)")
                    orParts.append("colloquial_names_text.ilike.\(p)")
                }
                if let a = expansion.address, !a.isEmpty {
                    let p = "%\(a)%"
                    orParts.append("address.ilike.\(p)")
                }
                if !orParts.isEmpty {
                    let expanded: [Building] = (try? await SupabaseService.shared.buildingsClient
                        .from(table).select(fields)
                        .or(orParts.joined(separator: ","))
                        .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                        .limit(20).execute().value) ?? []
                    // Distance-gate to the searched area. Grok's expansion is a
                    // guess; if it resolves to a building far from where the user
                    // is looking, it's almost certainly the wrong building. 2km
                    // covers a generous neighbourhood without crossing the city.
                    let mapCenter = CLLocation(latitude: searchCenter.latitude, longitude: searchCenter.longitude)
                    let gated = expanded.filter { b in
                        guard let lat = b.latitude, let lng = b.longitude else { return false }
                        return mapCenter.distance(from: CLLocation(latitude: lat, longitude: lng)) <= 2000
                    }
                    results = gated.dedupedByLot()
                    print("[ExploreViewModel] Grok fallback: \(expanded.count) raw → \(results.count) after distance-gate (≤2km of search center)")
                }
            }

            // 4. POI filter — one area-wide MapKit search, match each POI to its nearest building.
            // Building geocoords are centroids; POI coords are entrances — typical offset 50–200m in NYC.
            if let poiCategory = interpretation.poiCategory {
                // Semantic venue search leads — real FSQ venues ranked by vibe,
                // each carrying its host building's era. yearFrom/yearTo come from
                // the query interpretation ("midcentury"/"pre-war") → the moat: a
                // venue HARD-filtered to a building of that era.
                //
                // If the interpretation produced an era filter, re-fetch with it
                // (the early parallel fetch ran before interpretation, unfiltered);
                // otherwise reuse the early result so we don't pay a second round-trip.
                let needsEraFilter = interpretation.yearFrom != nil || interpretation.yearTo != nil
                let vh: [VenueHit]? = needsEraFilter
                    ? await SearchService.shared.searchVenues(
                        query: cleanQuery, center: searchCenter, radiusMeters: 1500,
                        yearFrom: interpretation.yearFrom, yearTo: interpretation.yearTo, limit: 20)
                    : earlyVenues
                if let vh, currentToken == token {
                    venueHits = vh
                    print("[ExploreViewModel] semantic venues: \(vh.count) (era \(interpretation.yearFrom?.description ?? "-")–\(interpretation.yearTo?.description ?? "-"))")
                }

                let poiNLQuery: String = {
                    switch poiCategory {
                    case .nightlife:    return "bar"
                    case .cafe:         return "cafe"
                    case .restaurant:   return "restaurant"
                    case .museum:       return "museum"
                    case .library:      return "library"
                    case .hotel:        return "hotel"
                    case .movieTheater: return "theater"
                    default:            return interpretation.poiQuery ?? "place"
                    }
                }()

                let req = MKLocalSearch.Request()
                req.naturalLanguageQuery = poiNLQuery
                req.pointOfInterestFilter = MKPointOfInterestFilter(including: [poiCategory])
                req.region = MKCoordinateRegion(center: searchCenter, latitudinalMeters: 1500, longitudinalMeters: 1500)
                req.resultTypes = .pointOfInterest

                let poiItems = (try? await MKLocalSearch(request: req).start().mapItems) ?? []
                print("[ExploreViewModel] POI area search '\(poiNLQuery)' returned \(poiItems.count) venues")

                // Always store all POI items for fallback carousel
                poiOnlyItems = Array(poiItems.prefix(10))

                // Pre-filter to buildings within 1.5km — style DB may have returned citywide matches
                let localResults = results.filter { b in
                    guard let lat = b.latitude, let lng = b.longitude else { return false }
                    return CLLocation(latitude: lat, longitude: lng)
                        .distance(from: CLLocation(latitude: searchCenter.latitude, longitude: searchCenter.longitude)) <= 1500
                }

                // Match each building to its nearest POI within 200m (entrance offset tolerance)
                var matched: [(Building, String?)] = []
                for building in localResults {
                    guard let lat = building.latitude, let lng = building.longitude else { continue }
                    let bLoc = CLLocation(latitude: lat, longitude: lng)
                    if let nearest = poiItems.min(by: {
                        bLoc.distance(from: CLLocation(latitude: $0.placemark.coordinate.latitude, longitude: $0.placemark.coordinate.longitude)) <
                        bLoc.distance(from: CLLocation(latitude: $1.placemark.coordinate.latitude, longitude: $1.placemark.coordinate.longitude))
                    }) {
                        let dist = bLoc.distance(from: CLLocation(latitude: nearest.placemark.coordinate.latitude, longitude: nearest.placemark.coordinate.longitude))
                        if dist <= 200 {
                            print("[ExploreViewModel] ✓ '\(building.name ?? building.bin)' ↔ '\(nearest.name ?? "?")' at \(String(format: "%.0f", dist))m")
                            matched.append((building, nearest.name))
                        }
                    }
                }

                print("[ExploreViewModel] POI filter: \(matched.count)/\(localResults.count) local buildings matched '\(poiNLQuery)'")
                if !matched.isEmpty {
                    // Tag matched buildings; keep full results on map for context
                    let matchedBins = Set(matched.map { $0.0.bin })
                    results = results.map { bld in
                        guard matchedBins.contains(bld.bin),
                              let venue = matched.first(where: { $0.0.bin == bld.bin })?.1 else { return bld }
                        var tagged = bld; tagged.poiName = venue; return tagged
                    }
                }
            }

            // 4. Ranking
            let mapCenter = CLLocation(latitude: searchCenter.latitude, longitude: searchCenter.longitude)
            let vectorToMatch = aestheticVec.isEmpty ? userAestheticVector : aestheticVec
            let hasPOI = interpretation.poiQuery != nil

            // Semantic relevance rank (lower = more relevant). When the backend
            // ranked a building, that order beats local aesthetic/distance
            // heuristics — but POI-distance and exact-name intent still win first.
            var semanticRank: [String: Int] = [:]
            for (i, bld) in sDedup.enumerated() {
                let clean = bld.bin.replacingOccurrences(of: ".0", with: "")
                if !clean.isEmpty, semanticRank[clean] == nil { semanticRank[clean] = i }
            }
            func sRank(_ b: Building) -> Int {
                semanticRank[b.bin.replacingOccurrences(of: ".0", with: "")] ?? Int.max
            }

            // The address exact-lane winner outranks everything — a typed street
            // address must lead over any semantic guess. Inject it if the other
            // tracks didn't already surface it, so the sort has something to pin.
            let addrKey = addrLeadBin
            if let addrKey, let addrLeadBuilding,
               !results.contains(where: { $0.bin.replacingOccurrences(of: ".0", with: "") == addrKey }) {
                results.insert(addrLeadBuilding, at: 0)
            }
            results.sort { b1, b2 in
                if let addrKey {
                    let a1 = b1.bin.replacingOccurrences(of: ".0", with: "") == addrKey ? 1 : 0
                    let a2 = b2.bin.replacingOccurrences(of: ".0", with: "") == addrKey ? 1 : 0
                    if a1 != a2 { return a1 > a2 }
                }
                if hasPOI {
                    let d1 = b1.latitude.map { mapCenter.distance(from: CLLocation(latitude: $0, longitude: b1.longitude ?? 0)) } ?? Double.infinity
                    let d2 = b2.latitude.map { mapCenter.distance(from: CLLocation(latitude: $0, longitude: b2.longitude ?? 0)) } ?? Double.infinity
                    if abs(d1 - d2) > 15 { return d1 < d2 }
                }
                let n1 = b1.name?.lowercased() ?? ""
                let n2 = b2.name?.lowercased() ?? ""
                let exact1 = n1 == queryLower ? 1 : 0
                let exact2 = n2 == queryLower ? 1 : 0
                if exact1 != exact2 { return exact1 > exact2 }
                // Semantic rank leads local heuristics when present.
                let s1 = sRank(b1), s2 = sRank(b2)
                if s1 != s2 { return s1 < s2 }
                let match1 = calculateScore(for: b1, against: vectorToMatch)
                let match2 = calculateScore(for: b2, against: vectorToMatch)
                if abs(match1 - match2) > 0.05 { return match1 > match2 }
                let d1 = b1.latitude.map { mapCenter.distance(from: CLLocation(latitude: $0, longitude: b1.longitude ?? 0)) } ?? Double.infinity
                let d2 = b2.latitude.map { mapCenter.distance(from: CLLocation(latitude: $0, longitude: b2.longitude ?? 0)) } ?? Double.infinity
                return d1 < d2
            }

        // Discard results if a newer search has already started
        guard currentToken == token else { return }

        buildings = results
        for b in results { BuildingCacheService.shared.prime(b) }
        if interpretation.poiCategory != nil {
            // Carousel shows only POI-matched buildings (those with poiName set), or empty → poiOnlyItems shown
            searchResults = results.filter { $0.poiName != nil }
        } else {
            searchResults = Array(results.prefix(20))
        }
        loreSearchResults = searchLore(query: cleanQuery)

        // The refined merge is done — drop the shimmer.
        isRefining = false

        // Query chips: surface how the prose parsed so it reads as understood.
        searchFacets = Self.facets(from: interpretation, rawQuery: cleanQuery)

        // Provenance: tag each shown result with the track that surfaced it.
        // Lexical keys win the label (a name/architect match is more meaningful
        // to show than "semantic"); everything else shown is semantic.
        let nameArchKeys = Set((d + a).map { cleanBinKey($0.bin) })
        let styleKeys = Set(b.map { cleanBinKey($0.bin) })
        var prov: [String: ResultSource] = [:]
        for bld in searchResults {
            let k = cleanBinKey(bld.bin)
            if (bld.architect ?? "").lowercased().contains(queryLower) {
                prov[k] = .architect
            } else if nameArchKeys.contains(k) {
                prov[k] = .name
            } else if styleKeys.contains(k) {
                prov[k] = .style
            } else {
                prov[k] = .semantic
            }
        }
        resultProvenance = prov

        // Cross-layer matches — light up + filter lore/plaque/contribution layers
        // to just these pins. The matched rows may not be in the currently-loaded
        // area sets, so fetch the area's lore/plaques if any layer matched.
        await applyLayerHits(layerHits, center: searchCenter, token: token)

        // Grounded JINK AI writeup — fires AFTER results are known so it
        // describes the EXACT places shown in the carousel, not a fresh web
        // search that names unrelated venues. Only for venue/POI queries.
        // Fire the grounded writeup for POI queries (as before) OR when the
        // structured result set is thin (<2) — a near-empty answer ("neil denari
        // buildings" → 1 row) reads as a dead end, so lead with an honest Grok
        // sentence + whatever card we did find instead of a blank list. Grounded
        // on searchResults so it never invents buildings beyond the DB; degrades
        // to the plain zero-state if Grok is down.
        let thinResults = searchResults.count < 2
        if isKeywordPOI || interpretation.poiCategory != nil || thinResults || !searchedRAEvents.isEmpty {
            // Pass up to 3 matched lore titles so the writeup can tie a venue to
            // the lore on the same block.
            let loreContext = searchedLoreEvents.prefix(3).map { $0.title }
            // Pass matched RA events ("<event> at <venue>") so the writeup can
            // ground on tonight's real programming instead of inventing venues.
            let eventContext = searchedRAEvents.prefix(3).map { "\($0.title) at \($0.venue.name)" }
            startGroundedLiveCard(
                query: cleanQuery,
                center: searchCenter,
                venues: venueHits,
                buildings: searchResults,
                loreTitles: Array(loreContext),
                events: Array(eventContext),
                token: token
            )
        }
    }

    /// Does a query read like it's about events/nightlife programming (as opposed
    /// to a building or an architectural style)? Broad net — RA fetch is cached
    /// and cheap, and non-matching terms yield zero RA rows downstream anyway.
    static func looksLikeEventQuery(_ q: String) -> Bool {
        let l = q.lowercased()
        let markers = ["tonight", "this weekend", "dance", "dancing", "rave", "party",
                       "dj", "techno", "house music", "club night", "lineup", "set ",
                       "gig", "show tonight", "live music", "warehouse", "afters"]
        return markers.contains { l.contains($0) }
    }

    /// Distinctive terms to match RA events on — the query minus generic POI/venue
    /// words that would match nearly every event. Returns [] for a bare generic
    /// venue query ("bar", "club") so we don't dump the whole feed.
    static func eventMatchTerms(_ q: String) -> [String] {
        let stop: Set<String> = ["bar", "bars", "pub", "club", "clubs", "venue", "venues",
            "place", "places", "spot", "spots", "near", "me", "nearby", "with", "and",
            "the", "a", "an", "for", "in", "on", "at", "to", "tonight", "somewhere",
            "something", "i", "can", "where", "good", "best", "outdoor", "indoor"]
        return q.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stop.contains($0) }
    }

    /// Remove a facet chip: strip its term from the last query and re-search.
    /// Best-effort — drops the matched words; the interpreter re-parses the rest.
    func removeFacet(_ facet: SearchFacet, center: CLLocationCoordinate2D?) {
        searchFacets.removeAll { $0.id == facet.id }
        let stripped = lastQuery
            .replacingOccurrences(of: facet.term, with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespaces)
        guard !stripped.isEmpty else { return }
        currentSearchTask = Task { await search(query: stripped, center: center) }
    }

    /// Map the interpreter's structured fields to display chips. Only includes
    /// facets that were actually detected. Reused by 1c (query chips UI).
    static func facets(from interp: SearchQueryInterpreter.Interpretation, rawQuery: String) -> [SearchFacet] {
        var out: [SearchFacet] = []
        // Architect/firm — the architecturalQuery carries the expanded firm name
        // for a name query; only chip it when the raw query reads like a person
        // (so we don't chip a style expansion). Heuristic: 1-3 word raw query.
        if let arch = interp.architecturalQuery, !arch.isEmpty {
            let wordCount = rawQuery.split(whereSeparator: { $0.isWhitespace }).count
            if wordCount <= 3, interp.styleFamily == nil {
                out.append(SearchFacet(kind: .architect, label: "Architect: \(rawQuery.capitalized)", term: rawQuery))
            }
        }
        if let sf = interp.styleFamily {
            let pretty = sf.replacingOccurrences(of: "_", with: " ").capitalized
            out.append(SearchFacet(kind: .style, label: "Style: \(pretty)", term: sf))
        }
        for m in interp.materialKeywords.prefix(2) {
            out.append(SearchFacet(kind: .material, label: "Material: \(m.capitalized)", term: m))
        }
        if let yf = interp.yearFrom, let yt = interp.yearTo {
            out.append(SearchFacet(kind: .year, label: "\(yf)–\(yt)", term: "\(yf)-\(yt)"))
        } else if let yf = interp.yearFrom {
            out.append(SearchFacet(kind: .year, label: "After \(yf)", term: "\(yf)"))
        } else if let yt = interp.yearTo {
            out.append(SearchFacet(kind: .year, label: "Before \(yt)", term: "\(yt)"))
        }
        if let poi = interp.poiQuery, !poi.isEmpty {
            out.append(SearchFacet(kind: .place, label: poi.capitalized, term: poi))
        }
        return out
    }

    /// Build the live-card prompt from the result set the user can actually see
    /// (venues first, else POI-matched buildings), so Grok narrates the cards
    /// instead of inventing a parallel list. Falls back to a neighborhood
    /// web-search prompt only when nothing was shown (e.g. an unseeded area).
    private func startGroundedLiveCard(
        query: String,
        center: CLLocationCoordinate2D,
        venues: [VenueHit],
        buildings: [Building],
        loreTitles: [String] = [],
        events: [String] = [],
        token: UUID
    ) {
        // Compose the "places shown" list from whatever the carousel is rendering.
        var lines: [String]
        if !venues.isEmpty {
            lines = venues.prefix(6).map { v in
                let yr = v.buildingYear.map { ", in a \($0) building" } ?? ""
                let cat = v.category.map { " (\($0))" } ?? ""
                return "- \(v.name)\(cat)\(yr)"
            }
        } else {
            lines = buildings.prefix(6).map { b in
                let yr = (b.yearBuilt.flatMap { Int($0.prefix(while: { $0.isNumber })) }).map { ", a \($0) building" } ?? ""
                let where_ = b.address.map { " at \($0)" } ?? ""
                let poi = b.poiName.map { "\($0)\(where_)" } ?? "\(b.displayName)\(where_)"
                return "- \(poi)\(yr)"
            }
        }
        // Real RA events tonight are also grounding material — prepend them so an
        // event-only match (no matching venue/building) still gets a grounded
        // answer instead of the empty state.
        if !events.isEmpty {
            lines = events.prefix(4).map { "- \($0) (live event tonight)" } + lines
        }

        // No grounding material → no JINK AI panel. The previous ungrounded
        // fallback ("What are the best {query} near {neighborhood}?") asked Grok
        // freeform and let it INVENT venues ("Kevin's Pub") or deny real ones
        // (a typo'd "Bemelmans" → "not familiar"). The panel must never speak
        // without real cards behind it — an honest empty state is correct here.
        guard !lines.isEmpty else {
            grokLiveText = ""
            grokLiveStreaming = false
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.currentToken == token else { return }
            self.grokLiveText = ""
            self.grokLiveStreaming = true

            let loreBlock = loreTitles.isEmpty ? "" : """


            Nearby lore on these blocks (weave in only if it fits naturally):
            \(loreTitles.map { "- \($0)" }.joined(separator: "\n"))
            """
            let prompt = """
            These are the ONLY places shown to the user for the search "\(query)":
            \(lines.joined(separator: "\n"))\(loreBlock)

            Write 2–3 sentences on why these fit "\(query)", focusing on their \
            architecture and the buildings they occupy. Discuss ONLY the places \
            listed above — never introduce, name, or reference any other venue, \
            bar, restaurant, or building. If one of the listed places doesn't fit \
            "\(query)", simply omit it rather than substituting another. Do not \
            speculate about places not in the list. Be concise and specific.
            """

            await GrokService.streamResponse(
                messages: [["role": "user", "content": prompt]],
                maxTokens: 220,
                // Low temperature: this is a grounded summary of a fixed list,
                // not creative writing. Keeps Grok from embellishing the shown
                // cards with invented neighbours.
                temperature: 0.3,
                onChunk: { @MainActor [weak self] chunk in
                    guard let self, self.currentToken == token else { return }
                    self.grokLiveText += chunk
                },
                onComplete: { @MainActor [weak self] in self?.grokLiveStreaming = false },
                onError: { @MainActor [weak self] _ in self?.grokLiveStreaming = false }
            )
        }
    }

    func searchLore(query: String) -> [LoreItem] {
        let q = query.lowercased()
        return loreItems.filter { $0.title.lowercased().contains(q) || $0.summary.lowercased().contains(q) }
    }

    /// Reset all search-derived state, including the cross-layer matches, so the
    /// map returns to its normal browse behavior. Called when the search clears.
    func clearSearchState() {
        currentSearchTask?.cancel()
        currentToken = UUID()
        searchResults = []
        searchSuggestions = []
        venueHits = []
        searchedRAEvents = []
        poiOnlyItems = []
        grokLiveText = ""
        grokLiveStreaming = false
        matchedLoreIds = []
        matchedPlaqueIds = []
        matchedContributionIds = []
        layerSearchActive = false
    }

    /// Apply cross-layer semantic hits: bucket matched ids by layer, ensure the
    /// underlying lore/plaque rows are loaded for the area (so the filtered map
    /// computeds can resolve them), and flip `layerSearchActive` so the map shows
    /// only the matched pins. Contributions are filtered by id at the map layer.
    private func applyLayerHits(_ hits: [LayerHit]?, center: CLLocationCoordinate2D, token: UUID) async {
        guard let hits, !hits.isEmpty else { return }
        var lore = Set<String>(), plaque = Set<String>(), contrib = Set<String>()
        for h in hits {
            switch h.layer {
            case "lore":         lore.insert(h.rawId)
            case "plaque":       plaque.insert(h.rawId)
            case "contribution": contrib.insert(h.rawId)
            default: break
            }
        }
        // Make sure the rows behind the matched ids are loaded for this area —
        // a wide radius so matches up to the search radius resolve. fetch* are
        // grid-cached, so this is usually free.
        if !lore.isEmpty, !lore.isSubset(of: Set(loreEvents.map { $0.id })) {
            let fetched = await LoreService.shared.fetchLoreEvents(near: center, radiusKm: 8.0)
            if currentToken == token {
                loreEvents = mergeAndPrune(
                    existing: loreEvents, fetched: fetched,
                    id: \.id, coord: { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) },
                    center: center, cap: Self.loreEventAccumulationCap
                )
            }
        }
        if !plaque.isEmpty, !plaque.isSubset(of: Set(plaques.map { $0.id })) {
            let fetched = await LoreService.shared.fetchPlaques(near: center, radiusKm: 5.0)
            if currentToken == token {
                plaques = mergeAndPrune(
                    existing: plaques, fetched: fetched,
                    id: \.id, coord: { $0.coordinate },
                    center: center, cap: Self.plaqueAccumulationCap
                )
            }
        }
        guard currentToken == token else { return }
        matchedLoreIds = lore
        matchedPlaqueIds = plaque
        matchedContributionIds = contrib
        layerSearchActive = !(lore.isEmpty && plaque.isEmpty && contrib.isEmpty)
        print("[ExploreViewModel] layer hits: lore=\(lore.count) plaque=\(plaque.count) contrib=\(contrib.count)")
    }

    nonisolated private func buildAestheticProfile(from val: AnyValue?) -> AestheticProfile? {
        guard let val else { return nil }
        var dict: [String: Double] = [:]
        switch val {
        case .string(let str):
            if let data = str.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (k, v) in parsed {
                    if let d = v as? Double { dict[k] = d }
                    else if let s = v as? String, let d = Double(s) { dict[k] = d }
                }
            }
        case .dictionary(let d): dict = d
        case .fallback: break
        }
        guard !dict.isEmpty else { return nil }
        let sum = dict.values.reduce(0, +)
        let factor = sum > 1.0 ? sum : 1.0
        func score(_ key: String) -> Double {
            let raw = dict[key] ?? 0.0
            return sum > 1.0 ? raw / factor : raw
        }
        return AestheticProfile(
            classicist: score("classicist"), romantic: score("romantic"), stylist: score("stylist"),
            modernist: score("modernist"), industrialist: score("industrialist"), visionary: score("visionary"),
            popCulturalist: score("pop_culturalist"), vernacularist: score("vernacularist"), austerist: score("austerist")
        )
    }

    private func calculateScore(for building: Building, against vector: [String: Double]) -> Double {
        var rawScore = 0.0
        if let profile = building.aestheticProfile {
            var dot = 0.0
            for item in profile.all {
                let key = item.name.lowercased()
                    .replacingOccurrences(of: " ", with: "")
                    .replacingOccurrences(of: "_", with: "")
                dot += item.score * (vector[key] ?? 0)
            }
            rawScore = dot
        } else {
            let aesthetic = (building.primaryAesthetic ?? building.style)?.lowercased() ?? ""
            
            func bucketMatch(_ keywords: [String], _ key: String) -> Double {
                for k in keywords { if aesthetic.contains(k) { return vector[key] ?? 0 } }
                return 0
            }
            
            rawScore = [
                bucketMatch(["vernacular", "local", "colonial", "neighborhood", "garden", "revival", "brick", "wood"], "vernacularist"),
                bucketMatch(["modern", "international", "steel", "glass"], "modernist"),
                bucketMatch(["classic", "beaux", "greek", "roman", "renaissance", "stone", "marble"], "classicist"),
                bucketMatch(["gothic", "tudor", "romantic", "queen anne", "atmospheric"], "romantic"),
                bucketMatch(["deco", "nouveau", "stylist", "elegant", "decorative"], "stylist"),
                bucketMatch(["industrial", "factory", "warehouse", "exposed"], "industrialist"),
                bucketMatch(["visionary", "future", "experimental"], "visionary"),
                bucketMatch(["minimal", "brutalist", "austerist", "simple", "concrete"], "austerist")
            ].max() ?? 0
        }
        
        if let lm = building.landmark, !lm.isEmpty, lm.lowercased() != "0", lm.lowercased() != "none" {
            rawScore += 0.05
        }
        return min(max(rawScore, 0), 1)
    }

    // Reverse geocode to a human-readable neighborhood string for Grok prompts
    nonisolated private func resolveNeighborhood(_ coord: CLLocationCoordinate2D) async -> String {
        let location = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let placemarks = try? await CLGeocoder().reverseGeocodeLocation(location)
        guard let p = placemarks?.first else {
            return "NYC (\(String(format: "%.4f", coord.latitude)), \(String(format: "%.4f", coord.longitude)))"
        }
        let parts = [p.subLocality, p.locality, p.administrativeArea]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? "New York City" : parts.joined(separator: ", ")
    }

    // MARK: - Colloquial-name expansion (Grok fallback)

    /// Parsed expansion of a colloquial NYC-building query. Any subset of
    /// the three fields may be nil; the caller composes an OR-clause from
    /// whatever is present.
    private struct ColloquialExpansion {
        let canonicalName: String?
        let architect: String?
        let address: String?
    }

    /// Best-effort: ask Grok to translate a colloquial NYC-building name
    /// ("NYT Tower", "Jenga Building", "Vessel") into the building's
    /// canonical name + architect + address. Returns nil if Grok answers
    /// "NONE" or fails to produce parseable JSON.
    ///
    /// Kept cheap: a single non-streaming call, web search ON, ~150
    /// tokens. Only fires when every ilike track has come up empty, so
    /// it never adds latency to successful searches.
    private func expandColloquialName(query: String) async -> ColloquialExpansion? {
        let prompt = """
        The user searched for a NYC building: "\(query)". They may have used \
        a colloquial nickname, abbreviation, or tenant name rather than the \
        building's official name. Use web search to identify the building.

        Return ONLY a single JSON object on one line, no markdown, no \
        commentary, with these keys:
          { "name": "<canonical building name>", "architect": "<primary \
        architect or firm>", "address": "<street address with number>" }

        Rules:
        - If you can't confidently identify a single NYC building, return \
          exactly {"name":"NONE"}.
        - "name" must be the canonical building name, not the user's query.
        - "address" should be the street address only (no city, no state).
        - "architect" should be the lead architect or firm — one name, not \
          a list.
        - Any field you can't verify, omit (don't guess).
        """
        guard let raw = await GrokService.colloquialExpansionSearch(prompt: prompt) else { return nil }

        // Strip code fences / surrounding noise, then parse the first {…}.
        guard let openIdx = raw.firstIndex(of: "{"),
              let closeIdx = raw.lastIndex(of: "}"),
              openIdx < closeIdx else { return nil }
        let jsonStr = String(raw[openIdx...closeIdx])
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        func clean(_ v: Any?) -> String? {
            guard let s = v as? String else { return nil }
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty || trimmed.uppercased() == "NONE" ? nil : trimmed
        }
        let name = clean(obj["name"])
        let architect = clean(obj["architect"])
        let address = clean(obj["address"])
        if name == nil && architect == nil && address == nil { return nil }
        return ColloquialExpansion(canonicalName: name, architect: architect, address: address)
    }
}

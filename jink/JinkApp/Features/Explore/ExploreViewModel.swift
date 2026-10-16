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

struct BuildingHint: Identifiable {
    let id: String  // bin
    let name: String
    let style: String?
    let lat: Double?
    let lng: Double?
    let colloquialNames: [String]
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
    /// A Wikipedia search hit the user tapped; MapView presents it in the
    /// Wikipedia layer's own sheet and clears it.
    var pendingLoreItem: LoreItem? = nil
    /// A park/cemetery/landmark search hit the user tapped; MapView presents
    /// its place sheet and clears it.
    var pendingPlace: Place? = nil

    /// Opens a place hit on its full row (with its Wikipedia slug), falling
    /// back to what the hit itself carries.
    func openPlace(_ hit: UnifiedHit) {
        guard let standIn = hit.standInPlace else { return }
        Task {
            let full = await PlacesService.shared.place(id: standIn.id)
            pendingPlace = full ?? standIn
        }
    }
    var isLoading = false
    /// True between the instant S+D early paint and the interpreter-refined
    /// merge — drives the "refining…" shimmer so the list reads as alive, not
    /// stalled, while Grok-dependent tracks land.
    var isRefining = false
    /// How the query parsed, surfaced as removable chips above results so a long
    /// prose query reads as understood. nil = no structured facets detected.
    var searchFacets: [SearchFacet] = []
    /// User-applied structured filters from the "add filter" sheet (era range,
    /// style family, borough, material, lore status, landmark). Merged into
    /// every `unifiedSearch` call alongside the server-parsed `searchFacets`.
    /// Cleared on `clearSearchState()`.
    var activeFilters = SearchService.Filters.empty
    /// Which track surfaced each result (clean-BIN keyed) — drives provenance
    /// badges. .name/.architect/.style = lexical, .semantic = meaning match.
    var userAestheticVector: [String: Double] = [:]
    var loadCenter: CLLocationCoordinate2D?

    // Search cancellation
    private var currentSearchTask: Task<Void, Never>?
    private var currentSuggestionTask: Task<Void, Never>?
    private var currentToken: UUID = UUID()
    /// The most recent query string — used to re-search when a facet chip is removed.
    private(set) var lastQuery: String = ""
    /// This search's top result is an Apple place the query named.
    private var namedPlaceLeads = false

    // Client-side name index for instant suggestions
    private var hintIndex: [BuildingHint] = []
    private var hintIndexLoaded = false

    // MARK: - Predictive search suggestions (recents + query completions)

    /// Last 8 submitted search queries, most-recent-first, deduped.
    private(set) var recentSearches: [String] = []
    /// Popular past query strings from `search_interpretations` (MAIN project),
    /// fetched once on first field focus. Prefix-filtered locally per keystroke.
    private var queryCompletionPool: [String] = []
    private var queryCompletionsLoaded = false
    private static let recentSearchesKey = "explore.recentSearches"
    private static let recentSearchesLimit = 8

    /// Query completions matching the current suggestion query, prefix-first.
    var suggestedCompletions: [String] = []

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
    /// Ingested listings (music, openings, museum shows, screenings) for the
    /// Events & Music layer, already narrowed to the visible box.
    var culturalEvents: [CulturalEvent] = []
    /// Sub-filter chips under the Events & Music layer. Resident Advisor
    /// listings count as `.music`.
    var activeEventKinds: Set<CulturalEvent.Kind> = Set(CulturalEvent.Kind.allCases)
    var showWikipedia = false
    var showLoreEvents = false
    var showPlaques = false
    var showResidentAdvisor = false
    /// Named-area layer: parks + cemeteries only (the `places` table, kind in
    /// park/cemetery). Browse layer, off by default like the others. The
    /// single-structure `landmark` kind has no map layer — it is dropped at
    /// fetch time in `loadPlaces`.
    var showPlaces = false
    /// Community posts pin layer. On by default — posts always rendered
    /// unconditionally before this toggle existed, so keep that behavior and
    /// let people turn them off rather than opt in.
    var showCommunityPosts = true
    var activeLoreCategories: Set<LoreEvent.Category> = Set(LoreEvent.Category.allCases)

    // Forgotten City / ghosts layer. A standalone top-level map layer (not a
    // sub-filter of lore): when on, demolished/unbuilt/transformed entries
    // render on the map regardless of whether `showLoreEvents` is on, and they
    // are NOT narrowed by `activeLoreCategories` — every ghost in view shows.
    var showGhosts = false

    // Cross-layer picks for LENS mode. Fetched quietly (no layer toggle
    // required) so Kit's constellation can include lore alongside buildings
    // on first launch. Superseded by the full lore layer when the user turns
    // it on. `lensOwnLoreEvents` are the user's own contributions — their
    // marks on the map render in lens mode unconditionally.
    var lensLorePicks: [LoreEvent] = []
    var lensOwnLoreEvents: [LoreEvent] = []
    private var lensLoreCenter: CLLocationCoordinate2D? = nil
    private var lensLoreTask: Task<Void, Never>? = nil

    /// Fetch lore near `coord` and promote a handful of standout entries to
    /// lens picks (see `selectLensLorePicks`). Debounced by center drift
    /// (mirrors the canon's 800m rule) so pans inside a neighborhood reuse
    /// the current picks. `buildingPickCoords` keeps lore pills out of cells
    /// already headlined by a building pick.
    func loadLensLorePicks(
        near coord: CLLocationCoordinate2D,
        buildingPickCoords: [CLLocationCoordinate2D],
        userId: String?
    ) async {
        if let last = lensLoreCenter {
            let dx = (coord.latitude - last.latitude) * 111_000
            let dy = (coord.longitude - last.longitude) * 85_000
            if (dx * dx + dy * dy).squareRoot() < 800 { return }
        }
        lensLoreTask?.cancel()
        let task = Task { @MainActor in
            let events = await LoreService.shared.fetchLoreEvents(near: coord, radiusKm: 3.0)
            guard !Task.isCancelled else { return }
            lensLoreCenter = coord
            lensLorePicks = selectLensLorePicks(
                events: events,
                buildingPickCoords: buildingPickCoords
            )
            if let uid = userId {
                // UUID case differs between Swift (upper) and Postgres (lower).
                lensOwnLoreEvents = events.filter {
                    ($0.contributedBy ?? "").caseInsensitiveCompare(uid) == .orderedSame
                }
            } else {
                lensOwnLoreEvents = []
            }
        }
        lensLoreTask = task
        _ = await task.value
    }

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

    var kitLiveText: String = ""
    var kitLiveStreaming: Bool = false
    /// Places Kit's take may cite, by number: `[[n]]` in `kitLiveText` is
    /// `kitLivePlaces[n]`, rendered as its tappable name.
    var kitLivePlaces: [UnifiedHit] = []
    /// The last search finished with nothing to show at all. The bar says so,
    /// instead of the map just sitting there.
    var searchFoundNothing = false
    /// The search bar is open for typing. The map hides the story card then,
    /// so the suggestions never run into it.
    var searchEditing = false
    var loreSearchResults: [LoreItem] = []
    // POI-only results when MapKit found venues but none matched a DB building
    var poiOnlyItems: [MKMapItem] = []
    // Semantic venue results (FSQ + building provenance) from the backend — the
    // "original midcentury bar" moat. Leads the carousel for POI/venue queries.
    var venueHits: [VenueHit] = []
    /// Spots whose caption, place or tag match the query. Shown as their own
    /// section under the results.
    var spotHits: [CommunityPost] = []
    // RA (Resident Advisor) events matching the current search — tonight's real
    // nightlife, filtered from the cached RA feed by title/venue/artist. Distinct
    // from the browse-layer `raEvents` (which only fills when the RA layer is on).
    // Cleared on clearSearchState so browse behaviour is untouched.
    var searchedRAEvents: [RAEvent] = []
    /// The query asked what is on, so events lead the results list.
    var eventsLead = false
    /// Listings from the Events layer (MAIN.cultural_events) that answer the
    /// search: galleries, museum shows, screenings, gigs.
    var searchedCulturalEvents: [CulturalEvent] = []
    /// Every upcoming listing, kept so a tapped result opens its venue's
    /// whole program, the same sheet the map pin opens.
    private(set) var culturalSearchPool: [CulturalEvent] = []
    /// A search result asked for an event sheet; MapView presents it.
    var pendingEventGroup: CulturalEventGroup? = nil

    // MARK: - Unified search (single `/api/search/unified` backend call)

    /// The raw, ordered hit list from the unified backend — ONE interleaved
    /// list (building/venue/lore/plaque/contribution) driving the results UI.
    var unifiedHits: [UnifiedHit] = []
    /// Deterministic one-line summary from the backend ("14 Art Deco buildings,
    /// mostly Midtown, 1927–1937"). Shown under RESULTS instead of a JINK AI panel.
    var searchHeader: String? = nil
    /// How the backend parsed the query ("name" | "address" | "poi" | ...).
    var searchIntent: String? = nil
    /// Hydrated `Building` rows for unifiedHits where type == "building", keyed
    /// by clean BIN. Non-building hits render from the UnifiedHit itself.
    var buildingsByBin: [String: Building] = [:]
    /// Opening sentence of a building's saved writeup, keyed by BIN. Shown as
    /// the result's second line in place of the backend's report excerpt:
    /// written for people, already paid for, no LLM call at search time.
    var writeupTeaserByBin: [String: String] = [:]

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
        // The archive layers are held whole and filtered to the viewport (see
        // `visibleBox` below). Wiki and RA stay request-per-viewport: they are
        // external APIs over unbounded corpora, not a table we can hold.
        async let events   = LoreService.shared.fetchAllLoreEvents()
        async let plaquesFetch = LoreService.shared.fetchAllPlaques()
        async let raFetch = RAService.shared.fetchEvents(near: coord)
        async let culturalFetch = CulturalEventService.shared.fetchUpcoming()

        // What the screen actually covers, plus a margin so a pin is already
        // placed by the time it slides into view rather than popping in at the
        // edge. Nil span (a programmatic recentre with no camera yet) falls
        // back to a city-sized box rather than to nothing.
        let box = Self.visibleBox(center: coord, span: span)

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
        // Assignment, not merge. The set on screen is a pure function of the
        // box: everything inside is shown, everything outside is dropped, and
        // anything that stays inside across a pan is byte-identical — so the
        // annotation diff leaves it alone instead of tearing it down and
        // rebuilding it. That is what makes panning stop feeling like a
        // re-render of the whole map.
        if showLoreEvents || showGhosts {
            let fetched = await events
            if showLoreEvents {
                loreEvents = fetched.filter {
                    !$0.status.isGhost && box.contains(lat: $0.lat, lng: $0.lng)
                }
            }
            if showGhosts {
                ghostLoreEvents = fetched.filter {
                    $0.status.isGhost && box.contains(lat: $0.lat, lng: $0.lng)
                }
            }
        } else { _ = await events }

        if showPlaques {
            plaques = await plaquesFetch.filter {
                box.contains(lat: $0.coordinate.latitude, lng: $0.coordinate.longitude)
            }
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

        if showResidentAdvisor {
            // Held whole, filtered to the box: same rule as the archive layers.
            culturalEvents = await culturalFetch.filter {
                box.contains(lat: $0.lat, lng: $0.lng)
            }
        } else { _ = await culturalFetch }
    }

    /// Events & Music pins: relevant listings of the active kinds, one group
    /// per place.
    var visibleEventGroups: [CulturalEventGroup] {
        let now = Date()
        return CulturalEventGroup.group(
            culturalEvents.filter { activeEventKinds.contains($0.kind) && $0.isRelevant(at: now) }
        )
    }

    /// The rectangle the archive layers render into.
    ///
    /// A rectangle rather than a radius on purpose: a circle inscribed in a
    /// 16:9 viewport leaves the four corners uncovered, which is why the old
    /// centre-distance prune emptied the corners of the screen first.
    struct VisibleBox {
        let minLat: Double, maxLat: Double, minLng: Double, maxLng: Double
        func contains(lat: Double, lng: Double) -> Bool {
            lat >= minLat && lat <= maxLat && lng >= minLng && lng <= maxLng
        }
    }

    /// Margin beyond the screen edge. Small enough that the set is still
    /// recognisably "the viewport", large enough that pins are placed before
    /// they scroll into view.
    private static let viewportMargin = 1.25

    static func visibleBox(center: CLLocationCoordinate2D, span: MKCoordinateSpan?) -> VisibleBox {
        // A missing span means no camera has reported yet. Falling back to a
        // point would render an empty archive on the first frame, so fall back
        // to a city-sized box instead.
        let latDelta = (span?.latitudeDelta ?? 0.12) * viewportMargin / 2.0
        let lngDelta = (span?.longitudeDelta ?? 0.12) * viewportMargin / 2.0
        return VisibleBox(
            minLat: center.latitude - latDelta, maxLat: center.latitude + latDelta,
            minLng: center.longitude - lngDelta, maxLng: center.longitude + lngDelta
        )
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

    /// Radius of the base-layer fetch. Also bounds the cache prefill and, in
    /// MapView, decides when a zoom-out has outrun the loaded data.
    static let loadRadiusKm: Double = 2.5

    /// Box height at or below which the base layer returns every building,
    /// unthinned. A block-tier viewport (lat span <= 0.012) plus MapView's
    /// margin and 0.01-degree snapping comes out at most ~0.03. Densest case
    /// (Midtown, 0.03 box) is ~1,500 rows in ~70ms warm.
    static let fullDetailMaxLatSpan: Double = 0.035

    /// The rectangle the base layer covers. See `load(near:box:)`.
    struct BoundingBox: Equatable {
        let minLat: Double, minLng: Double, maxLat: Double, maxLng: Double
    }

    /// Per-area building counts for the archive heatmap, from the
    /// `building_density_grid` matview on BUILDINGS. Counts, never rows. The
    /// base-layer fetch can't feed a heatmap: it keeps 3 rows per cell at wide
    /// zoom, and equal counts per cell is exactly what erases density.
    /// Nil on failure (RPC not deployed, DB down) so the caller keeps its fallback.
    func fetchDensityGrid(box: BoundingBox, cellDeg: Double) async -> [ArchiveHeatPoint]? {
        struct Row: Decodable { let lat: Double?; let lng: Double?; let n: Int? }
        var params: [String: AnyJSON] = [
            "in_min_lat": .double(box.minLat),
            "in_min_lng": .double(box.minLng),
            "in_max_lat": .double(box.maxLat),
            "in_max_lng": .double(box.maxLng),
            "in_cell_deg": .double(cellDeg)
        ]
        if !allErasActive {
            params["in_eras"] = .array(activeEras.map { .string($0.rawValue) })
        }
        do {
            let rows: [Row] = try await SupabaseService.shared.buildingsClient
                .rpc("building_density_in_box", params: params)
                .execute()
                .value
            return rows.compactMap { r in
                guard let lat = r.lat, let lng = r.lng, let n = r.n, n > 0 else { return nil }
                return ArchiveHeatPoint(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng), count: n)
            }
        } catch {
            print("[ExploreViewModel] density grid failed: \(error)")
            return nil
        }
    }

    /// Fallback box for callers that only have a point and a radius (the
    /// initial load, "search here"). Inscribes the radius as a square, so it
    /// covers at least as much as the old circle did.
    static func boundingBox(around c: CLLocationCoordinate2D, radiusKm: Double) -> BoundingBox {
        let dLat = radiusKm / 111.0
        let dLng = radiusKm / (111.0 * max(cos(c.latitude * .pi / 180), 0.1))
        return BoundingBox(minLat: c.latitude - dLat, minLng: c.longitude - dLng,
                           maxLat: c.latitude + dLat, maxLng: c.longitude + dLng)
    }


    /// Load the base building layer around a coordinate.
    ///
    /// Returns true only when fresh rows were actually assigned. A false return
    /// means the caller's viewport is NOT covered — either the RPC failed or a
    /// newer pan cancelled this load — so callers must not record the coordinate
    /// as loaded, otherwise the area stays permanently empty until the user pans
    /// past the drift threshold again.
    /// `radiusKm` defaults to the historic fixed 2.5km, but callers that know
    /// the viewport should pass one that covers it. A fixed radius smaller than
    /// the visible map is why wide zooms showed large empty swathes: the fetch
    /// simply never reached the edges of what the user could see.
    @discardableResult
    func load(
        near coordinate: CLLocationCoordinate2D,
        userId: String? = nil,
        radiusKm: Double = ExploreViewModel.loadRadiusKm,
        maxResults: Int = 400,
        box: BoundingBox? = nil
    ) async -> Bool {
        isLoading = true
        defer { isLoading = false }
        loadCenter = coordinate
        searchResults = []

        // Pre-populate from the cache for instant map render. Scoped to the same
        // radius as the RPC below — the cache holds every building fetched
        // anywhere across sessions, and painting all of it citywide was the
        // pin-count churn (see GPSGridCacheService.buildings(near:radiusKm:)).
        let cached = GPSGridCacheService.shared.buildings(
            near: coordinate, radiusKm: radiusKm
        )
        if !cached.isEmpty {
            buildings = cached
        }

        // Run profile fetch and building fetch in parallel
        async let profileFetch: Void = {
            if let uid = userId { await self.fetchUserProfile(userId: uid) }
        }()

        do {
            // A viewport is a rectangle, and `nearby_buildings` answered it with
            // "the N nearest to the centre". At Midtown density 400 rows run out
            // roughly 800m from the centre while the screen is 2,500m tall, so
            // the map drew a disc of pins and left the rest of the screen empty
            // — and panning slid the disc rather than filling anything in.
            //
            // `buildings_in_box` takes the box and returns the best few per grid
            // cell within it, so coverage is the screen by construction and the
            // survivors are spread rather than clustered at the centre.
            let b = box ?? Self.boundingBox(around: coordinate, radiusKm: radiusKm)
            // Per-cell thinning is for wide boxes. At street scale a cell is
            // ~100m and Midtown packs more than 3 curated buildings into one,
            // so a 3-per-cell cap silently dropped ~35% of the block (Bryant
            // Tower among them). With the building layer on, a street-scale
            // box returns everything; in_max_results still bounds the payload.
            let streetScale = (b.maxLat - b.minLat) <= Self.fullDetailMaxLatSpan
            let params: [String: AnyJSON] = [
                "in_min_lat": .double(b.minLat),
                "in_min_lng": .double(b.minLng),
                "in_max_lat": .double(b.maxLat),
                "in_max_lng": .double(b.maxLng),
                "in_per_cell": .integer(streetScale ? 10_000 : 3),
                "in_max_results": .integer(streetScale ? 2500 : min(maxResults, 700))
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
                .rpc("buildings_in_box", params: params)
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
            // Caching a superseded fetch's rows is harmless and useful, so merge
            // before the cancellation check.
            GPSGridCacheService.shared.mergeBuildings(uniqueBuildings)
            for b in uniqueBuildings { BuildingCacheService.shared.prime(b) }
            // A newer pan already cancelled this load — assigning here would let
            // a stale viewport's buildings overwrite the current one, leaving
            // `buildings` and what's rendered permanently out of step.
            if Task.isCancelled {
                await profileFetch
                return false
            }
            buildings = uniqueBuildings
        } catch {
            print("[ExploreViewModel]  buildings_in_box RPC failed: \(error)")
            await profileFetch
            return false
        }

        await profileFetch
        return true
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
        if recentSearches.isEmpty { loadRecentSearches() }

        // Kick off query-completion fetch alongside the hint index — both are
        // "warm up on first focus" concerns.
        async let completions: Void = loadQueryCompletions()

        if !hintIndexLoaded {
            hintIndexLoaded = true
            struct HintRow: Decodable {
                let bin: String?
                let building_name: String?
                let style_family: String?
                let geocoded_lat: String?
                let geocoded_lng: String?
                let colloquial_names: [String]?
                let landmark: String?
            }
            // Order famous buildings first so the row cap doesn't truncate them
            // out: NYC-designated landmarks (`landmark` non-null) surface before
            // the long tail of ungraded rows. There's no numeric fame/jink-score
            // column on this table (that's an RPC-computed value in
            // `kit_canon_near`), so `landmark` is the best durable proxy.
            guard let rows: [HintRow] = try? await SupabaseService.shared.buildingsClient
                .rpc("buildings_map_prefill", params: ["p_limit": AnyJSON.integer(3000)])
                .execute()
                .value else { return }
            hintIndex = rows.compactMap { row in
                guard let bin = row.bin, let name = row.building_name, !name.isEmpty else { return nil }
                return BuildingHint(
                    id: bin,
                    name: name,
                    style: row.style_family,
                    lat: row.geocoded_lat.flatMap(Double.init),
                    lng: row.geocoded_lng.flatMap(Double.init),
                    colloquialNames: row.colloquial_names ?? []
                )
            }
            print("[ExploreViewModel] hint index loaded: \(hintIndex.count) entries")
        }

        await completions
    }

    /// Fetch popular past query strings from `search_interpretations` (MAIN
    /// project) once. Best-effort — a failure just leaves the completions lane
    /// empty, never blocks the rest of search.
    private func loadQueryCompletions() async {
        guard !queryCompletionsLoaded else { return }
        queryCompletionsLoaded = true
        struct QueryRow: Decodable { let query: String }
        guard let rows: [QueryRow] = try? await SupabaseService.shared.client
            .from("search_interpretations")
            .select("query")
            .limit(300)
            .execute()
            .value else { return }
        var seen = Set<String>()
        queryCompletionPool = rows.compactMap { row in
            let q = row.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty, seen.insert(q.lowercased()).inserted else { return nil }
            return q
        }
    }

    // MARK: - Recent searches (persisted in UserDefaults)

    func loadRecentSearches() {
        guard let data = UserDefaults.standard.data(forKey: Self.recentSearchesKey),
              let saved = try? JSONDecoder().decode([String].self, from: data) else { return }
        recentSearches = saved
    }

    /// Record a submitted query as most-recent, deduped, capped at 8.
    func recordRecentSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        recentSearches.insert(trimmed, at: 0)
        if recentSearches.count > Self.recentSearchesLimit {
            recentSearches = Array(recentSearches.prefix(Self.recentSearchesLimit))
        }
        persistRecentSearches()
    }

    func clearRecentSearches() {
        recentSearches = []
        persistRecentSearches()
    }

    private func persistRecentSearches() {
        guard let data = try? JSONEncoder().encode(recentSearches) else { return }
        UserDefaults.standard.set(data, forKey: Self.recentSearchesKey)
    }

    // MARK: - Quick Search (instant client-side filter over hint index)

    private var prefetchTask: Task<Void, Never>?

    func quickSearch(query: String) {
        currentSuggestionTask?.cancel()
        guard query.count >= 2 else {
            searchSuggestions = []
            suggestedCompletions = []
            return
        }

        let q = query.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        suggestedCompletions = filterCompletions(matching: q)

        // Once typing pauses, ask the backend to start its query rewrite so
        // it is cached by the time the search is submitted.
        prefetchTask?.cancel()
        prefetchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await SearchService.shared.prefetch(query: query)
        }

        currentSuggestionTask = Task {
            // 150ms debounce — avoid a network/scan hit on every single keystroke.
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }

            // If the index isn't loaded yet, fall back to a single lightweight DB call
            if hintIndex.isEmpty {
                guard let results: [Building] = try? await SupabaseService.shared.buildingsClient
                    .rpc("buildings_text_search", params: [
                        "p_query": AnyJSON.string(query),
                        "p_limit": AnyJSON.integer(6),
                        "p_require_geo": AnyJSON.bool(true),
                    ])
                    .execute()
                    .value else { return }
                guard !Task.isCancelled else { return }
                searchSuggestions = results.dedupedByLot()
                return
            }

            // Client-side filter — no network, sub-frame latency. Prefix matches
            // (on name or any colloquial alias) rank above substring matches.
            var seen = Set<String>()
            var prefixMatches: [BuildingHint] = []
            var substringMatches: [BuildingHint] = []
            for hint in hintIndex {
                let name = hint.name.lowercased().folding(options: .diacriticInsensitive, locale: nil)
                let aliases = hint.colloquialNames.map { $0.lowercased().folding(options: .diacriticInsensitive, locale: nil) }
                let isPrefix = name.hasPrefix(q) || aliases.contains { $0.hasPrefix(q) }
                let isSubstring = !isPrefix && (name.contains(q) || aliases.contains { $0.contains(q) })
                guard isPrefix || isSubstring else { continue }
                let key = hint.id.replacingOccurrences(of: ".0", with: "")
                guard seen.insert(key).inserted else { continue }
                guard hint.lat != nil, hint.lng != nil else { continue }
                if isPrefix { prefixMatches.append(hint) } else { substringMatches.append(hint) }
            }

            let ordered = (prefixMatches + substringMatches).prefix(6)
            let matches = ordered.map { hint -> Building in
                Building.placeholder(
                    bin: hint.id, bbl: nil, name: hint.name, address: "",
                    latitude: hint.lat, longitude: hint.lng,
                    primaryAesthetic: nil, secondaryAesthetic: nil,
                    storytelling: nil, style: hint.style, yearBuilt: nil,
                    architect: nil, materials: nil, use: nil,
                    landmark: nil, historicDistrict: nil, borough: nil,
                    heroImageUrl: nil, aestheticProfile: nil
                )
            }
            guard !Task.isCancelled else { return }
            searchSuggestions = matches
        }
    }

    /// Prefix-first filter over the loaded query-completion pool. Case/diacritic
    /// insensitive, capped generously (the view trims to its own row budget).
    private func filterCompletions(matching q: String) -> [String] {
        guard !queryCompletionPool.isEmpty else { return [] }
        var prefix: [String] = []
        var substring: [String] = []
        for candidate in queryCompletionPool {
            let folded = candidate.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            if folded == q { continue }
            if folded.hasPrefix(q) { prefix.append(candidate) }
            else if folded.contains(q) { substring.append(candidate) }
            if prefix.count + substring.count >= 8 { break }
        }
        return Array((prefix + substring).prefix(8))
    }

    // MARK: - Batch photo fetch for search result carousel

    func batchFetchPhotos(bins: [String]) async -> [String: String] {
        guard !bins.isEmpty else { return [:] }
        // RPC returns the newest photo per BIN already, keyed on `.0`-stripped
        // BINs, and caps the input array at 200. Cross-user: any confirmed
        // scan photo of a building counts, not just the current viewer's own.
        return await ScanQueryService.shared.photos(bins: bins)
    }

    // MARK: - Search

    /// Converts an aesthetic dict to a 9-element array in canonical DB column order.
    nonisolated private func orderedVector(_ v: [String: Double]) -> [Double] {
        let keys = ["classicist","romantic","stylist","modernist","industrialist",
                    "visionary","popCulturalist","vernacularist","austerist"]
        return keys.map { v[$0] ?? 0.0 }
    }

    /// Merge Apple Maps hits into the backend's ranked list.
    ///
    /// Concatenation with a policy, NOT an interleave: Apple returns no score,
    /// and its ordering is not comparable to RRF's on any scale, so pretending
    /// the two lists can be sorted together would be dishonest ranking.
    ///
    /// The policy is about who is more likely to hold the answer:
    ///   - `address` intent, or a thin backend result → Apple LEADS. If someone
    ///     types a street address, Apple's geocoder is authoritative and our
    ///     buildings table is the one with gaps.
    ///   - otherwise → Apple TRAILS. Our own rows carry the lore, the archival
    ///     photos and the venue provenance; a bare Apple POI is the fallback.
    static func mergeAppleHits(
        _ appleHits: [UnifiedHit],
        into backendHits: [UnifiedHit],
        intent: String?
    ) -> [UnifiedHit] {
        guard !appleHits.isEmpty else { return backendHits }
        let fresh = appleHits.filter { !isDuplicate($0, of: backendHits) }
        guard !fresh.isEmpty else { return backendHits }

        // Apple only leads when we have NOTHING. The old threshold (`< 3`) let
        // a bare POI outrank one or two of our own rows, which is backwards:
        // a single hit of ours carries lore, archival photos and provenance,
        // and a thin result set is not the same thing as a wrong one.
        let haveAddress = fresh.contains { a in
            guard let k = addressKey(a.name) else { return false }
            return backendHits.contains { addressKey($0.name) == k }
        }
        // Ours always first. Apple leads only when we have nothing at all.
        _ = haveAddress
        let appleLeads = backendHits.isEmpty
        return appleLeads ? fresh + backendHits : backendHits + fresh
    }

    /// How well a result's name answers a search that names a thing.
    /// 2: the name is the query ("moonstruck diner" -> Moonstruck Diner).
    /// 1: every content word of the query starts a word of the name
    ///    ("chess" -> Chess Forum, "empire" -> Empire State Building).
    /// 0: no match. Question words and filler don't count as content.
    static func nameScore(_ name: String, query: String) -> Int {
        let filler: Set<String> = ["the", "where", "was", "what", "who", "which", "near", "best",
                                   "old", "famous", "that", "with", "and", "for", "place", "spot",
                                   "nyc", "new", "york", "manhattan"]
        func words(_ s: String) -> [String] {
            s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
                .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 3 }
        }
        let terms = words(query).filter { !filler.contains($0) }
        guard !terms.isEmpty else { return 0 }
        let nameWords = words(name).filter { !filler.contains($0) }
        if Set(nameWords) == Set(terms) { return 2 }
        return terms.allSatisfy { t in nameWords.contains { $0.hasPrefix(t) } } ? 1 : 0
    }

    /// One rule for every source. If any result's name answers the query,
    /// the query names a THING: the closest name match leads, whoever holds
    /// it (our building, our venue, Apple). Ties go to ours, in backend order.
    /// If nothing's name answers it, the query describes a vibe and the
    /// backend's ranking by meaning stands untouched.
    ///
    /// Needed because the backend always fills a page by meaning: "moonstruck
    /// diner" got 18 loosely related buildings with the diner itself below
    /// them (or, as a venue, filtered out entirely).
    static func promoteNamedPlaces(_ hits: [UnifiedHit], query: String) -> (hits: [UnifiedHit], promoted: Bool) {
        let scored = hits.enumerated().map { (i: $0.offset, hit: $0.element, score: nameScore($0.element.name, query: query)) }
        guard let best = scored.map(\.score).max(), best > 0 else { return (hits, false) }
        let leaders = scored.filter { $0.score == best }
            .sorted { a, b in
                let aOurs = a.hit.type != UnifiedHit.appleType, bOurs = b.hit.type != UnifiedHit.appleType
                return aOurs != bOurs ? aOurs : a.i < b.i
            }
            .prefix(3)
        let ids = Set(leaders.map { "\($0.hit.type):\($0.hit.id)" })
        return (leaders.map(\.hit) + hits.filter { !ids.contains("\($0.type):\($0.id)") }, true)
    }

    /// Drop Apple results that do not answer the query.
    ///
    /// `MKLocalSearch` is region-biased and always returns *something*: asked
    /// for "empire state" near Midtown it will happily hand back the Hudson
    /// River Greenway. With our own backend empty that POI became the entire
    /// result list, so the app answered a landmark query with a footpath.
    /// Requiring one shared word is crude but it is the difference between a
    /// wrong answer and no answer, and no answer is the honest one.
    ///
    /// Address intent is exempt: "20 w 34th" shares no word with the name of
    /// whatever stands there, and that is exactly the case Apple is best at.
    static func relevantAppleHits(_ hits: [UnifiedHit], query: String, intent: String?) -> [UnifiedHit] {
        guard intent != "address" else { return hits }
        let terms = Set(
            query.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 3 }
        )
        guard !terms.isEmpty else { return hits }
        return hits.filter { hit in
            // Apostrophes dropped before splitting, and short fragments
            // ignored: "Freeman's" split into "freeman" + "s", and "scene"
            // has the prefix "s", so a sports shop in Schenectady passed as
            // a match for "scene bars".
            let words = Set(
                hit.name.lowercased()
                    .replacingOccurrences(of: "'", with: "")
                    .replacingOccurrences(of: "’", with: "")
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { $0.count >= 3 }
            )
            // Prefix match, not equality, so "empire" catches "Empire State
            // Building" and "cafe" catches "Cafes".
            return terms.contains { t in words.contains { $0.hasPrefix(t) || t.hasPrefix($0) } }
        }
    }

    /// Coordinate proximity AND normalized-name equality.
    ///
    /// There is no shared identifier between Apple and our corpora — no BIN, no
    /// FSQ id — so this deliberately only catches the EXACT case. Fuzzy POI
    /// merging with no shared key produces false merges that silently hide our
    /// own rows (which carry the venue provenance the app is built on), and a
    /// visible duplicate is the cheaper failure.
    private static func isDuplicate(_ apple: UnifiedHit, of hits: [UnifiedHit]) -> Bool {
        guard let ac = apple.coordinate else { return false }
        let appleName = normalizedForDedupe(apple.name)
        guard !appleName.isEmpty else { return false }
        let appleLoc = CLLocation(latitude: ac.latitude, longitude: ac.longitude)

        let appleAddr = addressKey(apple.name)
        return hits.contains { hit in
            // Same street address within a block: "550 Madison" (Apple) and
            // "550 Madison Avenue" (ours) are one place.
            if let appleAddr, let hc = hit.coordinate, addressKey(hit.name) == appleAddr,
               CLLocation(latitude: hc.latitude, longitude: hc.longitude).distance(from: appleLoc) <= 150 {
                return true
            }
            guard normalizedForDedupe(hit.name) == appleName,
                  let hc = hit.coordinate else { return false }
            // 40m, not the 150m used for building-cluster dedupe: a Manhattan
            // block holds many distinct POIs, and 150m would merge neighbours.
            return CLLocation(latitude: hc.latitude, longitude: hc.longitude)
                .distance(from: appleLoc) <= 40
        }
    }

    /// "550 Madison Ave" and "550 Madison Avenue" -> "550 madison". Nil when
    /// the name does not start with a house number.
    static func addressKey(_ s: String) -> String? {
        let words = s.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard words.count >= 2, let first = words.first, first.allSatisfy(\.isNumber) else { return nil }
        let suffixes: Set<String> = ["ave", "avenue", "st", "street", "blvd", "boulevard", "pl", "place",
                                     "rd", "road", "dr", "drive", "ln", "lane", "pkwy", "parkway", "sq", "square"]
        let directions: [String: String] = ["e": "east", "w": "west", "n": "north", "s": "south"]
        var out = [first]
        for w in words.dropFirst() {
            if suffixes.contains(w) { break }
            out.append(directions[w] ?? w)
        }
        return out.count >= 2 ? out.joined(separator: " ") : nil
    }

    /// Buildings whose architect matches every word of the query, allowing
    /// one typo per word ("phillip johnson" finds Philip Johnson).
    static func architectMatches(for query: String) async -> [Building] {
        let terms = query.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { $0.count >= 3 }
        // Two or three words that read like a name. A single word
        // ("johnson") is more often a building; a phrase ("mob history in
        // little italy") is a topic, and running the full-table text match
        // for it only cost time.
        let words = query.lowercased().split(separator: " ")
        let topicWords: Set<String> = ["in", "of", "the", "and", "a", "at", "near", "with", "for",
                                       "history", "bar", "bars", "spots", "food", "buildings", "building"]
        guard terms.count >= 2, terms.count <= 3, words.count <= 3,
              !words.contains(where: { topicWords.contains(String($0)) }) else { return [] }
        // The RPC is an exact substring match, so also ask with the longest
        // word alone; a typo in the other word still reaches the rows.
        let longest = terms.max { $0.count < $1.count } ?? query
        // Sequential is fine: this whole call runs beside the backend search.
        let full = await SearchService.shared.fallbackSearch(query: query, limit: 30) ?? []
        let single = await SearchService.shared.fallbackSearch(query: longest, limit: 60) ?? []
        let rows = full + single
        var seen = Set<String>()
        return rows.filter { b in
            guard let arch = b.architect?.lowercased(), b.latitude != nil else { return false }
            let words = arch.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
            let match = terms.allSatisfy { t in words.contains { w in w == t || (w.count >= 4 && editDistance(w, t) <= 1) } }
            return match && seen.insert(b.bin.replacingOccurrences(of: ".0", with: "")).inserted
        }.dedupedByLot()
    }

    /// Architect matches first, in the backend's order where it had them,
    /// then any it missed; everything else keeps its order behind them.
    static func floatArchitectMatches(_ buildings: [Building], in hits: [UnifiedHit]) -> [UnifiedHit] {
        let bins = Set(buildings.map { $0.bin.replacingOccurrences(of: ".0", with: "") })
        let matched = hits.filter { $0.type == "building" && bins.contains($0.cleanBin ?? "") }
        let present = Set(matched.compactMap(\.cleanBin))
        let missing = buildings.compactMap { b -> UnifiedHit? in
            let bin = b.bin.replacingOccurrences(of: ".0", with: "")
            guard !present.contains(bin) else { return nil }
            return UnifiedHit(type: "building", id: bin, score: 0, name: b.name ?? b.address ?? "Building",
                              year: b.yearBuilt.flatMap { Int($0.prefix(4)) }, style: b.style,
                              lat: b.latitude, lng: b.longitude, photoUrl: b.heroImageUrl, bin: bin, bbl: b.bbl)
        }
        let rest = hits.filter { !($0.type == "building" && bins.contains($0.cleanBin ?? "")) }
        return matched + missing + rest
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    private static func normalizedForDedupe(_ s: String) -> String {
        s.lowercased()
            .folding(options: .diacriticInsensitive, locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }

    /// Client-side re-rank for house-number address queries. The unified backend
    /// scores "matched: name" fuzzily and lets fame dominate, so "469 broome"
    /// puts 570 Broome at rank 1 and the exact 469-475 Broome at rank 21. When
    /// the query carries a street number, float building hits whose address range
    /// contains that number to the top (tier 0), keeping the backend's relative
    /// order within each tier and leaving non-building hits in place. Stable and
    /// order-preserving; a no-op when the query has no number.
    /// Cached Kit writeups (MAIN `narratives`) for these BINs, falling
    /// back to the building row's own `storytelling`, reduced to one opening
    /// sentence. A cache read only; nothing is generated here.
    static func writeupTeasers(for buildings: [String: Building]) async -> [String: String] {
        struct Row: Decodable { let bin: String; let narrative: String }
        let bins = Array(buildings.keys)
        var byBin = buildings.compactMapValues { $0.description }
        if !bins.isEmpty,
           let rows: [Row] = try? await SupabaseService.shared.client
               .from("narratives")
               .select("bin, narrative")
               .in("bin", values: bins)
               .execute()
               .value {
            for r in rows { byBin[r.bin.replacingOccurrences(of: ".0", with: "")] = r.narrative }
        }
        var teasers = byBin.compactMapValues(teaser(from:))
        // Voice-layer hooks win when they exist: one short line per building
        // written by the backend job (docs/VOICE_LAYER_AND_COMPUTE.md). The
        // table may not exist yet; the read fails silently until it does.
        struct HookRow: Decodable { let bin: String; let hook: String }
        if !bins.isEmpty,
           let hooks: [HookRow] = try? await SupabaseService.shared.client
               .from("building_hooks")
               .select("bin, hook")
               .in("bin", values: bins)
               .execute()
               .value {
            for h in hooks where !h.hook.isEmpty {
                teasers[h.bin.replacingOccurrences(of: ".0", with: "")] = h.hook
            }
        }
        // No saved writeup: Wikipedia's opening sentence, also free.
        let missing = buildings.filter { teasers[$0.key] == nil }
        for (bin, line) in await wikipediaLeads(for: missing) { teasers[bin] = line }
        return teasers
    }

    /// Put the fast first pass on screen while the full answer is coming:
    /// hits in the same order the full pass will use, building rows from the
    /// hits themselves. The status line keeps saying it is still working.
    private func showFirstPass(_ quick: UnifiedSearchResponse, center: CLLocationCoordinate2D,
                               isAreaSearch: Bool, query: String) {
        let ranked = Self.rerankByHouseNumber(Self.orderForIntent(quick.hits, intent: quick.intent, query: query), query: query)
        unifiedHits = isAreaSearch ? ranked : Self.nearbyFirst(ranked, center: center, intent: quick.intent)
        var standIns: [String: Building] = [:]
        for hit in unifiedHits where hit.type == "building" {
            if let bin = hit.cleanBin, let b = hit.standInBuilding { standIns[bin] = b }
        }
        buildingsByBin = standIns
        searchHeader = quick.header
        searchIntent = quick.intent
        isRefining = true
    }

    /// Opening sentence of each building's Wikipedia article, in ONE batched
    /// request (the API takes up to 20 titles). Matched by exact title, and
    /// kept only when the article's own geotag is within 200m of the building:
    /// a title alone collides ("Albea" is also a Fiat), a geotag does not.
    static func wikipediaLeads(for buildings: [String: Building]) async -> [String: String] {
        let named = buildings.compactMap { bin, b -> (String, String, CLLocation)? in
            guard let name = b.name, name.count > 3, name != "0",
                  let lat = b.latitude, let lng = b.longitude else { return nil }
            return (bin, name, CLLocation(latitude: lat, longitude: lng))
        }.prefix(20)
        guard !named.isEmpty else { return [:] }
        var comps = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        comps.queryItems = [
            .init(name: "action", value: "query"), .init(name: "format", value: "json"),
            .init(name: "prop", value: "extracts|coordinates"), .init(name: "exintro", value: "1"),
            .init(name: "explaintext", value: "1"), .init(name: "exsentences", value: "2"),
            .init(name: "redirects", value: "1"),
            .init(name: "titles", value: named.map(\.1).joined(separator: "|")),
        ]
        guard let url = comps.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = json["query"] as? [String: Any],
              let pages = query["pages"] as? [String: Any] else { return [:] }
        // Follow the API's title rewrites back to the name we asked for.
        var canonical: [String: String] = [:]
        for key in ["normalized", "redirects"] {
            for m in (query[key] as? [[String: Any]]) ?? [] {
                if let from = m["from"] as? String, let to = m["to"] as? String { canonical[from] = to }
            }
        }
        func resolve(_ t: String) -> String { canonical[canonical[t] ?? t] ?? canonical[t] ?? t }
        var byTitle: [String: (String, CLLocation)] = [:]
        for p in pages.values.compactMap({ $0 as? [String: Any] }) {
            guard let title = p["title"] as? String, let extract = p["extract"] as? String,
                  let c = (p["coordinates"] as? [[String: Any]])?.first,
                  let lat = c["lat"] as? Double, let lon = c["lon"] as? Double else { continue }
            byTitle[title] = (extract, CLLocation(latitude: lat, longitude: lon))
        }
        var out: [String: String] = [:]
        for (bin, name, here) in named {
            guard let (extract, tagged) = byTitle[resolve(name)],
                  tagged.distance(from: here) <= 200,
                  let line = teaser(from: extract) else { continue }
            out[bin] = line
        }
        return out
    }

    /// First sentence of a writeup, citations and markdown stripped. Nil when
    /// what is left is too short to be a sentence worth showing.
    static func teaser(from writeup: String) -> String? {
        var text = InlineCitations.extract(from: writeup).clean
        text = text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "#", with: "")
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Sentence end: terminal punctuation followed by a space and a capital.
        if let r = text.range(of: "[.!?](?=\\s+[A-Z])", options: .regularExpression) {
            text = String(text[..<r.upperBound])
        }
        return text.count >= 40 ? text : nil
    }

    /// Our own rows (buildings, venues) before everything derived from
    /// elsewhere (lore, plaques, contributions). "st bartholomew" returned the
    /// Wikipedia lore item for St. Bartholomew's above the building row itself,
    /// so the result that opens the building page, with its photo and pin,
    /// sat second. Stable within each tier so the backend's order survives.
    /// Topic searches ("mob history in little italy") keep the backend's
    /// order, where the stories lead: moving every building ahead of them
    /// buried Murder Inc. and the Joe Gallo murder under police HQ. Name,
    /// address and place searches still put our own rows first.
    static func orderForIntent(_ hits: [UnifiedHit], intent: String?, query: String = "") -> [UnifiedHit] {
        // A question ("who lived at the dakota") is answered by stories as
        // much as by buildings: keep the backend's order, or Lennon's lore
        // sinks under every apartment house that mentions the Dakota.
        let questionWords: Set<String> = ["who", "whose", "what", "when", "where", "which", "why", "how"]
        if let first = query.lowercased().split(separator: " ").first, questionWords.contains(String(first)) {
            return hits
        }
        switch intent {
        case "lore", "prose", "event", "architect", "style": return hits
        default: return ourRowsFirst(hits)
        }
    }

    static func ourRowsFirst(_ hits: [UnifiedHit]) -> [UnifiedHit] {
        func tier(_ hit: UnifiedHit) -> Int {
            hit.type == "building" || hit.type == "venue" ? 0 : 1
        }
        return hits.enumerated()
            .sorted { a, b in
                let ta = tier(a.element), tb = tier(b.element)
                return ta != tb ? ta < tb : a.offset < b.offset
            }
            .map(\.element)
    }

    /// Neighbourhood first for browse-style queries ("irish bars", "spooky
    /// spots"). The backend treats radius as a soft signal, so a query with
    /// good matches farther out (Astoria, Midtown) can outrank the ones on
    /// your own block. Hits within `nearMeters` of the user move ahead of the
    /// rest, backend order kept inside each group. If nothing is near, the
    /// list is untouched, which is the wider-radius fallback. A direct search
    /// (a name or an address) skips this: the user asked for that place
    /// wherever it is.
    static let nearMeters: Double = 1_500

    static func nearbyFirst(_ hits: [UnifiedHit], center: CLLocationCoordinate2D, intent: String?) -> [UnifiedHit] {
        if intent == "name" || intent == "address" { return hits }
        let here = CLLocation(latitude: center.latitude, longitude: center.longitude)
        func isNear(_ hit: UnifiedHit) -> Bool {
            guard let c = hit.coordinate else { return false }
            return here.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)) <= nearMeters
        }
        let near = hits.filter(isNear)
        guard !near.isEmpty, near.count < hits.count else { return hits }
        let far = hits.filter { !isNear($0) }
        return near + far
    }

    static func rerankByHouseNumber(_ hits: [UnifiedHit], query: String) -> [UnifiedHit] {
        guard let qn = leadingNumber(in: query) else { return hits }
        func tier(_ hit: UnifiedHit) -> Int {
            guard hit.type == "building", let (lo, hi) = addressNumberRange(hit.name) else { return 1 }
            return (qn >= lo && qn <= hi) ? 0 : 1
        }
        return hits.enumerated()
            .sorted { a, b in
                let ta = tier(a.element), tb = tier(b.element)
                return ta != tb ? ta < tb : a.offset < b.offset   // stable within tier
            }
            .map(\.element)
    }

    /// First run of digits anywhere in `s`, e.g. "469 broome" / "broome 469" -> 469.
    private static func leadingNumber(in s: String) -> Int? {
        let digits = s.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber })
        return digits.isEmpty ? nil : Int(digits)
    }

    /// Leading house-number range of a building display name.
    /// "469-475 Broome Street (Aka 55 Greene Street)" -> (469, 475);
    /// "570 Broome Street" -> (570, 570); "Gunther Building" -> nil.
    private static func addressNumberRange(_ name: String) -> (Int, Int)? {
        let chars = Array(name)
        var i = 0
        func readInt() -> Int? {
            var d = ""
            while i < chars.count, chars[i].isNumber { d.append(chars[i]); i += 1 }
            return d.isEmpty ? nil : Int(d)
        }
        while i < chars.count, !chars[i].isNumber { i += 1 }   // guard: skip any leading non-digits
        guard let lo = readInt() else { return nil }
        if i < chars.count, chars[i] == "-" {                  // optional hyphenated range
            i += 1
            if let hi = readInt() { return (min(lo, hi), max(lo, hi)) }
        }
        return (lo, lo)
    }

    /// - Parameter areaRadiusMeters: set by "search this area". Bounds every
    ///   result to that radius around `center` (the visible viewport), and
    ///   keeps the current results on screen until the new ones land, the way
    ///   Maps does, instead of blanking the list and re-framing the camera.
    func search(query: String, center: CLLocationCoordinate2D? = nil, areaRadiusMeters: Double? = nil) async {
        guard !query.isEmpty else { return }

        // Cancel any in-flight search — prevents stale results overwriting fresh ones
        currentSearchTask?.cancel()
        let token = UUID()
        currentToken = token

        isLoading = true
        searchFoundNothing = false
        defer { if currentToken == token { isLoading = false } }
        let isAreaSearch = areaRadiusMeters != nil
        if !isAreaSearch {
        // The last search's take must not sit over this one's results.
        kitLiveText = ""
        kitLiveStreaming = false
        kitLivePlaces = []
        poiOnlyItems = []
        venueHits = []
        matchedLoreIds = []
        matchedPlaqueIds = []
        matchedContributionIds = []
        layerSearchActive = false
        searchFacets = []
        searchHeader = nil
        searchIntent = nil
        // Clear the PREVIOUS query's hits now, not just on the new query's
        // arrival — otherwise a second search shows the old building set
        // (with the old query's KitSearchSurface still mounted) throughout
        // the whole refine window, silently stale.
        unifiedHits = []
        spotHits = []
        namedPlaceLeads = false
        }

        let searchCenter = center ?? loadCenter ?? CLLocationCoordinate2D(latitude: 40.7128, longitude: -74.0060)
        let cleanQuery = query.trimmingCharacters(in: .whitespaces)
        lastQuery = cleanQuery

        // Spots run alongside the main search; they never block it.
        if !isAreaSearch {
            let spotToken = token
            Task { @MainActor in
                let spots = (try? await CommunityPostService.shared.searchSpots(query: cleanQuery)) ?? []
                guard self.currentToken == spotToken else { return }
                self.spotHits = spots
            }
        }

        // (a) Instant local first paint — provisional, from the hint-index prefix
        // match already used by quickSearch. Renders immediately so the sheet
        // never looks stalled while the network call is in flight.
        isRefining = true
        // Area searches skip the name-prefix first paint: it is citywide, and
        // would briefly replace the list with places outside the viewport.
        let provisional = isAreaSearch ? [] : provisionalMatches(for: cleanQuery)
        // Unconditional, even when empty: a semantic query ("futuristic
        // buildings") has no name-prefix provisional match, and without this
        // the PREVIOUS query's building set (and its now-stale KitSearchSurface)
        // would keep showing through the whole refine window.
        if currentToken == token, !isAreaSearch {
            searchResults = provisional
            buildings = provisional
        }
        if !provisional.isEmpty, currentToken == token {
            for b in provisional { BuildingCacheService.shared.prime(b) }
        }

        // (b) Call the unified backend. Cheap scanned-BINs set is already
        // maintained in-memory by BuildingCacheService for the AR/dog-ear
        // overlay — reuse it here instead of a fresh fetch.
        let scannedBins = BuildingCacheService.shared.scannedBuildings
            .map { $0.bin.replacingOccurrences(of: ".0", with: "") }
        let vector = orderedVector(userAestheticVector)
        // Re-enabled 2026-09-21. The backend really was applying this as an
        // unbounded multiplier, and the cause was that neither side of the dot
        // product was normalized: stored profile vectors had magnitudes up to
        // 88 (mean 65), so a 0.02 weight meant to be worth ~1 rank step was
        // worth ~110 and personal taste outranked the whole RRF fusion — the
        // "oculus" → Odyssey House #1, The Oculus #5 result. Both sides are
        // L2-normalized now, so the weight means what it says.
        //
        // Verified against production before flipping this: "oculus" returns
        // The Oculus #1 with no vector, with a strong vector, and with an
        // extreme magnitude-99 vector that would have blown up the old math.
        let hasVector = vector.contains { $0 != 0 }

        // Apple Maps runs CONCURRENTLY with the backend, not after it. MapKit
        // answers in a few hundred ms against unifiedSearch's 8s ceiling, so
        // joined below it costs effectively nothing.
        let appleHitsTask = Task { await AppleSearchService.shared.search(
            query: cleanQuery,
            center: searchCenter
        ) }

        // The backend ranks people poorly: "philip johnson" returned Lever
        // House and Seagram, never 550 Madison. The plain text RPC matches
        // the architect column directly, so run it alongside and float its
        // fuzzy architect matches. Area searches skip it (it is citywide).
        let architectTask: Task<[Building], Never>? = isAreaSearch ? nil : Task {
            await Self.architectMatches(for: cleanQuery)
        }

        let filters = activeFilters
        func unified(fast: Bool) async -> UnifiedSearchResponse? {
            await SearchService.shared.unifiedSearch(
                query: cleanQuery,
                center: searchCenter,
                radiusMeters: areaRadiusMeters ?? 4000,
                filters: filters,
                userVector: hasVector ? vector : nil,
                scannedBins: scannedBins.isEmpty ? nil : scannedBins,
                // 40 was a quota the backend filled with whatever the corpus
                // had, because no relevance floor existed. The floor now trims
                // the tail server-side, so this is a genuine ceiling.
                limit: 18,
                areaOnly: isAreaSearch,
                fast: fast
            )
        }

        // Stream: the first pass (no wait for the AI rewrite) and the full
        // answer run side by side. A topic query's first run used to wait
        // up to 4.5s on the rewrite with nothing on screen, and past the
        // timeout showed nothing at all. Now the first pass shows as soon as
        // it lands and the full answer replaces it.
        let fullTask = Task { await unified(fast: false) }
        let fastTask = Task { await unified(fast: true) }
        let firstBack: (isFast: Bool, response: UnifiedSearchResponse?) = await withTaskGroup(
            of: (Bool, UnifiedSearchResponse?).self
        ) { group in
            group.addTask { (false, await fullTask.value) }
            group.addTask { (true, await fastTask.value) }
            let first = await group.next() ?? (false, nil)
            group.cancelAll()
            return first
        }
        var response: UnifiedSearchResponse?
        // `??` takes its right side as an autoclosure, which can't await, so
        // each fallback is awaited into a value first.
        if !firstBack.isFast {
            if let full = firstBack.response {
                response = full
            } else {
                response = await fastTask.value
            }
        } else {
            if let quick = firstBack.response, !quick.hits.isEmpty, currentToken == token {
                showFirstPass(quick, center: searchCenter, isAreaSearch: isAreaSearch, query: cleanQuery)
            }
            let full = await fullTask.value
            response = full ?? firstBack.response
        }
        guard currentToken == token else { return }

        // MKLocalSearch's region is only a hint: "cutty bars" came back as the
        // Cutty Sark in London and "scene bars" as Schenectady, and the camera
        // flew there to frame them. Hold Apple to the viewport on "search
        // this area", to the backend's own radius for anything else, and to
        // city scale for an address, which is the one thing Apple is best at.
        let here = CLLocation(latitude: searchCenter.latitude, longitude: searchCenter.longitude)
        // Apple is a garnish, so it never holds the backend's answer for more
        // than a second once the backend is back.
        let rawAppleHits: [UnifiedHit] = await withTaskGroup(of: [UnifiedHit].self) { group in
            group.addTask { await appleHitsTask.value }
            group.addTask {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                return []
            }
            let first = await group.next() ?? []
            group.cancelAll()
            return first
        }
        func appleNearby(intent: String?) -> [UnifiedHit] {
            let radius = areaRadiusMeters ?? (intent == "address" ? 40_000 : 4_000)
            return rawAppleHits.filter { hit in
                guard let c = hit.coordinate else { return false }
                return here.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)) <= radius
            }
        }
        var appleHits = appleNearby(intent: nil)

        guard currentToken == token else {
            print("[ExploreViewModel] search \"\(cleanQuery)\" superseded before results landed")
            return
        }
        print("[ExploreViewModel] search \"\(cleanQuery)\" backend=\(response?.hits.count ?? -1) apple=\(appleHits.count)")

        if let response {
            // (c) Unified hits landed — replace provisional with the real thing.
            // Client-side house-number re-rank first: the backend scores
            // "matched: name" fuzzily and lets fame dominate, so "469 broome"
            // returns 570 Broome (a famous tower) at rank 1 and the exact
            // 469-475 Broome at rank 21. When the query carries a street number
            // we float the buildings whose address range contains it to the top,
            // preserving backend order otherwise. No-op for non-numeric queries.
            let ranked = Self.rerankByHouseNumber(Self.orderForIntent(response.hits, intent: response.intent, query: cleanQuery), query: cleanQuery)
            // "Search this area" is already bounded to the viewport.
            var rankedHits = isAreaSearch
                ? ranked
                : Self.nearbyFirst(ranked, center: searchCenter, intent: response.intent)
            appleHits = appleNearby(intent: response.intent)
            // Venues, Kit's way: only when you're asking for a place, always
            // after the stories and buildings, and each one read through the
            // building it's in (the backend's `why`). Not a restaurant
            // finder; the place inside the building with the story.
            let wantsPlaces = Self.isPlaceQuery(cleanQuery, intent: response.intent)
            let merged = Self.mergeAppleHits(
                Self.relevantAppleHits(appleHits, query: cleanQuery, intent: response.intent),
                into: rankedHits, intent: response.intent
            )
            // The backend can send the same venue twice.
            var seen = Set<String>()
            let deduped = merged.filter { seen.insert("\($0.type):\($0.id)").inserted }
            let promotion = Self.promoteNamedPlaces(deduped, query: cleanQuery)
            namedPlaceLeads = promotion.promoted
            // Venues used to be DROPPED unless the query had a food or drink
            // word. The logs showed what that cost: "chess" got 7 venues back
            // as its top results and the user saw none, "moonstruck diner"
            // and "where was limelight" the same. Now a venue the query names
            // leads (above), the backend's order stands for place queries,
            // and otherwise venues trail the stories and buildings.
            unifiedHits = (promotion.promoted || wantsPlaces)
                ? promotion.hits
                : promotion.hits.filter { $0.type != "venue" } + promotion.hits.filter { $0.type == "venue" }
            searchHeader = response.header
            searchIntent = response.intent
            searchFacets = response.facets

            // RA events only depend on `searchCenter` (known up-front) and
            // `response.intent` (known now) — kick it off immediately so it
            // runs concurrently with building hydration + layer loading below
            // instead of waiting behind them.
            let eventsAsk = response.events
            // Always fetched (cached for the hour): a query that names a venue
            // ("nowadays", "whats on at public records") gets its listings even
            // when nothing in it says "events".
            async let raEventsTask: [RAEvent] = RAService.shared.fetchEvents(near: searchCenter)
            // Held in memory for the map layer already (30-minute cache), so
            // searching it costs nothing on every query, not just "what's on".
            async let culturalTask = CulturalEventService.shared.fetchUpcoming()

            // First paint from the hits themselves, before hydration, so the
            // list shows as soon as the backend answers.
            var standIns: [String: Building] = [:]
            for hit in rankedHits where hit.type == "building" {
                if let bin = hit.cleanBin, let b = hit.standInBuilding { standIns[bin] = b }
            }
            buildingsByBin = standIns
            if response.events == nil, response.intent != "event" { isRefining = false }

            // Never hold the results for it: the text RPC is a full-table
            // match and can take seconds. Use it if it's back within 1.2s.
            let architectHits: [Building] = await withTaskGroup(of: [Building]?.self) { group in
                group.addTask { await architectTask?.value }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    return nil
                }
                let first = (await group.next() ?? nil) ?? []
                group.cancelAll()
                return first
            }
            guard currentToken == token else { return }
            if !architectHits.isEmpty {
                unifiedHits = Self.floatArchitectMatches(architectHits, in: unifiedHits)
                rankedHits = Self.floatArchitectMatches(architectHits, in: rankedHits)
            }

            let buildingBins = rankedHits.compactMap { $0.type == "building" ? $0.cleanBin : nil }
            var fetched = await SearchService.shared.hydrateBuildings(bins: buildingBins)
            for b in architectHits {
                let k = b.bin.replacingOccurrences(of: ".0", with: "")
                if fetched[k] == nil { fetched[k] = b }
            }
            guard currentToken == token else { return }
            // A hit whose row did not load (network, or the buildings project
            // being unreachable) still gets a record built from the hit, so it
            // renders as a normal row with a photo and a clean year/style
            // line, has a pin, and opens a building page, instead of a bare
            // card showing the backend's raw snippet that does nothing on tap.
            var hydrated = fetched
            for hit in rankedHits where hit.type == "building" {
                guard let bin = hit.cleanBin, hydrated[bin] == nil,
                      let stand = hit.standInBuilding else { continue }
                hydrated[bin] = stand
            }
            buildingsByBin = hydrated
            writeupTeaserByBin = [:]
            let teaserBuildings = fetched
            Task { [weak self] in
                let teasers = await Self.writeupTeasers(for: teaserBuildings)
                guard let self, self.currentToken == token else { return }
                self.writeupTeaserByBin = teasers
            }

            // Ordered building hits, for any legacy consumer (map pins etc.)
            // that still reads `searchResults`.
            let orderedBuildings = rankedHits.compactMap { hit -> Building? in
                guard hit.type == "building", let bin = hit.cleanBin else { return nil }
                return hydrated[bin]
            }
            searchResults = orderedBuildings
            buildings = orderedBuildings
            // Stand-ins are thin; never let them into the shared cache.
            for b in orderedBuildings where fetched[b.bin.replacingOccurrences(of: ".0", with: "")] != nil {
                BuildingCacheService.shared.prime(b)
            }

            // Logged on the RANKED result, not the provisional first paint, so
            // `result_ids` is the ordering the user actually chose from. Free
            // text is the highest-bandwidth taste signal in the app — one query
            // says more than fifty likes — and pairing it with the full result
            // list turns every subsequent tap into a ranking label.
            // ChoiceEventService emits `search_performed` to PostHog AND mirrors
            // the row to Postgres. Calling PostHogService.searchPerformed here
            // as well would double every search count.
            //
            // Keyed `type:id`, not the bare `hit.id`. A search result list mixes
            // buildings, venues, lore, plaques and contributions whose id spaces
            // are unrelated, and for buildings the joinable key is `cleanBin`,
            // which is a different field from `id`. Matching a tap against the
            // wrong key would silently record every choice as rank-unknown.
            ChoiceEventService.shared.recordImpression(
                surface: .search,
                // What was actually on screen, not the backend's raw list: the
                // two differed whenever venues were filtered, so the log said
                // users were shown results they never saw.
                candidates: unifiedHits.enumerated().map {
                    .init(id: ChoiceEventService.searchKey(type: $1.type, id: $1.cleanBin ?? $1.id), rank: $0)
                },
                query: cleanQuery,
                centerLat: searchCenter.latitude,
                centerLng: searchCenter.longitude
            )

            // Venue hits, for VenueDetailSheet / venue rows.
            venueHits = unifiedHits.filter { $0.type == "venue" }.map(VenueHit.init)

            // Lore/plaque/contribution hits light up + narrow the matching map
            // layers (same mechanism as before, driven by the unified response
            // instead of a separate /api/search/layers call).
            var lore = Set<String>(), plaque = Set<String>(), contrib = Set<String>()
            for hit in response.hits {
                switch hit.type {
                case "lore":         lore.insert(hit.id)
                case "plaque":       plaque.insert(hit.id)
                case "contribution": contrib.insert(hit.id)
                default: break
                }
            }
            // Results are on screen. Plain queries stop showing the refining
            // state now instead of waiting on layer and event fetches.
            if eventsAsk == nil, response.intent != "event" { isRefining = false }
            await ensureLayerRowsLoaded(lore: lore, plaque: plaque, center: searchCenter, token: token)
            guard currentToken == token else { return }
            matchedLoreIds = lore
            matchedPlaqueIds = plaque
            matchedContributionIds = contrib
            layerSearchActive = !(lore.isEmpty && plaque.isEmpty && contrib.isEmpty)

            // RA events only surface for event-flavoured queries — POI queries
            // (e.g. "art deco bar") should lead with venue/building hits, not
            // Resident Advisor listings burying the real results. `raEventsTask`
            // was already kicked off above, concurrently with hydration/layer
            // loading, so this just joins it.
            if let eventsAsk {
                // "whats going on tonight" names nothing an event title would
                // contain, so every event nearby is a match. A genre narrows
                // it only when some event actually carries that word.
                let raAll = await raEventsTask
                let genres = eventsAsk.genres.map { $0.lowercased() }
                let byGenre = genres.isEmpty ? [] : raAll.filter { ev in
                    let hay = ([ev.title, ev.venue.name] + ev.artists.map { $0.name })
                        .joined(separator: " ").lowercased()
                    return genres.contains { hay.contains($0) }
                }
                // "whats on at nowadays": only that venue's nights.
                let atVenue = Self.namedVenue(cleanQuery, in: raAll.map(\.venue.name))
                let chosen = !atVenue.isEmpty ? raAll.filter { atVenue.contains($0.venue.name) }
                    : (byGenre.isEmpty ? raAll : byGenre)
                // RA is club music only: no RA when the query asked for films
                // or galleries.
                let kinds = eventsAsk.kinds ?? []
                searchedRAEvents = (kinds.isEmpty || kinds.contains("music"))
                    ? chosen.sorted { ($0.date, $0.startTime ?? "") < ($1.date, $1.startTime ?? "") }
                    : []
                culturalSearchPool = await culturalTask
                let culturalVenue = Self.namedVenue(cleanQuery, in: culturalSearchPool.compactMap(\.venueName))
                searchedCulturalEvents = !culturalVenue.isEmpty
                    ? culturalSearchPool.filter { e in e.endsAt >= Date() && culturalVenue.contains(e.venueName ?? "") }
                        .sorted { $0.startsAt < $1.startsAt }
                    : Self.culturalMatches(culturalSearchPool, ask: eventsAsk, center: searchCenter)
                eventsLead = !searchedRAEvents.isEmpty || !searchedCulturalEvents.isEmpty
            } else if response.intent == "event" {
                eventsLead = false
                culturalSearchPool = await culturalTask
                searchedCulturalEvents = Self.culturalTitleMatches(culturalSearchPool, query: cleanQuery)
                let raAll = await raEventsTask
                let raTerms = Self.eventMatchTerms(cleanQuery)
                searchedRAEvents = raTerms.isEmpty ? [] : raAll.filter { ev in
                    let hay = ([ev.title, ev.venue.name] + ev.artists.map { $0.name })
                        .joined(separator: " ").lowercased()
                    return raTerms.contains { hay.contains($0) }
                }
            } else {
                searchedRAEvents = []; eventsLead = false; searchedCulturalEvents = []
                // A query that names a show, a film or an artist finds it
                // even without asking what is on.
                culturalSearchPool = await culturalTask
                searchedCulturalEvents = Self.culturalTitleMatches(culturalSearchPool, query: cleanQuery)
                // A query that names a venue shows what's on there too.
                let raAll = await raEventsTask
                let atVenue = Self.namedVenue(cleanQuery, in: raAll.map(\.venue.name))
                searchedRAEvents = atVenue.isEmpty ? [] : raAll
                    .filter { atVenue.contains($0.venue.name) }
                    .sorted { ($0.date, $0.startTime ?? "") < ($1.date, $1.startTime ?? "") }
            }

            isRefining = false
        } else {
            // (d) Backend down — fall back to the plain ILIKE path.
            print("[ExploreViewModel] unifiedSearch failed — falling back to ILIKE")
            unifiedHits = []
            searchHeader = nil
            searchIntent = nil
            var fallback = await SearchService.shared.fallbackSearch(query: cleanQuery) ?? []
            guard currentToken == token else { return }
            // The ILIKE path is city-wide. "Search this area" promised the
            // viewport, so keep only what falls inside it.
            if let areaRadiusMeters {
                fallback = fallback.filter { b in
                    guard let lat = b.latitude, let lng = b.longitude else { return false }
                    return searchCenter.distance(to: CLLocationCoordinate2D(latitude: lat, longitude: lng)) <= areaRadiusMeters
                }
            }
            let deduped = fallback.dedupedByLot()
            searchResults = deduped
            buildings = deduped
            for b in deduped { BuildingCacheService.shared.prime(b) }
            buildingsByBin = Dictionary(
                uniqueKeysWithValues: deduped.compactMap { b -> (String, Building)? in
                    let k = b.bin.replacingOccurrences(of: ".0", with: "")
                    return k.isEmpty ? nil : (k, b)
                }
            )
            isRefining = false
        }

        loreSearchResults = searchLore(query: cleanQuery)

        // Grounded JINK AI writeup — fires ONLY on the dead-end case (< 2 hits)
        // so it reads as an honest answer to a near-empty result set instead of
        // appearing alongside a full unified results list.
        let thinResults = (unifiedHits.isEmpty ? searchResults.count : unifiedHits.count) < 2
        searchFoundNothing = unifiedHits.isEmpty && searchResults.isEmpty && venueHits.isEmpty
        if thinResults {
            // Apple as a RESCUE for a near-empty result set — never as a
            // replacement for a good one.
            //
            // These two branches were inverted, and it was the whole bug
            // behind "the Apple POI comes up before ours". The Apple
            // substitution sat in the `else`, so it ran when results were
            // PLENTIFUL: a search for "chrysler building" fetched 18 correct
            // buildings (confirmed server-side: 18 results in 1000ms) and then
            // threw all of them away for Apple Maps' single card.
            //
            // It only looked intermittent because it depended on Apple: for
            // "jenga tower" and "spooky spots" MKLocalSearch has no
            // word-overlapping POI, so `usable` came back empty, the
            // assignment was skipped, and the real results survived. Every
            // query Apple happened to know was replaced.
            let usable = Self.relevantAppleHits(appleHits, query: cleanQuery, intent: nil)
            if !usable.isEmpty {
                unifiedHits = usable
                kitLiveText = ""
                kitLiveStreaming = false
            } else {
                let loreContext = searchedLoreEvents.prefix(3).map { $0.title }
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
        } else if namedPlaceLeads || Self.wantsTake(query: cleanQuery, intent: searchIntent) {
            // A named place we only know from Apple still gets Kit's short
            // take, grounded in the result rows like any topic search.
            // A topic search gets a short answer from Kit that names the
            // places in the results, each one tappable.
            startTopicTake(query: cleanQuery, hits: unifiedHits, token: token)
        } else {
            kitLiveText = ""
            kitLiveStreaming = false
            kitLivePlaces = []
        }
    }

    /// Kit's take on a topic search: 3 or 4 sentences answering it from the
    /// facts on the result rows only. Places are written as `[[n]]` and the
    /// panel shows each as its tappable name, so every claim points at a
    /// result the user can open.
    /// Worth asking Kit about? Questions, story searches and longer phrases
    /// are; a name, an address, an architect's buildings or a kind of place
    /// is a lookup the list already answers. Kit makes the final call (it can
    /// answer NONE), this only keeps it from being asked every time.
    static func wantsTake(query: String, intent: String?) -> Bool {
        if ["address", "poi"].contains(intent ?? "") { return false }
        let words = query.lowercased().split(separator: " ").map(String.init)
        let questionWords: Set<String> = ["who", "what", "when", "where", "why", "how", "which", "whose"]
        if let first = words.first, questionWords.contains(first) { return true }
        if query.hasSuffix("?") { return true }
        if ["lore", "prose", "event"].contains(intent ?? "") { return words.count >= 3 }
        return words.count >= 5
    }

    /// Kit's take: a short answer above the results, only when the search
    /// asks something the list alone doesn't say ("who lived at the dakota").
    /// Built only from the result rows and the top buildings' saved stories.
    /// Places are written as `[[n]]` and shown as their tappable names. Kit
    /// answers NONE when there's nothing worth adding, and then nothing shows.
    private func startTopicTake(query: String, hits: [UnifiedHit], token: UUID) {
        let places = Array(hits.filter { $0.coordinate != nil || $0.type == "building" }.prefix(8))
        guard places.count >= 1 else { return }
        kitLivePlaces = places
        kitLiveText = ""
        kitLiveStreaming = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            // The saved stories for the top three buildings: that's where the
            // good facts live (who lived there, what happened), not the row.
            struct Row: Decodable { let bin: String; let narrative: String }
            let bins = places.prefix(3).compactMap { $0.type == "building" ? $0.cleanBin : nil }
            var stories: [String: String] = [:]
            if !bins.isEmpty, let rows: [Row] = try? await SupabaseService.shared.client
                .from("narratives").select("bin, narrative").in("bin", values: bins)
                .execute().value {
                for r in rows {
                    stories[r.bin.replacingOccurrences(of: ".0", with: "")] =
                        InlineCitations.extract(from: r.narrative).clean
                }
            }
            guard self.currentToken == token else { return }
            let facts = places.enumerated().map { i, h -> String in
                var line = "[[\(i)]] \(h.name) (\(h.type)"
                if let y = h.year { line += ", \(y)" }
                line += ")"
                let row = (h.summary ?? h.snippet ?? h.why ?? "").replacingOccurrences(of: "\n", with: " ")
                if !row.isEmpty { line += ": " + String(row.prefix(320)) }
                if let bin = h.cleanBin, let story = stories[bin] {
                    line += "\n    Its story: " + String(story.replacingOccurrences(of: "\n", with: " ").prefix(900))
                }
                return line
            }.joined(separator: "\n")
            let prompt = KitAIService.kitVoice + "\n\n" + """
            Someone searched: "\(query)"
            These are the results they can see, numbered, with what we know:
            \(facts)

            If the search is a plain lookup that the list itself answers (a name,
            an address, a kind of place), reply with exactly: NONE

            Otherwise answer it directly in 2 to 4 short sentences, using ONLY the
            facts above. Lead with the answer ("John Lennon lived at [[0]]..."),
            not a summary of the list.

            Rules:
            - Use only places that truly fit the search. Skip any place whose facts
              put it somewhere else or about something else (if the search names a
              neighborhood, a story set in another borough does not count).
            - Refer to a place by writing just its number in double brackets where
              its name would go, like [[2]]. The app shows the name, so never also
              write the name, and never write "here" or "this place" instead.
            - Never mention the results, the list, the facts, the data, or what is
              missing from them. No hedging, no "though", no "no further detail".
            - State only what the facts say. Don't add dates, numbers or claims of
              your own.
            - A story's title is not a person. "The Dakota — Rosemary's Baby" is a
              film shot there, not a resident: say what the story is, or leave it out.
            - If no place truly fits, or the facts don't answer it,
              reply with exactly: NONE
            """
            // Held until we know it isn't NONE, so a declined take never
            // flashes on screen.
            let buf = TakeBuffer()
            await KitAIService.streamResponse(
                messages: [["role": "user", "content": prompt]],
                maxTokens: 260,
                temperature: 0.3,
                onChunk: { @MainActor [weak self] chunk in
                    guard let self, self.currentToken == token else { return }
                    if buf.shown { self.kitLiveText += chunk; return }
                    buf.pending += chunk
                    let head = buf.pending.trimmingCharacters(in: .whitespacesAndNewlines)
                    if head.count >= 4 && !head.uppercased().hasPrefix("NONE") {
                        buf.shown = true
                        self.kitLiveStreaming = true
                        self.kitLiveText = buf.pending
                    }
                },
                onComplete: { @MainActor [weak self] in
                    guard let self, self.currentToken == token else { return }
                    self.kitLiveStreaming = false
                    if !buf.shown {
                        let head = buf.pending.trimmingCharacters(in: .whitespacesAndNewlines)
                        if head.isEmpty || head.uppercased().hasPrefix("NONE") {
                            self.kitLivePlaces = []
                        } else {
                            self.kitLiveText = buf.pending
                        }
                    }
                },
                onError: { @MainActor [weak self] _ in
                    guard let self else { return }
                    self.kitLiveStreaming = false
                    if self.kitLiveText.isEmpty { self.kitLivePlaces = [] }
                }
            )
        }
    }


    /// Instant, provisional first paint from the client-side hint index (same
    /// prefix/substring matching `quickSearch` uses), so the sheet shows
    /// something the instant the user submits — before the network round-trip
    /// to the unified backend lands.
    private func provisionalMatches(for query: String) -> [Building] {
        guard !hintIndex.isEmpty else { return [] }
        let q = query.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        var seen = Set<String>()
        var prefixMatches: [BuildingHint] = []
        var substringMatches: [BuildingHint] = []
        for hint in hintIndex {
            let name = hint.name.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            let aliases = hint.colloquialNames.map { $0.lowercased().folding(options: .diacriticInsensitive, locale: nil) }
            let isPrefix = name.hasPrefix(q) || aliases.contains { $0.hasPrefix(q) }
            let isSubstring = !isPrefix && (name.contains(q) || aliases.contains { $0.contains(q) })
            guard isPrefix || isSubstring else { continue }
            let key = hint.id.replacingOccurrences(of: ".0", with: "")
            guard seen.insert(key).inserted else { continue }
            guard hint.lat != nil, hint.lng != nil else { continue }
            if isPrefix { prefixMatches.append(hint) } else { substringMatches.append(hint) }
        }
        let ordered = (prefixMatches + substringMatches).prefix(20)
        return ordered.map { hint in
            Building.placeholder(
                bin: hint.id, bbl: nil, name: hint.name, address: "",
                latitude: hint.lat, longitude: hint.lng,
                primaryAesthetic: nil, secondaryAesthetic: nil,
                storytelling: nil, style: hint.style, yearBuilt: nil,
                architect: nil, materials: nil, use: nil,
                landmark: nil, historicDistrict: nil, borough: nil,
                heroImageUrl: nil, aestheticProfile: nil
            )
        }
    }

    /// Ensure the underlying lore/plaque rows for matched unified-search ids are
    /// loaded into the area's arrays so the map's filtered computeds can resolve
    /// them (fetch* are grid-cached, so this is usually free).
    private func ensureLayerRowsLoaded(lore: Set<String>, plaque: Set<String>, center: CLLocationCoordinate2D, token: UUID) async {
        if !lore.isEmpty, !lore.isSubset(of: Set(loreEvents.map { $0.id } + ghostLoreEvents.map { $0.id })) {
            let fetched = await LoreService.shared.fetchLoreEvents(near: center, radiusKm: 8.0)
            if currentToken == token {
                loreEvents = mergeAndPrune(
                    existing: loreEvents, fetched: fetched.filter { !$0.status.isGhost },
                    id: \.id, coord: { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) },
                    center: center, cap: Self.loreEventAccumulationCap
                )
                ghostLoreEvents = mergeAndPrune(
                    existing: ghostLoreEvents, fetched: fetched.filter { $0.status.isGhost },
                    id: \.id, coord: { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) },
                    center: center, cap: Self.ghostEventAccumulationCap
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
    /// The Events layer answer to a "what's on" query: the kinds asked for,
    /// on during the time asked about, a genre narrowing only when it matches
    /// something, soonest first and then nearest.
    static func culturalMatches(_ all: [CulturalEvent], ask: SearchEventsAsk,
                                center: CLLocationCoordinate2D) -> [CulturalEvent] {
        let now = Date()
        let cal = Calendar.current
        let windowEnd: Date = {
            switch ask.when {
            case "tonight", "today":
                return cal.date(bySettingHour: 23, minute: 59, second: 59, of: now) ?? now
            case "weekend":
                // Through the coming Sunday night.
                let sunday = cal.nextDate(after: now, matching: DateComponents(weekday: 1),
                                          matchingPolicy: .nextTime) ?? now.addingTimeInterval(7 * 86_400)
                return cal.date(bySettingHour: 23, minute: 59, second: 59, of: sunday) ?? sunday
            default:
                return now.addingTimeInterval(7 * 86_400)
            }
        }()
        let kinds = Set(ask.kinds ?? [])
        let inWindow = all.filter { e in
            (kinds.isEmpty || kinds.contains(e.kind.rawValue))
                && e.endsAt >= now && e.startsAt <= windowEnd
        }
        let genres = ask.genres.map { $0.lowercased() }
        let byGenre = genres.isEmpty ? [] : inWindow.filter { e in
            let hay = [e.title, e.subtitle ?? "", e.description ?? "", e.venueName ?? ""]
                .joined(separator: " ").lowercased()
            return genres.contains { hay.contains($0) }
        }
        let here = CLLocation(latitude: center.latitude, longitude: center.longitude)
        func dist(_ e: CulturalEvent) -> Double {
            CLLocation(latitude: e.lat, longitude: e.lng).distance(from: here)
        }
        // A show that is already up has no useful start time; rank it by
        // distance alongside tonight's openings rather than by an old date.
        return (byGenre.isEmpty ? inWindow : byGenre).sorted { a, b in
            let da = cal.startOfDay(for: max(a.startsAt, now)), db = cal.startOfDay(for: max(b.startsAt, now))
            return da != db ? da < db : dist(a) < dist(b)
        }
    }

    /// Listings whose title, subtitle or venue carry every word of the query:
    /// "hopper", "wes anderson", "caravaggio".
    static func culturalTitleMatches(_ all: [CulturalEvent], query: String) -> [CulturalEvent] {
        let terms = eventMatchTerms(query)
        guard !terms.isEmpty else { return [] }
        let now = Date()
        return all.filter { e in
            guard e.endsAt >= now else { return false }
            let hay = [e.title, e.subtitle ?? "", e.venueName ?? ""].joined(separator: " ").lowercased()
            return terms.allSatisfy { hay.contains($0) }
        }
        .sorted { $0.startsAt < $1.startsAt }
    }

    /// The venue's whole upcoming program, with `event` first.
    func eventGroup(for event: CulturalEvent) -> CulturalEventGroup? {
        let now = Date()
        let same = culturalSearchPool.filter { e in
            e.endsAt >= now && (event.venueSlug != nil ? e.venueSlug == event.venueSlug
                                                       : (e.lat == event.lat && e.lng == event.lng))
        }
        return CulturalEventGroup.group(same.isEmpty ? [event] : same).first
    }

    /// Is this query asking for somewhere to go (a drink, dinner, coffee)?
    /// Venue results only show for these.
    static func isPlaceQuery(_ q: String, intent: String?) -> Bool {
        if let intent, ["venue", "poi", "category", "food", "drink"].contains(intent) { return true }
        let words: Set<String> = ["bar", "bars", "drink", "drinks", "cocktail", "cocktails",
            "wine", "beer", "pub", "dive", "dinner", "lunch", "brunch", "breakfast", "food",
            "eat", "restaurant", "restaurants", "coffee", "cafe", "café", "bakery", "pizza",
            "date", "speakeasy", "club", "jazz", "diner", "deli", "shop", "store", "bookstore",
            "market", "theater", "theatre", "cinema", "gallery", "museum", "venue"]
        return q.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .contains { words.contains($0) }
    }

    /// Venue names the query names in full ("nowadays", "public records").
    /// Whole words only, and at least 5 letters, so "bar" or "the" never
    /// matches every venue with that word in its name.
    static func namedVenue(_ query: String, in venues: [String]) -> Set<String> {
        func norm(_ s: String) -> String {
            s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty && $0 != "the" }.joined(separator: " ")
        }
        let q = " " + norm(query) + " "
        var out = Set<String>()
        for v in Set(venues) {
            let n = norm(v)
            if n.count >= 5, q.contains(" " + n + " ") { out.insert(v) }
        }
        return out
    }

    static func eventMatchTerms(_ q: String) -> [String] {
        let stop: Set<String> = ["bar", "bars", "pub", "club", "clubs", "venue", "venues",
            "place", "places", "spot", "spots", "near", "me", "nearby", "with", "and",
            "the", "a", "an", "for", "in", "on", "at", "to", "tonight", "somewhere",
            "something", "i", "can", "where", "good", "best", "outdoor", "indoor"]
        return q.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stop.contains($0) }
    }

    /// Remove a facet chip: re-run unifiedSearch with that param excluded. The
    /// backend re-parses the raw query fresh; we just drop the one structured
    /// filter the chip represented by not round-tripping it back (facets are
    /// backend-computed constraints layered ON TOP of the free-text query, so
    /// removing one just means asking the same query again — the backend's
    /// facet extraction is naturally re-derived from the query text itself,
    /// and any residual constraint the user wants gone should be edited out of
    /// the query text). Kept simple: re-search the same query, then drop the
    /// removed facet from the display list so the chip visibly disappears even
    /// if the backend still detects it.
    func removeFacet(_ facet: SearchFacet, center: CLLocationCoordinate2D?) {
        searchFacets.removeAll { $0.id == facet.id }
        guard !lastQuery.isEmpty else { return }
        let query = lastQuery
        currentSearchTask = Task { await self.search(query: query, center: center) }
    }

    /// Replace `activeFilters` with the sheet's selection and re-run the last
    /// search with it merged in. No-op if there's no active query yet — the
    /// filters still take effect the next time `search` runs.
    func applyFilters(_ filters: SearchService.Filters, center: CLLocationCoordinate2D?) {
        activeFilters = filters
        guard !lastQuery.isEmpty else { return }
        let query = lastQuery
        currentSearchTask = Task { await self.search(query: query, center: center) }
    }

    /// Clear one user-applied filter field by its backend param name (matches
    /// `SearchFacet.param` so the same removable-chip UI can drive both server
    /// facets and user filters) and re-run the search.
    func clearFilter(param: String, center: CLLocationCoordinate2D?) {
        switch param {
        case "year_from": activeFilters.yearFrom = nil
        case "year_to": activeFilters.yearTo = nil
        case "borough": activeFilters.borough = nil
        case "style_family": activeFilters.styleFamily = nil
        case "material": activeFilters.material = nil
        case "lore_status": activeFilters.loreStatus = nil
        case "landmark": activeFilters.landmark = nil
        default: break
        }
        guard !lastQuery.isEmpty else { return }
        let query = lastQuery
        currentSearchTask = Task { await self.search(query: query, center: center) }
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
            kitLiveText = ""
            kitLiveStreaming = false
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.currentToken == token else { return }
            self.kitLiveText = ""
            self.kitLivePlaces = []
            self.kitLiveStreaming = true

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

            await KitAIService.streamResponse(
                messages: [["role": "user", "content": prompt]],
                maxTokens: 220,
                // Low temperature: this is a grounded summary of a fixed list,
                // not creative writing. Keeps Grok from embellishing the shown
                // cards with invented neighbours.
                temperature: 0.3,
                onChunk: { @MainActor [weak self] chunk in
                    guard let self, self.currentToken == token else { return }
                    self.kitLiveText += chunk
                },
                onComplete: { @MainActor [weak self] in self?.kitLiveStreaming = false },
                onError: { @MainActor [weak self] _ in self?.kitLiveStreaming = false }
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
        suggestedCompletions = []
        venueHits = []
        searchedRAEvents = []; eventsLead = false; searchedCulturalEvents = []
        poiOnlyItems = []
        kitLiveText = ""
        kitLiveStreaming = false
        kitLivePlaces = []
        searchFoundNothing = false
        matchedLoreIds = []
        matchedPlaqueIds = []
        matchedContributionIds = []
        layerSearchActive = false
        unifiedHits = []
        spotHits = []
        searchHeader = nil
        searchIntent = nil
        buildingsByBin = [:]
        searchFacets = []
        activeFilters = .empty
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

    // Reverse geocode to a human-readable neighborhood string for Kit prompts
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
        building's official name. Identify the building using the web results \
        supplied below plus what you already know.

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
        guard let raw = await KitAIService.colloquialExpansionSearch(prompt: prompt, subject: query) else { return nil }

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

/// Kit's take, held back until it's clear the answer isn't NONE.
@MainActor
private final class TakeBuffer {
    var pending = ""
    var shown = false
}

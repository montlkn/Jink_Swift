import Auth
import Supabase
import os
import SwiftUI
import MapKit
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import ImageIO

// MARK: - MapView
//
// Map render model — four tiers, one constellation
// =================================================
// Buildings on the map render in one of four visual tiers, decided by the
// Kit canon RPC + a per-cell dominance pass in `computeMapItems`.
//
//   .pick           — colored archetype pill with the building name.
//                     The neighborhood headliner. At most ONE per ~500m
//                     cell at city zoom. Always tappable.
//   .demotedPick    — archetype-colored 11pt dot ringed in white. Kit's
//                     pick that lost the cell-dominant contest to a
//                     higher-jink-score neighbor. Tappable.
//   .ghost          — neutral grey 8pt dot. Top-30 by fame minus picks;
//                     reads as "tourists go here, Kit doesn't endorse."
//                     Tappable only at block zoom.
//   .defaultLandmark — faint archetype-tinted 6pt dot. Background texture
//                      of the neighborhood. Tappable only at block zoom.
//
// Signals:
//   `kit_canon_near` returns up to 200 buildings within the viewport.
//   Top 30 by `final_jink_score` (merit + 0.4·surprise − 0.5·fame, plus
//   optional 0.6·archetype_match) are `is_pick`. Top 30 by fame, minus the
//   picks, are `is_ghost`. Everything else falls through as `.defaultLandmark`.
//
// Per-cell dominance:
//   At city zoom (`span > 0.005`), `computeMapItems` groups annotations into
//   ~500m cells. The pick with the highest jink_score in each cell renders
//   as the pill; other picks in the same cell demote to `.demotedPick`. At
//   block zoom this collapse turns off and all picks render as pills.
//
// Viewport-bound canon:
//   `loadKitCanon` fetches around `region.center`, NOT the user's GPS, with
//   radius derived from the viewport half-diagonal (clamped 800m–4000m).
//   Debounced via `mapRefreshMeters` (600m), shared with the base archive so
//   both layers refresh on the same pan. Pans inside a neighborhood reuse the
//   current canon; pans across neighborhoods, and any zoom change, refetch.
//
// "Kit's read" line:
//   For each pick, the canon returns three component norms (merit, surprise,
//   fame). `KitCanonService.ScoreComponents.kitReadLine` maps these to a
//   one-line reason ("An architect's building, hiding in plain sight" etc.)
//   that renders above the Grok narrative in BuildingDetailSheet. No LLM —
//   provable from data the user can see.

struct MapView: View {
    let focusedBuilding: Building?
    let initialQuery: String?

    init(focusedBuilding: Building? = nil, initialQuery: String? = nil) {
        self.focusedBuilding = focusedBuilding
        self.initialQuery = initialQuery
    }

    @Environment(LocationService.self) private var locationService
    @Environment(AppState.self) private var appState
    @State private var vm = ExploreViewModel()
    @State private var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 40.7549, longitude: -73.9840),
        span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
    )
    // The Map owns its camera; `region` mirrors it but is updated only at the
    // END of a gesture (in onMapCameraChange .onEnd), never per-frame. Driving
    // the Map directly from `region` state created a per-frame feedback loop
    // (camera move → write region → body re-eval → rebuild every annotation),
    // which made pan janky regardless of annotation count. Programmatic moves
    // (search recenter, tap-to-zoom) write `cameraPosition` and `region` together.
    /// Bumped by `recenter` to tell `MapKitView` to animate the camera to
    /// `region`. User pans never bump it, so the map only moves programmatically
    /// when we ask. `animateRecenter` carries the animated flag for that move.
    @State private var programmaticMoveToken = 0
    @State private var animateRecenter = true
    @State private var lastLoadCenter: CLLocationCoordinate2D? = nil
    /// Span at the last committed base-layer load. Paired with `lastLoadCenter`
    /// so a zoom-out can trigger a refetch that a centre-only test would miss.
    @State private var lastLoadSpan: Double? = nil
    /// Grid-snapped centre of the last base fetch. Small pans that resolve to
    /// the same cell reuse the same fetch instead of re-sampling.
    /// The grid-snapped rectangle of the last committed base-layer load.
    @State private var lastSnappedBox: ExploreViewModel.BoundingBox? = nil
    /// Region at the last camera settle that was actually acted on. Used to
    /// reject layout-induced region changes — see `handleCameraChangeEnd`.
    @State private var lastSettledRegion: MKCoordinateRegion? = nil
    /// Anomaly-band fold-in. Stored so a superseded viewport's fetch cannot
    /// resume and write into the current one's meta.
    @State private var anomalyFoldTask: Task<Void, Never>? = nil
    @State private var showSearchHere = false
    /// The viewport a search last ran against. Kept apart from
    /// `lastLoadCenter`, which drives the building archive loader: sharing
    /// it made a search mark its centre as "archive loaded" and stranded the
    /// archive empty there.
    @State private var searchAnchor: MKCoordinateRegion? = nil
    /// An area search must not re-frame the camera: the user just chose the
    /// frame by moving the map.
    @State private var suppressSearchFit = false
    /// Shown in place of the button when an area search finds nothing, so an
    /// empty viewport reads as "nothing here", not as a broken search.
    @State private var areaSearchNote: String? = nil
    @State private var searchText = ""
    @State private var mapItems: [MapItem] = []
    // Precomputed legend rows. Derived once when mapItems changes (in
    // recomputeMapItems) rather than on every body pass — deriving it inline in
    // ArchetypeLegend looped over every MapItem on each render, freezing the
    // main thread for ~2s whenever the LAYERS panel toggled and re-evaluated.
    @State private var legendEntries: [(name: String, color: Color)] = []
    @State private var lastClusteredSpan: MKCoordinateSpan = MKCoordinateSpan(latitudeDelta: 0, longitudeDelta: 0)
    /// Center of the viewport the last time mapItems were clustered. Paired
    /// with lastClusteredSpan so recomputeMapItems can skip the full re-cluster
    /// (and the 150–400-annotation re-render it triggers) on trivial pans.
    @State private var lastClusteredCenter: CLLocationCoordinate2D? = nil
    /// Snapshot of scanned-building BINs, rebuilt once per recompute. The
    /// annotation body looks up membership here instead of doing an O(n) scan
    /// of `BuildingCacheService.shared.scannedBuildings` for every pin on every
    /// body pass — that linear scan was a per-frame O(items × scanned) cost.
    @State private var scannedBins: Set<String> = []
    /// `registerStrength` captured at cluster time. The per-item pick pill keeps
    /// its smooth pill→dot morph, but reads this constant value instead of the
    /// live `region.span`-derived one, so a zoom no longer invalidates every
    /// annotation body until the next recompute settles.
    @State private var clusterRegisterStrength: Double = 1.0
    /// Per-building display metadata (role / scanned / memory / labelAllowed),
    /// keyed by clean BIN, built once per recompute alongside `mapItems` so the
    /// MKMapView annotation views are pure functions of this — no per-frame
    /// Set lookups or cache scans.
    @State private var buildingMeta: [String: BuildingPinMeta] = [:]
    @State private var communityPosts: [CommunityPost] = []
    /// In-flight community-post fetch. Cancelled before a new fetch starts so
    /// a slower fetch from the prior viewport can't overwrite fresh data —
    /// the bug where a brownish dot cluster "refused to leave" Sunnyside.
    @State private var communityPostsTask: Task<Void, Never>? = nil
    // In-flight base-layer reload (nearby_buildings) triggered by panning. Held
    // so a slow fetch from a stale viewport can be cancelled before it lands.
    @State private var baseLoadTask: Task<Void, Never>? = nil
    // In-flight Kit canon RPC. Cancelled before a new fetch so a slow stale
    // fetch can't land after a fresh one and wipe the picks visible now.
    @State private var kitCanonTask: Task<Void, Never>? = nil
    @State private var selectedPost: CommunityPost? = nil
    /// LENS BY DEFAULT: the archive tier (ghost dots + default-landmark
    /// texture + era chips) is opt-in via the LAYERS panel. Picks, demoted
    /// picks, wishlist stars, and passage dog-ears render unconditionally —
    /// they ARE the lens. Deliberately session-only `@State` (never
    /// `@AppStorage`): the map opens to the lens on every launch; the archive
    /// is something you open today, not a setting you left on.
    @State private var showArchive = false
    /// Kit-picks layer: the pulsing building picks AND the lens lore picks
    /// (lore + ghost-status stories Kit promotes without a layer on). Both are
    /// Kit's recommendations, so one toggle owns both. Persisted, unlike the
    /// archive: turning Kit off is a preference, not a one-off peek.
    @AppStorage("map_show_picks") private var showPicks: Bool = true
    @State private var selectedLoreItem: LoreItem? = nil
    @State private var selectedLoreEvent: LoreEvent? = nil
    @State private var selectedLoreStack: LoreStackPresentation? = nil
    @State private var selectedPlaque: PlaqueMark? = nil
    /// A saved (liked / want-to-see) item that isn't a building, opened on
    /// its own page.
    @State private var savedRefPage: SavedRefPage? = nil
    /// `UnifiedHit.id` of the currently-selected search pin. Drives both the
    /// selected pin's emphasis and the de-emphasis of every other one.
    @State private var selectedSearchHitID: String? = nil
    @State private var selectedRAEvent: RAEvent? = nil
    @State private var selectedEventGroup: CulturalEventGroup? = nil
    /// Named-area layer (parks + cemeteries). Fetched from the `places_near`
    /// RPC on camera settle; a small citywide seed set.
    @State private var places: [Place] = []
    @State private var selectedPlace: Place? = nil
    @State private var loreMapItems: [LoreMapItem] = []
    /// Live screen geometry of the map chrome, in global points: the bottom
    /// edge of the top bar and the top edge of the bottom controls. MapKitView
    /// hides marks under these bands. Measured, never hardcoded, so it follows
    /// the chrome's layout.
    @State private var hudTopEdge: CGFloat = 0
    @State private var hudBottomEdge: CGFloat = 0
    @State private var loreClusterDebounceTask: Task<Void, Never>? = nil
    @State private var clusterDebounceTask: Task<Void, Never>? = nil
    @State private var photosByBin: [String: String] = [:]
    @State private var photoFetchTask: Task<Void, Never>? = nil
    @State private var droppedPin: CLLocationCoordinate2D? = nil
    @State private var showPinAskMore = false
    @State private var droppedPinNearby: [String] = []
    @State private var droppedPinAddress: String? = nil
    /// Nearest building to the dropped pin, resolved from the in-memory set (or a
    /// one-shot RPC fallback). Anchors the pin chat + the "add to map" contribution.
    @State private var droppedPinBuilding: Building? = nil
    /// First-run tour of this screen. The map is the one surface where nothing
    /// is self-evident: a pill, a dot and a bloom are three different claims
    /// and none of them announces itself.
    @State private var mapTourBeats: [(beat: MapTourBeat, target: CLLocationCoordinate2D?)] = []
    @State private var mapTourReturnRegion: MKCoordinateRegion? = nil
    /// Bump to put the cursor in ASK KIT.
    @State private var searchFocusTrigger = 0
    @State private var contributeImageCoord: CLLocationCoordinate2D? = nil
    @State private var showContributePicker = false
    /// The system photo picker's selection. SwiftUI's own picker, not the
    /// PHPicker wrapper in a sheet, which came up blank on the first tap.
    @State private var contributePhotoItem: PhotosPickerItem? = nil
    /// The picked photo travels WITH the sheet. A separate `isPresented` flag
    /// let the sheet build before the image state landed, so the first pick
    /// of every session opened a blank white sheet.
    @State private var contributeDraft: SpotDraft? = nil
    @State private var contributeComposeIsEvent = false
    @State private var contributeResolvedBuilding: Building? = nil
    @State private var showContributeCorrection = false
    @State private var contributeCorrectionIsStory = false
    @State private var showQuiz = false
    /// The route wheel: orb in the middle, moods around it, tap the orb for
    /// a route. Opened by the "Jink route" chip.
    @State private var showWheel = false
    /// The route and the question that produced it, together.
    ///
    /// These were two separate @State values, and the summary read the intent
    /// from the parent while the route came through the cover's item binding.
    /// The presented content captured a stale intent, so a route full of bars
    /// rendered under the header BUILDINGS. Carrying both in one item removes
    /// the ordering question rather than papering over it.
    struct WheelResult: Identifiable {
        let route: DiscoveryRoute
        let intent: JinkIntent
        var id: String { route.id }
    }
    @State private var wheelResult: WheelResult? = nil
    /// The last wheel route's rating loop (map tab + end-of-walk sheet).
    @State private var routeRatings = RouteRatingService.shared
    /// Non-nil presents the full route rating sheet under that context.
    @State private var ratingSheetContext: RouteRatingContext? = nil
    /// In-flight semantic search. Stored here (the View owns the Task that runs
    /// the VM's async `search`) so a new search cancels the prior one — without
    /// this, rapid submits each held an 8s backend timeout open and stale
    /// network work raced to completion. Cancelling also trips the VM's
    /// `Task.isCancelled` guards so a stale fetch can't land after a fresh one.
    @State private var searchTask: Task<Void, Never>? = nil
    /// True once a search has produced results — drives the Maps-style results
    /// sheet. The orb panel handles browse + mood; this sheet handles results.

    // Kit canon state — picks (top jink_score) and ghosts (tourist-fame).
    // BINs are the lookup key. The three-tier visual treatment in
    // buildingCalloutView consults these sets to render each building.
    @State private var kitPicks: Set<String> = []
    /// Archive coordinates for the city density field. Snapshotted in
    /// recomputeMapItems so the body never maps hundreds of buildings per pass.
    @State private var archiveHeatPoints: [ArchiveHeatPoint] = []
    /// Neighborhood heat under the dots: the density grid when loaded, else the
    /// loaded buildings the per-cell caps left off the map.
    @State private var archiveHiddenPoints: [ArchiveHeatPoint] = []
    /// True per-area counts for the archive heatmap (building_density_in_box).
    /// Empty until loaded or if the RPC isn't deployed; then the heat falls
    /// back to the thinned loaded set.
    @State private var densityGrid: [ArchiveHeatPoint] = []
    @State private var densityGridKey: String? = nil
    @State private var densityGridTask: Task<Void, Never>? = nil
    @State private var kitGhosts: Set<String> = []
    /// Phase 4.2 — BINs the user has saved a conversation about. Drives the
    /// dog-ear overlay across all four pin tiers. Refreshed on .task,
    /// passportRefreshTrigger change, and sign-in/out.
    @State private var savedBins: Set<String> = []
    /// Building objects for saved-conversation BINs not in the current 2km
    /// viewport fetch. Injected into `recomputeMapItems` so the dog-ear
    /// overlay still renders at city zoom across the full map.
    @State private var savedConversationBuildings: [Building] = []
    /// Conversation selected via map-pin bubble tap. Presented as a sheet so
    /// the user can read past chat without leaving the map.
    @State private var presentedSavedConversation: SavedConversation? = nil
    /// Full building objects for wishlisted BINs not returned by the current
    /// viewport's nearby_buildings fetch — injected into the map so the star
    /// pins always appear regardless of where the user is panned. Source of
    /// truth for the BIN set is `WishlistService.shared.wishlistedBins`
    /// (@Observable); this array is just for map-injection coordinates.
    @State private var wishlistBuildings: [Building] = []
    @AppStorage("map_show_wishlist") private var showWishlist: Bool = true
    /// Full Building objects for everything the canon RPC returned. Used to
    /// inject picks into the map even when they weren't returned by
    /// nearby_buildings (the two RPCs draw from the same table with different
    /// filters, so the sets can diverge).
    /// `kitPickBuildings` order matches `kit_canon_near`'s `final_jink_score`
    /// DESC ranking — the first element is the strongest pick. Downstream code
    /// (per-cell dominant-pick selection in clustering) relies on this order.
    @State private var kitPickBuildings: [Building] = []
    /// Same idea for ghosts — inject into the map even when nearby_buildings
    /// didn't return them. Without this, fame-only landmarks vanish.
    @State private var kitGhostBuildings: [Building] = []
    /// Picks that lost the per-cell dominant contest. Populated by the
    /// clustering pass. Renderer treats them as dots instead of pills.
    @State private var demotedPickBins: Set<String> = []
    /// Pick BINs allowed to render a caption at block zoom — the rest get
    /// their dot but no text label. Capped at ~3 per ~80m cell by the
    /// clustering pass so the tactical register doesn't drown in text.
    @State private var labeledBins: Set<String> = []
    /// Per-BIN component scores from the canon RPC. Passed into the detail
    /// sheet so Kit's "why this" line can render without re-querying.
    @State private var kitScoreComponents: [String: KitCanonService.ScoreComponents] = [:]
    @State private var kitCanonCenter: CLLocationCoordinate2D? = nil  // last fetch center
    /// Span the canon was last fetched at. The fetch radius is span-derived, so
    /// a zoom-out must refetch even when the center hasn't moved at all.
    @State private var kitCanonSpan: Double? = nil
    /// ONE drift threshold for both map data layers. The canon used to refresh
    /// at 800m and the base archive at 600m, so a pan of 700m swapped Kit's
    /// picks while leaving the archive beneath them stale — the map changed, but
    /// not completely. Both now refresh together from `handleCameraChangeEnd`.
    private let mapRefreshMeters: Double = 600
    /// Below this much centre movement AND span change, a camera settle is
    /// treated as layout noise rather than a user move.
    private static let settleDriftMeters: Double = 120
    private static let settleSpanTolerance: Double = 0.08

    // Kit bubble state — ephemeral editorial line floating above the orb.
    // Cleared after a short window. Triggered by first-launch + random
    // dwell + zoom-threshold cross. Not on every map gesture.
    @State private var kitBubbleText: String? = nil
    /// True when the current bubble is the area brief's hook — tapping it
    /// expands the KitBriefCard instead of opening a building.
    @State private var kitBubbleIsBrief = false
    /// Kit's writeup for the current ~1km brief cell (see KitAreaBriefService).
    @State private var kitAreaBrief: KitAreaBrief? = nil
    /// The featured story card (Figma "Story peek"): the nearest building in
    /// view with a headline from the `building_hooks` job.
    @State private var storyPeek: StoryPeekItem? = nil
    @State private var storyPeekDismissed: Set<String> = []
    /// Collapsed to a small STORY tab. Remembered, so someone who wants the
    /// plain map keeps it.
    @AppStorage("storyPeekCollapsed") private var storyPeekCollapsed = false
    /// Story kinds the user switched off with the chips under the map
    /// ("lore:crime", "wiki", "plaques", "lost", "places"). Kept across
    /// launches; stored as hidden, so a new kind shows until switched off.
    @AppStorage("storyHiddenKinds") private var storyHiddenRaw = ""
    /// Stories chip state, separate from the layers, so hiding every kind
    /// doesn't also turn the chip (and the kind chips) off.
    @State private var storiesChipOn = false
    /// The map Key is open. It grows upward over where the story tab sits,
    /// so the story steps aside while it's open.
    @State private var legendExpanded = false
    /// Saved chip: only your collected, liked and want-to-see places.
    @State private var savedMode = false
    /// Layer state from before Saved was turned on, restored when it's off.
    @State private var layersBeforeSaved: (stories: Bool, spots: Bool, tonight: Bool, archive: Bool)? = nil
    /// Brief cell the current `kitAreaBrief` belongs to — refetch only when
    /// the map settles in a different cell.
    @State private var lastBriefCell: String? = nil
    /// BIN of the building Kit's current bubble refers to. When non-nil the
    /// bubble is tappable and opens that building's info sheet.
    @State private var kitBubbleBin: String? = nil
    @State private var kitBubbleClearTask: Task<Void, Never>? = nil

    // Discovery-route preview (takeover mode) state. The route itself lives on
    // AppState so it survives tab switches; these drive the map's mode.
    @State private var routePreviewActive = false
    @State private var routePreviewIndex = 0
    /// Bumped whenever the rendered route changes so MapKitView rebuilds its
    /// MKOverlays exactly once per change.
    @State private var routeToken = 0
    /// True while the current Kit bubble is the discovery-route offer —
    /// tapping it enters preview mode instead of opening a building.
    @State private var kitBubbleIsRoute = false
    /// True while the current Kit bubble is the standing invitation to fit the
    /// lens (the archetype quiz). Declining the reveal card must not be
    /// terminal — Passport is hidden at that stage, so the card is otherwise
    /// the only door and "not now" would strand the user permanently.
    @State private var kitBubbleIsLensOffer = false
    @State private var reveal = RevealStore.shared
    /// The walk vm for an in-flight discovery walk. Owned here (not
    /// WalkStartView) because the route bypasses the duration/mood flow.
    @State private var discoveryWalkVM: WalkViewModel? = nil
    @State private var showDiscoveryWalk = false
    /// True once the discovery check actually ran with a GPS fix. The map's
    /// `.task` usually fires while GPS is still acquiring, so a location
    /// onChange retries the check until a real coordinate exists.
    @State private var discoveryCheckRan = false
    @State private var firstBuildingShown = false
    @State private var firstRunBin: String? = nil
    @State private var kitHasCrossedThreshold = false
    @State private var lastBubbleTime: Date = .distantPast

    /// Building's role under Kit's editorial register. Drives the three-tier
    /// visual treatment at city zoom. `.searchResult` is a search-only
    /// override so every hit is a visible, always-tappable pill instead of
    /// falling to a faint dot that's only tappable at block zoom.
    enum KitRole { case wantToVisit, pick, demotedPick, ghost, defaultLandmark, searchResult }

    /// Clean BINs of the TOP search hits — capped to match
    /// `fitCameraToTopSearchHits`'s own top-10 framing, not the full ~40-hit
    /// set. Elevating every single result to an always-visible name pill
    /// produced an unreadable wall of overlapping pills at city zoom (user
    /// feedback: "the pins dont really work"); only the results the camera
    /// actually frames earn the loud treatment, the rest keep their normal
    /// tier so the map stays legible.
    private var searchResultBins: Set<String> {
        guard hasSearchResults else { return [] }
        if !vm.unifiedHits.isEmpty {
            let building = vm.unifiedHits.filter { $0.type == "building" }
            return Set(building.prefix(10).compactMap { $0.cleanBin })
        }
        return Set(vm.searchResults.prefix(10).map { $0.bin.replacingOccurrences(of: ".0", with: "") })
    }

    /// Search hits that need their own pin: everything that is not a
    /// building (lore, plaques, contributions, Apple POIs), plus any building
    /// hit whose row did not hydrate. Hydrated buildings render through the
    /// buildings layer (`searchResultBins`); an unhydrated one had no pin at
    /// all, so tapping its row flew the camera to empty map.
    private var nonBuildingSearchHits: [UnifiedHit] {
        guard hasSearchResults else { return [] }
        return vm.unifiedHits.filter { hit in
            guard hit.coordinate != nil else { return false }
            guard hit.type == "building" else { return true }
            return hit.cleanBin.flatMap { vm.buildingsByBin[$0] } == nil
        }
    }

    /// Open the right detail surface for a hit tapped on the MAP. Mirrors
    /// `handleUnifiedHitTap`'s list behaviour so a pin and its row do the same
    /// thing — but resolves lore/plaque/contribution to their real sheets when
    /// the underlying row is loaded, instead of only recentering.
    private func openUnifiedHitDetail(_ hit: UnifiedHit) {
        // Saved pins: a building opens its page (fetched if it isn't loaded);
        // anything else centres on it.
        if ["collected", "liked", "want"].contains(hit.type) {
            if let bin = hit.cleanBin {
                if let b = vm.buildingsByBin[bin] ?? (kitPickBuildings + vm.buildings + wishlistBuildings)
                    .first(where: { $0.bin.replacingOccurrences(of: ".0", with: "") == bin }) {
                    vm.selectedBuilding = b
                } else {
                    Task {
                        let fetched = await SearchService.shared.hydrateBuildings(bins: [bin])
                        if let b = fetched[bin] { vm.selectedBuilding = b }
                        else if let c = hit.coordinate { recenter(to: c, span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004)) }
                    }
                }
            } else if let ref = savedRef(forHitID: hit.id) {
                // Lore, plaques, venues, events: the same page the Passport
                // opens for them, not just a pan of the map.
                Task { savedRefPage = await SavedRefResolver.page(for: ref) }
            } else if let c = hit.coordinate {
                recenter(to: c, span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004))
            }
            return
        }
        switch hit.type {
        case "building":
            if let b = hit.cleanBin.flatMap({ vm.buildingsByBin[$0] }) { vm.selectedBuilding = b }
        case "wiki":
            vm.pendingLoreItem = hit.wikiLoreItem
        case "place":
            vm.openPlace(hit)
        case "venue", "apple":
            vm.selectedVenue = VenueHit(hit: hit)
        case "plaque":
            if let p = vm.plaques.first(where: { $0.id == hit.id }) { selectedPlaque = p }
        case "contribution":
            if let post = communityPosts.first(where: { $0.id == hit.id }) { selectedPost = post }
        default:
            if let e = (vm.loreEvents + vm.ghostLoreEvents).first(where: { $0.id == hit.id }) {
                selectedLoreEvent = e
            }
        }
    }

    private func kitRole(for bin: String) -> KitRole {
        let clean = bin.replacingOccurrences(of: ".0", with: "")
        if showWishlist && WishlistService.shared.wishlistedBins.contains(clean) { return .wantToVisit }
        if showPicks && (kitPicks.contains(bin) || kitPicks.contains(clean)) {
            let isDemoted = demotedPickBins.contains(bin) || demotedPickBins.contains(clean)
            if isDemoted { return searchResultBins.contains(clean) ? .searchResult : .demotedPick }
            return .pick
        }
        if kitGhosts.contains(bin) || kitGhosts.contains(clean) {
            return searchResultBins.contains(clean) ? .searchResult : .ghost
        }
        return searchResultBins.contains(clean) ? .searchResult : .defaultLandmark
    }

    /// Interpolation factor across the strategic/tactical zoom threshold.
    /// 1.0 at city zoom (strategic register dominant) -> 0.0 at block zoom
    /// (tactical archive dominant). Continuous between the two thresholds.
    private var registerStrength: Double {
        let span = region.span.latitudeDelta
        let cityThreshold = 0.02     // strategic at this span and above
        let blockThreshold = 0.005   // tactical at this span and below
        if span >= cityThreshold { return 1.0 }
        if span <= blockThreshold { return 0.0 }
        return (span - blockThreshold) / (cityThreshold - blockThreshold)
    }

    var body: some View {
        mainContentView
            // A saved pin that isn't a building (story, plaque, venue, event).
            .savedRefSheet($savedRefPage)
            .modifier(ExploreSheetsModifier(
                vm: vm,
                appState: appState,
                selectedPost: $selectedPost,
                selectedLoreItem: $selectedLoreItem,
                selectedLoreEvent: $selectedLoreEvent,
                selectedLoreStack: $selectedLoreStack,
                selectedPlaque: $selectedPlaque,
                selectedRAEvent: $selectedRAEvent,
                selectedEventGroup: $selectedEventGroup,
                selectedPlace: $selectedPlace,
                showPinAskMore: $showPinAskMore,
                droppedPin: $droppedPin,
                droppedPinNearby: $droppedPinNearby,
                droppedPinAddress: $droppedPinAddress,
                droppedPinBuilding: $droppedPinBuilding,
                presentedSavedConversation: $presentedSavedConversation,
                kitScoreComponents: kitScoreComponents,
                firstRunBin: firstRunBin,
                onRecenter: { coord in
                    recenter(to: coord, span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005))
                }
            ))
            .photosPicker(isPresented: $showContributePicker, selection: $contributePhotoItem, matching: .images)
            .onChange(of: contributePhotoItem) { _, item in
                guard let item else { return }
                contributePhotoItem = nil
                Task { @MainActor in
                    guard let picked = await SpotPhotoLoader.load(item) else { return }
                    contributeImageCoord = picked.location
                    if let location = picked.location {
                        Task {
                            contributeResolvedBuilding = await ExploreViewModel().nearestBuilding(lat: location.latitude, lng: location.longitude)
                        }
                    }
                    // Let the photo picker finish dismissing first; presenting
                    // over a closing sheet is the other way to get a blank one.
                    try? await Task.sleep(for: .milliseconds(350))
                    contributeDraft = SpotDraft(image: picked.image)
                }
            }
            .sheet(item: $contributeDraft, onDismiss: {
                contributeImageCoord = nil
                contributeResolvedBuilding = nil
                loadCommunityPosts()
            }) { draft in
                Group {
                    let image = draft.image
                    if let coord = contributeImageCoord ?? locationService.location?.coordinate {
                        CommunityPostSheet(
                            image: image,
                            latitude: coord.latitude,
                            longitude: coord.longitude,
                            buildingBin: contributeResolvedBuilding?.bin,
                            buildingAddress: contributeResolvedBuilding?.address,
                            initialMode: contributeComposeIsEvent ? .event : .post,
                            hideModeSwitch: true
                        )
                        .environment(appState)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                    } else {
                        WaitingForFixView(onCancel: { contributeDraft = nil })
                            .presentationDetents([.large])
                    }
                }
            }
            .sheet(isPresented: $showContributeCorrection) {
                ContributeSheet(
                    kind: .place,
                    entityId: "",
                    entityTitle: "",
                    accent: AppColors.accent,
                    preselected: contributeCorrectionIsStory ? [ContributableFields.note] : [],
                    headerTitle: contributeCorrectionIsStory ? "STORY" : "FIX"
                )
                .environment(appState)
            }
            .sheet(isPresented: $showQuiz) {
                OnboardingQuizView(isPresented: $showQuiz)
                    .environment(appState)
            }
            .onAppear {
                refreshLensOffer()
                // A saved route handed over from the Passport. Checked on
                // appear as well as on change because the tab switch and the
                // assignment land in the same run loop turn.
                consumePendingWalkRoute()
                consumeFocusPost()
                consumeComposeSpot()
            }
            .onChange(of: appState.requestComposeSpot) { _, _ in consumeComposeSpot() }
            .onChange(of: appState.pendingWalkRoute?.id) { _, _ in consumePendingWalkRoute() }
            .onChange(of: appState.focusPostId) { _, _ in consumeFocusPost() }
            .onChange(of: appState.listRouteRequest) { _, request in
                guard let request else { return }
                appState.listRouteRequest = nil
                guard discoveryWalkVM?.isWalkActive != true else {
                    showKitBubble("Finish the walk you're on first.", duration: 4.0)
                    return
                }
                enterRoutePreview()
                if let note = request.note { showKitBubble(note, duration: 6.0) }
            }
            .onChange(of: reveal.pendingNarration) { _, _ in refreshLensOffer() }
            .onChange(of: showQuiz) { _, isShowing in
                // Played it — the offer is spent. Clear it rather than leaving
                // a stale invitation parked over the map.
                if !isShowing, !reveal.canOfferLens, kitBubbleIsLensOffer {
                    kitBubbleText = nil
                    kitBubbleIsLensOffer = false
                }
            }
            // The route wheel, opened by the Jink route chip.
            .fullScreenCover(isPresented: $showWheel) {
                JinkWheelView(seededIntent: nil) { route, intent in
                    showWheel = false
                    // A new spin replaces any rating still owed on the last one.
                    routeRatings.begin(route: route, intent: intent)
                    wheelResult = WheelResult(route: route, intent: intent)
                    MapFunnel.log("wheel_route_built")
                }
                .environment(locationService)
                .environment(appState)
            }
            .fullScreenCover(item: $wheelResult) { result in
                RouteSummaryView(
                    route: result.route,
                    intent: result.intent,
                    onStart: { live in
                        // The walk needs an account; a guest's GO goes nowhere,
                        // so their route counts as unwalked.
                        if appState.currentUser != nil {
                            routeRatings.markWalking(route: live)
                        } else {
                            routeRatings.markAbandoned()
                        }
                        appState.discoveryRoute = live
                        wheelResult = nil
                        startDiscoveryWalk(live)
                    },
                    onDismiss: {
                        routeRatings.markAbandoned()
                        wheelResult = nil
                    },
                    // The rebuild lives here rather than in the summary: it
                    // needs the user's position and taste vector, and the
                    // summary is a screen about a route, not a thing that goes
                    // looking for one.
                    onReroll: { pinned, excluding in
                        let coord = locationService.location?.coordinate ?? region.center
                        return await DiscoveryRouteService.shared.buildRoute(
                            near: coord,
                            intent: result.intent,
                            userVector: appState.retrievalProfile?.normalizedVector,
                            excluding: excluding,
                            pinned: pinned
                        )
                    }
                )
                .environment(locationService)
                .environment(appState)
            }
            .navigationBarHidden(true)
            .task {
                let coord = locationService.location?.coordinate ?? CLLocationCoordinate2D(latitude: 40.7549, longitude: -73.9840)
                recenter(to: coord)
                lastLoadCenter = coord
                lastLoadSpan = region.span.latitudeDelta
                let userId = appState.currentUser?.id.uuidString

                // Paint instantly from the disk-hydrated cache before any network
                // round-trip, so a cold start shows the last-seen constellation
                // rather than a blank map.
                //
                // Scoped to the load radius, not `allBuildings`. The citywide
                // set is the documented churn anti-pattern (GPSGridCacheService
                // line ~108) — up to 2,000 persisted buildings pushed through
                // dedup and clustering on the cold path, painting a dense map
                // that then visibly settles down to ~400 once the real fetch
                // lands. 962cae3 fixed this in ExploreViewModel.load and missed
                // this site.
                let cached = GPSGridCacheService.shared.buildings(
                    near: coord,
                    radiusKm: ExploreViewModel.loadRadiusKm
                )
                if vm.buildings.isEmpty && !cached.isEmpty {
                    vm.buildings = cached
                    recomputeMapItems()
                }

                // Fetch the base layer + canon + user pins concurrently rather
                // than as a five-deep await chain — first real paint lands as
                // soon as the slowest of these settles, not their sum.
                loadCommunityPosts()
                async let baseLoad: Bool = vm.load(near: coord, userId: userId)
                async let canonLoad: Void = loadKitCanon()
                async let savedLoad: Void = refreshSavedBins()
                async let wishlistLoad: Void = refreshWishlist()
                async let placesLoad: Void = loadPlaces(near: coord)
                _ = await (baseLoad, canonLoad, savedLoad, wishlistLoad, placesLoad)
                // After canon: lens lore picks need the building-pick
                // coordinates for spatial dedup; the area brief needs both.
                await loadLensLorePicks()
                recomputeMapItems()

                // Anyone who has already opened a building (an existing user)
                // gets the tour here. A first-run user gets it when their first
                // card closes instead; see the selectedBuilding onChange.
                if reveal.hasOpenedBuilding, !firstBuildingShown {
                    Task { @MainActor in
                        // Give tiles and pins time to draw before pointing at them.
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        startMapTourIfNeeded()
                    }
                }

                Task { await loadStoryPeek() }
                await loadAreaBrief()
                // After the map has settled and everything's loaded: Kit's
                // discovery-route offer (overrides the generic greeting when
                // it fires — the route IS the greeting).
                await checkDiscoveryRoute()
                if let building = focusedBuilding {
                    vm.selectedBuilding = building
                    if let lat = building.latitude, let lng = building.longitude {
                        recenter(to: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                                 span: MKCoordinateSpan(latitudeDelta: 0.003, longitudeDelta: 0.003))
                    }
                }
                if let query = initialQuery, !query.isEmpty {
                    searchText = query
                    runSearch()
                }
            }
    }

    private var mapWithTour: some View {
        mapLayerView.overlay { mapTourLayer }
    }

    @ViewBuilder
    private var mapTourLayer: some View {
        if !mapTourBeats.isEmpty {
            MapTourOverlay(
                beats: mapTourBeats.map(\.beat),
                onBeat: { i in
                    guard let target = mapTourBeats[i].target else { return }
                    recenter(to: target)
                },
                onFinish: {
                    mapTourBeats = []
                    if let back = mapTourReturnRegion { recenter(to: back.center, span: back.span) }
                    mapTourReturnRegion = nil
                }
            )
        }
    }

    @ViewBuilder
    private var mainContentView: some View {
        ZStack(alignment: .top) {
            mapWithTour

            // Top scrim removed — the search bar's own material backing
            // provides sufficient legibility against the map. The previous
            // gradient was reading as a black/grey overlay band at the top
            // of the screen in dark or auto color mode.

            // Route-preview takeover: all chrome yields to the map + card.
            // Featured story: under the controls column, so the Key covers it.
            storyPeekLayer
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .zIndex(0.5)

            if !routePreviewActive {
                VStack(spacing: 0) {
                    // ASK KIT is pinned here, inside the safe area, above the
                    // map's transient chrome. It is always on screen — search is
                    // no longer something the user has to open.
                    KitAskBar(
                        vm: vm,
                        searchText: $searchText,
                        onSearch: { runSearch() },
                        onTextChange: { newValue in
                            if newValue.isEmpty {
                                vm.clearSearchState()
                                photosByBin = [:]
                                return
                            }
                            vm.quickSearch(query: newValue)
                        },
                        onFocus: {
                            Task { await vm.loadHintIndex() }
                            Task { await SearchService.shared.warm() }
                        },
                        onSelectResult: { building in
                            // Which rank the user reached for is the ranking
                            // label the search backend can be trained against.
                            ChoiceEventService.shared.recordChoice(
                                surface: .search,
                                chosenId: ChoiceEventService.searchKey(type: "building", id: building.bin)
                            )
                            vm.selectedBuilding = building
                        },
                        onRecenter: { coord in
                            recenter(to: coord, span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005))
                        },
                        focusTrigger: searchFocusTrigger
                    )
                    // Same 16pt edge as the chips below, so the two line up.
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { hudTopEdge = $0 }
                    // Its suggestions float over the chips below, so it draws on top.
                    .zIndex(2)
                    topBarView
                    Spacer()
                    bottomAreaView
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { hudBottomEdge = $0 }
                }
                .zIndex(1)
            }

            // Legend is now co-located with layerControlsToolbar in bottomAreaView.

        }
        // Kit orb — the bottom-right control. The orb is you: tapping it
        // opens your Passport. Search lives in the pinned KitAskBar at the top.
        .overlay(alignment: .bottomTrailing) {
            if routePreviewActive { EmptyView() } else {
            KitOrbPanel(
                aesthetic: appState.aestheticProfile ?? AestheticProfile.default,
                vm: vm,
                onOrbTap: {
                    MapFunnel.log("orb_opened_passport")
                    appState.showPassport = true
                },
                onCloseResults: { closeSearch() },
                bubbleText: kitBubbleText,
                onBubbleTap: kitBubbleIsRoute
                    ? { enterRoutePreview() }
                    : kitBubbleIsLensOffer
                        ? { showQuiz = true }
                        : kitBubbleBin.map { bin in { openBuilding(forBin: bin) } },
                bubbleEmphasized: kitBubbleIsRoute || kitBubbleIsLensOffer,
                onBubbleDismiss: {
                    // Cancel the auto-clear too, otherwise a queued timer from
                    // this bubble fires later and wipes whatever Kit says next.
                    kitBubbleClearTask?.cancel()
                    kitBubbleClearTask = nil
                    if kitBubbleIsRoute { DiscoveryRouteService.shared.markOfferConsumed() }
                    kitBubbleText = nil
                    kitBubbleBin = nil
                    kitBubbleIsBrief = false
                    kitBubbleIsRoute = false
                    // Deliberately not persisted. Dismissing clears it for now;
                    // it comes back next time the map appears, because the
                    // alternative is a permanently closed door.
                    kitBubbleIsLensOffer = false
                },
                areaBrief: kitBubbleIsBrief ? kitAreaBrief : nil,
                onBriefExpanded: { MapFunnel.log("brief_expanded") },
                onBriefLookFor: { bin in
                    MapFunnel.log("brief_lookfor_tapped")
                    openBuilding(forBin: bin)
                }
            )
            }
        }
        // Route-preview bottom card — pages through the stops, CTA into the walk.
        .overlay(alignment: .bottom) {
            if routePreviewActive, let route = appState.discoveryRoute {
                RoutePreviewCard(
                    route: route,
                    currentIndex: $routePreviewIndex,
                    userCoordinate: locationService.location?.coordinate,
                    onStartWalk: {
                        guard appState.requireAccount(toDo: "walk a route") else { return }
                        startDiscoveryWalk(route)
                    },
                    onExit: { exitRoutePreview() }
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // Picks often land after the first settle; try the card again then.
        .onChange(of: kitPickBuildings.count) { _, _ in
            guard storyPeek == nil else { return }
            Task { await loadStoryPeek() }
        }
        // Paused discovery walk — persistent resume affordance on the map.
        .overlay(alignment: .bottom) {
            if !routePreviewActive, !showDiscoveryWalk, discoveryWalkVM?.isWalkActive == true {
                Button {
                    showDiscoveryWalk = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "figure.walk")
                            .font(.system(size: 10, weight: .bold))
                        Text("RESUME")
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(AppColors.accent, in: Rectangle())
                    .shadow(color: AppColors.accent.opacity(0.4), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 10)
            }
        }
        // Where the location prompt now lives. It used to fire from RootView's
        // onAppear on cold launch, before the user had seen anything; asking
        // here means the map is already on screen when iOS presents the dialog,
        // so the reason for it is visible behind the alert. Starting updates is
        // what triggers the ask (LocationService requests WhenInUse only when
        // the status is still undetermined), and it is idempotent afterwards.
        .onAppear {
            locationService.startLowPowerUpdating()
        }
        // GPS fix often lands AFTER the .task's discovery check — retry once
        // a real coordinate exists.
        .onChange(of: locationService.location) { _, loc in
            guard loc != nil, !discoveryCheckRan else { return }
            Task { await checkDiscoveryRoute() }
        }
        .onChange(of: reveal.hasOpenedBuilding) { _, opened in
            guard opened, !discoveryCheckRan else { return }
            Task { await checkDiscoveryRoute() }
        }
        // The first card just closed: the person is back on the map and
        // wondering what the rest of it is. That's when the tour plays.
        .onChange(of: vm.selectedBuilding?.bin) { old, new in
            guard new == nil, let old, old == firstRunBin else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 600_000_000)
                startMapTourIfNeeded()
            }
        }
        // Quiz-miss / wishlist redemption — no background permission needed,
        // this only runs while the map is open and already receiving updates.
        // The service's own per-item cooldown (shared with the background
        // push) keeps it from re-firing every time the map redraws.
        .onChange(of: locationService.location) { _, loc in
            guard let coord = loc?.coordinate,
                  let hit = WishlistProximityService.shared.checkForegroundRedemption(from: coord)
            else { return }
            let text = hit.kind == .quizMiss
                ? "You missed this one in today's quiz."
                : "This one's on your list."
            showKitBubble(text, bin: hit.bin, duration: 8.0, reply: true)
        }
        // Spots v1.1: which public spots are still out of reach (testers).
        .onChange(of: locationService.location) { _, loc in
            SpotReveal.shared.recompute(posts: communityPosts, userId: appState.currentUser?.id.uuidString, location: loc)
        }
        .onChange(of: communityPosts.map(\.id)) { _, _ in
            SpotReveal.shared.recompute(posts: communityPosts, userId: appState.currentUser?.id.uuidString, location: locationService.location)
        }
        // Back from the walk cover. A QUIT (walk no longer active, route
        // still pending) re-offers the route — it's cached, not gone.
        .onChange(of: showDiscoveryWalk) { _, showing in
            guard !showing,
                  discoveryWalkVM?.isWalkActive == false,
                  appState.discoveryRoute != nil else { return }
            showKitBubble("Your route's still here if you want another go.", persistent: true, reply: true)
            kitBubbleIsRoute = true
        }
        // Wheel route rating: a quit walk leaves the "rate it" tab; a finished
        // one with unrated stops asks now, once the walk cover is gone.
        .onChange(of: showDiscoveryWalk) { _, showing in
            guard !showing, discoveryWalkVM?.isWalkActive != true,
                  let session = routeRatings.session else { return }
            switch session.phase {
            case .walking:
                routeRatings.markAbandoned()
            case .finished:
                if session.unratedStops.isEmpty {
                    routeRatings.finishRating()
                } else {
                    Task {
                        try? await Task.sleep(for: .milliseconds(650))
                        ratingSheetContext = .postRoute
                    }
                }
            case .previewing, .abandoned:
                break
            }
        }
        .sheet(item: $ratingSheetContext) { ctx in
            RouteRatingSheet(context: ctx, onClose: { ratingSheetContext = nil })
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: routePreviewIndex) { _, newIndex in
            guard routePreviewActive,
                  let route = appState.discoveryRoute,
                  route.stops.indices.contains(newIndex) else { return }
            recenter(to: route.stops[newIndex].coordinate,
                     span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004))
        }
        .fullScreenCover(isPresented: $showDiscoveryWalk) {
            if let walkVM = discoveryWalkVM {
                NavigationStack {
                    WalkNavView(vm: walkVM, isLight: true, onWalkComplete: {
                        routeRatings.markFinished()
                        appState.discoveryRoute = nil
                        discoveryWalkVM = nil
                        showDiscoveryWalk = false
                        DiscoveryRouteService.shared.clearPending()
                    })
                }
                .environment(appState)
                .environment(locationService)
            }
        }
        // Maps-style results surface — appears once a search actually returns
        // something (unified hits, or the legacy ILIKE fallback list). No search
        // field of its own: KitAskBar at the top of the screen owns search.
        .overlay(alignment: .bottom) {
            if hasSearchResults {
                KitSearchSurface(
                    vm: vm,
                    photosByBin: photosByBin,
                    searchText: $searchText,
                    onSelect: { building in vm.selectedBuilding = building },
                    onRecenter: { coord in
                        recenter(to: coord, span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005))
                    },
                    onSelectPin: { hit in selectedSearchHitID = hit.id },
                    onClose: { closeSearch() }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.88), value: hasSearchResults)
        // Fires simultaneously with map gestures — dismisses keyboard on any tap or pan
        .simultaneousGesture(TapGesture().onEnded {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        })
        .onChange(of: hasSearchResults) { _, hasResults in
            if hasResults && !suppressSearchFit {
                fitCameraToTopSearchHits()
                // The fitted frame IS where the search is anchored; otherwise
                // the fit itself reads as a pan and raises the button at once.
                searchAnchor = region
            }
        }
    }

    /// Refresh the lens-mode cross-layer lore picks around the map center.
    /// Fired after canon loads so building-pick coordinates are current.
    private func loadLensLorePicks() async {
        let pickCoords = kitPickBuildings.compactMap { b -> CLLocationCoordinate2D? in
            guard let lat = b.latitude, let lng = b.longitude else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lng)
        }
        await vm.loadLensLorePicks(
            near: region.center,
            buildingPickCoords: pickCoords,
            userId: appState.currentUser?.id.uuidString.lowercased()
        )
    }

    /// True once a search has produced anything worth showing in the sheet.
    private var hasSearchResults: Bool {
        !vm.unifiedHits.isEmpty || !vm.searchResults.isEmpty || !vm.venueHits.isEmpty || !vm.poiOnlyItems.isEmpty
            // A search with no hits answers with Kit's write-up. That panel
            // lives in the results surface, which never opened for it, so a
            // dead-end search left the screen blank.
            || vm.kitLiveStreaming || !vm.kitLiveText.isEmpty
    }

    /// Fit the camera to the top ~10 unified-hit coordinates when a search
    /// lands. Kept minimal — no pin dimming/highlighting (would need deeper
    /// MKMapView surgery on the reuse-pool renderer; deferred). Falls back to
    /// a plain recenter-to-first-hit when there's only one usable coordinate.
    private func fitCameraToTopSearchHits() {
        let coords: [CLLocationCoordinate2D] = {
            if !vm.unifiedHits.isEmpty {
                return vm.unifiedHits.prefix(10).compactMap { $0.coordinate }
            }
            return vm.searchResults.prefix(10).compactMap { b -> CLLocationCoordinate2D? in
                guard let lat = b.latitude, let lng = b.longitude else { return nil }
                return CLLocationCoordinate2D(latitude: lat, longitude: lng)
            }
        }()
        guard !coords.isEmpty else { return }
        guard coords.count > 1 else {
            recenter(to: coords[0], span: MKCoordinateSpan(latitudeDelta: 0.006, longitudeDelta: 0.006))
            return
        }
        // Frame the BEST hit, not the average of everything.
        //
        // This fitted the bounding box of the top 10, so one far result blew
        // the frame open: "spooky spot" returned hits from Columbus Circle to
        // Peck Slip, ~8km apart, and the map zoomed out across the Hudson to
        // hold them — reported as "we're zooming out to include NJ". No New
        // Jersey result was involved; a wide enough frame simply contains New
        // Jersey.
        //
        // A semantic query legitimately returns results all over the city, so
        // this is normal for exactly the searches where losing your bearings
        // hurts most. The cap keeps the map at a walkable scale and the user
        // can still pan; the list already carries the rest.
        let maxSpan = 0.035   // ~3.9km lat, ~3km lng at this latitude
        let anchor = coords[0]
        var minLat = anchor.latitude, maxLat = anchor.latitude
        var minLng = anchor.longitude, maxLng = anchor.longitude
        for c in coords {
            // Ignore hits that would drag the frame past the cap — they are
            // still in the list and still pinned, just not framed.
            guard abs(c.latitude - anchor.latitude) <= maxSpan / 2,
                  abs(c.longitude - anchor.longitude) <= maxSpan / 2 else { continue }
            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
            minLng = min(minLng, c.longitude); maxLng = max(maxLng, c.longitude)
        }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLng + maxLng) / 2)
        let span = MKCoordinateSpan(
            latitudeDelta: min(maxSpan, max(0.006, (maxLat - minLat) * 1.4)),
            longitudeDelta: min(maxSpan, max(0.006, (maxLng - minLng) * 1.4))
        )
        recenter(to: center, span: span)
    }

    @ViewBuilder
    private var mapLayerView: some View {
        MapKitView(
            region: $region,
            programmaticMoveToken: programmaticMoveToken,
            animateProgrammaticMove: animateRecenter,
            onCameraChangeLive: { handleCameraChangeLive($0) },
            onCameraChangeEnd: { handleCameraChangeEnd($0) },
            // The building layer always exists — lens vs archive is decided
            // upstream by what recomputeMapItems feeds it, not by removal.
            showBuildings: true,
            buildingItems: mapItems,
            // Layer content declutters (clusters, badges, city heatmap) only
            // while a content layer is on; base buildings never do. With a
            // content layer on and the archive off, base pins step aside so
            // only the chosen layers show.
            // The archive declutters too: at city zoom its buildings become
            // heat like every other layer instead of a carpet of pins.
            declutterLayers: contentLayerOn || !archiveHeatPoints.isEmpty,
            hideBaseBuildings: contentLayerOn && !showArchive && vm.searchResults.isEmpty,
            archiveHeat: archiveHeatPoints,
            archiveHidden: archiveHiddenPoints,
            // Chrome edges for the HUD mask. Nil while the route-preview
            // takeover hides the chrome, or before it has been measured.
            hudTopY: (routePreviewActive || hudTopEdge <= 0) ? nil : hudTopEdge,
            hudBottomY: (routePreviewActive || hudBottomEdge <= 0) ? nil : hudBottomEdge,
            buildingMeta: buildingMeta,
            selectedBin: vm.selectedBuilding?.bin,
            registerStrength: clusterRegisterStrength,
            // Choice logging happens in MapKitView's didSelect, next to the
            // impression it resolves against.
            onSelectBuilding: { vm.selectedBuilding = $0 },
            onMemoryTap: { openSavedConversation(forBin: $0) },
            // Wikipedia is a user-toggled overlay independent of Kit/building
            // search. Do NOT suppress it when searchResults is non-empty — the
            // user explicitly enabled the layer and expects to see pins. Other
            // layers (lore, plaques) participate in cross-layer search and
            // correctly gate on searchResults; wikipedia does not.
            loreItems: vm.showWikipedia ? vm.loreItems : [],
            // During a cross-layer search, matched layers light up regardless of
            // their toggle, narrowed to the search hits (loreMapItems is already
            // filtered via vm.filteredLoreEvents; plaques/posts filtered here).
            loreMapItems: vm.layerSearchActive
                ? (vm.matchedLoreIds.isEmpty ? [] : loreMapItems)
                : (((vm.showLoreEvents || vm.showGhosts) && vm.searchResults.isEmpty)
                    ? loreMapItems
                    // Lens mode: the user's OWN contributions still render —
                    // their marks on the map don't need a layer toggle.
                    : (vm.searchResults.isEmpty ? vm.lensOwnLoreEvents.map { .single($0) } : [])),
            // Cross-layer picks only exist in lens mode — the full lore layer
            // or an active search supersedes them.
            lensLorePicks: (!showPicks || vm.showLoreEvents || vm.showGhosts || vm.layerSearchActive || !vm.searchResults.isEmpty)
                ? [] : vm.lensLorePicks,
            onSelectLensLorePick: { event in
                MapFunnel.log("lore_pick_tapped")
                selectedLoreEvent = event
            },
            plaques: vm.layerSearchActive
                ? vm.searchedPlaques
                : ((vm.showPlaques && vm.searchResults.isEmpty) ? vm.plaques : []),
            // Named-area layer: parks + cemeteries, hidden while a building
            // search owns the map. `places` never contains the landmark kind —
            // loadPlaces drops it.
            places: (vm.showPlaces && vm.searchResults.isEmpty) ? places : [],
            communityPosts: !vm.showCommunityPosts
                // Tonight also shows events people posted for tonight, beside
                // RA and the listings, even with Spots off.
                ? ((vm.showResidentAdvisor && vm.searchResults.isEmpty)
                    ? communityPosts.filter(\.isTonight) : [])
                : vm.layerSearchActive
                    ? communityPosts.filter { vm.matchedContributionIds.contains($0.id) }
                    // Lens mode still shows the user's OWN posts — same rule as
                    // their lore contributions above.
                    : communityPosts,
            // During a search that matched RA events, show those pins (tonight's
            // real programming for the query). Otherwise the browse-layer set,
            // gated to when no search results are on top.
            raEvents: !vm.searchedRAEvents.isEmpty
                ? vm.searchedRAEvents
                : ((vm.showResidentAdvisor && vm.searchResults.isEmpty && vm.activeEventKinds.contains(.music))
                    ? vm.raEvents : []),
            // Events & Music: ingested listings (music, openings, museum
            // shows, screenings), one pin per place, filtered by the chips.
            eventGroups: (vm.showResidentAdvisor && vm.searchResults.isEmpty) ? vm.visibleEventGroups : [],
            // Non-building hits pinned straight from the unified response.
            // The layer arrays above can only render a hit whose full row is
            // already loaded locally, which silently dropped any lore/plaque
            // match outside the fetch radius and EVERY contribution match.
            searchHits: (savedMode ? savedHits : []) + nonBuildingSearchHits,
            selectedSearchHitID: selectedSearchHitID,
            onSelectSearchHit: { hit in
                selectedSearchHitID = hit.id
                openUnifiedHitDetail(hit)
            },
            droppedPin: droppedPin,
            onSelectLoreItem: { selectedLoreItem = $0 },
            onSelectLoreEvent: { selectedLoreEvent = $0 },
            onSelectLoreStack: { events in
                selectedLoreStack = LoreStackPresentation(events: events)
            },
            onSelectPlaque: { selectedPlaque = $0 },
            onSelectPlace: { selectedPlace = $0 },
            onSelectCommunityPost: { post in
                if SpotReveal.shared.lockedIds.contains(post.id) {
                    showKitBubble("Someone left a spot here. Walk within 200 m to see it.", duration: 5.0, reply: true)
                } else {
                    selectedPost = post
                }
            },
            onSelectRAEvent: { selectedRAEvent = $0 },
            onSelectEventGroup: { selectedEventGroup = $0 },
            onDroppedPinTap: { showPinAskMore = true },
            onLongPressDropPin: { handleDropPin(at: $0) },
            routeStops: routePreviewActive ? (appState.discoveryRoute?.stops ?? []) : [],
            highlightedRouteStopIndex: routePreviewActive ? routePreviewIndex : nil,
            routeCircle: routePreviewActive
                ? appState.discoveryRoute.map { (center: $0.center, radius: $0.radiusMeters) }
                : nil,
            routeToken: routeToken,
            onSelectRouteStop: { routePreviewIndex = $0 }
        )
        .ignoresSafeArea(.all)
        // Subtle white scrim — mutes the Apple basemap so the archetype pins
        // and pills read as the foreground. Non-interactive so it never eats
        // map gestures.
        .overlay(Color.white.opacity(0.20).allowsHitTesting(false).ignoresSafeArea(.all))
        .simultaneousGesture(TapGesture().onEnded {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        })
        .modifier(mapReactiveModifier)
    }

    /// Per-frame camera handler. Only the cheap search-here pill visibility,
    /// computed straight from the live camera region. We deliberately do NOT
    /// write `region` state here — that feedback loop rebuilt every annotation
    /// each frame and was the real source of pan lag. Heavy state (region) syncs
    /// once at gesture end. (Also do NOT dismiss the keyboard here — this fires
    /// on programmatic recenters too and was stealing search focus.)
    private func handleCameraChangeLive(_ liveRegion: MKCoordinateRegion) {
        updateSearchHereVisibility(liveRegion: liveRegion)
    }

    /// Gesture-end camera handler: the heavy state sync.
    ///
    /// MapKit reports `regionDidChangeAnimated` for far more than user gestures:
    /// the search surface animating in, the layers panel auto-closing, the
    /// keyboard, a sheet dismissing, and MapKit's own callout auto-pan all
    /// resize or shift the map frame. Each of those used to run this entire load
    /// chain — canon, places, lore, base layer — with the user's hands off the
    /// phone, which is what made the map appear to re-pick itself while
    /// stationary.
    ///
    /// The gate is on the region DELTA, not on trying to identify the source.
    /// Gesture-recogniser state is unreliable here: it misses momentum and
    /// inertial settles, so classifying by cause would drop real pans. A
    /// layout-induced change is by definition a small delta, so measuring the
    /// delta catches it without needing to know why it happened.
    private func handleCameraChangeEnd(_ endRegion: MKCoordinateRegion) {
        // `region` is the SwiftUI mirror of the real camera and must stay
        // truthful even when we skip the loads, or overlays drift out of sync.
        region = endRegion

        if let last = lastSettledRegion {
            let dLat = (endRegion.center.latitude - last.center.latitude) * 111_000
            let dLng = (endRegion.center.longitude - last.center.longitude) * 85_000
            let drift = (dLat * dLat + dLng * dLng).squareRoot()
            let spanChange = last.span.latitudeDelta > 0
                ? abs(endRegion.span.latitudeDelta - last.span.latitudeDelta) / last.span.latitudeDelta
                : 1.0
            // 120m sits well under the base layer's own 600m `mapRefreshMeters`,
            // so a genuine small pan still reaches the loads it needs.
            if drift < Self.settleDriftMeters && spanChange < Self.settleSpanTolerance { return }
        }
        lastSettledRegion = endRegion

        loadCommunityPosts()
        loadDensityGrid()
        Task {
            await loadKitCanon()
            await loadLensLorePicks()
            await loadStoryPeek()
            await loadAreaBrief()
        }
        Task { await loadPlaces(near: endRegion.center) }
        reloadBaseLayerIfDrifted()
        if vm.showWikipedia || vm.showLoreEvents || vm.showGhosts || vm.showPlaques || vm.showResidentAdvisor {
            Task { await vm.loadLoreItems(near: endRegion.center, span: endRegion.span) }
        }
        // First time the user pinches into the tactical register, Kit mentions
        // the archive is here. One-time, locked copy.
        if !kitHasCrossedThreshold && endRegion.span.latitudeDelta < 0.012 {
            kitHasCrossedThreshold = true
            showKitBubble("The archive's here if you want it.", duration: 5.0)
        }
        // Occasional idle commentary as the user pans around.
        maybeShowIdleBubble()
    }

    /// Fetch the named-area layer (parks + cemeteries) near a coordinate and
    /// swap it in. The seed set is tiny and citywide, so a single wide-radius
    /// fetch covers the viewport; PlacesService caches by tile so pan-backs are
    /// instant. A superseded task is guarded so a stale fetch can't win a race.
    /// Single-structure landmarks have no map layer, so they are dropped here
    /// rather than fetched and then filtered at render time.
    private func loadPlaces(near center: CLLocationCoordinate2D) async {
        guard vm.showPlaces else { places = []; return }
        let fetched = await PlacesService.shared.fetchPlaces(
            near: (lat: center.latitude, lng: center.longitude)
        )
        if Task.isCancelled { return }
        places = fetched.filter { $0.kind != .landmark }
    }

    /// All the data-reactive `.onChange` listeners for the map, bundled into a
    /// single modifier. Extracted from `mapLayerView` so the Map's modifier
    /// chain stays short enough for the SwiftUI type-checker.
    private var mapReactiveModifier: some ViewModifier {
        MapReactiveModifier(
            spanDelta: region.span.latitudeDelta,
            buildingsCount: vm.buildings.count,
            searchResultsCount: vm.searchResults.count,
            loreEventsCount: vm.loreEvents.count,
            activeLoreCategories: vm.activeLoreCategories,
            passportRefreshTrigger: appState.passportRefreshTrigger,
            currentUserId: appState.currentUser?.id,
            showWishlist: showWishlist,
            activeEras: vm.activeEras,
            buildingSelected: vm.selectedBuilding == nil,
            layerSearchKey: vm.layerSearchSignature,
            // Lore no longer clusters by zoom (MapDeclutter does, across all
            // layers), so a span change only touches the building tiers.
            onSpanChange: { recomputeMapItems(force: false) },
            onBuildingsChange: { recomputeMapItems() },
            onSearchResultsChange: {
                recomputeMapItems()
                let bins = vm.searchResults.map(\.bin)
                photoFetchTask?.cancel()
                photoFetchTask = Task {
                    guard !bins.isEmpty else { return }
                    let fetched = await vm.batchFetchPhotos(bins: bins)
                    guard !Task.isCancelled else { return }
                    photosByBin = fetched
                }
            },
            onLoreEventsChange: { recomputeLoreMapItems() },
            onLoreCategoriesChange: { recomputeLoreMapItems() },
            onPassportRefresh: { Task { await refreshSavedBins() } },
            onUserChange: {
                // A different user has a different aesthetic vector → picks
                // re-rank. Drop the canon cache so we don't serve the prior
                // user's picks.
                Task { await KitCanonService.shared.invalidateCache(); await refreshSavedBins(); await refreshWishlist() }
            },
            onWishlistChange: { recomputeMapItems() },
            onErasChange: { loadDensityGrid(); recomputeMapItems() },
            onSelectionCleared: { Task { await refreshWishlist() } },
            onLayerSearchChange: { recomputeLoreMapItems() }
        )
    }

    /// Buildings/places farther than this from a dropped pin are too far away
    /// to be "the thing at this pin" — treating them as the anchor misleads
    /// Kit into answering about the wrong structure (e.g. a pin on a skybridge
    /// or a street feature anchoring to whatever named building happens to be
    /// nearest in a sparse dataset, several buildings away).
    private static let pinAnchorMaxDistanceMeters: CLLocationDistance = 70

    /// Drop a pin at a map coordinate (fed from MapKitView's long-press, which
    /// converts the touch point precisely — no more manual screen math).
    private func handleDropPin(at coord: CLLocationCoordinate2D) {
        let lat = coord.latitude
        let lng = coord.longitude
        let radius = 0.004
        let nearbyBuildings = vm.buildings
            .filter { b in
                guard let bLat = b.latitude, let bLng = b.longitude else { return false }
                return abs(bLat - lat) < radius && abs(bLng - lng) < radius
            }
        let nearby = nearbyBuildings
            .prefix(12)
            .map { "\($0.displayName) (\($0.address ?? ""))" }
        // Nearest building anchors the pin chat + contribution — but only when
        // it's genuinely close. From the already-loaded set pick the single
        // closest by true geographic distance, then gate it by distance so a
        // building several blocks away can't hijack the chat (see
        // pinAnchorMaxDistanceMeters).
        let pinLoc = CLLocation(latitude: lat, longitude: lng)
        let nearestLoaded = nearbyBuildings
            .compactMap { b -> (Building, CLLocationDistance)? in
                guard let bLat = b.latitude, let bLng = b.longitude else { return nil }
                return (b, CLLocation(latitude: bLat, longitude: bLng).distance(from: pinLoc))
            }
            .min { $0.1 < $1.1 }
            .flatMap { $0.1 <= Self.pinAnchorMaxDistanceMeters ? $0.0 : nil }
        droppedPin = coord
        droppedPinNearby = Array(nearby)
        droppedPinAddress = nil
        droppedPinBuilding = nearestLoaded
        showPinAskMore = true
        Task {
            // If the pin landed outside the loaded viewport, the in-memory set is
            // empty — fall back to a one-shot nearest-building RPC so the chat is
            // still anchored. Best-effort; nil leaves the pin building-less. The
            // RPC already applies its own 150m radius, but re-check against our
            // tighter anchor threshold so the same "too far to be the subject"
            // rule applies on both paths.
            if droppedPinBuilding == nil {
                if let nearest = await vm.nearestBuilding(lat: lat, lng: lng),
                   let nLat = nearest.latitude, let nLng = nearest.longitude,
                   CLLocation(latitude: nLat, longitude: nLng).distance(from: pinLoc) <= Self.pinAnchorMaxDistanceMeters {
                    droppedPinBuilding = nearest
                }
            }
            // Parks/cemeteries/landmarks (skybridges, follies, …) from the
            // `places` layer never show up in `vm.buildings` — pull them in
            // separately so Kit knows they exist near this pin at all.
            let nearbyPlaces = await PlacesService.shared.fetchPlaces(near: (lat: lat, lng: lng), radiusMeters: 400)
            if !nearbyPlaces.isEmpty {
                let placeNames = nearbyPlaces.prefix(8).map { "\($0.name) (\($0.kind.label.capitalized))" }
                droppedPinNearby = placeNames + droppedPinNearby
            }
            let location = CLLocation(latitude: lat, longitude: lng)
            async let geocodeTask = CLGeocoder().reverseGeocodeLocation(location)
            async let landmarkTask: [MKMapItem] = {
                let req = MKLocalSearch.Request()
                req.pointOfInterestFilter = MKPointOfInterestFilter.includingAll
                req.region = MKCoordinateRegion(center: coord, latitudinalMeters: 400, longitudinalMeters: 400)
                req.resultTypes = .pointOfInterest
                return (try? await MKLocalSearch(request: req).start().mapItems) ?? []
            }()

            let (placemarks, landmarks) = await (try? geocodeTask, landmarkTask)

            // Build resolved address — prefer named place (park, landmark) over street address
            if let p = placemarks?.first {
                let placeName = p.name
                let streetParts = [p.subThoroughfare, p.thoroughfare].compactMap { $0 }.joined(separator: " ")
                let neighborhood = p.subLocality ?? p.subAdministrativeArea
                if let name = placeName, !name.isEmpty, name != streetParts {
                    // It's a named place (park, transit hub, etc.) — use name + neighborhood
                    let suffix = neighborhood.map { ", \($0)" } ?? ""
                    droppedPinAddress = name + suffix
                } else {
                    let parts = [streetParts.isEmpty ? nil : streetParts, neighborhood].compactMap { $0 }
                    droppedPinAddress = parts.isEmpty ? nil : parts.joined(separator: ", ")
                }
            }

            // Prepend nearby landmarks to the buildings list so Grok knows what's actually here
            let landmarkNames = landmarks
                .compactMap { $0.name }
                .filter { !$0.isEmpty }
                .prefix(8)
                .map { $0 }
            if !landmarkNames.isEmpty {
                droppedPinNearby = landmarkNames + droppedPinNearby
            }
        }
    }

    // MARK: - Sub-expressions (split out to avoid type-checker timeout)

    @ViewBuilder
    private var topBarView: some View {
        // Search moved into KitSearchSheet (bottom). topBarView now carries only
        // the map's transient chrome: "search this area" and the GPS banner.

        // v1 redesign: what the map shows is four always-visible chips under
        // the search bar, not a LAYERS panel behind a button.
        mapFilterChips
            .padding(.top, 8)

        // Search Here button
        // Lens mode keeps the chrome quiet — canon refetches on pan by itself,
        // so "search this area" only earns its place once the archive is open.
        // Also offered while RESULTS are up, not only in archive mode: a
        // search is anchored to the centre it ran from, so panning away
        // silently leaves the list describing somewhere the user is no longer
        // looking. Re-running the same query at the new centre is the whole
        // point of moving the map.
        if (showArchive || hasSearchResults || areaSearchNote != nil) && (showSearchHere || vm.isLoading || areaSearchNote != nil) {
            let searchAreaBg: AnyShapeStyle = showSearchHere ? AnyShapeStyle(AppColors.accent) : AnyShapeStyle(.regularMaterial)
            Button {
                guard !vm.isLoading else { return }
                Task {
                    showSearchHere = false
                    let coord = region.center
                    // With a query active, "search this area" means RE-RUN
                    // THAT QUERY, bounded to what is on screen -- not reload
                    // the building archive, which would drop the results the
                    // user is looking at. The camera stays put.
                    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if searchAnchor != nil && !q.isEmpty {
                        runAreaSearch(query: q)
                        return
                    }
                    lastLoadCenter = coord
                    let userId = appState.currentUser?.id.uuidString
                    await vm.load(near: coord, userId: userId)
                }
            } label: {
                HStack(spacing: 6) {
                    if vm.isLoading {
                        ProgressView().scaleEffect(0.7).tint(.primary)
                        Text("SEARCHING…").font(.appMonospacedCaption(size: 12, weight: .bold))
                    } else if let note = areaSearchNote, !showSearchHere {
                        Text(note).font(.appMonospacedCaption(size: 12, weight: .bold))
                    } else {
                        Image(systemName: "magnifyingglass").font(.appCaptionSemi)
                        Text("SEARCH THIS AREA").font(.appMonospacedCaption(size: 12, weight: .bold))
                    }
                }
                .foregroundStyle(showSearchHere ? .white : .primary)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(searchAreaBg, in: Rectangle())
                .overlay(Rectangle().stroke(showSearchHere ? Color.clear : Color.primary.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(0.15), radius: 6, x: 0, y: 2)
            }
            .padding(.top, 12)
            .transition(.scale.combined(with: .opacity).animation(.spring(response: 0.3, dampingFraction: 0.7)))
        }

        // GPS / location banner
        if locationService.location == nil {
            HStack(spacing: 6) {
                Image(systemName: "location.slash").font(.appCaptionSemi)
                Text("ACQUIRING GPS…").font(.appMonospacedCaption(size: 11, weight: .bold))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.regularMaterial, in: Rectangle())
            .overlay(Rectangle().stroke(Color.primary.opacity(0.12), lineWidth: 1))
            .padding(.top, 8)
        }
    }

    /// Block-zoom threshold: span < this value = tactical register (archive
    /// view). Span > this value = strategic register (city-zoom view, Kit's
    /// constellation). NOTE: the LAYERS control is no longer gated on this —
    /// it's always available (collapsed chip) at every zoom when no search is
    /// active. This flag now only governs incidental block-only affordances.
    private var isBlockZoom: Bool { region.span.latitudeDelta < 0.012 }

    /// The Key/legend explains the ghost + default-landmark tiers, which only
    /// render once the map crosses into the tactical register. Gate it on the
    /// SAME threshold the tiers use (blockThreshold in `registerStrength`) so
    /// the Key never appears before the dots it describes, nor lingers after.
    private var isTierKeyZoom: Bool { region.span.latitudeDelta <= 0.005 }

    @ViewBuilder
    private var bottomAreaView: some View {
        let hasResults = (!vm.searchResults.isEmpty || !vm.poiOnlyItems.isEmpty || !vm.venueHits.isEmpty) && !searchText.isEmpty

        // Result cards + grounded JINK AI now live in KitSearchSheet. Here we
        // keep only the map's own layer controls. The LAYERS panel is ALWAYS
        // available (collapsed chip) at every zoom when no search is active —
        // the user can always toggle layers. The Key/legend is on-demand and
        // only appears once zoomed into the tactical register (block tier),
        // since it explains the ghost/landmark dots that only exist there.
        // Bottom inset clears the collapsed Kit sheet (~132pt peek).
        VStack(spacing: 8) {
            if !hasResults {
                // One stack, bottom up: the + / locate controls, the story
                // chips, then the STORY tab and Key. The chips used to sit at
                // a fixed offset on their own layer, so whatever stacked above
                // the controls (the collapsed STORY tab) slid under them.
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .bottom) {
                        // Legend + LAYERS share ONE leading-aligned margin, so
                        // the Key/legend always lines up with the controls'
                        // left edge and never sits flush against the screen.
                        VStack(alignment: .leading, spacing: 8) {
                            // Collapsed STORY tab, stacked above the Key.
                            if let peek = visibleStoryPeek, storyPeekCollapsed {
                                StoryPeekCard(item: peek, collapsed: $storyPeekCollapsed, onTap: {}, onDismiss: {})
                                    .fixedSize()
                                    .transition(.opacity)
                            }
                            if showArchive && vm.searchResults.isEmpty && vm.poiOnlyItems.isEmpty {
                                // Available at EVERY zoom: archetype color is the
                                // map's whole language. The TIERS half still
                                // waits for the tiers it describes.
                                MapLegend(entries: legendEntries, showsTiers: isTierKeyZoom, expanded: $legendExpanded)
                                    .frame(maxWidth: 240, alignment: .leading)
                                    .transition(.opacity)
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)

                    // Full width; carries its own 16pt inset and edge fade.
                    // 14 + the stack's 8 keeps the row where it always sat,
                    // 22pt above the controls, clear of the orb.
                    if showStoryKindChips {
                        storyKindChips
                            .padding(.bottom, 14)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    HStack {
                        layerControlsToolbar
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        // 24pt would line this column's BOTTOM EDGE up with the orb's, which
        // is not the same thing as lining it up with the orb. The controls are
        // 40pt tall and the orb's circle is 64, so matching bottom edges left
        // the row visibly low against it. The extra 12pt is half that
        // difference — it centres the 40pt row on the orb's centre instead.
        // Centres the + / locate row on the orb's centre line. The Apple logo
        // fits under it.
        .padding(.bottom, 36)
        .animation(.easeInOut(duration: 0.25), value: isTierKeyZoom)
    }


    /// Any content layer on (everything but the archive, which IS the
    /// building layer).
    private var contentLayerOn: Bool {
        vm.showWikipedia || vm.showLoreEvents || vm.showGhosts || vm.showPlaques
            || vm.showResidentAdvisor || vm.showPlaces || vm.showCommunityPosts
    }

    private var mapFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // Your own places first: what you collected, liked or want.
                mapChip("Saved", on: savedMode) { toggleSaved() }
                mapChip("Stories", on: storiesLayerOn) { setStoriesLayer(!storiesLayerOn) }
                mapChip("Spots", on: vm.showCommunityPosts) { vm.showCommunityPosts.toggle() }
                if FeatureFlags.shared.tonight {
                    mapChip("Tonight", on: vm.showResidentAdvisor) {
                        vm.showResidentAdvisor.toggle()
                        if vm.showResidentAdvisor { Task { await vm.loadLoreItems(near: region.center, span: region.span) } }
                        else { vm.raEvents = []; vm.culturalEvents = [] }
                    }
                }
                mapChip("Buildings", on: showArchive) {
                    showArchive.toggle()
                    if showArchive { MapFunnel.log("archive_layer_on") }
                    loadDensityGrid()
                    recomputeMapItems()
                }
                // A Jink route: pick a mood on the wheel, tap the orb, get a
                // few story stops nearby. Walking it is optional.
                mapChip("Jink route", on: showWheel || wheelResult != nil) {
                    MapFunnel.log("jink_route_tapped")
                    showWheel = true
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func mapChip(_ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.appSubheadlineSemi)
                .foregroundStyle(on ? .white : AppColors.ink.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                // Selected = brand orange (one orange does all the pointing).
                .background(on ? AppColors.accent : AppColors.paper.card, in: Rectangle())
                .overlay(Rectangle().stroke(on ? Color.clear : AppColors.ink.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 1)
        }
        .buttonStyle(.plain)
    }

    /// Collected, liked and want-to-see places as pins. One pin per place;
    /// collected wins over want, want over liked.
    private var savedHits: [UnifiedHit] {
        var out: [UnifiedHit] = []
        var seen = Set<String>()
        func add(_ type: String, key: String, name: String, lat: Double?, lng: Double?,
                 photo: String?, bin: String?) {
            guard let lat, let lng, seen.insert(key).inserted else { return }
            out.append(UnifiedHit(type: type, id: "saved:\(key)", score: 0, name: name,
                                  lat: lat, lng: lng, photoUrl: photo, bin: bin))
        }
        for s in BuildingCacheService.shared.scannedBuildings {
            let bin = s.bin.replacingOccurrences(of: ".0", with: "")
            add("collected", key: "building:\(bin)", name: s.name ?? s.address ?? "Collected",
                lat: s.latitude, lng: s.longitude, photo: s.photoUrl, bin: bin)
        }
        for (type, refs) in [("want", WishlistService.shared.wishlisted), ("liked", LikesService.shared.liked)] {
            for r in refs {
                let isBuilding = r.kind == .building
                let bin = isBuilding ? r.refId.replacingOccurrences(of: ".0", with: "") : nil
                add(type, key: isBuilding ? "building:\(bin ?? "")" : "\(r.kind.rawValue):\(r.refId)",
                    name: r.title, lat: r.lat, lng: r.lng, photo: r.imageURL, bin: bin)
            }
        }
        return out
    }

    /// The liked / want-to-see row behind a saved pin ("saved:kind:refId").
    private func savedRef(forHitID id: String) -> SavedRef? {
        let key = id.replacingOccurrences(of: "saved:", with: "")
        return (WishlistService.shared.wishlisted + LikesService.shared.liked)
            .first { "\($0.kind.rawValue):\($0.refId)" == key }
    }

    /// Saved on: hide the other layers (remembering them) and fit the map to
    /// your places. Off: put the layers back as they were.
    private func toggleSaved() {
        selectedSearchHitID = nil
        if savedMode {
            savedMode = false
            if let prev = layersBeforeSaved {
                setStoriesLayer(prev.stories)
                vm.showCommunityPosts = prev.spots
                vm.showResidentAdvisor = prev.tonight
                showArchive = prev.archive
                loadDensityGrid()
                recomputeMapItems()
            }
            layersBeforeSaved = nil
            return
        }
        MapFunnel.log("saved_chip_on")
        layersBeforeSaved = (storiesLayerOn, vm.showCommunityPosts, vm.showResidentAdvisor, showArchive)
        setStoriesLayer(false)
        vm.showCommunityPosts = false
        vm.showResidentAdvisor = false
        showArchive = false
        recomputeMapItems()
        savedMode = true
        let coords = savedHits.compactMap(\.coordinate)
        guard let first = coords.first else { return }
        var minLat = first.latitude, maxLat = first.latitude
        var minLng = first.longitude, maxLng = first.longitude
        for c in coords {
            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
            minLng = min(minLng, c.longitude); maxLng = max(maxLng, c.longitude)
        }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLng + maxLng) / 2)
        // Room for the chips above and the controls below.
        let span = MKCoordinateSpan(latitudeDelta: max(0.006, (maxLat - minLat) * 1.6),
                                    longitudeDelta: max(0.006, (maxLng - minLng) * 1.4))
        recenter(to: center, span: span)
    }

    /// The Stories chip: every layer that is a story about a place.
    private var storiesLayerOn: Bool {
        storiesChipOn || vm.showLoreEvents || vm.showWikipedia || vm.showGhosts || vm.showPlaques || vm.showPlaces
    }

    // MARK: Story kind chips

    private var storyHidden: Set<String> {
        Set(storyHiddenRaw.split(separator: ",").map(String.init))
    }

    private var showStoryKindChips: Bool {
        storiesLayerOn && !savedMode && !hasSearchResults && !routePreviewActive
            && !vm.searchEditing && vm.selectedBuilding == nil
    }

    /// One chip per kind of story. Lore categories come from the lore loaded
    /// here (plus any the user hid, so they can be switched back on); the
    /// sources are always offered.
    private struct StoryKindChip: Identifiable {
        let key: String
        let label: String
        var id: String { key }
    }

    private var storyKinds: [StoryKindChip] {
        let hidden = storyHidden
        let present = Set(vm.loreEvents.map(\.category))
        let cats = LoreEvent.Category.allCases.filter {
            present.contains($0) || hidden.contains("lore:\($0.rawValue)")
        }
        let lore = cats.map { StoryKindChip(key: "lore:\($0.rawValue)", label: $0.label) }
        let sources = [StoryKindChip(key: "lost", label: "Lost"),
                       StoryKindChip(key: "wiki", label: "Wikipedia"),
                       StoryKindChip(key: "plaques", label: "Plaques"),
                       StoryKindChip(key: "places", label: "Parks")]
        return lore + sources
    }

    private var storyKindChips: some View {
        let hidden = storyHidden
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(storyKinds) { kind in
                    mapChip(kind.label, on: !hidden.contains(kind.key)) { toggleStoryKind(kind.key) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .mask(chipStripFade)
    }

    private func toggleStoryKind(_ key: String) {
        var hidden = storyHidden
        let turningOn = hidden.contains(key)
        if turningOn { hidden.remove(key) } else { hidden.insert(key) }
        storyHiddenRaw = hidden.sorted().joined(separator: ",")
        MapFunnel.log(turningOn ? "story_kind_on" : "story_kind_off")
        switch key {
        case "wiki":
            vm.showWikipedia = turningOn
            if !turningOn { vm.loreItems = [] }
        case "lost":
            vm.showGhosts = turningOn
            if !turningOn { vm.ghostLoreEvents = [] }
        case "plaques":
            vm.showPlaques = turningOn
            if !turningOn { vm.plaques = [] }
        case "places":
            vm.showPlaces = turningOn
            if turningOn { Task { await loadPlaces(near: region.center) } } else { places = [] }
        default:
            let cats = Set(LoreEvent.Category.allCases.filter { !hidden.contains("lore:\($0.rawValue)") })
            vm.activeLoreCategories = cats
            vm.showLoreEvents = !cats.isEmpty
        }
        if turningOn { Task { await vm.loadLoreItems(near: region.center, span: region.span) } }
        recomputeLoreMapItems()
    }

    /// Turns the five story layers on or off together, with the same load and
    /// clear each one did as its own toggle. Kinds switched off with the
    /// story chips stay off.
    private func setStoriesLayer(_ on: Bool) {
        let hidden = storyHidden
        let cats = Set(LoreEvent.Category.allCases.filter { !hidden.contains("lore:\($0.rawValue)") })
        vm.activeLoreCategories = cats
        vm.showLoreEvents = on && !cats.isEmpty
        vm.showWikipedia = on && !hidden.contains("wiki")
        vm.showGhosts = on && !hidden.contains("lost")
        vm.showPlaques = on && !hidden.contains("plaques")
        vm.showPlaces = on && !hidden.contains("places")
        // Every kind hidden: Stories still reads as on, so the chips stay up
        // and something can be switched back.
        storiesChipOn = on
        if on {
            Task { await vm.loadLoreItems(near: region.center, span: region.span) }
            Task { await loadPlaces(near: region.center) }
        } else {
            vm.loreEvents = []
            vm.loreItems = []
            vm.ghostLoreEvents = []
            vm.plaques = []
            places = []
        }
        recomputeLoreMapItems()
    }



    /// Trailing-edge fade for the horizontal chip strips. Lets chips run the
    /// full row and scroll off screen-right without a hard mid-pill clip that
    /// reads as a layout bug. Opaque through the body, feathering the last ~24pt.
    private var chipStripFade: some View {
        LinearGradient(
            stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: 0.90),
                .init(color: .clear, location: 1.0)
            ],
            startPoint: .leading, endPoint: .trailing
        )
    }

    @ViewBuilder
    private var layerControlsToolbar: some View {
        VStack(alignment: .leading, spacing: 8) {

            // The row at full size needs ~270pt and an iPhone 15 leaves it 269
            // once the orb reserve is taken, so it used to compress there and
            // every label wrapped ("LAYER / S", "FRE / E"). Labels are now
            // fixedSize, so they never wrap, and ViewThatFits falls back to the
            // compact row when the full one does not fit.
            ViewThatFits(in: .horizontal) {
                mapControlRow(compact: false)
                mapControlRow(compact: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Hard reserve for the Kit orb, which lives in a sibling overlay
            // and therefore cannot push this row out of its way.
            //
            // Shaving control widths is not a fix on its own: the LAYERS chip
            // grows by a digit when layers are active, so the row that cleared
            // the orb while idle ran under it the moment someone used it. This
            // makes the collision structurally impossible instead — 64pt of
            // orb, the ~12pt of glow buffer it keeps beyond its circle, and a
            // gap. A row that outgrows the remainder switches to its compact
            // form above rather than sliding under the orb.
            .padding(.trailing, 92)
        }
        // Horizontal margin is now owned by the shared legend+LAYERS column in
        // bottomAreaView, so the legend and this toolbar share one left edge.
    }

    /// The bottom-left map controls. `compact` tightens spacing and swaps
    /// the LAYERS word for a glyph, for widths where the full row cannot
    /// clear the Kit orb.
    @ViewBuilder
    private func mapControlRow(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            mapControlButtons(compact: compact)
        }
    }

    @ViewBuilder
    private func mapControlButtons(compact: Bool) -> some View {
        // .center (not .bottom) — LAYERS, the contribute "+", and recenter
        // are all 44pt tall now, but centering here keeps them locked
        // together even if any one control's height changes later.
        HStack(alignment: .center, spacing: compact ? 6 : 8) {
            // LAYERS button removed in the v1 redesign; the chips under the
            // search bar replace it.

            // Contribute — ALWAYS present, never gated on a layer, a mode
            // or a selection. Adding something you know is the fastest
            // action on this screen, so it sits permanently between LAYERS
            // and locate and wears the same chrome as both.
            Button {
                // Asked here, not at submit. A guest could compose a whole
                // post — photo, caption, place, lineup — and only then be
                // told "Not signed in", with the draft dying inside a sheet
                // that can't raise the auth prompt over itself.
                guard appState.requireAccount(toDo: "post what you find") else { return }
                // v1 redesign: "+" posts a spot, straight to the photo picker.
                // Events are a spot with a date (set in the composer); facts
                // and stories live under "Fix or add info" on the building.
                contributeComposeIsEvent = false
                showContributePicker = true
            } label: {
                Image(systemName: "plus")
                    .font(.appSubheadlineSemi)
                    .foregroundStyle(.primary)
                    .frame(width: compact ? 36 : 40)
                    .mapControlChrome()
            }
            .accessibilityLabel("Post a spot")

            // Location button — kept on the LEFT side so it doesn't
            // collide with the bottom-right Kit orb anchor. Sits next to
            // the layers button, and shares its shape: two map controls in
            // one row reading as a circle and a rounded rect looked like
            // two unrelated widgets that happened to land together.
            Button {
                let coord = locationService.location?.coordinate ?? CLLocationCoordinate2D(latitude: 40.7549, longitude: -73.9840)
                recenter(to: coord)
            } label: {
                Image(systemName: "location.fill")
                    .font(.appSubheadlineSemi)
                    .foregroundStyle(.primary)
                    .frame(width: compact ? 36 : 40)
                    .mapControlChrome()
            }

        }
    }


    private func openSavedConversation(forBin bin: String) {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        Task {
            if let convo = await SavedConversationBinsService.fetchMostRecent(
                forBin: bin, userId: userId
            ) {
                await MainActor.run { presentedSavedConversation = convo }
            }
        }
    }

    private func refreshSavedBins() async {
        guard let userId = appState.currentUser?.id.uuidString else {
            savedBins = []
            savedConversationBuildings = []
            return
        }
        let fresh = await SavedConversationBinsService.fetch(userId: userId)
        savedBins = fresh
        let buildings = await SavedConversationBinsService.fetchBuildings(forBins: fresh)
        savedConversationBuildings = buildings
        print("[MapView] refreshSavedBins: bins=\(fresh.count) buildings=\(buildings.count)")
        recomputeMapItems()
    }

    private func refreshWishlist() async {
        guard let userId = appState.currentUser?.id.uuidString else {
            WishlistService.shared.clear()
            wishlistBuildings = []
            return
        }
        let rows = await WishlistService.shared.loadAll(userId: userId)
        wishlistBuildings = rows.compactMap { row -> Building? in
            guard row.kind == .building, let lat = row.lat, let lng = row.lng else { return nil }
            return Building(
                bin: row.refId,
                bbl: nil,
                name: row.title,
                address: row.address,
                architect: nil,
                yearBuilt: nil,
                style: nil,
                description: nil,
                aestheticProfile: nil,
                latitude: lat,
                longitude: lng,
                materials: nil,
                use: nil,
                landmark: nil,
                historicDistrict: nil,
                borough: nil,
                primaryAesthetic: nil,
                secondaryAesthetic: nil,
                heroImageUrl: nil
            )
        }
        recomputeMapItems()
    }

    /// - Parameter force: when false (camera-driven path only) the recompute is
    ///   skipped if the zoom bucket is unchanged and the center barely moved —
    ///   the cluster result would be identical, so we avoid the dedup +
    ///   computeMapItems + 150–400-annotation re-render. Content-driven callers
    ///   (fetches, filter toggles, canon reloads) leave `force` at its default.
    private func recomputeMapItems(force: Bool = true) {
        clusterDebounceTask?.cancel()
        clusterDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000) // 100ms debounce
            guard !Task.isCancelled else { return }
            // Trivial-pan skip — see `force` above.
            let curSpan = region.span
            if !force,
               let lastCenter = lastClusteredCenter,
               clusterZoomBucket(curSpan.latitudeDelta) == clusterZoomBucket(lastClusteredSpan.latitudeDelta) {
                let cellSize = clusterZoomBucket(curSpan.latitudeDelta) / 5.5
                let dLat = abs(region.center.latitude - lastCenter.latitude)
                let dLng = abs(region.center.longitude - lastCenter.longitude)
                if dLat < cellSize && dLng < cellSize { return }
            }
            // Era filter — narrow the general building set to the selected
            // construction eras. Wishlist + saved-conversation buildings are
            // injected separately below and are exempt, so the user's own pins
            // never vanish when an era is deselected.
            // LENS vs ARCHIVE: with the archive layer off, the base building
            // set contributes nothing — the map is picks + the user's own
            // marks (wishlist, passages), injected below. Search results
            // always render regardless (an explicit query overrides the lens).
            let isSearching = !vm.searchResults.isEmpty
            let baseSource: [Building] = {
                if isSearching { return vm.searchResults }
                return showArchive ? vm.buildings : []
            }()
            let source = vm.filteredByEra(baseSource)
            // Archive heat reads the era-filtered base set BEFORE the per-cell
            // caps below; density built from the capped pins comes out flat.
            let archiveHeatOn = !isSearching && showArchive
            let grid = densityGrid
            let heat: [ArchiveHeatPoint] = !archiveHeatOn ? [] :
                (!grid.isEmpty ? grid : source.compactMap { b in
                    guard let lat = b.latitude, let lng = b.longitude else { return nil }
                    return ArchiveHeatPoint(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng), count: 1)
                })
            // Merge in canon picks AND ghosts that aren't already in the
            // source — the canon RPC and nearby_buildings query the same table
            // with different filters, so the sets can diverge. Without this,
            // canon picks/ghosts never reach the map.
            // Normalize bins for dedup — DB stores BIN as numeric so the same
            // building can surface as "12345" from one query and "12345.0"
            // from another. Without normalizing here the wishlist injection
            // would render a second pin overlapping the source default-dot.
            func cleanBin(_ s: String) -> String { s.replacingOccurrences(of: ".0", with: "") }
            let sourceBins = Set(source.map { cleanBin($0.bin) })
            // While an explicit search is active, the map shows ONLY the
            // search results — like Google Maps — so the whole city's canon
            // picks/ghosts/wishlist/saved-passage layers don't pile on top and
            // bury the actual hits (user feedback: "the pins dont really
            // work" — this was the root cause, not the pin styling).
            // Picks layer off: no injection AND no pick ranking below, or picks
            // that are also in the archive still win headliner slots and captions.
            let activePickBuildings = showPicks ? kitPickBuildings : []
            let extraPicks = isSearching ? [] :
                vm.filteredByEra(activePickBuildings.filter { !sourceBins.contains(cleanBin($0.bin)) })
            // Ghosts are archive-tier ("famous, not endorsed") — lens hides them.
            let extraGhosts = (isSearching || !showArchive) ? [] :
                vm.filteredByEra(kitGhostBuildings.filter { !sourceBins.contains(cleanBin($0.bin)) })
            // Wishlist injection — wishlisted buildings must render at every
            // zoom, even if outside the current 2km fetch. Dedup against the
            // source AND injected picks/ghosts so we don't double-insert.
            let injectedBins = sourceBins
                .union(extraPicks.map { cleanBin($0.bin) })
                .union(extraGhosts.map { cleanBin($0.bin) })
            let extraWishlist = (isSearching || !showWishlist) ? [] :
                wishlistBuildings.filter { !injectedBins.contains(cleanBin($0.bin)) }
            // Saved-conversation injection — always included so dog-ear pins
            // never flicker when the viewport shifts or the canon reloads.
            // Suppressed during search for the same reason as the layers above.
            // dedupComplexes (with savedBins in protectedBins) handles duplicates.
            // BBL-aware dedup BEFORE the name+grid dedupComplexes pass. The
            // injected canon picks/ghosts were never run through dedupTwoPass
            // (only the base layer was, at fetch), so multiple BINs sharing one
            // BBL — e.g. the three "McCarren Play Center" rows, same BBL,
            // different BIN — survived to the map as stacked duplicate pins.
            // dedupComplexes only catches them if same-name AND within ~33m, so
            // grid-boundary straddling or a slightly-different name left them
            // doubled. dedupedByLot collapses same-BBL rows the way the search
            // list already does, so map and list now agree.
            let extraSaved = isSearching ? [] : savedConversationBuildings
            let prefiltered = (source + extraPicks + extraGhosts + extraWishlist + extraSaved)
                .filter { $0.latitude != nil && $0.longitude != nil }
                .dedupedByLot()
            let span = region.span
            // Pass picks in the order KitCanonService returned them
            // (jink_score DESC) so per-cell dominant-pick selection is
            // deterministic.
            // Clean BINs so the per-cell pick/ghost contest in computeMapItems
            // matches the clean-binned `filtered` buildings (canon BINs carry a
            // ".0"; the base layer doesn't).
            let orderedPicks = activePickBuildings.map { cleanBin($0.bin) }
            let ghostBinSet = kitGhosts   // already cleaned at assignment
            // Complex dedup — collapse same-displayName buildings within ~25m
            // into the highest-priority representative (pick > ghost > other,
            // tiebroken by canon order). Stops "Court Name: Wilson Court"
            // stacking 8 identical pills at Phipps Garden Apartments, Sunnyside
            // Gardens, etc. Tap on the representative still opens that BIN's
            // detail sheet.
            let pickRankMap: [String: Int] = Dictionary(uniqueKeysWithValues:
                orderedPicks.enumerated().map { ($0.element, $0.offset) })
            let pickBins = Set(orderedPicks)
            let wishlistBinSet = WishlistService.shared.wishlistedBins
            // Saved-conversation buildings also exempt from dedup — the user
            // engaged with this specific BIN, must not be silently collapsed
            // under a same-named neighbor.
            // Pinged buildings join the protected set: collapsing one into a
            // same-named neighbour would silently answer a different question
            // than the one the ping answered.
            let protectedBins = wishlistBinSet.union(savedBins)
            let filtered = dedupComplexes(
                prefiltered,
                pickBins: pickBins,
                ghostBins: ghostBinSet,
                pickRank: pickRankMap,
                wishlistBins: protectedBins
            )
            let result = await Task.detached(priority: .userInitiated) {
                computeMapItems(
                    buildings: filtered,
                    span: span,
                    orderedPicks: orderedPicks,
                    ghostBins: ghostBinSet
                )
            }.value
            guard !Task.isCancelled else { return }
            #if DEBUG
            // Where buildings leave the map, stage by stage. Answers "am I
            // seeing everything?" with numbers instead of a guess.
            var singles = 0
            for item in result.items { if case .single = item { singles += 1 } }
            var injected: Int = source.count + extraPicks.count + extraGhosts.count
            injected += extraWishlist.count + extraSaved.count
            let spanText: String = String(format: "%.4f", span.latitudeDelta)
            let counts: String = "base=\(baseSource.count) era=\(source.count) injected=\(injected) lot=\(prefiltered.count) complex=\(filtered.count) items=\(singles)"
            print("[MapCount] span=\(spanText) " + counts)
            #endif
            mapItems = result.items
            archiveHeatPoints = heat
            if heat.isEmpty {
                archiveHiddenPoints = []
            } else if !grid.isEmpty {
                archiveHiddenPoints = grid
            } else {
                var pinned = Set<String>()
                for item in result.items {
                    if case .single(let b) = item { pinned.insert(cleanBin(b.bin)) }
                }
                archiveHiddenPoints = source.compactMap { b in
                    guard !pinned.contains(cleanBin(b.bin)),
                          let lat = b.latitude, let lng = b.longitude else { return nil }
                    return ArchiveHeatPoint(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng), count: 1)
                }
            }
            demotedPickBins = result.demotedPickBins
            labeledBins = result.labeledBins
            lastClusteredSpan = span
            lastClusteredCenter = region.center
            // Snapshot the per-item display inputs so the annotation bodies
            // don't recompute them on every pass. registerStrength is captured
            // here (constant until the next recompute) yet still drives the
            // smooth pill→dot morph.
            let freshScanned = Set(BuildingCacheService.shared.scannedBuildings.map { $0.bin.replacingOccurrences(of: ".0", with: "") })
            scannedBins = freshScanned
            clusterRegisterStrength = registerStrength
            // Precompute per-building display meta for the MKMapView layer.
            var meta: [String: BuildingPinMeta] = [:]
            for item in result.items {
                guard case .single(let b) = item else { continue }
                let clean = b.bin.replacingOccurrences(of: ".0", with: "")
                let hasMemory = savedBins.contains(b.bin) || savedBins.contains(clean)
                meta[clean] = BuildingPinMeta(
                    role: kitRole(for: b.bin),
                    isScanned: freshScanned.contains(b.bin) || freshScanned.contains(clean),
                    hasMemory: hasMemory,
                    labelAllowed: registerStrength > 0.0 || result.labeledBins.contains(b.bin),
                    anomalyBand: AnomalyBandService.shared.band(for: clean)
                )
            }
            buildingMeta = meta

            // Anomaly bands for whatever is now on screen. Deliberately AFTER
            // the meta assignment above: the map must render immediately from
            // whatever is already cached, and the ebb appears on the next
            // recompute for anything newly fetched. A decoration must never
            // sit on the map's critical path.
            let visibleBins = meta.keys.map { $0 }
            anomalyFoldTask?.cancel()
            anomalyFoldTask = Task { @MainActor in
                await AnomalyBandService.shared.load(bins: visibleBins)
                guard !Task.isCancelled else { return }
                // Fold the newly-arrived bands in without a full recompute.
                // `band(for:)` returns nil for anything that isn't "high", so
                // this touches ~4.3% of pins instead of all of them — which is
                // what keeps the Equatable early-out in the annotation diff
                // doing its job.
                var updated = buildingMeta
                var changed = false
                for (bin, var m) in updated {
                    let band = AnomalyBandService.shared.band(for: bin)
                    if m.anomalyBand != band {
                        m.anomalyBand = band
                        updated[bin] = m
                        changed = true
                    }
                }
                if changed { buildingMeta = updated }
            }
            legendEntries = Self.deriveLegendEntries(from: result.items)
            // Pin-set impression logging lives in MapKitView.schedulePinSetLog,
            // against the annotations MapKit actually ended up with rather than
            // the items proposed here.
        }
    }

    /// Collapse map items into one row per archetype color. Computed off the
    /// render path (only when mapItems changes) so the legend never loops over
    /// every item during a body pass.
    private static func deriveLegendEntries(from items: [MapItem]) -> [(name: String, color: Color)] {
        var colorToName: [String: (name: String, color: Color)] = [:]
        func record(_ rawName: String?) {
            guard let raw = rawName, !raw.isEmpty else { return }
            let color = archetypeColor(for: raw)
            let hexKey = color.description
            if colorToName[hexKey] == nil {
                colorToName[hexKey] = (name: canonicalArchetypeName(for: raw), color: color)
            }
        }
        for item in items {
            switch item {
            case .single(let b): record(b.primaryAesthetic ?? b.style)
            case .cluster(_, _, let dominant): record(dominant)
            }
        }
        return colorToName.values.sorted { $0.name < $1.name }.map { ($0.name, $0.color) }
    }

    private func recomputeLoreMapItems() {
        loreClusterDebounceTask?.cancel()
        loreClusterDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            let events = vm.filteredLoreEvents
            let items = await Task.detached(priority: .userInitiated) {
                computeLoreMapItems(events: events)
            }.value
            guard !Task.isCancelled else { return }
            loreMapItems = items
        }
    }

    /// Auto-reload the building base layer (nearby_buildings) when the map
    /// center has drifted far enough from the last load. The canon layer already
    /// refetches on pan; without this the 150–400 background buildings stayed
    /// anchored to the launch location, leaving big empty swaths anywhere the
    /// user panned. Debounced by distance and gated so it never clobbers an
    /// active search or stacks overlapping fetches.
    private func reloadBaseLayerIfDrifted() {
        // Base data keeps loading even in lens mode — it feeds search,
        // dropped-pin anchoring, and detail sheets. Only rendering is gated.
        //
        // Deliberately NOT gated on `vm.isLoading`: bailing out mid-flight meant
        // a pan during a load was simply dropped, and if the user then stopped
        // panning nothing ever re-fetched, leaving the new viewport empty.
        // Supersession is handled properly now — `baseLoadTask.cancel()` plus
        // the cancellation check in `load` — so starting a newer load is safe.
        guard vm.searchResults.isEmpty else { return }
        let center = region.center
        // No centre-drift gate here any more. It ran BEFORE the box test and
        // returned early whenever the centre had moved less than 600m — so a
        // pan that exposed a new strip of map at the edge was suppressed, and
        // that strip stayed empty until the user moved far enough to trip the
        // distance threshold. The snapped box below is the authoritative test:
        // it changes exactly when the covered rectangle changes, which is the
        // only thing that actually decides whether a refetch is needed.

        // Snap the viewport rectangle OUTWARD onto a fixed ~1.1km grid.
        //
        // This is the fix for "a slight move refetches the entire map", and it
        // snaps the BOX rather than the centre. Snapping a centre and then
        // fetching a radius around it can leave part of the viewport outside
        // what was fetched; expanding the box out to the enclosing grid lines
        // cannot, because the result always contains the screen.
        //
        // A small pan resolves to the same snapped box, so the same fetch is
        // reused and the constellation simply does not move.
        let snapDeg = 0.01   // ~1.1km
        let marginLat = region.span.latitudeDelta * 0.075
        let marginLng = region.span.longitudeDelta * 0.075
        let rawMinLat = region.center.latitude - region.span.latitudeDelta / 2 - marginLat
        let rawMaxLat = region.center.latitude + region.span.latitudeDelta / 2 + marginLat
        let rawMinLng = region.center.longitude - region.span.longitudeDelta / 2 - marginLng
        let rawMaxLng = region.center.longitude + region.span.longitudeDelta / 2 + marginLng
        let box = ExploreViewModel.BoundingBox(
            minLat: (rawMinLat / snapDeg).rounded(.down) * snapDeg,
            minLng: (rawMinLng / snapDeg).rounded(.down) * snapDeg,
            maxLat: (rawMaxLat / snapDeg).rounded(.up) * snapDeg,
            maxLng: (rawMaxLng / snapDeg).rounded(.up) * snapDeg
        )
        if lastSnappedBox == box { return }
        lastSnappedBox = box

        // Committed only once a load actually assigns rows — see below.
        let previousLoadCenter = lastLoadCenter
        let previousLoadSpan = lastLoadSpan
        lastLoadCenter = center
        lastLoadSpan = region.span.latitudeDelta
        withAnimation { showSearchHere = false }
        let userId = appState.currentUser?.id.uuidString
        baseLoadTask?.cancel()
        baseLoadTask = Task {
            let loaded = await vm.load(
                near: region.center, userId: userId, box: box
            )
            guard !Task.isCancelled else { return }
            guard loaded else {
                // The fetch failed. Restoring the previous center means the next
                // camera-end retries this area; leaving it set would mark the
                // viewport as loaded and strand it empty until the user panned
                // a further 600m.
                lastLoadCenter = previousLoadCenter
                lastLoadSpan = previousLoadSpan
                return
            }
            recomputeMapItems()
        }
    }

    /// Fetch the archive density grid for the viewport. Cell size follows the
    /// zoom (power-of-two steps of 0.001 degrees, ~1/50 of the span) and the
    /// box is padded and snapped to that cell, so small pans reuse the result.
    private func loadDensityGrid() {
        guard showArchive else {
            densityGridTask?.cancel()
            densityGrid = []
            densityGridKey = nil
            return
        }
        let span = region.span
        let steps = max(1.0, span.latitudeDelta / 50.0 / 0.001)
        let cellDeg = 0.001 * pow(2.0, log2(steps).rounded(.up))
        let snap = cellDeg * 8
        func down(_ v: Double) -> Double { (v / snap).rounded(.down) * snap }
        func up(_ v: Double) -> Double { (v / snap).rounded(.up) * snap }
        let box = ExploreViewModel.BoundingBox(
            minLat: down(region.center.latitude - span.latitudeDelta * 0.75),
            minLng: down(region.center.longitude - span.longitudeDelta * 0.75),
            maxLat: up(region.center.latitude + span.latitudeDelta * 0.75),
            maxLng: up(region.center.longitude + span.longitudeDelta * 0.75)
        )
        let eras = vm.activeEras.map(\.rawValue).sorted().joined(separator: ",")
        let key = "\(box.minLat),\(box.minLng),\(box.maxLat),\(box.maxLng),\(cellDeg),\(eras)"
        guard key != densityGridKey else { return }
        densityGridKey = key
        densityGridTask?.cancel()
        densityGridTask = Task {
            // PostgREST returns at most 1,000 rows, and a cut-off grid is an
            // arbitrary subset: whole districts vanish from the heatmap. On a
            // full page, coarsen and ask again.
            var cellSize = cellDeg
            var cells = await vm.fetchDensityGrid(box: box, cellDeg: cellSize)
            while let c = cells, c.count >= 1000, cellSize < 0.064, !Task.isCancelled {
                cellSize *= 2
                cells = await vm.fetchDensityGrid(box: box, cellDeg: cellSize)
            }
            guard !Task.isCancelled else { return }
            guard let cells else {
                // Retry on the next settle instead of pinning a failure.
                densityGridKey = nil
                return
            }
            #if DEBUG
            print("[MapCount] density cells=\(cells.count) buildings=\(cells.reduce(0) { $0 + $1.count }) cell=\(cellSize)")
            #endif
            densityGrid = cells
            recomputeMapItems()
        }
    }

    /// Half the viewport's diagonal, in metres. Both data layers size their
    /// fetch radius (canon) or test their coverage (base archive) against this.
    private static func viewportHalfDiagonalMeters(_ span: MKCoordinateSpan) -> Double {
        let latM = span.latitudeDelta * 111_000
        let lngM = span.longitudeDelta * 85_000   // ~m per deg lng at NYC lat
        return (latM * latM + lngM * lngM).squareRoot() / 2.0
    }

    /// Clear search entirely — same effect whether triggered from
    /// KitSearchSurface's own X or by tapping the orb while results are up.
    private func closeSearch() {
        searchAnchor = nil
        areaSearchNote = nil
        suppressSearchFit = false
        searchText = ""
        vm.clearSearchState()
        photosByBin = [:]
        selectedSearchHitID = nil
    }

    /// Run a unified search for the current `searchText`. Owns the Task so a
    /// fresh search cancels the prior one (see `searchTask`). On results, the
    /// `hasSearchResults` change handler shows KitSearchSurface and fits the
    /// camera to the top hits (see `fitCameraToTopSearchHits`).
    private func runSearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            vm.clearSearchState()
            return
        }
        print("[ExploreViewModel] runSearch \"\(query)\"")
        vm.recordRecentSearch(query)
        searchTask?.cancel()
        // Anchor drift detection to where this search ran, so panning or
        // zooming away raises "SEARCH THIS AREA".
        searchAnchor = region
        suppressSearchFit = false
        areaSearchNote = nil
        searchTask = Task {
            vm.searchSuggestions = []
            vm.suggestedCompletions = []
            await vm.search(query: query, center: region.center)
        }
    }

    /// Programmatically move the map. Updates both the camera (what the Map
    /// actually renders) and `region` (the value the fetch/cull/zoom logic
    /// reads), keeping them in sync. Use this for every non-gesture move —
    /// search recenter, tap-to-zoom, focus building, GPS recenter.
    private func recenter(to center: CLLocationCoordinate2D, span: MKCoordinateSpan? = nil, animated: Bool = true) {
        let newSpan = span ?? region.span
        region = MKCoordinateRegion(center: center, span: newSpan)
        // Tell MapKitView to move its camera to `region`. Bumping the token
        // (rather than relying on region equality) guarantees the move fires
        // even for back-to-back recenters to nearby points.
        animateRecenter = animated
        programmaticMoveToken += 1
    }

    /// "Search this area": re-run the current query bounded to the visible
    /// viewport, keeping the camera where the user put it.
    private func runAreaSearch(query: String) {
        let area = region
        searchAnchor = area
        suppressSearchFit = true
        areaSearchNote = nil
        // Half the viewport diagonal covers the corners; the floor keeps a
        // street-level zoom from asking for a 90m circle.
        let radius = min(max(Self.viewportHalfDiagonalMeters(area.span), 350), 12_000)
        searchTask?.cancel()
        searchTask = Task {
            await vm.search(query: query, center: area.center, areaRadiusMeters: radius)
            guard !Task.isCancelled else { return }
            if !hasSearchResults {
                withAnimation { areaSearchNote = "NOTHING HERE FOR “\(query.uppercased())”" }
            }
        }
    }

    private func updateSearchHereVisibility(liveRegion: MKCoordinateRegion? = nil) {
        let live = liveRegion ?? region
        // While a search is up, staleness is measured against the viewport
        // the search ran in, and a ZOOM counts as much as a pan: zooming out
        // from Midtown to the whole island is a new question, like in Maps.
        if let anchor = searchAnchor, hasSearchResults || areaSearchNote != nil {
            let a = CLLocation(latitude: anchor.center.latitude, longitude: anchor.center.longitude)
            let b = CLLocation(latitude: live.center.latitude, longitude: live.center.longitude)
            let viewport = Self.viewportHalfDiagonalMeters(anchor.span)
            let panned = b.distance(from: a) > max(250, viewport * 0.35)
            let ratio = live.span.latitudeDelta / max(anchor.span.latitudeDelta, 1e-6)
            let zoomed = ratio > 1.6 || ratio < 0.6
            let stale = panned || zoomed
            if stale != showSearchHere { withAnimation { showSearchHere = stale } }
            return
        }
        guard let last = lastLoadCenter else { return }
        let centerCoord = live.center
        let current = CLLocation(latitude: centerCoord.latitude, longitude: centerCoord.longitude)
        let loaded = CLLocation(latitude: last.latitude, longitude: last.longitude)
        let drifted = current.distance(from: loaded) > 300
        if drifted && !showSearchHere { withAnimation { showSearchHere = true } }
        else if !drifted && showSearchHere { withAnimation { showSearchHere = false } }
    }

    /// Display a Kit bubble for ~5s, then clear. Calls cancel any pending
    /// clear task so back-to-back bubbles don't dismiss each other early.
    /// Provisional copy throughout — final voice pass in Phase 5.
    private func showKitBubble(_ text: String, bin: String? = nil, duration: TimeInterval = 5.0, isBrief: Bool = false, persistent: Bool = false, isLensOffer: Bool = false, reply: Bool = false) {
        // v1 redesign: Kit only speaks when it is answering something (a tap,
        // a saved place nearby, a route offer for testers, a walk error).
        // Unprompted lines (lens offer, area briefs, arrival picks, zoom and
        // empty-map remarks) are off.
        guard reply else { return }
        // Never let passing commentary (idle lines, zoom crossings, brief
        // hooks) stomp a live offer — route or lens. Both stay until acted on.
        if (kitBubbleIsRoute || kitBubbleIsLensOffer) && !persistent { return }
        kitBubbleClearTask?.cancel()
        kitBubbleText = text
        kitBubbleBin = bin
        kitBubbleIsBrief = isBrief
        kitBubbleIsRoute = false
        kitBubbleIsLensOffer = isLensOffer
        lastBubbleTime = Date()
        // Persistent bubbles (the route offer) stay until acted on or
        // manually dismissed — no auto-clear.
        guard !persistent else {
            kitBubbleClearTask = nil
            return
        }
        kitBubbleClearTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            kitBubbleText = nil
            kitBubbleBin = nil
            kitBubbleIsBrief = false
            kitBubbleIsRoute = false
            kitBubbleIsLensOffer = false
        }
    }

    /// Put the standing lens invitation back on the map.
    ///
    /// Called when the map appears and when Kit's reveal card is resolved, so a
    /// "not now" costs the user this session's card and nothing else. Yields to
    /// a live route offer rather than fighting it, and never re-fires once the
    /// quiz has been played (`canOfferLens` goes false the moment it is).
    private func refreshLensOffer() {
        guard reveal.canOfferLens,
              reveal.pendingNarration == nil,   // the card is still up; let it speak first
              !kitBubbleIsRoute,
              !kitBubbleIsLensOffer else { return }
        showKitBubble(
            "Still up for showing me what you like? A minute of buildings and I'll stop guessing.",
            persistent: true,
            isLensOffer: true
        )
    }

    /// First run only: open the best building near you, so the first minute
    /// shows a building instead of an empty ask. Once anything is opened,
    /// `hasOpenedBuilding` flips and this never runs again on this install.
    private func showFirstBuildingIfNeeded(near center: CLLocationCoordinate2D) {
        guard !firstBuildingShown, !reveal.hasOpenedBuilding,
              vm.selectedBuilding == nil, focusedBuilding == nil,
              !hasSearchResults, !kitPickBuildings.isEmpty else { return }
        let origin = locationService.location
            ?? CLLocation(latitude: center.latitude, longitude: center.longitude)
        // kitPickBuildings is score-ordered: the closest of the top few is both
        // one of the best on the map and plausibly on the person's own block.
        let nearest = kitPickBuildings
            .prefix(5)
            .compactMap { b -> (Building, CLLocationDistance)? in
                guard let lat = b.latitude, let lng = b.longitude else { return nil }
                return (b, origin.distance(from: CLLocation(latitude: lat, longitude: lng)))
            }
            .min { $0.1 < $1.1 }?.0
        guard let building = nearest else { return }
        firstBuildingShown = true
        Task { @MainActor in
            // Let the pins land first so the card reads as "one of these".
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard vm.selectedBuilding == nil, !reveal.hasOpenedBuilding else { return }
            firstRunBin = building.bin
            vm.selectedBuilding = building
        }
    }

    /// The first run, shown once: five animated beats on this person's own
    /// map, a few words each. A story to tap, scanning to collect, posting a
    /// spot, a route of stories, and the orb. Nothing to read. `first_run_v2` so
    /// people who saw the old tour see this one too.
    private func startMapTourIfNeeded() {
        guard SpotlightCoachOverlay.shouldShow("first_run_v2"), mapTourBeats.isEmpty,
              vm.selectedBuilding == nil, !routePreviewActive else { return }
        let origin = locationService.location
            ?? CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)
        func dist(_ c: CLLocationCoordinate2D) -> CLLocationDistance {
            origin.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
        }
        func coord(_ b: Building) -> CLLocationCoordinate2D? {
            guard let lat = b.latitude, let lng = b.longitude else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lng)
        }
        // Only pins actually drawn right now: a pick folded into a cluster or
        // deduped away would leave the spotlight on empty street.
        let singles: [Building] = mapItems.compactMap { if case .single(let b) = $0 { return b } else { return nil } }
        let nearestBuilding = singles.compactMap { b in coord(b).map { (b, $0) } }
            .min { dist($0.1) < dist($1.1) }
        // Beat 1 points at a real story when one is on the map, else the
        // nearest building (its page opens on the story).
        let storyCoord = vm.loreEvents.map(\.coordinate).min { dist($0) < dist($1) }
            ?? nearestBuilding?.1
        guard let storyTarget = storyCoord else { return }
        let orbTint = appState.aestheticProfile?.dominant?.color ?? AppColors.accent
        let beats: [(beat: MapTourBeat, target: CLLocationCoordinate2D?)] = [
            (MapTourBeat(kind: .story, label: "TAP A STORY"), storyTarget),
            (MapTourBeat(kind: .scan, label: "SCAN IT TO COLLECT"), nearestBuilding?.1 ?? storyTarget),
            (MapTourBeat(kind: .spot, label: "+ POST A SPOT YOU KNOW"), nil),
            (MapTourBeat(kind: .route, label: "JINK ROUTE · A WALK OF STORIES"), nil),
            (MapTourBeat(kind: .orb, label: "THE ORB IS YOU", tint: orbTint), nil),
        ]
        SpotlightCoachOverlay.markSeen("first_run_v2")
        MapFunnel.log("first_run_started")
        mapTourReturnRegion = region
        mapTourBeats = beats
    }

    // MARK: - Discovery route (Kit's login offer + preview takeover)

    /// On a qualifying app-open (moved since last ping, or the ping went
    /// stale) build Kit's discovery route and offer it via the bubble.
    private func checkDiscoveryRoute() async {
        // Route offers are v1.1 (testers only).
        guard FeatureFlags.shared.walkThese else { return }
        guard !discoveryCheckRan else { return }
        guard appState.currentUser != nil else {
            print("[DiscoveryRoute] check skipped — not logged in yet")
            return
        }
        guard reveal.hasOpenedBuilding else {
            print("[DiscoveryRoute] check skipped — no building opened yet")
            return
        }
        guard let coord = locationService.location?.coordinate else {
            // GPS not fixed yet — leave the flag unset so the location
            // onChange below retries when the first real coordinate lands.
            print("[DiscoveryRoute] check skipped — no GPS fix yet")
            return
        }
        discoveryCheckRan = true
        guard DiscoveryRouteService.shared.qualifies(at: coord) else {
            // Same area, inside cooldown — but a cached route the user never
            // finished comes back instead of vanishing with the process.
            if appState.discoveryRoute == nil,
               let cached = DiscoveryRouteService.shared.loadPending() {
                print("[DiscoveryRoute] restoring cached route (\(cached.stops.count) stops)")
                appState.discoveryRoute = cached
                showKitBubble(cached.greeting, persistent: true, reply: true)
                kitBubbleIsRoute = true
            }
            return
        }
        // Record BEFORE building so a failed build doesn't retry every settle.
        DiscoveryRouteService.shared.recordPing(at: coord)

        // A new area's route replaces the old one — including an unfinished
        // walk, whose accrued XP gets banked by cancelWalk.
        if let vm = discoveryWalkVM, vm.isWalkActive {
            vm.cancelWalk(userId: appState.currentUser?.id.uuidString)
            discoveryWalkVM = nil
        }

        guard let route = await DiscoveryRouteService.shared.buildRoute(
            near: coord,
            userVector: appState.retrievalProfile?.normalizedVector
        ) else {
            print("[DiscoveryRoute] build returned nil — not enough candidates near \(coord)")
            return
        }
        print("[DiscoveryRoute] offering \(route.stops.count) stops, local=\(route.isLocal), tour=\(route.tourMinutes)min")
        appState.discoveryRoute = route
        DiscoveryRouteService.shared.savePending(route)
        showKitBubble(route.greeting, persistent: true, reply: true)
        kitBubbleIsRoute = true
        DiscoveryRouteService.shared.markOfferShown()
        MapFunnel.log("discovery_route_offered")
    }

    private func enterRoutePreview() {
        guard let route = appState.discoveryRoute else { return }
        routePreviewIndex = 0
        routeToken += 1
        kitBubbleClearTask?.cancel()
        kitBubbleText = nil
        kitBubbleIsRoute = false
        withAnimation(.spring(response: 0.35, dampingFraction: 0.88)) {
            routePreviewActive = true
        }
        fitCameraToRoute(route)
        DiscoveryRouteService.shared.markOfferConsumed()
        MapFunnel.log("discovery_route_preview_opened")
    }

    private func exitRoutePreview() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.88)) {
            routePreviewActive = false
        }
        routeToken += 1
    }

    private func fitCameraToRoute(_ route: DiscoveryRoute) {
        // Fit the dotted circle (plus padding) rather than just the pins so
        // the radius ring never clips at the edges.
        let degLat = (route.radiusMeters * 2.6) / 111_000.0
        let degLng = (route.radiusMeters * 2.6) / (111_000.0 * cos(route.center.latitude * .pi / 180))
        recenter(to: route.center, span: MKCoordinateSpan(
            latitudeDelta: max(0.004, degLat),
            longitudeDelta: max(0.004, degLng)
        ))
    }

    /// The wheel's route and Kit's offered route enter the walk the same way —
    /// there is one engine, and it already takes an arbitrary stop list.
    /// Start a route the Passport saved. Same engine as the wheel's — there is
    /// one walk, and a saved route is just a stop list that arrived earlier.
    private func consumePendingWalkRoute() {
        guard let route = appState.pendingWalkRoute else { return }
        appState.pendingWalkRoute = nil
        appState.discoveryRoute = route
        startDiscoveryWalk(route)
    }

    /// "+ ADD" on the Spots tab: open the same photo picker as the map's "+".
    private func consumeComposeSpot() {
        guard appState.requestComposeSpot else { return }
        appState.requestComposeSpot = false
        contributeComposeIsEvent = false
        showContributePicker = true
    }

    /// Handles a post tapped in the Spots tab: fly the map to it and
    /// open its detail sheet. The post may not be in the currently-loaded
    /// `communityPosts` window (the feed is global, the map view is bbox-
    /// limited), so fall back to a direct fetch by id.
    private func consumeFocusPost() {
        guard let postId = appState.focusPostId else { return }
        appState.focusPostId = nil
        if !vm.showCommunityPosts { vm.showCommunityPosts = true }
        if let post = communityPosts.first(where: { $0.id == postId }),
           let lat = post.latitude, let lng = post.longitude {
            recenter(to: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                     span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004))
            selectedPost = post
            return
        }
        Task {
            guard let post = try? await CommunityPostService.shared.fetchPost(id: postId),
                  let lat = post.latitude, let lng = post.longitude else { return }
            communityPosts.append(post)
            recenter(to: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                     span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004))
            selectedPost = post
        }
    }

    private func startDiscoveryWalk(_ route: DiscoveryRoute) {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        let walkVM = discoveryWalkVM ?? WalkViewModel(locationService: locationService)
        discoveryWalkVM = walkVM
        Task {
            if !walkVM.isWalkActive {
                await walkVM.startCustomWalk(stops: route.stops, userId: userId)
            }
            guard walkVM.isWalkActive else {
                print("[DiscoveryRoute] startCustomWalk failed: \(walkVM.errorMessage ?? "unknown")")
                routeRatings.markAbandoned()
                showKitBubble(walkVM.errorMessage ?? "Couldn't start the walk — try again.", duration: 6.0, reply: true)
                return
            }
            exitRoutePreview()
            showDiscoveryWalk = true
            MapFunnel.log("discovery_route_walk_started")
        }
    }

    /// Fetch (or reuse) Kit's area brief for the map center's ~1km cell and
    /// surface its hook as the bubble. Grounded exclusively in what's on the
    /// map: canon picks, lens lore picks, the user's own marks. Fail-silent —
    /// the service caches per cell per day and remembers failures.
    private func loadAreaBrief() async {
        let cell = KitAreaBriefService.cellKey(for: region.center)
        guard cell != lastBriefCell else { return }

        let picks = kitPickBuildings.prefix(5).map { b in
            KitAreaBriefContext.Pick(
                bin: b.bin.replacingOccurrences(of: ".0", with: ""),
                name: b.displayName,
                architect: b.architect,
                archetype: b.primaryAesthetic ?? b.style,
                kitReadLine: kitScoreComponents[b.bin]?.kitReadLine(for: b)
            )
        }
        let loreTitles = vm.lensLorePicks.map { e in
            e.status.badge.map { "\(e.title) (\($0))" } ?? e.title
        }
        // The user's own history near this viewport: passages, contributions,
        // scans, and wishlist stars within ~2km — Kit can nod at them.
        let center = region.center
        func near(_ lat: Double?, _ lng: Double?) -> Bool {
            guard let lat, let lng else { return false }
            return abs(lat - center.latitude) < 0.018 && abs(lng - center.longitude) < 0.024
        }
        var ownNames: [String] = []
        for b in savedConversationBuildings where near(b.latitude, b.longitude) {
            ownNames.append("\(b.displayName) (saved passage)")
        }
        for e in vm.lensOwnLoreEvents {
            ownNames.append("\(e.title) (their contribution)")
        }
        let scannedNear = BuildingCacheService.shared.scannedBuildings
            .filter { near($0.latitude, $0.longitude) }
            .prefix(3)
        for s in scannedNear {
            if let n = s.name ?? s.address { ownNames.append("\(n) (scanned)") }
        }
        let starredNear = wishlistBuildings
            .filter { near($0.latitude, $0.longitude) }
            .prefix(3)
        for w in starredNear {
            ownNames.append("\(w.displayName) (starred, not yet visited)")
        }
        let hasExceptionalPick = kitPickBuildings.prefix(5).contains { b in
            guard let score = kitScoreComponents[b.bin] else { return false }
            return score.merit == .high || score.surprise == .high || score.fame == .high
        }
        let context = KitAreaBriefContext(
            picks: Array(picks),
            loreTitles: loreTitles,
            ownEntryNames: ownNames,
            hasAestheticProfile: appState.aestheticProfile != nil,
            hasExceptionalPick: hasExceptionalPick
        )

        guard let brief = await KitAreaBriefService.shared.brief(for: region.center, context: context)
        else { return }
        guard !Task.isCancelled else { return }
        lastBriefCell = cell
        kitAreaBrief = brief
        // Even an exceptional find shouldn't interrupt too often — floor of
        // two minutes between area-brief callouts so panning across several
        // good blocks in a row doesn't read as chatter.
        // Raised from 2 to 5 minutes in the v1 redesign: one good callout
        // beats a stream of them.
        guard Date().timeIntervalSince(lastBubbleTime) > 300 else { return }
        // The story card already speaks for this area; don't say it twice.
        guard storyPeek == nil else { return }
        // The hook takes the bubble slot — it outranks idle flavor lines.
        showKitBubble(brief.hook, duration: 10.0, isBrief: true)
    }


    /// The featured story card / STORY tab. Sits in the map's own layer stack
    /// under the controls, so the open Key draws over it rather than under.
    /// The story to show, if nothing outranks it right now.
    private var visibleStoryPeek: StoryPeekItem? {
        guard let peek = storyPeek, !routePreviewActive, !hasSearchResults,
              kitBubbleText == nil, !vm.searchEditing,
              vm.selectedBuilding == nil, !storyPeekDismissed.contains(peek.bin) else { return nil }
        return peek
    }

    @ViewBuilder
    private var storyPeekLayer: some View {
            // Kit's bubble wins while it's up; the card comes back after.
            // Collapsed, the STORY tab lives in the Key's column instead
            // (see the legend stack), so the two never overlap.
            if let peek = visibleStoryPeek, !storyPeekCollapsed {
                StoryPeekCard(item: peek, collapsed: $storyPeekCollapsed, onTap: {
                    MapFunnel.log("story_peek_opened")
                    openBuilding(forBin: peek.bin)
                }, onDismiss: {
                    withAnimation(.easeOut(duration: 0.2)) { _ = storyPeekDismissed.insert(peek.bin) }
                })
                .padding(.horizontal, 20)
                // Just above the orb's top edge, or above the story chips
                // when they're up. The Key, when open, draws over it.
                .padding(.bottom, showStoryKindChips ? 150 : 98)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }

    /// Pick the featured story for the viewport: buildings in view nearest
    /// the centre, first one with a `building_hooks` headline wins.
    private func loadStoryPeek() async {
        let center = CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)
        var seen = Set<String>()
        let nearby = (kitPickBuildings + vm.buildings).compactMap { b -> (Building, Double)? in
            let bin = b.bin.replacingOccurrences(of: ".0", with: "")
            guard let lat = b.latitude, let lng = b.longitude, seen.insert(bin).inserted else { return nil }
            let d = center.distance(from: CLLocation(latitude: lat, longitude: lng))
            return d <= 900 ? (b, d) : nil
        }
        .sorted { $0.1 < $1.1 }
        .prefix(40)
        guard !nearby.isEmpty else {
            print("[StoryPeek] no buildings loaded within 900 m of the map centre")
            return
        }
        struct HookRow: Decodable { let bin: String; let hook: String }
        let bins = nearby.map { $0.0.bin.replacingOccurrences(of: ".0", with: "") }
        let rows: [HookRow] = (try? await SupabaseService.shared.client
            .from("building_hooks")
            .select("bin, hook")
            .in("bin", values: bins)
            .execute()
            .value) ?? []
        guard !Task.isCancelled else { return }
        var hooks: [String: String] = [:]
        for r in rows where !r.hook.isEmpty { hooks[r.bin.replacingOccurrences(of: ".0", with: "")] = r.hook }
        // No hooks here yet (the job hasn't reached this area): fall back to
        // the same first-sentence teaser the building page uses (saved Kit
        // narrative, then storytelling, then Wikipedia) for the nearest few.
        if hooks.isEmpty {
            let nearest = Dictionary(nearby.prefix(8).map {
                ($0.0.bin.replacingOccurrences(of: ".0", with: ""), $0.0)
            }, uniquingKeysWith: { a, _ in a })
            hooks = await ExploreViewModel.writeupTeasers(for: nearest)
            guard !Task.isCancelled else { return }
        }
        print("[StoryPeek] \(nearby.count) buildings in range, \(rows.count) hooks, \(hooks.count) usable")
        guard let (b, _) = nearby.first(where: {
            let bin = $0.0.bin.replacingOccurrences(of: ".0", with: "")
            return hooks[bin] != nil && !storyPeekDismissed.contains(bin)
        }), let lat = b.latitude, let lng = b.longitude else { return }
        let bin = b.bin.replacingOccurrences(of: ".0", with: "")
        // Walk time from you when we know where you are, else from the centre.
        let from = locationService.location ?? center
        let meters = from.distance(from: CLLocation(latitude: lat, longitude: lng))
        let item = StoryPeekItem(
            bin: bin,
            year: StickerRarity.year(from: b.yearBuilt),
            headline: hooks[bin] ?? "",
            place: b.address.map(StoryPeekItem.street(from:)) ?? b.displayName,
            walkMinutes: max(1, Int((meters / 80).rounded())),
            name: b.displayName,
            address: b.address,
            borough: b.borough,
            architect: b.architect,
            heroURL: b.heroImageUrl,
            lat: lat,
            lng: lng
        )
        withAnimation(.easeOut(duration: 0.25)) { storyPeek = item }
    }

    /// Open a building's detail sheet from a BIN reference (bubble/brief tap).
    private func openBuilding(forBin bin: String) {
        let clean = bin.replacingOccurrences(of: ".0", with: "")
        let all = kitPickBuildings + vm.buildings + kitGhostBuildings
        guard let b = all.first(where: { $0.bin.replacingOccurrences(of: ".0", with: "") == clean })
        else { return }
        if let lat = b.latitude, let lng = b.longitude {
            recenter(to: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                     span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004))
        }
        vm.selectedBuilding = b
    }

    /// Random idle bubble — only fires if enough time has passed since the
    /// last bubble + with a low probability per call site. Keeps Kit's
    /// commentary ephemeral and surprising rather than constant.
    private func maybeShowIdleBubble() {
        // v1 redesign: idle commentary is off. Beta users found Kit's
        // unprompted chatter cute but noisy; Kit now speaks when asked, on an
        // area brief, or when something on your list is near.
        return
        // Throttle: never more than one bubble per 3 minutes.
        //
        // Was 30s at a 40% chance, which fired on every camera settle — and
        // settles are frequent while browsing, so Kit was pointing at something
        // almost continuously. Constant nudging reads as nagging and, worse,
        // devalues the pick: if Kit always has something to say, nothing it
        // says is notable. Rarer and quieter is the whole point of the voice.
        guard Date().timeIntervalSince(lastBubbleTime) > 180 else { return }
        guard Double.random(in: 0..<1) < 0.18 else { return }
        // Kit's bubble is a pointer at a pick; with the picks layer off it
        // would point at a pin that isn't there.
        guard showPicks else { return }

        // Kit only speaks when there's a real Kit pick visible on the map.
        // The vibe-lines below are paired with that pick — tapping the bubble
        // always opens a real building, so any flavor text is grounded in
        // something the user can immediately verify rather than a vague hand-
        // wave at the surrounding blocks.
        // Skip anything the user already engaged with — wishlisted or
        // conversation-saved. Kit nudges toward the new, not what's already
        // on the user's radar.
        let engagedBins = WishlistService.shared.wishlistedBins.union(savedBins)
        let visiblePicks = vm.buildings.filter { b in
            guard kitPicks.contains(b.bin), b.displayName.count > 0 else { return false }
            let clean = b.bin.replacingOccurrences(of: ".0", with: "")
            return !engagedBins.contains(b.bin) && !engagedBins.contains(clean)
        }
        guard let pick = visiblePicks.randomElement() else { return }

        // If the user is actually standing in a known snark zone, Kit gets
        // ~40% chance to riff about the neighborhood instead of the pick. The
        // bubble still resolves to a real visible pick on tap, so any vibe
        // line is grounded by a tangible next step.
        if let userCoord = locationService.location?.coordinate,
           let hood = KitNeighborhoodSnark.neighborhood(at: userCoord),
           Double.random(in: 0..<1) < 0.4,
           let line = hood.lines.randomElement() {
            showKitBubble(line, bin: pick.bin)
            return
        }

        let line = KitBubbleCopy.lineForPick(pick)
        showKitBubble(line, bin: pick.bin)
    }

    /// Fetch Kit's canon picks + ghosts for the current viewport. Centered on
    /// `region.center` (the map's visible center, not the user's GPS) with a
    /// radius derived from the viewport's half-diagonal. This stops canon
    /// picks from another neighborhood leaking onto a viewport where the user
    /// has panned far from their GPS — e.g. user in Sunnyside seeing Manhattan
    /// picks across the river because of a fixed 4 km GPS-centered radius.
    /// Debounced via `kitCanonCenter` + `mapRefreshMeters` so small pans don't
    /// thrash the RPC, and by `kitCanonSpan` so a zoom always refetches.
    private func loadKitCanon() async {
        // Cancel any in-flight canon fetch. Without this, a slow fetch from a
        // prior viewport can land AFTER a fresh one and overwrite the picks
        // visible now — same root cause as the community-posts task above.
        kitCanonTask?.cancel()
        let task = Task { @MainActor in await self.loadKitCanonInner() }
        kitCanonTask = task
        _ = await task.value
    }

    private func loadKitCanonInner() async {
        let center = region.center
        let span = region.span
        if let last = kitCanonCenter {
            let dx = (center.latitude - last.latitude) * 111_000  // m per deg lat
            let dy = (center.longitude - last.longitude) * 85_000 // ~m per deg lng at NYC lat
            let distance = (dx * dx + dy * dy).squareRoot()
            // Same threshold as the base archive (`mapRefreshMeters`) so both
            // layers refresh on the same pan — two different thresholds meant a
            // mid-length pan swapped the picks but not the archive under them.
            // A zoom change refetches regardless of drift: the radius below is
            // span-derived, so the loaded canon no longer covers the viewport.
            let sameZoom = kitCanonSpan.map { abs($0 - span.latitudeDelta) < 0.0005 } ?? false
            if distance < mapRefreshMeters && sameZoom { return }
        }

        // Radius = viewport half-diagonal, clamped to [800m, 4000m]. At a
        // typical default zoom (~5km wide viewport) this lands around 2.5 km.
        let radiusMeters = max(800, min(4000, Int(Self.viewportHalfDiagonalMeters(span))))

        // Picks are AESTHETIC-FIRST and nothing else. The RPC ranks by the
        // user's durable archetype vector via cosine distance.
        //
        // The dial deliberately does NOT reach this call. It used to: picking
        // an intent re-tinted the whole map and left it that way after the
        // sheet closed, so backing out of a question you never finished
        // silently rewrote the city behind it. The dial is a one-shot request
        // that produces a route — it is not a mode the map sits in. Intent
        // biasing still happens, scoped to the route being built, in
        // JinkWheelView.
        let userVector = appState.retrievalProfile?.normalizedVector
        guard let result = await KitCanonService.shared.fetchCanon(
            near: (lat: center.latitude, lng: center.longitude),
            radiusMeters: radiusMeters,
            limit: 500,
            userVector: userVector
        ) else {
            // RPC failed. Keep prior picks rather than blanking the map; the
            // service already logged the SQL hint.
            return
        }

        // A superseded fetch (a newer pan cancelled this task) must not land its
        // picks over the fresh viewport. `recomputeMapItems` already guards
        // cancellation downstream; guard it here too, right before we mutate the
        // pick/ghost @State, so a stale fetch can't win a race to the assignment.
        if Task.isCancelled { return }

        // DETERMINISTIC REPLACE (no merge-and-prune). Every settled fetch sets
        // the pick/ghost sets outright from the fresh RPC result, so the same
        // viewport always renders the same constellation. The old merge kept
        // prior picks inside a prune zone around the fetch's captured center; a
        // transitional/off-center fetch pruned them to empty and the ~400m result
        // cache then PINNED that empty answer for the cell — the reproducible
        // "picks 30 → 0 for the same area" flicker. Replacing outright trades a
        // brief repaint on a long pan for a constellation that never vanishes.
        //
        // result.buildings arrives sorted by final_jink_score DESC — preserve
        // that order in kitPickBuildings so the per-cell dominant-pick pass
        // downstream picks the strongest pick deterministically.
        //
        // BINs are normalized to CLEAN form (no ".0") at this single assignment
        // point. The canon RPC returns "1083860.0" but the base layer and
        // `mapItems` use clean "1083860"; an un-cleaned set makes kitRole's
        // membership test miss every pick, rendering picks as default dots
        // instead of pills ("HUD picks 30, zero pills"). Clean here, once.
        func clean(_ s: String) -> String { s.replacingOccurrences(of: ".0", with: "") }

        // Base pick/ghost sets straight from the RPC (aesthetic-first ranking).
        let pickBuildings = result.buildings.filter { result.picks.contains($0.bin) }
        let ghostBuildings = result.buildings.filter { result.ghosts.contains($0.bin) }
        let pickBins = Set(pickBuildings.map { clean($0.bin) })
        let ghostBins = Set(ghostBuildings.map { clean($0.bin) })

        // The mood pass used to happen HERE, in MoodReranker.swift — a second
        // complete ranking model in the binary, with its own per-mood weights,
        // archetype boosts and use boosts, running on the raw score components
        // the RPC handed back. It now runs inside kit_canon_near from the
        // server-owned `kit_mood_weights` table, so `result.picks` already
        // reflects the active mood and there is nothing to re-elect here.

        // Wrap the swap in a short crossfade so the constellation eases in.
        withAnimation(.easeOut(duration: 0.25)) {
            kitPicks = pickBins
            kitGhosts = ghostBins
            kitPickBuildings = pickBuildings
            kitGhostBuildings = ghostBuildings
        }
        // Components live outside the animation — they're metadata, not
        // visual state, and animating a dictionary swap has no effect.
        kitScoreComponents = result.components

        kitCanonCenter = center
        kitCanonSpan = span.latitudeDelta
        recomputeMapItems()
        showFirstBuildingIfNeeded(near: center)

        // Warm the narratives cache for the strongest picks in this
        // canon refresh so tapping one is a cache hit instead of a cold (up
        // to 90s) Grok call. Gated by the same 800m debounce as the canon
        // fetch itself (this function only runs past it), so it can't fire a
        // prefetch storm on ordinary panning. Capped to the top jink-score
        // picks to bound concurrent Grok calls per refresh.
        Self.prefetchNarratives(for: Array(pickBuildings.prefix(6)))

        // Empty-lens fallback: in lens mode a pickless area renders a blank
        // map, which reads as "broken" unless Kit owns it in voice. Fires at
        // most once per canon refresh cell (this code only runs past the
        // 800m debounce) and respects the global bubble throttle.
        guard showPicks else { return }
        if pickBuildings.isEmpty && !showArchive && vm.searchResults.isEmpty,
           Date().timeIntervalSince(lastBubbleTime) > 30 {
            MapFunnel.log("empty_lens_shown")
            showKitBubble("Thin out here — nothing I'd vouch for yet. Tap Buildings up top, or add something you know.", duration: 7.0)
            return
        }

        // After a meaningful pan (this code only runs when the debounce
        // threshold was crossed), nudge Kit to surface one pick. Building-
        // specific, tappable. Throttle-respecting via showKitBubble's caller
        // semantics — gated to once every 20s by `lastBubbleTime`.
        let engagedBins = WishlistService.shared.wishlistedBins.union(savedBins)
        if Date().timeIntervalSince(lastBubbleTime) > 30,
           let top = result.buildings.first(where: { b in
               guard result.picks.contains(b.bin) else { return false }
               let clean = b.bin.replacingOccurrences(of: ".0", with: "")
               return !engagedBins.contains(b.bin) && !engagedBins.contains(clean)
           }),
           let name = top.name, !name.isEmpty {
            _ = name  // line built below uses displayName via helper
            let line = KitBubbleCopy.lineForArrival(top)
            showKitBubble(line, bin: top.bin, duration: 5.0)
        }
    }

    /// Fire-and-forget warm-up for freshly-loaded picks. CACHE-ONLY: it asks
    /// the backend for lore that already exists and never causes any to be
    /// generated.
    ///
    /// It used to call `BuildingNarrativeService.fetch`, which runs the full
    /// chain — roughly four billed Brave queries plus an LLM call per building.
    /// Six of those fired on every canon refresh, and the canon refreshes on
    /// pan AND zoom, for buildings the user might never tap. One tester
    /// generated 287 search requests before launch. The comment claiming an
    /// 800m debounce protected this was wrong: 800m is the canon radius clamp,
    /// not a guard against repeat fires.
    ///
    /// `LoreAPIService.fetch` is called DIRECTLY rather than going through
    /// `BuildingNarrativeService`, because that service owns the Grok fallback —
    /// routing through it would restore the same spend by another path on every
    /// cache miss, which is exactly what a prefetch must not do.
    ///
    /// The result is intentionally discarded. The value is the server-side cache
    /// read confirming warmth; the tap path re-reads it in milliseconds.
    private static func prefetchNarratives(for buildings: [Building]) {
        for building in buildings {
            Task.detached(priority: .utility) {
                _ = await LoreAPIService.fetch(bin: building.bin, generate: false)
            }
        }
    }

    private func loadCommunityPosts() {
        // Cancel any in-flight fetch from a stale viewport. Without this, a
        // slower fetch from the prior viewport can land *after* a faster fetch
        // from the current viewport and overwrite fresh data — the visible
        // bug where dots refused to leave Sunnyside.
        communityPostsTask?.cancel()
        let span = region.span
        let center = region.center
        communityPostsTask = Task { @MainActor in
            do {
                let fetched = try await CommunityPostService.shared.fetchPosts(
                    minLat: center.latitude - span.latitudeDelta / 2,
                    maxLat: center.latitude + span.latitudeDelta / 2,
                    minLng: center.longitude - span.longitudeDelta / 2,
                    maxLng: center.longitude + span.longitudeDelta / 2
                )
                // Don't assign if a newer fetch has been scheduled.
                guard !Task.isCancelled else { return }
                // Events expire off the map once their end has passed (or the
                // inferred end, for an event filed without one) —
                // nothing is deleted, so they stay in the user's Passport and
                // stay eligible for their XP. Ordinary posts never expire.
                communityPosts = fetched.filter { !$0.isPastEvent }
            } catch is CancellationError {
                // Expected when the user pans faster than the network.
            } catch let urlError as URLError where urlError.code == .cancelled {
                // Same thing one layer down: a cancelled URLSession task throws
                // URLError(-999), which is NOT a CancellationError, so the catch
                // above never saw it and every ordinary pan printed a failure.
            } catch {
                print("[MapView] Failed to load community posts: \(error)")
            }
        }
    }
}

// MARK: - Map funnel logging
// Instrumentation for the lens-by-default hypothesis ("fewer pins on launch
// = better"). Routed through PostHog for the real funnel, mirrored to os_log
// so a TestFlight session is inspectable in Console without dashboards.

enum MapFunnel {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "jink", category: "map_funnel")
    static func log(_ event: String) {
        PostHogService.shared.capture(event)
        logger.log("funnel_event=\(event, privacy: .public)")
    }
}

// MARK: - Layer Row
// Single row in the LAYERS ink card. One ink — on/off is carried by an accent
// fill vs. a hairline outline, never a per-layer color. Icon + monospaced-cased
// name keep each layer's identity.


// MARK: - Map reactive modifier

/// Bundles the map's data-reactive `.onChange` listeners. Lives in its own
/// ViewModifier so `MapView.mapLayerView`'s Map modifier chain stays short
/// enough for the SwiftUI type-checker. Each `on…` closure is the handler the
/// MapView wants to run; the keys are passed in as plain values.
private struct MapReactiveModifier: ViewModifier {
    let spanDelta: Double
    let buildingsCount: Int
    let searchResultsCount: Int
    let loreEventsCount: Int
    let activeLoreCategories: Set<LoreEvent.Category>
    let passportRefreshTrigger: Int
    let currentUserId: UUID?
    let showWishlist: Bool
    let activeEras: Set<Era>
    let buildingSelected: Bool
    /// Signature of the cross-layer search state — changes when a search lights
    /// up / narrows / clears the matched lore set, so the lore map recomputes.
    let layerSearchKey: Int

    let onSpanChange: () -> Void
    let onBuildingsChange: () -> Void
    let onSearchResultsChange: () -> Void
    let onLoreEventsChange: () -> Void
    let onLoreCategoriesChange: () -> Void
    let onPassportRefresh: () -> Void
    let onUserChange: () -> Void
    let onWishlistChange: () -> Void
    let onErasChange: () -> Void
    let onSelectionCleared: () -> Void
    let onLayerSearchChange: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: spanDelta) { _, _ in onSpanChange() }
            .onChange(of: buildingsCount) { _, _ in onBuildingsChange() }
            .onChange(of: searchResultsCount) { _, _ in onSearchResultsChange() }
            .onChange(of: loreEventsCount) { _, _ in onLoreEventsChange() }
            .onChange(of: activeLoreCategories) { _, _ in onLoreCategoriesChange() }
            .onChange(of: passportRefreshTrigger) { _, _ in onPassportRefresh() }
            .onChange(of: currentUserId) { _, _ in onUserChange() }
            .onChange(of: showWishlist) { _, _ in onWishlistChange() }
            .onChange(of: activeEras) { _, _ in onErasChange() }
            .onChange(of: buildingSelected) { _, becameNil in if becameNil { onSelectionCleared() } }
            .onChange(of: layerSearchKey) { _, _ in onLayerSearchChange() }
    }
}

// MARK: - Building callout pill

struct BuildingCallout: View {
    let building: Building
    let isSelected: Bool
    let isScanned: Bool
    /// Phase 4.2 — true if the user has saved a conversation about this
    /// building. Renders a small dog-ear corner glyph on the pin so the map
    /// reads as the user's annotated copy of the city.
    let hasMemory: Bool
    // Four tiers, each visually distinct so the user can read the editorial
    // hierarchy at a glance:
    //   .pick          — colored archetype pill with label (the headliner)
    //   .demotedPick   — archetype-tinted dot with a white ring (Kit chose it
    //                    too, just wasn't the dominant in this neighborhood)
    //   .ghost         — grey dot, no archetype color (tourists go here,
    //                    Kit doesn't endorse — fame without merit)
    //   .defaultLandmark — small archetype-tinted dot, faint (background
    //                      texture of the neighborhood)
    // registerStrength is 1.0 at city zoom and 0.0 at block zoom.
    let role: MapView.KitRole
    let registerStrength: Double
    /// At block zoom only picks within the per-cell label budget caption.
    /// Ignored at city zoom (pills always label there). Default true keeps
    /// callers that don't yet pass it unchanged.
    var labelAllowed: Bool = true
    /// "Unusual for this block" — mirrors `BuildingPinMeta.anomalyBand` on the
    /// CALayer dot tiers. Carried here too so the glow survives a role change
    /// (e.g. a glowing default/demoted pick getting promoted to a pick pill
    /// while zooming in) instead of vanishing the moment the annotation
    /// switches families. A glowing pin stays glowing regardless of tier or
    /// selection state.
    var anomalyBand: String? = nil
    /// When non-nil and `hasMemory` is true, the conversation glyph becomes
    /// its own tap target. Tapping it opens the most recent saved
    /// conversation for the building rather than the BuildingDetailSheet.
    /// Lit by a sonar ping — one of the five unscanned buildings the user
    /// just spent XP to be pointed at.
    ///
    /// Deliberately outranks every tier below it. A ping is a paid, expiring,
    /// explicitly requested answer to "where should I point the camera", and
    /// an answer the user bought must not be rendered as ambient texture
    /// because the building happens to be a default landmark.
    var isSonar: Bool = false
    var onMemoryTap: (() -> Void)? = nil

    private var isAnomalous: Bool { anomalyBand == "high" }

    private var color: Color { archetypeColor(for: building.primaryAesthetic ?? building.style) }
    private var label: String { building.mapLabel }

    /// Widest a pill label may be. Names that still overflow after
    /// `Building.mapLabel` shortens them are NOT truncated — the pill drops to
    /// its dot form instead (see `tierBody`). A truncated label costs the full
    /// pixel budget and delivers half the information; an ellipsis on the map
    /// reads as a layout bug.
    /// Pills were stretching most of the way across the map. A label is an
    /// identifier, not a headline: past roughly a dozen characters it stops
    /// being scannable and starts crowding its neighbours off the screen.
    /// `Building.mapLabel` already shortens names, and `labelMinScale` earns
    /// back a few characters, so a tighter budget drops fewer names than it
    /// looks like it should.
    private static let maxLabelWidth: CGFloat = 106

    /// How far the label may shrink to fit its pill. This is what earns back the
    /// long names, in place of a hand-maintained abbreviation table: scaling to
    /// 0.85 buys roughly five more characters and applies to every name in the
    /// database, not to the handful whose wording someone anticipated.
    /// Below this the text stops reading at pill size, so we drop it instead.
    private static let labelMinScale: CGFloat = 0.85

    /// Measured against the pill's own font (Atkinson Hyperlegible Bold 9pt,
    /// `.appNanoBold`) at its smallest permitted scale. `.frame(maxWidth:)`
    /// alone can't tell us this — SwiftUI truncates silently.
    private func labelFits(_ maxWidth: CGFloat) -> Bool {
        let font = MapLabelFont.nanoBold
        let width = (label as NSString).size(withAttributes: [.font: font]).width
        return width * Self.labelMinScale <= maxWidth
    }

    /// Caption width under the block-zoom dot form. Narrower than the pill, so
    /// a name can fit the pill and still be dropped from the caption.
    private static let maxCaptionWidth: CGFloat = 88

    /// The caption's own measured width, capped at the budget. Captions hang
    /// under a 44pt dot box; without an explicit width (and `fixedSize` on the
    /// caption) that 44pt parent squeezed them and SwiftUI truncated them
    /// ("Old To..."). `labelFits` has already guaranteed the text fits this
    /// width at `labelMinScale`.
    private var sonarLabelWidth: CGFloat {
        let w = MapPillLabel.width(of: label)
        return w * Self.labelMinScale <= Self.maxLabelWidth ? min(w, Self.maxLabelWidth) : w
    }

    private var captionWidth: CGFloat {
        let font = MapLabelFont.nanoBold
        let width = (label as NSString).size(withAttributes: [.font: font]).width
        return min(ceil(width) + 1, Self.maxCaptionWidth)
    }

    // Pick label nearly always full strength — only a tiny fade as we zoom
    // into block range where the archive's labels take over.
    private var pickOpacity: Double { 0.95 }
    private var demotedPickOpacity: Double { 0.90 }
    private var ghostOpacity: Double { 0.75 }
    // Defaults are very faint at city zoom (texture only — picks/ghosts must
    // pop against them), brighter at block zoom where individual buildings
    // need to be readable.
    private var defaultOpacity: Double { 0.30 + 0.50 * (1.0 - registerStrength) }

    private var dogEarTint: Color {
        role == .ghost ? Color.black.opacity(0.55) : color
    }

    /// How much the pill form is visually shrunk. `scaleEffect` does NOT change
    /// the measured height, so the anchor math has to know this number too —
    /// hence one definition read by both `pickCallout` and `mapCenterOffsetY`.
    private var pillScale: CGFloat { 1.0 }

    /// True when `tierBody` will render the labelled pill (nub-at-the-bottom)
    /// rather than one of the dot forms.
    private var rendersPill: Bool {
        // Sonar is checked before everything: `sonarPin` is a nub-anchored
        // pill whatever the building's own tier is, and the offset math has
        // to agree with what `body` actually draws.
        if isSonar { return true }
        if hasMemory, role != .pick, role != .wantToVisit { return false }
        switch role {
        case .searchResult: return true
        case .pick: return registerStrength > 0.4 && labelFits(Self.maxLabelWidth)
        default: return false
        }
    }

    /// Vertical `centerOffset` for an `MKAnnotationView` hosting this callout at
    /// measured height `h`. The MARK is what gets anchored, not the frame:
    ///
    ///  - pill forms put their nub tip ON the coordinate (and account for
    ///    `pillScale`, which shrinks the pill about the frame center without
    ///    shrinking the frame);
    ///  - dot/glyph forms centre the dot on the coordinate, matching the
    ///    overlay-pin convention — their captions hang below it.
    ///
    /// Before this, every dot form inherited the pill's `-h/2`, which parked a
    /// 44pt hit box entirely above the coordinate and floated the visible mark
    /// ~14pt too high.
    func mapCenterOffsetY(hostHeight h: CGFloat) -> CGFloat {
        if rendersPill { return -h * pillScale / 2 }
        // Top-aligned VStack forms: the mark sits at the top of the box, so the
        // offset only has to lift the box by the distance from the mark's centre
        // to the box centre.
        let markHalf: CGFloat
        if hasMemory, role != .pick, role != .wantToVisit {
            markHalf = 10          // memoryPin — 20pt quote glyph
        } else {
            switch role {
            case .pick:        markHalf = 13  // pickDotWithCaption — 26pt glyph
            case .wantToVisit: markHalf = 7   // wishlistStar — 14pt star
            default:           return 0       // plain dots are centred in a 44pt box
            }
        }
        return markHalf - h / 2
    }

    var body: some View {
        // A saved passage promotes any dot tier to the dedicated memory pin —
        // your own passages are among the loudest marks on the lens, not a
        // glyph on the faintest dot. Pick/wishlist keep their pill + dog-ear.
        if isSonar {
            sonarPin
        } else if hasMemory, role != .pick, role != .wantToVisit {
            memoryPin
        } else {
            tierBody
        }
    }

    @ViewBuilder
    private var tierBody: some View {
        switch role {
        case .wantToVisit:
            wishlistStar
        case .pick:
            // Flatten the pill to dot+caption as we cross from city → block.
            // The pill is the strategic-register signal; at block zoom it's
            // noisy on top of the archive. registerStrength does the linear
            // interpolation; below 0.4 we hand off to the dot form so the
            // pill doesn't visually fight with the surrounding density.
            if registerStrength > 0.4 && labelFits(Self.maxLabelWidth) {
                pickCallout.opacity(pickOpacity)
            } else {
                // Either we're at block zoom, or the name is too long to render
                // whole. Both hand off to the dot form; the dot keeps the
                // archetype color and the tap target, it just ships no text.
                pickDotWithCaption.opacity(pickOpacity)
            }
        case .demotedPick:
            demotedPickDot.opacity(demotedPickOpacity)
        case .ghost:
            ghostDot.opacity(ghostOpacity)
        case .defaultLandmark:
            defaultDot.opacity(defaultOpacity)
        case .searchResult:
            // Search hits stay a legible name+archetype pill at EVERY zoom —
            // unlike `.pick`, never flattening to a dot — so a result is
            // always visible and tappable regardless of how far out the
            // camera is, instead of vanishing into a faint dot. This is also
            // why they keep their label even when it doesn't fit: an unlabeled
            // dot is a worse answer to an explicit query than a clipped name.
            pickCallout.opacity(pickOpacity)
        }
    }

    /// Dedicated pin for buildings with a saved passage: the quote glyph IS
    /// the mark (tap → re-read the conversation), with the building name
    /// captioned at block zoom (tap caption/rest → building sheet).
    private var memoryPin: some View {
        VStack(spacing: 1) {
            DogEar(tint: color, onTap: onMemoryTap)
                .scaleEffect(isSelected ? 1.15 : 1.0)
                .animation(.easeOut(duration: 0.15), value: isSelected)
            if registerStrength < 0.4, labelAllowed, labelFits(Self.maxCaptionWidth),
               let n = building.name, !n.isEmpty, n != "0" {
                Text(building.mapLabel)
                    .font(.appNanoBold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(Self.labelMinScale)
                    .frame(width: captionWidth)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                    .fixedSize()
            }
        }
        .frame(width: 44, height: 44, alignment: .top)
        .contentShape(Rectangle())
    }

    private var wishlistStar: some View {
        // 14pt, no white outer stroke. At 22pt with a white ring the star was
        // the heaviest mark on the map, so a building the user saved outranked
        // everything Kit actually picked. Save state is personal bookkeeping; it
        // should be findable, not dominant.
        VStack(spacing: 2) {
            Image(systemName: "star.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(AppColors.accent)
                .shadow(color: .black.opacity(0.35), radius: 1.5, x: 0, y: 1)
                .overlay(alignment: .topTrailing) {
                    if hasMemory {
                        DogEar(tint: AppColors.accent, onTap: onMemoryTap)
                            .offset(x: 7, y: -7)
                    }
                }
                .scaleEffect(isSelected ? 1.15 : 1.0)
            if registerStrength < 0.4, labelFits(Self.maxCaptionWidth),
               let n = building.name, !n.isEmpty, n != "0" {
                Text(building.mapLabel)
                    .font(.appNanoBold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(Self.labelMinScale)
                    .frame(width: captionWidth)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                    .fixedSize()
            }
        }
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }

    /// Behind-the-mark bloom for `anomalyBand == "high"` buildings. Mirrors
    /// `BuildingDotAnnotationView.applyEbb` so the SwiftUI-hosted pill/dot
    /// tiers glow the same way the CALayer dot tiers do — always animating,
    /// never gated on `isSelected`, so a glowing pin never goes dark when the
    /// user taps it or zooms across a tier boundary.
    @ViewBuilder
    private func anomalyGlow(diameter: CGFloat) -> some View {
        if isAnomalous {
            AnomalyGlowView(tint: color, diameter: diameter)
        }
    }

    /// A pinged building. The pick pill's shape, so it reads as part of the
    /// same map, with two differences that are the whole point: the accent
    /// ring says the app chose this for you *now*, and the pulse says it is
    /// going to stop being true.
    ///
    /// Always labelled and never flattens to a dot at block zoom. The ping is
    /// an instruction — walk to this one — and an instruction that dissolves
    /// into texture the moment you zoom in to follow it would be useless
    /// exactly when it is being acted on.
    private var sonarPin: some View {
        VStack(spacing: 0) {
            Text(label)
                .font(.appNanoBold)
                .foregroundStyle(AppColors.ink.primary)
                .lineLimit(1)
                .minimumScaleFactor(Self.labelMinScale)
                // Always labelled, so the pill widens rather than truncating
                // a name that will not fit the usual budget.
                .frame(width: sonarLabelWidth)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(AppColors.paper.card)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.accent, lineWidth: isSelected ? 3 : 2.25)
                )
                .background(SonarPulse(tint: AppColors.accent))
                .scaleEffect(isSelected ? 1.08 : 1.0)
            Triangle().fill(AppColors.paper.card).frame(width: 8, height: 6)
        }
        .shadow(color: .black.opacity(0.25), radius: 1.5, x: 0, y: 1)
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }

    private var pickCallout: some View {
        // Scale the whole pill smoothly with registerStrength so the
        // transition into the dot form doesn't jump. At s=1 we're full size;
        // at s=0.4 we're at ~0.7 — visually noticeably shrunken, just before
        // the switch to the dot+caption form.
        let scale = pillScale
        return VStack(spacing: 0) {
            Text(label)
                .font(.appNanoBold)
                // Fixed ink, NOT `.primary`. The pill body is a fixed paper
                // white, so an adaptive text colour turns white-on-white in
                // dark mode — which is exactly what shipped.
                .foregroundStyle(AppColors.ink.primary)
                .lineLimit(1)
                .minimumScaleFactor(Self.labelMinScale)
                // Measured width, not `maxWidth`: a name that passed
                // `labelFits` (or a search result, which always carries its
                // name) widens the pill a little instead of truncating.
                .frame(width: sonarLabelWidth)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    ZStack {
                        AppColors.paper.card
                        if isScanned {
                            DiagonalHatchPattern()
                                .stroke(color.opacity(0.35), lineWidth: 1)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: 6))
                // Archetype rides the EDGE, not the fill. One material across
                // the map; hue is an accent for whoever reads the legend.
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(color, lineWidth: isSelected ? 2.5 : 1.75)
                )
                .overlay(alignment: .topTrailing) {
                    if hasMemory {
                        DogEar(tint: dogEarTint, onTap: onMemoryTap)
                            .offset(x: 8, y: -10)
                    }
                }
                .scaleEffect(isSelected ? 1.08 : 1.0)
                .background(anomalyGlow(diameter: 28))
            Triangle().fill(AppColors.paper.card).frame(width: 8, height: 6)
        }
        .scaleEffect(scale)
        .shadow(color: .black.opacity(0.25), radius: 1.5, x: 0, y: 1)
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }

    /// Block-zoom pick form: dot matching the demoted-pick visual so picks
    /// and demoted picks read as one family, plus a small caption underneath
    /// when the label budget permits. Caption gets a BIN-hashed vertical
    /// stagger so two colocated captions don't sit on top of each other.
    private var pickDotWithCaption: some View {
        // Small BIN-hashed vertical nudge so two colocated captions don't sit
        // exactly on top of each other. Kept tight (0/4/8pt) so the caption
        // still reads as belonging to its dot rather than floating away.
        let staggerY = CGFloat((abs(building.bin.hashValue) % 3)) * 4.0
        return VStack(spacing: 1) {
            BuildingGlyphView(size: 26, color: color)
                .overlay(alignment: .topTrailing) {
                    if hasMemory {
                        DogEar(tint: dogEarTint, onTap: onMemoryTap)
                            .offset(x: 8, y: -10)
                    }
                }
                .scaleEffect(isSelected ? 1.15 : 1.0)
                .background(anomalyGlow(diameter: 26))
                .animation(.easeOut(duration: 0.15), value: isSelected)
            if labelAllowed, labelFits(Self.maxCaptionWidth) {
                Text(label)
                    .font(.appNanoBold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(Self.labelMinScale)
                    .frame(width: captionWidth)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                    .fixedSize()
                    .offset(y: staggerY)
            }
        }
        .frame(width: 44, height: 44, alignment: .top)
        .contentShape(Rectangle())
    }

    // Demoted pick: Kit chose this building, but a better pick is the
    // neighborhood headliner. Visually it carries the archetype color (so
    // it reads as part of the same family as the headliner pill) and gets a
    // bold white ring so the user can tell it apart from ghosts and defaults.
    private var demotedPickDot: some View {
        BuildingGlyphView(size: 24, color: color)
            .overlay(alignment: .topTrailing) {
                if hasMemory {
                    DogEar(tint: dogEarTint, onTap: onMemoryTap)
                        .offset(x: 8, y: -10)
                }
            }
            .background(anomalyGlow(diameter: 24))
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }

    // Ghosts: dark neutral, no archetype color, slightly smaller than the
    // demoted pick. Reads as "tourists go here" rather than as a lens reading.
    // The previous `Color.secondary.opacity(0.65)` rendered nearly identical
    // to the default archetype tint in light mode — bumped to a darker grey
    // so the ghost / default distinction is legible.
    private var ghostDot: some View {
        Circle()
            .fill(Color.black.opacity(0.55))
            .frame(width: 17, height: 17)
            .overlay(Circle().stroke(.white.opacity(0.85), lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if hasMemory {
                    DogEar(tint: dogEarTint, onTap: onMemoryTap)
                        .offset(x: 8, y: -10)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }

    // Default landmark: archetype-tinted dot. Background texture vs. demoted
    // picks but still tappable — bumped to 10pt + soft archetype glow so the
    // user can actually hit it without zooming all the way in. A 44pt
    // transparent hit area wraps it so the visual size stays modest while the
    // tap target meets the iOS guideline.
    private var defaultDot: some View {
        Circle()
            .fill(color.opacity(0.85))
            .frame(width: 14, height: 14)
            .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 0.75))
            .overlay(alignment: .topTrailing) {
                if hasMemory {
                    DogEar(tint: dogEarTint, onTap: onMemoryTap)
                        .offset(x: 8, y: -10)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}

/// Radial bloom for anomalous buildings on the SwiftUI-hosted pin tiers.
/// Sits behind the mark via `.background`, `.allowsHitTesting(false)` so it
/// never steals the tap. Static on purpose: a `repeatForever` here kept the
/// render loop running for every visible anomaly pin. The bloom is a permanent
/// property of a building, so a fixed glow reads the same without the cost.
private struct AnomalyGlowView: View {
    let tint: Color
    let diameter: CGFloat

    var body: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [tint.opacity(0.55), tint.opacity(0.22), tint.opacity(0)],
                    center: .center,
                    startRadius: 0,
                    endRadius: diameter * 1.8
                )
            )
            .frame(width: diameter * 3.6, height: diameter * 3.6)
            .scaleEffect(1.0)
            .opacity(0.45)
            .allowsHitTesting(false)
    }
}

/// The expanding ring behind a pinged pin. Two rings on a staggered phase so
/// the mark reads as actively transmitting rather than merely decorated —
/// which is what distinguishes it from the anomaly bloom, a permanent property
/// of a building, at a glance.
///
/// Behind the mark via `.background` and hit-testing off, exactly like
/// `AnomalyGlowView`: a decoration must never eat the tap that opens the
/// building the user was just told to go look at.
private struct SonarPulse: View {
    let tint: Color
    @State private var animating = false

    var body: some View {
        ZStack {
            ring(delay: 0)
            ring(delay: 0.9)
        }
        .allowsHitTesting(false)
        .onAppear { animating = true }
    }

    private func ring(delay: Double) -> some View {
        Rectangle()
            .stroke(tint.opacity(0.7), lineWidth: 2)
            .frame(width: 34, height: 34)
            .scaleEffect(animating ? 2.2 : 0.5)
            .opacity(animating ? 0.0 : 0.85)
            .animation(
                .easeOut(duration: 1.8).repeatForever(autoreverses: false).delay(delay),
                value: animating
            )
    }
}

/// Phase 4.2 — folded-corner glyph that marks pins for buildings the user
/// has saved a conversation about. ~7pt; paper fill on top, tinted edge,
/// shadow casting the "lifted corner" feel. Decorative — never receives
/// taps (callers wrap in .allowsHitTesting(false)).
private struct DogEar: View {
    let tint: Color
    var onTap: (() -> Void)? = nil
    var body: some View {
        let glyph = Image(systemName: "quote.bubble.fill")
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(tint)
            .shadow(color: Color(.systemBackground), radius: 0, x: 0.8, y: 0.8)
            .shadow(color: Color(.systemBackground), radius: 0, x: -0.8, y: 0.8)
            .shadow(color: Color(.systemBackground), radius: 0, x: 0.8, y: -0.8)
            .shadow(color: Color(.systemBackground), radius: 0, x: -0.8, y: -0.8)
            .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
        if let onTap {
            Button(action: onTap) { glyph }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
        } else {
            glyph
        }
    }
}

// Triangle is defined in ExploreHelpers.swift as internal

// MARK: - Map Legend

private struct MapLegend: View {
    let entries: [(name: String, color: Color)]
    /// The ghost / landmark dot tiers only render at block zoom, so their rows
    /// only earn their place there. The archetype key is always relevant.
    var showsTiers: Bool = true
    @Binding var expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if expanded {
                VStack(alignment: .leading, spacing: 12) {
                    if showsTiers { tierSection }
                    if !entries.isEmpty {
                        if showsTiers { Divider() }
                        archetypeSection
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 8)
            }
            // Collapsed chip / toggle row
            Button(action: { withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { expanded.toggle() } }) {
                HStack(spacing: 5) {
                    Image(systemName: "circle.grid.2x2.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text("Key")
                        .font(.appMicroSemi)
                        .foregroundStyle(.primary)
                    Image(systemName: expanded ? "chevron.down" : "chevron.up")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .buttonStyle(.plain)
        }
        .background(AppColors.paper.card, in: Rectangle())
        .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.6), lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
    }

    private var tierSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("TIERS")
                .font(.appMicroSemi)
                .foregroundStyle(.secondary)
                .kerning(0.5)
            TierRow(label: "Pick", symbol: .pick)
            TierRow(label: "Notable", symbol: .demotedPick)
            TierRow(label: "Ghost", symbol: .ghost)
            TierRow(label: "Landmark", symbol: .landmark)
        }
    }

    private var archetypeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ARCHETYPES")
                .font(.appMicroSemi)
                .foregroundStyle(.secondary)
                .kerning(0.5)
            let cols = Array(entries.chunked(into: 2))
            ForEach(cols.indices, id: \.self) { i in
                HStack(spacing: 12) {
                    ForEach(cols[i], id: \.0) { name, color in
                        HStack(spacing: 5) {
                            Circle().fill(color).frame(width: 7, height: 7)
                            Text(name.replacingOccurrences(of: "_", with: " "))
                                .font(.appMicroSemi)
                                .foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}

private enum TierSymbol { case pick, demotedPick, ghost, landmark }

private struct TierRow: View {
    let label: String
    let symbol: TierSymbol

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                switch symbol {
                case .pick:
                    Capsule()
                        .fill(Color.accentColor.opacity(0.85))
                        .frame(width: 22, height: 10)
                case .demotedPick:
                    Circle()
                        .fill(Color.accentColor.opacity(0.7))
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(.white, lineWidth: 1.5))
                case .ghost:
                    Circle()
                        .fill(Color.gray.opacity(0.5))
                        .frame(width: 7, height: 7)
                case .landmark:
                    Circle()
                        .fill(Color.gray.opacity(0.25))
                        .frame(width: 5, height: 5)
                }
            }
            .frame(width: 24, alignment: .center)
            Text(label)
                .font(.appMicroSemi)
                .foregroundStyle(.primary)
        }
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0 ..< Swift.min($0 + size, count)]) }
    }
}

// MARK: - Community Post Pin

struct CommunityPostPin: View {
    let post: CommunityPost

    private var accent: Color { Self.accent(for: post) }

    /// Edge colour, and the post's colour in the map's cluster composition
    /// bar. Events are red, matching their pill.
    static func accent(for post: CommunityPost) -> Color { post.isEvent ? .red : .yellow }

    /// An event's pin: its name in white on red, the flyer beside it, so a
    /// posted event reads as an event on Spots and on Tonight alike.
    static func eventLabel(for post: CommunityPost) -> String {
        let name = post.caption.isEmpty ? (post.placeName ?? "Event") : post.caption
        return shortMapLabel(name)
    }

    var body: some View {
        if post.isEvent { eventPill } else { photoPin }
    }

    private var eventPill: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                CachedAsyncImage(url: URL(string: post.imageUrl), contentMode: .fill)
                    .frame(width: 18, height: 18)
                    .clipShape(Rectangle())
                Text(Self.eventLabel(for: post))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.leading, 3)
            .padding(.trailing, 7)
            .padding(.vertical, 3)
            .background(Color.red, in: Rectangle())
            .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 1)
            Triangle().fill(Color.red).frame(width: 8, height: 6)
        }
    }

    private var photoPin: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                CachedAsyncImage(url: URL(string: post.imageUrl), contentMode: .fill)
                    .frame(width: 28, height: 28)
                    // Out-of-reach public spots (v1.1) show as a blur.
                    .blur(radius: SpotReveal.shared.lockedIds.contains(post.id) ? 8 : 0)
                    .clipShape(Rectangle())
                    .overlay(Rectangle().stroke(accent, lineWidth: 2))
                    .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 1)
                if post.likeCount > 0 {
                    Text("\(post.likeCount)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(Color.red, in: Rectangle())
                        .offset(x: 6, y: -6)
                }
            }
            Triangle().fill(accent).frame(width: 8, height: 6)
        }
    }
}

// MARK: - Community Post Detail Sheet

struct CommunityPostDetailSheet: View {
    let post: CommunityPost

    /// Date-only events were stored at the start of their day, so printing a
    /// time for them would be inventing one.
    static func eventDateText(_ date: Date, hasTime: Bool) -> String {
        let f = DateFormatter()
        f.dateFormat = hasTime ? "EEE d MMM · h:mm a" : "EEE d MMM"
        return f.string(from: date).uppercased()
    }

    /// The end, appended to the start line. A party that runs past midnight
    /// ends on the next day, so the day is repeated only when it differs —
    /// "9:00 PM – 4:00 AM" reads wrong without the "SAT 11" on a 4am finish.
    static func eventEndText(start: Date, end: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDate(end, inSameDayAs: start)
            ? "h:mm a"
            : "EEE d MMM · h:mm a"
        return f.string(from: end).uppercased()
    }
    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService: LocationService?
    @State private var authorName: String? = nil
    /// This is already a sheet, so a profile opened from it is presented
    /// here rather than from RootView.
    @State private var profileRoute: ProfileRoute? = nil
    @State private var addingToList = false
    @State private var pendingLikerId: String? = nil
    @State private var showLikers = false
    @State private var showReportConfirm = false
    @State private var reported = false
    @State private var imageExpanded = false
    @State private var isLiked = false
    @State private var likeCount = 0
    @State private var isTogglingLike = false

    @State private var comments: [CommunityPostComment] = []
    @State private var commenterNames: [String: String] = [:]
    @State private var commentsLoaded = false
    @State private var draftComment = ""
    @State private var isPostingComment = false
    @State private var commentMentions: Set<String> = []

    private let accent = AppColors.accent

    /// "SPOT · ROOFTOP", "EVENT".
    private var kindLabel: String {
        if post.isEvent { return "Event" }
        if let label = SpotTag.label(for: post.tag) { return "Spot · \(label)" }
        return "Spot"
    }

    /// When it happens for an event; how long ago it was posted otherwise.
    private var kindTrailing: String? {
        if let startsAt = post.startsAt {
            let start = Self.eventDateText(startsAt, hasTime: post.startsAtHasTime)
            guard let endsAt = post.endsAt else { return start }
            return start + " – " + Self.eventEndText(start: startsAt, end: endsAt)
        }
        guard let date = post.createdAt else { return nil }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: date, relativeTo: Date())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {

                // ── Hero: the building sheet's full-bleed plate ─────────
                let encodedUrl = URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
                ZStack(alignment: .bottomTrailing) {
                    DossierHero(url: encodedUrl, height: 320, onTap: { imageExpanded = true })
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(.black.opacity(0.5), in: Rectangle())
                        .padding(12)
                        .allowsHitTesting(false)
                }

                VStack(alignment: .leading, spacing: DossierSheet.spacing) {

                    // ── Kind row: SPOT · tag, or EVENT with its date ─────
                    // An event leads with when it happens, not when it was
                    // filed: "posted 3 days ago" is the wrong fact to put at
                    // the top of a party.
                    DossierKindRow(label: kindLabel, color: accent, trailing: kindTrailing)

                    // ── Caption as title, place under it ─────────────────
                    DossierTitleBlock(
                        title: post.caption.isEmpty ? (post.placeName ?? "A spot") : post.caption,
                        subtitle: post.caption.isEmpty ? nil : post.placeName
                    )

                    // ── People mentioned in the caption ─────────────────
                    let mentioned = Mentions.usernames(in: post.caption)
                    if !mentioned.isEmpty {
                        FlowLayout(spacing: 8) {
                            Text("WITH")
                                .font(.appMonospacedCaption(size: 11, weight: .bold))
                                .tracking(1)
                                .foregroundStyle(AppColors.ink.tertiary)
                            ForEach(mentioned, id: \.self) { name in
                                Button {
                                    Task { await appState.open(.profile(username: name)) }
                                } label: {
                                    Text("@" + name.uppercased())
                                        .font(.appMonospacedCaption(size: 11, weight: .bold))
                                        .tracking(1)
                                        .foregroundStyle(accent)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // ── Author ───────────────────────────────────────────
                    if let authorName {
                        Button {
                            profileRoute = ProfileRoute(id: post.userId)
                        } label: {
                            Text("BY @" + authorName.uppercased())
                                .font(.appMonospacedCaption(size: 11, weight: .bold))
                                .tracking(1)
                                .foregroundStyle(AppColors.ink.primary)
                                .underline()
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens their Passport")
                    }

                    // ── Lineup ────────────────────────────────────────
                    // One artist per row, the way it was entered — a lineup
                    // reads as a bill, not as a sentence.
                    if let lineup = post.lineup, !lineup.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            DossierEyebrow(text: "Lineup", color: accent)
                            ForEach(Array(lineup.enumerated()), id: \.offset) { _, artist in
                                Text(artist)
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .dossierPlate()
                    }

                    // ── Divider ───────────────────────────────────────
                    DossierRule()

                    // ── Like / Comment count / Report row ────────────
                    HStack(spacing: 18) {
                        Button {
                            guard !isTogglingLike, let userId = appState.currentUser?.id.uuidString else { return }
                            isTogglingLike = true
                            Task {
                                if let newLiked = try? await CommunityPostService.shared.toggleLike(postId: post.id, userId: userId) {
                                    isLiked = newLiked
                                    likeCount = max(0, likeCount + (newLiked ? 1 : -1))
                                }
                                isTogglingLike = false
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isLiked ? "heart.fill" : "heart")
                                    .foregroundStyle(isLiked ? Color.red : AppColors.ink.secondary)
                                if likeCount == 0 {
                                    Text("Like")
                                        .font(.appMonospacedCaption(size: 12, weight: .semibold))
                                        .foregroundStyle(AppColors.ink.secondary)
                                }
                            }
                        }
                        .disabled(isTogglingLike)

                        // The count opens who liked it.
                        if likeCount > 0 {
                            Button { showLikers = true } label: {
                                Text("\(likeCount) \(likeCount == 1 ? "like" : "likes")")
                                    .font(.appMonospacedCaption(size: 12, weight: .semibold))
                                    .foregroundStyle(isLiked ? Color.red : AppColors.ink.secondary)
                                    .underline()
                                    .padding(.vertical, 8)
                                    .padding(.horizontal, 4)
                                    .contentShape(Rectangle())
                            }
                            .padding(.leading, -12)
                            .accessibilityLabel("\(likeCount) likes. Show who liked this.")
                        }

                        HStack(spacing: 6) {
                            Image(systemName: "text.bubble")
                                .foregroundStyle(AppColors.ink.secondary)
                            Text(comments.isEmpty ? "Comment" : "\(comments.count)")
                                .font(.appMonospacedCaption(size: 12, weight: .semibold))
                                .foregroundStyle(AppColors.ink.secondary)
                        }

                        // Add this spot to one of your lists.
                        Button { addingToList = true } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "text.badge.plus")
                                    .foregroundStyle(AppColors.ink.secondary)
                                Text("List")
                                    .font(.appMonospacedCaption(size: 12, weight: .semibold))
                                    .foregroundStyle(AppColors.ink.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Add to list")
                        .buttonStyle(.plain)

                        if post.latitude != nil, post.longitude != nil {
                            Button(action: openDirections) {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.triangle.turn.up.right.circle")
                                        .foregroundStyle(AppColors.ink.secondary)
                                    Text("Directions")
                                        .font(.appMonospacedCaption(size: 12, weight: .semibold))
                                        .foregroundStyle(AppColors.ink.secondary)
                                }
                            }
                        }

                        Spacer()

                        Button(action: { showReportConfirm = true }) {
                            Image(systemName: reported ? "flag.fill" : "flag")
                                .foregroundStyle(reported ? AppColors.ink.tertiary : Color.red.opacity(0.8))
                        }
                        .disabled(reported)
                    }
                    .confirmationDialog("Report this post?", isPresented: $showReportConfirm, titleVisibility: .visible) {
                        Button("Report as inappropriate", role: .destructive) {
                            Task {
                                try? await CommunityPostService.shared.flagPost(id: post.id)
                                reported = true
                            }
                        }
                        Button("Cancel", role: .cancel) { }
                    }

                    // ── Comments ──────────────────────────────────────
                    DossierEyebrow(text: comments.isEmpty ? "Comments" : "Comments · \(comments.count)")
                        .padding(.top, 4)

                    if commentsLoaded && comments.isEmpty {
                        Text("No comments yet. Be the first.")
                            .font(.appCaption)
                            .foregroundStyle(AppColors.ink.tertiary)
                            .padding(.vertical, 4)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(comments) { comment in
                            CommunityCommentRow(
                                comment: comment,
                                username: commenterNames[comment.userId] ?? "Explorer",
                                accent: accent,
                                // Lowercased on both sides: Swift's uuidString is
                                // uppercase and the database's is not, so the plain
                                // == never matched and the trash never showed.
                                canDelete: comment.userId.lowercased() == appState.currentUser?.id.uuidString.lowercased(),
                                onDelete: {
                                    Task {
                                        // Gone from the list only once the row is gone.
                                        if await CommunityPostService.shared.deleteComment(id: comment.id) {
                                            comments.removeAll { $0.id == comment.id }
                                        }
                                    }
                                },
                                onEdit: commentEditor(for: comment),
                                onOpenProfile: {
                                    profileRoute = ProfileRoute(id: comment.userId)
                                }
                            )
                        }
                    }

                    // ── Composer ──────────────────────────────────────
                    HStack(spacing: 10) {
                        MentionTextView(text: $draftComment, confirmed: commentMentions,
                                        placeholder: "Add a comment…")
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(AppColors.paper.inset, in: Rectangle())
                            .overlay(
                                Rectangle()
                                    .stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1)
                            )

                        Button {
                            postComment()
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(draftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? AppColors.ink.hairline : accent)
                        }
                        .disabled(draftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isPostingComment)
                    }
                    .padding(.top, 4)
                    MentionSuggestions(text: $draftComment, confirmed: $commentMentions)

                }
                .dossierSheetBody()
                .padding(.top, 16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .ignoresSafeArea(edges: .top)
        .scrollContentBackground(.hidden)
        .dossierSheetBackground()
        .sheet(isPresented: $imageExpanded) {
            let encodedUrl = URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
            ExploreFullScreenImageViewer(url: encodedUrl, onDismiss: { imageExpanded = false })
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $addingToList) {
            SaveToListSheet(item: .venue(StoredVenue(spot: post)))
                .environment(appState)
        }
        .sheet(isPresented: $showLikers, onDismiss: {
            // Open the liker's page once the sheet is fully gone.
            if let id = pendingLikerId {
                pendingLikerId = nil
                profileRoute = ProfileRoute(id: id)
            }
        }) {
            LikersView(postId: post.id, onOpenProfile: { id in
                pendingLikerId = id
                showLikers = false
            })
                .environment(appState)
                .environment(locationService)
                .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $profileRoute) { route in
            NavigationStack {
                UserProfileView(profileId: route.id)
            }
            .environment(appState)
            .environment(BuildingCacheService.shared)
            .environment(locationService)
        }
        .task {
            likeCount = post.likeCount
            if let names = try? await CommunityPostService.shared.fetchCommenterProfiles(userIds: [post.userId]) {
                authorName = names[post.userId]
            }
            if let userId = appState.currentUser?.id.uuidString {
                async let liked = CommunityPostService.shared.hasUserLiked(postId: post.id, userId: userId)
                async let count = CommunityPostService.shared.fetchLikeCount(postId: post.id)
                isLiked = (try? await liked) ?? false
                if let fresh = try? await count { likeCount = fresh }
            }
            await loadComments()
        }
    }

    private func loadComments() async {
        guard let fetched = try? await CommunityPostService.shared.fetchComments(postId: post.id) else {
            commentsLoaded = true
            return
        }
        comments = fetched
        commentsLoaded = true
        let names = (try? await CommunityPostService.shared.fetchCommenterProfiles(userIds: fetched.map { $0.userId })) ?? [:]
        commenterNames = names
    }

    /// The save action for editing a comment, only for your own.
    private func commentEditor(for comment: CommunityPostComment) -> (@MainActor (String) async -> Bool)? {
        guard comment.userId.lowercased() == appState.currentUser?.id.uuidString.lowercased() else { return nil }
        return { newBody in
            guard let updated = await CommunityPostService.shared.updateComment(id: comment.id, body: newBody) else { return false }
            if let i = comments.firstIndex(where: { $0.id == comment.id }) { comments[i] = updated }
            return true
        }
    }

    private func postComment() {
        let trimmed = draftComment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let userId = appState.currentUser?.id.uuidString, !isPostingComment else { return }
        isPostingComment = true
        draftComment = ""
        endEditingEverywhere()
        Task {
            if let comment = try? await CommunityPostService.shared.addComment(postId: post.id, userId: userId, body: trimmed) {
                comments.append(comment)
                if commenterNames[userId] == nil {
                    commenterNames[userId] = "You"
                }
            }
            isPostingComment = false
        }
    }

    private func openDirections() {
        guard let lat = post.latitude, let lng = post.longitude else { return }
        if let url = URL(string: "maps://?daddr=\(lat),\(lng)&dirflg=w") {
            UIApplication.shared.open(url)
        }
    }
}

struct CommunityCommentRow: View {
    let comment: CommunityPostComment
    let username: String
    let accent: Color
    let canDelete: Bool
    let onDelete: () -> Void
    /// Saves an edit of your own comment; true once the database took it.
    /// Nil means no editing (someone else's comment).
    var onEdit: (@MainActor (String) async -> Bool)? = nil
    /// Opens the commenter's Passport. Nil leaves the name as plain text.
    var onOpenProfile: (() -> Void)? = nil
    /// Swipe left on your own comment to show the delete button, as on
    /// Instagram. `swipe` is the live offset; `revealed` is the resting state.
    @State private var swipe: CGFloat = 0
    @State private var revealed = false
    private let deleteWidth: CGFloat = 64
    @State private var editing = false
    @State private var draft = ""
    @State private var draftMentions: Set<String> = []
    @State private var saving = false

    var body: some View {
        row
            .contentShape(Rectangle())
            .offset(x: swipe)
            // Sits behind the row at its resting frame; the row slides off it.
            .background(alignment: .trailing) {
                if canDelete { deleteButton.opacity(min(1, -swipe / deleteWidth)) }
            }
            // While open, a tap anywhere on the row closes it instead of
            // opening a profile or a name.
            .overlay {
                if revealed {
                    Color.clear
                        .contentShape(Rectangle())
                        .padding(.trailing, deleteWidth)
                        .onTapGesture { close() }
                }
            }
            .clipped()
            .simultaneousGesture(swipeGesture, including: canDelete && !editing ? .all : .subviews)
            // VoiceOver can't swipe; it gets the delete as an action.
            .accessibilityActions {
                if canDelete { Button("Delete comment", action: onDelete) }
            }
    }

    private var deleteButton: some View {
        Button {
            close()
            onDelete()
        } label: {
            Image(systemName: "trash")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: deleteWidth)
                .frame(maxHeight: .infinity)
                .background(AppColors.error, in: Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Delete comment")
    }

    /// Horizontal drags only, so the page still scrolls under a vertical one.
    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { v in
                guard abs(v.translation.width) > abs(v.translation.height) * 1.5 else { return }
                let base: CGFloat = revealed ? -deleteWidth : 0
                // Rubber-band past the button, never right of rest.
                let raw = min(0, base + v.translation.width)
                swipe = raw < -deleteWidth ? -deleteWidth + (raw + deleteWidth) / 3 : raw
            }
            .onEnded { v in
                let base: CGFloat = revealed ? -deleteWidth : 0
                let horizontal = abs(v.translation.width) > abs(v.translation.height) * 1.5
                let end = horizontal ? base + v.predictedEndTranslation.width : base
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    revealed = end < -deleteWidth / 2
                    swipe = revealed ? -deleteWidth : 0
                }
            }
    }

    private func close() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            revealed = false
            swipe = 0
        }
    }

    private var row: some View {
        HStack(alignment: .top, spacing: 10) {
            Button { onOpenProfile?() } label: {
                Text(String(username.prefix(1)).uppercased())
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(accent, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(onOpenProfile == nil)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Button { onOpenProfile?() } label: {
                        Text(username)
                            .font(.appCaptionBold)
                            .foregroundStyle(AppColors.ink.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(onOpenProfile == nil)
                    if let date = comment.createdAt {
                        Text(date, style: .relative)
                            .font(.appMonospacedCaption(size: 10, weight: .medium))
                            .foregroundStyle(AppColors.ink.tertiary)
                    }
                    if comment.editedAt != nil {
                        Text("· edited")
                            .font(.appMonospacedCaption(size: 10, weight: .medium))
                            .foregroundStyle(AppColors.ink.tertiary)
                    }
                    Spacer()
                    if onEdit != nil, !editing {
                        Button {
                            draft = comment.body
                            draftMentions = Set(Mentions.usernames(in: comment.body).map { $0.lowercased() })
                            editing = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(.appCaption)
                                .foregroundStyle(AppColors.ink.secondary)
                                .frame(width: 28, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Edit comment")
                    }
                }
                if editing {
                    editor
                } else {
                    // @names in a comment open that profile, as in captions.
                    MentionCaption(text: comment.body, font: .appSubheadline, color: AppColors.ink.secondary)
                }
            }
        }
    }

    /// Inline editor: same box, people list and orange names as the composer.
    private var editor: some View {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = (1...500).contains(trimmed.count) && trimmed != comment.body
        return VStack(alignment: .leading, spacing: 6) {
            MentionTextView(text: $draft, confirmed: draftMentions, placeholder: "Edit your comment", fontSize: 15)
                .padding(8)
                .background(AppColors.paper.inset, in: Rectangle())
                .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))
            MentionSuggestions(text: $draft, confirmed: $draftMentions)
            HStack(spacing: 14) {
                Button("CANCEL") { editing = false }
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .foregroundStyle(AppColors.ink.secondary)
                Button(saving ? "SAVING…" : "SAVE") {
                    guard let onEdit, valid, !saving else { return }
                    saving = true
                    Task {
                        let ok = await onEdit(trimmed)
                        saving = false
                        if ok { editing = false; endEditingEverywhere() }
                    }
                }
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .foregroundStyle(valid ? AppColors.accent : AppColors.ink.tertiary)
                .disabled(!valid || saving)
                Spacer()
                Text("\(trimmed.count)/500")
                    .font(.appMonospacedCaption(size: 10, weight: .medium))
                    .foregroundStyle(trimmed.count > 500 ? AppColors.accent : AppColors.ink.tertiary)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct ExploreFullScreenImageViewer: View {
    let url: URL?
    let onDismiss: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            CachedAsyncImage(url: url, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(20)
            }
        }
    }
}


// MARK: - Dropped Pin

struct DroppedPinView: View {
    @State private var pulse = false
    var body: some View {
        ZStack {
            Rectangle()
                .fill(AppColors.accent.opacity(0.2))
                .frame(width: 44, height: 44)
                .scaleEffect(pulse ? 1.4 : 1.0)
                .opacity(pulse ? 0 : 1)
                .animation(.easeOut(duration: 1.0).repeatForever(autoreverses: false), value: pulse)
            Rectangle()
                .fill(AppColors.accent)
                .frame(width: 20, height: 20)
                .overlay(Rectangle().stroke(.white, lineWidth: 2))
                .shadow(color: AppColors.accent.opacity(0.5), radius: 4, x: 0, y: 2)
            Image(systemName: "sparkles")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
        }
        .onAppear { pulse = true }
    }
}

// MARK: - Explore Sheets Modifier

private struct ExploreSheetsModifier: ViewModifier {
    @Bindable var vm: ExploreViewModel
    var appState: AppState
    @Binding var selectedPost: CommunityPost?
    @Binding var selectedLoreItem: LoreItem?
    @Binding var selectedLoreEvent: LoreEvent?
    @Binding var selectedLoreStack: LoreStackPresentation?
    @Binding var selectedPlaque: PlaqueMark?
    @Binding var selectedRAEvent: RAEvent?
    @Binding var selectedEventGroup: CulturalEventGroup?
    @Binding var selectedPlace: Place?
    @Binding var showPinAskMore: Bool
    @Binding var droppedPin: CLLocationCoordinate2D?
    @Binding var droppedPinNearby: [String]
    @Binding var droppedPinAddress: String?
    @Binding var droppedPinBuilding: Building?
    @Binding var presentedSavedConversation: SavedConversation?
    /// Per-BIN component scores from the most recent canon fetch. Detail
    /// sheet uses this to render Kit's "why this" line.
    var kitScoreComponents: [String: KitCanonService.ScoreComponents]
    /// The building opened automatically on first launch, if any.
    var firstRunBin: String?
    /// Recenter the map camera — used by VenueDetailSheet's "MAP" action.
    var onRecenter: (CLLocationCoordinate2D) -> Void

    /// The lore event nearest `b`, if the lore layer has one worth naming.
    ///
    /// This is the cheap way to make the map feel like one place instead of two
    /// overlays: Kit mentions the lore, and nothing gets ranked against
    /// anything. A lore event has no architectural merit and no block to be
    /// anomalous against, so scoring one against a building would mean picking
    /// the cross-type coefficient by hand — the single number that decides
    /// whether the feature feels right, and the one worth waiting to fit from
    /// behaviour rather than guessing and unpicking later.
    private func nearbyLore(for b: Building) -> KitCanonService.ScoreComponents.NearbyLore? {
        // Suppress only on evidence. An absent lore_event slice means we have
        // never recorded lore engagement for this user, not that they dislike
        // lore — reading absence as dislike would keep the mention permanently
        // switched off for everyone and make the signal unmeasurable, which is
        // the failure that had to be avoided in the first place.
        if let affinity = appState.tasteAffinity, affinity.isFitted,
           let lore = affinity.entities.first(where: { $0.key == AestheticEntity.loreEvent.rawValue }),
           lore.band == "low" {
            return nil
        }

        guard let lat = b.latitude, let lng = b.longitude else { return nil }
        let origin = CLLocation(latitude: lat, longitude: lng)
        let candidates = vm.loreEvents + vm.ghostLoreEvents
        let nearest = candidates
            .map { ($0, origin.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lng))) }
            .min { $0.1 < $1.1 }

        guard let (event, meters) = nearest else { return nil }
        return .init(title: event.title, meters: meters, badge: event.status.badge)
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: $vm.selectedBuilding) { b in
                BuildingInfoView(
                    bin: b.bin,
                    name: b.displayName,
                    address: b.address ?? "",
                    latitude: b.latitude,
                    longitude: b.longitude,
                    preloadedBuilding: b,
                    matchScore: vm.matchScore(for: b),
                    // components is keyed by the canon row's raw bin (can carry
                    // a ".0"); selectedBuilding.bin is clean. Try both forms.
                    kitScore: kitScoreComponents[b.bin] ?? kitScoreComponents[b.bin + ".0"],
                    nearbyLore: nearbyLore(for: b),
                    isAnomalous: AnomalyBandService.shared.band(for: b.bin) == "high",
                    anomalyReason: AnomalyBandService.shared.reason(for: b.bin),
                    introLine: b.bin == firstRunBin ? "A STORY NEAR YOU" : nil
                )
                    .environment(appState)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $vm.selectedVenue) { venue in
                VenueDetailSheet(venue: venue, onShowOnMap: onRecenter)
                    .environment(appState)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $selectedPost) { post in
                CommunityPostDetailSheet(post: post)
                    .environment(appState)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $presentedSavedConversation) { convo in
                NavigationStack {
                    SavedConversationDetailView(conversation: convo)
                        .environment(appState)
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .onChange(of: vm.pendingEventGroup?.id) { _, id in
                guard id != nil, let group = vm.pendingEventGroup else { return }
                selectedEventGroup = group
                vm.pendingEventGroup = nil
            }
            .onChange(of: vm.pendingPlace?.id) { _, id in
                guard id != nil, let place = vm.pendingPlace else { return }
                selectedPlace = place
                vm.pendingPlace = nil
            }
            .onChange(of: vm.pendingLoreItem?.id) { _, id in
                guard id != nil, let item = vm.pendingLoreItem else { return }
                selectedLoreItem = item
                vm.pendingLoreItem = nil
            }
            .sheet(item: $selectedLoreItem) { item in
                LoreDetailSheet(item: item)
                    .environment(appState)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $selectedLoreEvent) { event in
                LoreEventSheet(event: event)
                    .environment(appState)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $selectedLoreStack) { stack in
                LoreStackSheet(events: stack.events) { picked in
                    // Hand off to the single-event sheet. Close the stack first
                    // so the two sheets don't fight for presentation.
                    selectedLoreStack = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        selectedLoreEvent = picked
                    }
                }
            }
            .sheet(item: $selectedPlaque) { plaque in
                PlaqueSheet(plaque: plaque)
                    .environment(appState)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $selectedRAEvent) { event in
                RAEventSheet(event: event)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $selectedEventGroup) { group in
                CulturalEventSheet(group: group)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $selectedPlace) { place in
                PlaceDetailSheet(place: place)
                    .environment(appState)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showPinAskMore, onDismiss: { droppedPin = nil; droppedPinNearby = []; droppedPinAddress = nil; droppedPinBuilding = nil }) {
                if let pin = droppedPin {
                    AskMoreSheet(context: .mapPin(coordinate: pin, nearbyBuildings: droppedPinNearby, resolvedAddress: droppedPinAddress, anchorBuilding: droppedPinBuilding))
                        .environment(appState)
                }
            }
    }
}

/// Turns a picked photo into the composer's image plus where it was taken.
/// One file read feeds both the EXIF location and a downsampled decode
/// (2048 px, above the 1920 px upload), same as the old PHPicker path.
enum SpotPhotoLoader {
    static func load(_ item: PhotosPickerItem) async -> (image: UIImage, location: CLLocationCoordinate2D?)? {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data).map { ($0, location(from: properties)) }
        }
        return (UIImage(cgImage: cg), location(from: properties))
    }

    static func location(from properties: [String: Any]?) -> CLLocationCoordinate2D? {
        guard let gps = properties?[kCGImagePropertyGPSDictionary as String] as? [String: Any],
              let lat = gps[kCGImagePropertyGPSLatitude as String] as? Double,
              let lng = gps[kCGImagePropertyGPSLongitude as String] as? Double else { return nil }
        let latRef = gps[kCGImagePropertyGPSLatitudeRef as String] as? String ?? "N"
        let lngRef = gps[kCGImagePropertyGPSLongitudeRef as String] as? String ?? "E"
        return CLLocationCoordinate2D(latitude: latRef == "S" ? -lat : lat,
                                      longitude: lngRef == "W" ? -lng : lng)
    }
}

// Internal, not private: the Passport contributions "+" presents the same
// photo-first flow as the map's contribute control and reuses this picker.
struct ContributePickerWrapper: UIViewControllerRepresentable {
    let onPick: (UIImage, CLLocationCoordinate2D?) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onCancel = onCancel
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick, onCancel: onCancel) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        var onPick: (UIImage, CLLocationCoordinate2D?) -> Void
        var onCancel: () -> Void

        init(onPick: @escaping (UIImage, CLLocationCoordinate2D?) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        /// One pass over the file, not two.
        ///
        /// This used to call `loadDataRepresentation` (full original bytes —
        /// an iCloud photo downloads here) and then `loadObject` on top of it,
        /// which downloads and decodes the whole thing a *second* time at full
        /// resolution. A 48MP HEIC therefore cost two transfers and a ~200MB
        /// decode before the composer could show a 200pt thumbnail. Now a
        /// single file URL feeds both the EXIF read and a downsampled decode,
        /// and the bitmap handed back is already the size we display.
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            // Dismiss the picker itself before the decode callback fires. On a
            // cold Photos-framework start (first pick of the session), the file
            // load below can take noticeably longer, and leaving the dismissal
            // to the SwiftUI binding flip in onPick races the still-settling
            // UIKit sheet transition — the white screen that only showed up on
            // the first use.
            picker.dismiss(animated: true)

            guard let provider = results.first?.itemProvider else {
                onCancel()
                return
            }

            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] url, _ in
                guard let self else { return }
                guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                    self.fallbackLoad(provider)
                    return
                }

                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
                let location = Self.coordinate(from: properties)

                // 2048px is above what we ever upload (1920) and far above the
                // preview, so nothing visible is lost.
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2048,
                ]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                    self.fallbackLoad(provider)
                    return
                }
                let image = UIImage(cgImage: cg)
                DispatchQueue.main.async { self.onPick(image, location) }
            }
        }

        /// Non-image providers and anything Image I/O can't open.
        private func fallbackLoad(_ provider: NSItemProvider) {
            guard provider.canLoadObject(ofClass: UIImage.self) else {
                DispatchQueue.main.async { self.onCancel() }
                return
            }
            provider.loadObject(ofClass: UIImage.self) { [weak self] image, _ in
                DispatchQueue.main.async {
                    if let image = image as? UIImage {
                        self?.onPick(image, nil)
                    } else {
                        self?.onCancel()
                    }
                }
            }
        }

        private static func coordinate(from properties: [String: Any]?) -> CLLocationCoordinate2D? {
            guard let gps = properties?[kCGImagePropertyGPSDictionary as String] as? [String: Any],
                  let lat = gps[kCGImagePropertyGPSLatitude as String] as? Double,
                  let latRef = gps[kCGImagePropertyGPSLatitudeRef as String] as? String,
                  let lon = gps[kCGImagePropertyGPSLongitude as String] as? Double,
                  let lonRef = gps[kCGImagePropertyGPSLongitudeRef as String] as? String
            else { return nil }
            return CLLocationCoordinate2D(
                latitude: latRef == "N" ? lat : -lat,
                longitude: lonRef == "E" ? lon : -lon
            )
        }
    }
}

// MARK: - Kit bubble copy
//
// All Kit-spoken one-liners. Two entry points:
//   - `lineForArrival(building)` fires when a fresh canon load promotes a new
//     top pick into view. The line is a soft pointer at the building.
//   - `lineForPick(building)` fires on idle pan with ~40% probability. Same
//     pool plus some neighborhood-agnostic vibe lines that don't name the
//     building directly.
//
// Pool varies on the building's BIN so the same pick always lands on the
// same line (predictable across sessions), but adjacent picks differ. Order:
// pull architect/year-aware variants first when the data supports them,
// otherwise fall through to generic copy.

enum KitBubbleCopy {
    static func lineForArrival(_ b: Building) -> String {
        let name = b.displayName
        let seed = bucket(b)
        var pool: [String] = [
            "Don't miss \(name).",
            "\(name) — worth the detour.",
            "While you're here: \(name).",
            "\(name). Look up.",
            "Stop at \(name).",
            "\(name) is the one on this trip.",
            "Two minutes at \(name).",
            "If you only see one thing nearby: \(name)."
        ]
        if let arch = trimmedArchitect(b) {
            pool.append(contentsOf: [
                "\(name) — \(arch).",
                "\(arch)'s \(name). Worth it.",
                "Pay attention to \(name) — \(arch)."
            ])
        }
        if let era = era(b) {
            pool.append("\(name). \(era).")
        }
        return pool[seed % pool.count]
    }

    static func lineForPick(_ b: Building) -> String {
        let name = b.displayName
        let seed = bucket(b)
        // Every line MUST name the building. The bubble is tappable and opens
        // the named pick; generic vibe lines made the tap target ambiguous.
        var pool: [String] = [
            name,
            "Worth a detour: \(name).",
            "\(name) — the one nobody photographs.",
            "Most people walk right past \(name).",
            "Slow down at \(name).",
            "\(name). One block, two surprises.",
            "If you've got five minutes, spend them at \(name).",
            "Front door is the worst angle at \(name). Look up.",
            "\(name) is quieter than it looks on paper."
        ]
        if let arch = trimmedArchitect(b) {
            pool.append(contentsOf: [
                "\(arch) at \(name).",
                "\(name) — a \(arch) building.",
                "\(arch) wasn't being subtle here."
            ])
        }
        if let era = era(b) {
            pool.append("\(era). Look at \(name).")
        }
        return pool[seed % pool.count]
    }

    private static func bucket(_ b: Building) -> Int {
        // Mix BIN with a per-minute salt so the same building can still
        // surface different lines across long sessions. Stable within a
        // minute, varied across days.
        let binHash = b.bin.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        let minuteSalt = Int(Date().timeIntervalSince1970 / 60)
        return abs((binHash &* 17) &+ minuteSalt)
    }

    private static func trimmedArchitect(_ b: Building) -> String? {
        guard let a = b.architect?.trimmingCharacters(in: .whitespaces),
              !a.isEmpty, a.lowercased() != "unknown", a != "0",
              a.count < 60 else { return nil }
        // Use surname only when the field has commas/ampersands ("Stein &
        // Wright" → "Stein & Wright" stays; "Smith, Jane" → "Smith").
        return a
    }

    private static func era(_ b: Building) -> String? {
        guard let raw = b.yearBuilt,
              let y = Int(raw.replacingOccurrences(of: ".0", with: "")),
              y > 1700 && y < 2100 else { return nil }
        switch y {
        case ..<1900: return "Pre-1900"
        case 1900..<1930: return "Pre-war"
        case 1930..<1945: return "1930s built"
        case 1945..<1970: return "Postwar"
        case 1970..<1990: return "Late twentieth century"
        default: return "Recent build"
        }
    }
}


// MARK: - Map control chrome
//
// One definition of the bottom-left control row's look — LAYERS, contribute,
// locate. They had three hand-rolled copies of the same rounded-rect/material/
// stroke/shadow stack (and the contribute button had drifted into a filled
// circle), so this is factored out to stop them diverging again. Callers own
// their own width/padding; height, shape and surface live here.
struct MapControlChrome: ViewModifier {
    /// Selected state — accent fill, no stroke (LAYERS while its panel is open).
    var active: Bool = false

    func body(content: Content) -> some View {
        content
            // 40, not 44. The row shares its baseline with the Kit orb and has
            // to fit beside it; four points off each control is the cheapest
            // width this row has, and at 40 they still clear the touch-target
            // minimum.
            .frame(height: 40)
            .background(
                active ? AnyShapeStyle(AppColors.accent) : AnyShapeStyle(.regularMaterial),
                in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(active ? Color.clear : Color.primary.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
    }
}

extension View {
    func mapControlChrome(active: Bool = false) -> some View {
        modifier(MapControlChrome(active: active))
    }
}



// MARK: - Story peek (Figma 2 · Map)

struct StoryPeekItem: Equatable {
    let bin: String
    let year: Int?
    let headline: String
    let place: String
    let walkMinutes: Int
    // The building's photo, shown on the card's left.
    let name: String
    let address: String?
    let borough: String?
    let architect: String?
    let heroURL: String?
    let lat: Double
    let lng: Double

    /// "142 Mulberry Street" -> "Mulberry St". The card names the street, not
    /// the door.
    static func street(from address: String) -> String {
        var words = address.split(separator: " ").map(String.init)
        if let first = words.first, first.first?.isNumber == true { words.removeFirst() }
        let short = ["Street": "St", "Avenue": "Ave", "Place": "Pl", "Boulevard": "Blvd"]
        return words.map { w in
            let cap = w.prefix(1).uppercased() + w.dropFirst().lowercased()
            return short[cap] ?? cap
        }.joined(separator: " ")
    }
}

struct StoryPeekCard: View {
    let item: StoryPeekItem
    @Binding var collapsed: Bool
    let onTap: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        if collapsed {
            // Collapsed: a small tab at the leading edge, tap to open again.
            HStack {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { collapsed = false }
                } label: {
                    HStack(spacing: 6) {
                        Text("STORY")
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(AppColors.accent)
                        Image(systemName: "chevron.up")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(AppColors.ink.secondary)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(Color.white, in: Rectangle())
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show story")
                Spacer()
            }
        } else {
            ZStack(alignment: .topTrailing) {
                Button(action: onTap) {
                    HStack(alignment: .center, spacing: 12) {
                    LookAroundThumb(
                        bin: item.bin, name: item.name, address: item.address, borough: item.borough,
                        lat: item.lat, lng: item.lng, architect: item.architect, heroURL: item.heroURL
                    )
                    .frame(width: 64, height: 64)
                    .clipped()
                    VStack(alignment: .leading, spacing: 4) {
                        // String(year): plain interpolation of an Int adds a
                        // thousands separator ("1,928").
                        Text(item.year.map { "STORY  ·  " + String($0) } ?? "STORY")
                            .font(.appMonospacedCaption(size: 11, weight: .medium))
                            .tracking(1)
                            .foregroundStyle(AppColors.accent)
                        Text(item.headline)
                            .font(.syne(size: 17))
                            .foregroundStyle(AppColors.ink.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(item.place), \(item.walkMinutes) min walk")
                            .font(.workSans(size: 13))
                            .foregroundStyle(AppColors.ink.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 44)
                    .padding(.vertical, 14)
                    .background(Color.white, in: Rectangle())
                    .shadow(color: .black.opacity(0.12), radius: 14, y: 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { collapsed = true }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(AppColors.ink.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Collapse story")
            }
            // Swipe down also collapses.
            .gesture(DragGesture(minimumDistance: 12).onEnded { v in
                if v.translation.height > 30 {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { collapsed = true }
                }
            })
            .accessibilityHint("Opens the building's story.")
        }
    }
}


/// A photo picked for a new spot, presented as one sheet item.
struct SpotDraft: Identifiable {
    let id = UUID()
    let image: UIImage
}

import Auth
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
//   Debounced via `kitCanonRefreshMeters` (800m). Pans inside a neighborhood
//   reuse the current canon; pans across neighborhoods refetch.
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
    @FocusState private var searchFocused: Bool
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
    @State private var cameraPosition: MapCameraPosition = .region(MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 40.7549, longitude: -73.9840),
        span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
    ))
    @State private var lastLoadCenter: CLLocationCoordinate2D? = nil
    @State private var showSearchHere = false
    @State private var searchText = ""
    @State private var liveSearchText = ""
    @State private var mapItems: [MapItem] = []
    @State private var lastClusteredSpan: MKCoordinateSpan = MKCoordinateSpan(latitudeDelta: 0, longitudeDelta: 0)
    @State private var communityPosts: [CommunityPost] = []
    /// In-flight community-post fetch. Cancelled before a new fetch starts so
    /// a slower fetch from the prior viewport can't overwrite fresh data —
    /// the bug where a brownish dot cluster "refused to leave" Sunnyside.
    @State private var communityPostsTask: Task<Void, Never>? = nil
    // In-flight base-layer reload (nearby_buildings) triggered by panning. Held
    // so a slow fetch from a stale viewport can be cancelled before it lands.
    @State private var baseLoadTask: Task<Void, Never>? = nil
    @State private var selectedPost: CommunityPost? = nil
    @State private var showBuildings = true
    @State private var showCommunityPosts = false  // off by default — opt-in at block zoom
    @State private var selectedLoreItem: LoreItem? = nil
    @State private var selectedLoreEvent: LoreEvent? = nil
    @State private var selectedPlaque: PlaqueMark? = nil
    @State private var selectedRAEvent: RAEvent? = nil
    @State private var loreMapItems: [LoreMapItem] = []
    @State private var loreClusterDebounceTask: Task<Void, Never>? = nil
    @State private var clusterDebounceTask: Task<Void, Never>? = nil
    @State private var searchWarmedUp = false
    @State private var photosByBin: [String: String] = [:]
    @State private var photoFetchTask: Task<Void, Never>? = nil
    @State private var droppedPin: CLLocationCoordinate2D? = nil
    @State private var showPinAskMore = false
    @State private var droppedPinNearby: [String] = []
    @State private var droppedPinAddress: String? = nil
    @State private var showLayersPanel = false
    @State private var showContributeFlow = false
    @State private var contributePickedImage: UIImage? = nil
    @State private var contributeImageCoord: CLLocationCoordinate2D? = nil
    @State private var showContributeCompose = false
    @State private var showJinkMoodSheet = false
    @State private var showKitNudgeSheet = false
    @State private var showQuiz = false
    @State private var pendingJinkMood: JinkMood? = nil
    @State private var activeTooltip: String? = nil
    @State private var tooltipTask: Task<Void, Never>? = nil

    // Kit canon state — picks (top jink_score) and ghosts (tourist-fame).
    // BINs are the lookup key. The three-tier visual treatment in
    // buildingCalloutView consults these sets to render each building.
    @State private var kitPicks: Set<String> = []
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
    // 800m (was 500m): casual pans inside a neighborhood don't yank the
    // entire pick set. The user's pans easily crossed 500m, causing jitter.
    private let kitCanonRefreshMeters: Double = 800

    // Kit bubble state — ephemeral editorial line floating above the orb.
    // Cleared after a short window. Triggered by first-launch + random
    // dwell + zoom-threshold cross. Not on every map gesture.
    @State private var kitBubbleText: String? = nil
    /// BIN of the building Kit's current bubble refers to. When non-nil the
    /// bubble is tappable and opens that building's info sheet.
    @State private var kitBubbleBin: String? = nil
    @State private var kitBubbleClearTask: Task<Void, Never>? = nil
    @State private var kitHasGreeted = false
    @State private var kitHasCrossedThreshold = false
    @State private var lastBubbleTime: Date = .distantPast

    @MapContentBuilder
    private var mapAnnotations: some MapContent {
        UserAnnotation()
        buildingAnnotations
        communityPostAnnotations
        loreItemAnnotations
        loreEventAnnotations
        plaqueAnnotations
        raEventAnnotations
        droppedPinAnnotation
    }

    @MapContentBuilder
    private var raEventAnnotations: some MapContent {
        if vm.showResidentAdvisor && vm.searchResults.isEmpty {
            ForEach(vm.raEvents) { event in
                if let coord = event.coordinate {
                    Annotation("", coordinate: coord) {
                        RAEventPin(event: event)
                            .onTapGesture { selectedRAEvent = event }
                    }
                    .annotationTitles(.hidden)
                }
            }
        }
    }

    @MapContentBuilder
    private var buildingAnnotations: some MapContent {
        if showBuildings {
            ForEach(mapItems) { item in
                Annotation("", coordinate: item.coordinate) {
                    buildingCalloutView(for: item)
                }
                .annotationTitles(.hidden)
            }
        }
    }

    /// Building's role under Kit's editorial register. Drives the three-tier
    /// visual treatment at city zoom.
    enum KitRole { case wantToVisit, pick, demotedPick, ghost, defaultLandmark }

    private func kitRole(for bin: String) -> KitRole {
        let clean = bin.replacingOccurrences(of: ".0", with: "")
        if showWishlist && WishlistService.shared.wishlistedBins.contains(clean) { return .wantToVisit }
        if kitPicks.contains(bin) || kitPicks.contains(clean) {
            return (demotedPickBins.contains(bin) || demotedPickBins.contains(clean)) ? .demotedPick : .pick
        }
        if kitGhosts.contains(bin) || kitGhosts.contains(clean) { return .ghost }
        return .defaultLandmark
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

    @ViewBuilder
    private func buildingCalloutView(for item: MapItem) -> some View {
        switch item {
        case .single(let b):
            let isSelected = vm.selectedBuilding?.bin == b.bin
            let isScanned = BuildingCacheService.shared.scannedBuildings.contains { $0.bin == b.bin }
            let cleanedBin = b.bin.replacingOccurrences(of: ".0", with: "")
            let hasMemory = savedBins.contains(b.bin) || savedBins.contains(cleanedBin)
            let role = kitRole(for: b.bin)
            BuildingCallout(
                building: b,
                isSelected: isSelected,
                isScanned: isScanned,
                hasMemory: hasMemory,
                role: role,
                registerStrength: registerStrength,
                labelAllowed: registerStrength > 0.0 || labeledBins.contains(b.bin),
                onMemoryTap: hasMemory ? { openSavedConversation(forBin: b.bin) } : nil
            )
            // Picks (named callouts) and demoted picks (Kit-chose-it dots)
            // are tappable. Ghosts and default dots are ambient texture at
            // city zoom; at block zoom everything becomes tappable since the
            // archive returns. Dog-eared pins (hasMemory) are always tappable
            // regardless of tier — the user's annotation outranks Kit's rank.
            .allowsHitTesting(role == .wantToVisit || role == .pick || role == .demotedPick || registerStrength < 0.2 || hasMemory)
            .onTapGesture { vm.selectedBuilding = b }
        case .cluster(let n, _, let d):
            ClusterPin(count: n, dominantAesthetic: d)
                .onTapGesture {
                    recenter(to: item.coordinate, span: MKCoordinateSpan(
                        latitudeDelta: region.span.latitudeDelta * 0.4,
                        longitudeDelta: region.span.longitudeDelta * 0.4
                    ))
                }
        }
    }

    @MapContentBuilder
    private var communityPostAnnotations: some MapContent {
        if showCommunityPosts {
            ForEach(communityPosts) { post in
                if let lat = post.latitude, let lng = post.longitude {
                    let coord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                    Annotation("", coordinate: coord) {
                        CommunityPostPin(post: post)
                            .onTapGesture { selectedPost = post }
                    }
                    .annotationTitles(.hidden)
                }
            }
        }
    }

    @MapContentBuilder
    private var loreItemAnnotations: some MapContent {
        if vm.showWikipedia && vm.searchResults.isEmpty {
            ForEach(vm.loreItems) { item in
                Annotation("", coordinate: item.coordinate) {
                    LorePin(item: item)
                        .onTapGesture { selectedLoreItem = item }
                }
                .annotationTitles(.hidden)
            }
        }
    }

    @MapContentBuilder
    private var loreEventAnnotations: some MapContent {
        if vm.showLoreEvents && vm.searchResults.isEmpty {
            ForEach(loreMapItems) { item in
                Annotation("", coordinate: item.coordinate) {
                    loreEventCalloutView(for: item)
                }
                .annotationTitles(.hidden)
            }
        }
    }

    @ViewBuilder
    private func loreEventCalloutView(for item: LoreMapItem) -> some View {
        switch item {
        case .single(let event):
            LoreEventPin(event: event)
                .onTapGesture { selectedLoreEvent = event }
        case .cluster(let n, _, let dominant):
            LoreClusterPin(count: n, dominantCategory: dominant)
                .onTapGesture {
                    recenter(to: item.coordinate, span: MKCoordinateSpan(
                        latitudeDelta: region.span.latitudeDelta * 0.4,
                        longitudeDelta: region.span.longitudeDelta * 0.4
                    ))
                }
        }
    }

    @MapContentBuilder
    private var plaqueAnnotations: some MapContent {
        if vm.showPlaques && vm.searchResults.isEmpty {
            ForEach(vm.plaques) { plaque in
                Annotation("", coordinate: plaque.coordinate) {
                    PlaquePin(plaque: plaque)
                        .onTapGesture { selectedPlaque = plaque }
                }
                .annotationTitles(.hidden)
            }
        }
    }

    @MapContentBuilder
    private var droppedPinAnnotation: some MapContent {
        if let pin = droppedPin {
            Annotation("", coordinate: pin) {
                DroppedPinView()
                    .onTapGesture { showPinAskMore = true }
            }
            .annotationTitles(.hidden)
        }
    }

    var body: some View {
        mainContentView
            .modifier(ExploreSheetsModifier(
                vm: vm,
                appState: appState,
                selectedPost: $selectedPost,
                selectedLoreItem: $selectedLoreItem,
                selectedLoreEvent: $selectedLoreEvent,
                selectedPlaque: $selectedPlaque,
                selectedRAEvent: $selectedRAEvent,
                showPinAskMore: $showPinAskMore,
                droppedPin: $droppedPin,
                droppedPinNearby: $droppedPinNearby,
                droppedPinAddress: $droppedPinAddress,
                presentedSavedConversation: $presentedSavedConversation,
                kitScoreComponents: kitScoreComponents
            ))
            .sheet(isPresented: $showContributeFlow) {
                if let coord = locationService.location?.coordinate {
                    ContributePickerWrapper(
                        onPick: { image, location in
                            contributePickedImage = image
                            contributeImageCoord = location
                            showContributeFlow = false
                            Task {
                                try? await Task.sleep(nanoseconds: 400_000_000)
                                showContributeCompose = true
                            }
                        },
                        onCancel: { showContributeFlow = false }
                    )
                    .ignoresSafeArea()
                }
            }
            .sheet(isPresented: $showContributeCompose, onDismiss: {
                contributePickedImage = nil
                contributeImageCoord = nil
                loadCommunityPosts()
            }) {
                if let image = contributePickedImage {
                    let coord = locationService.location?.coordinate
                    let lat = contributeImageCoord?.latitude ?? coord?.latitude ?? 0
                    let lng = contributeImageCoord?.longitude ?? coord?.longitude ?? 0
                    CommunityPostSheet(image: image, latitude: lat, longitude: lng)
                        .environment(appState)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                }
            }
            .sheet(isPresented: $showKitNudgeSheet) {
                KitNudgeSheet(
                    aesthetic: appState.aestheticProfile ?? AestheticProfile.default,
                    onTakeQuiz: { showQuiz = true },
                    onContinue: { showJinkMoodSheet = true }
                )
            }
            .sheet(isPresented: $showQuiz) {
                OnboardingQuizView(isPresented: $showQuiz)
                    .environment(appState)
            }
            .sheet(isPresented: $showJinkMoodSheet) {
                JinkMoodSheet(
                    aesthetic: appState.aestheticProfile ?? AestheticProfile.default,
                    onPick: { mood in
                        // Tint the map immediately — the user shouldn't have to
                        // start a jink before seeing Kit's canon respond to
                        // their mood. WalkStartView still receives `seededMood`
                        // and behaves unchanged.
                        appState.activeMood = mood
                        pendingJinkMood = mood
                    }
                )
            }
            .fullScreenCover(item: $pendingJinkMood) { mood in
                WalkStartView(seededMood: mood)
                    .environment(locationService)
                    .environment(appState)
            }
            .navigationBarHidden(true)
            .task {
                let coord = locationService.location?.coordinate ?? CLLocationCoordinate2D(latitude: 40.7549, longitude: -73.9840)
                recenter(to: coord)
                lastLoadCenter = coord
                let userId = appState.currentUser?.id.uuidString

                // Paint instantly from the disk-hydrated cache before any network
                // round-trip, so a cold start shows the last-seen constellation
                // rather than a blank map.
                let cached = GPSGridCacheService.shared.allBuildings
                if vm.buildings.isEmpty && !cached.isEmpty {
                    vm.buildings = cached
                    recomputeMapItems()
                }

                // Fetch the base layer + canon + user pins concurrently rather
                // than as a five-deep await chain — first real paint lands as
                // soon as the slowest of these settles, not their sum.
                loadCommunityPosts()
                async let baseLoad: Void = vm.load(near: coord, userId: userId)
                async let canonLoad: Void = loadKitCanon()
                async let savedLoad: Void = refreshSavedBins()
                async let wishlistLoad: Void = refreshWishlist()
                _ = await (baseLoad, canonLoad, savedLoad, wishlistLoad)
                recomputeMapItems()
                // First-launch greeting from Kit. Locked copy.
                if !kitHasGreeted {
                    kitHasGreeted = true
                    try? await Task.sleep(nanoseconds: 700_000_000)  // let map settle
                    showKitBubble("Pick one. I get sharper as you go.", duration: 6.0)
                }
                if let building = focusedBuilding {
                    vm.selectedBuilding = building
                    if let lat = building.latitude, let lng = building.longitude {
                        recenter(to: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                                 span: MKCoordinateSpan(latitudeDelta: 0.003, longitudeDelta: 0.003))
                    }
                }
                if let query = initialQuery, !query.isEmpty {
                    searchText = query
                    liveSearchText = query
                    await vm.search(query: query, center: region.center)
                    if let first = vm.searchResults.first, let lat = first.latitude, let lng = first.longitude {
                        recenter(to: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                                 span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005))
                    }
                }
            }
    }

    @ViewBuilder
    private var mainContentView: some View {
        ZStack(alignment: .top) {
            mapLayerView

            // Top scrim removed — the search bar's own material backing
            // provides sufficient legibility against the map. The previous
            // gradient was reading as a black/grey overlay band at the top
            // of the screen in dark or auto color mode.

            VStack(spacing: 0) {
                topBarView
                Spacer()
                bottomAreaView
            }
            .zIndex(1)

            // Archetype legend — only at block zoom alongside the layer toolbar.
            // At city zoom the map should breathe; legend returns when archive
            // view is active.
            if showBuildings && vm.searchResults.isEmpty && vm.poiOnlyItems.isEmpty && isBlockZoom {
                VStack {
                    Spacer()
                    HStack(alignment: .bottom) {
                        ArchetypeLegend(mapItems: mapItems)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                            .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, showLayersPanel ? (vm.showLoreEvents ? 220 : 176) : 116)
                }
                .zIndex(2)
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // Floating layer-toggle tooltip — sits above legend (zIndex 2) so it's never clipped
            if let label = activeTooltip {
                VStack {
                    Spacer()
                    HStack(alignment: .bottom) {
                        TooltipBubble(label: label)
                            .scaleEffect(1, anchor: .bottom)
                            .animation(.spring(response: 0.35, dampingFraction: 0.6), value: activeTooltip)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, showLayersPanel ? (vm.showLoreEvents ? 274 : 230) : 170)
                }
                .zIndex(3)
                .allowsHitTesting(false)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.8, anchor: .bottomLeading)),
                    removal: .opacity
                ))
            }

        }
        #if DEBUG
        // Debug HUD — tier counts + span at a glance. Makes regressions a
        // 5-second visual check instead of a console crawl. Tap to dismiss.
        .overlay(alignment: .topTrailing) {
            DebugCanonHUD(
                picks: kitPicks.count,
                ghosts: kitGhosts.count,
                items: mapItems.count,
                demoted: demotedPickBins.count,
                span: region.span.latitudeDelta
            )
            .padding(.top, 60)
            .padding(.trailing, 8)
        }
        #endif
        // Kit orb — floating overlay anchored to the bottom-trailing corner.
        // Bottom padding aligns the orb's visible center with the bottom
        // utility row's button centers at block zoom. The orb's internal
        // frame is size + 24 = 80pt; visible center sits ~40pt from frame
        // edge, so a bottom inset of 14pt puts the orb center at ~54pt
        // from the safe-area edge — matching the 44pt utility buttons
        // sitting at .padding(.bottom, 48) + 22pt half-height = 70pt.
        // Tweak by feel.
        .overlay(alignment: .bottomTrailing) {
            KitOrbBadge(
                aesthetic: appState.aestheticProfile ?? AestheticProfile.default,
                action: {
                    if appState.aestheticProfile == nil {
                        showKitNudgeSheet = true
                    } else {
                        showJinkMoodSheet = true
                    }
                },
                bubbleText: kitBubbleText,
                onBubbleTap: kitBubbleBin.flatMap { bin in
                    // Bubbles can refer to picks loaded from KitCanonService
                    // that aren't in vm.buildings yet (e.g. low-zoom views
                    // where only canon picks render). Fall back to the canon
                    // pools so tapping a bubble always opens the building.
                    let b = vm.buildings.first(where: { $0.bin == bin })
                        ?? kitPickBuildings.first(where: { $0.bin == bin })
                        ?? kitGhostBuildings.first(where: { $0.bin == bin })
                    return b.map { building in { vm.selectedBuilding = building } }
                },
                onBubbleDismiss: {
                    kitBubbleClearTask?.cancel()
                    kitBubbleText = nil
                    kitBubbleBin = nil
                },
                activeMood: appState.activeMood,
                onClearMood: { appState.activeMood = nil },
                layerPanelOpen: showLayersPanel
            )
            .padding(.trailing, 8)
            .padding(.bottom, 30)
            .zIndex(99)
        }
        // Fires simultaneously with map gestures — dismisses keyboard on any tap or pan
        .simultaneousGesture(TapGesture().onEnded {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        })
    }

    @ViewBuilder
    private var mapLayerView: some View {
        Map(position: $cameraPosition) {
            mapAnnotations
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .environment(\.colorScheme, .light)
        .ignoresSafeArea(.all, edges: .top)
        .onMapCameraChange { context in
            // Per-frame: only the cheap search-here pill visibility, computed
            // straight from the live camera region. We deliberately do NOT
            // write `region` state here — that feedback loop rebuilt every
            // annotation each frame and was the real source of pan lag. Heavy
            // state (region) syncs once at gesture end below.
            updateSearchHereVisibility(liveCenter: context.region.center)
            // NOTE: do NOT dismiss the keyboard here either — this fires on
            // programmatic recenters too and was stealing search focus.
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            region = context.region
            loadCommunityPosts()
            Task { await loadKitCanon() }
            reloadBaseLayerIfDrifted()
            if vm.showWikipedia || vm.showLoreEvents || vm.showPlaques || vm.showResidentAdvisor {
                Task { await vm.loadLoreItems(near: context.region.center) }
            }
            // First time the user pinches into the tactical register, Kit
            // mentions the archive is here. One-time, locked copy.
            if !kitHasCrossedThreshold && context.region.span.latitudeDelta < 0.012 {
                kitHasCrossedThreshold = true
                showKitBubble("The archive's here if you want it.", duration: 5.0)
            }
            // Occasional idle commentary as the user pans around.
            maybeShowIdleBubble()
        }
        .simultaneousGesture(TapGesture().onEnded {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        })
        .onChange(of: region.span.latitudeDelta) { _, _ in recomputeMapItems(); recomputeLoreMapItems() }
        .onChange(of: vm.buildings.count) { _, _ in recomputeMapItems() }
        .onChange(of: vm.searchResults.count) { _, _ in
            recomputeMapItems()
            let bins = vm.searchResults.map(\.bin)
            let userId = appState.currentUser?.id.uuidString
            photoFetchTask?.cancel()
            photoFetchTask = Task {
                guard let uid = userId, !bins.isEmpty else { return }
                let fetched = await vm.batchFetchPhotos(bins: bins, userId: uid)
                guard !Task.isCancelled else { return }
                photosByBin = fetched
            }
        }
        .onChange(of: vm.loreEvents.count) { _, _ in recomputeLoreMapItems() }
        .onChange(of: vm.activeLoreCategories) { _, _ in recomputeLoreMapItems() }
        // Mood toggles bypass the pan-distance debounce — picking a mood is
        // a deliberate action, the user expects the canon to refresh now.
        .onChange(of: appState.activeMood) { _, _ in
            kitCanonCenter = nil
            Task { await loadKitCanon() }
        }
        .onChange(of: appState.passportRefreshTrigger) { _, _ in
            Task { await refreshSavedBins() }
        }
        .onChange(of: appState.currentUser?.id) { _, _ in
            Task {
                await refreshSavedBins()
                await refreshWishlist()
            }
        }
        .onChange(of: showWishlist) { _, _ in recomputeMapItems() }
        .onChange(of: vm.selectedBuilding == nil) { _, becameNil in
            if becameNil { Task { await refreshWishlist() } }
        }
        .mapControls { }
        .simultaneousGesture(longPressDropPinGesture)
    }

    private var longPressDropPinGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.6)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
            .onEnded { value in
                guard case .second(true, let drag) = value, let loc = drag?.location else { return }
                handleDropPin(at: loc)
            }
    }

    private func handleDropPin(at loc: CGPoint) {
        let screenSize = UIScreen.main.bounds.size
        let lat = region.center.latitude
            - (Double(loc.y / screenSize.height) - 0.5) * region.span.latitudeDelta
        let lng = region.center.longitude
            + (Double(loc.x / screenSize.width) - 0.5) * region.span.longitudeDelta
        let coord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
        let radius = 0.004
        let nearby = vm.buildings
            .filter { b in
                guard let bLat = b.latitude, let bLng = b.longitude else { return false }
                return abs(bLat - lat) < radius && abs(bLng - lng) < radius
            }
            .prefix(12)
            .map { "\($0.displayName) (\($0.address ?? ""))" }
        droppedPin = coord
        droppedPinNearby = Array(nearby)
        droppedPinAddress = nil
        showPinAskMore = true
        Task {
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
        VStack(spacing: 0) {
            // Row 1: search bar
            HStack(spacing: 10) {
                ExploreSearchBar(searchText: $searchText, onSearch: {
                    guard !searchText.isEmpty else {
                        vm.searchResults = []
                        vm.searchSuggestions = []
                        liveSearchText = ""
                        return
                    }
                    liveSearchText = searchText
                    Task {
                        vm.searchSuggestions = []
                        await vm.search(query: searchText, center: region.center)
                        if let first = vm.searchResults.first, let lat = first.latitude, let lng = first.longitude {
                            recenter(to: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                                     span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005))
                        }
                    }
                }, onTextChange: { newValue in
                    liveSearchText = newValue
                    if newValue.isEmpty {
                        vm.searchSuggestions = []
                        vm.searchResults = []
                        photosByBin = [:]
                        return
                    }
                    // quickSearch is now synchronous client-side — fires immediately
                    vm.quickSearch(query: newValue)
                }, onFocus: {
                    // Load hint index for instant suggestions; warm interpreter in background
                    Task { await vm.loadHintIndex() }
                    guard !searchWarmedUp else { return }
                    searchWarmedUp = true
                    Task { await SearchQueryInterpreter.warmUp() }
                })
            }
            .padding(.horizontal, 16).padding(.top, 8)

            if liveSearchText.isEmpty {
                Text("Drop a pin and ask anything")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, 20)
                    .transition(.opacity)
            }

            // Prediction dropdown
            if !vm.searchSuggestions.isEmpty && !liveSearchText.isEmpty {
                VStack(spacing: 0) {
                    ForEach(vm.searchSuggestions.prefix(6)) { building in
                        Button {
                            searchText = building.name ?? building.address ?? ""
                            vm.searchSuggestions = []
                            if let lat = building.latitude, let lng = building.longitude {
                                recenter(to: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                                         span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005))
                                vm.selectedBuilding = building
                            }
                            Task { await vm.search(query: searchText, center: region.center) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "building.2")
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(building.displayName)
                                        .font(.appFootnoteBold)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let style = building.style ?? building.primaryAesthetic {
                                        Text(style)
                                            .font(.appCaption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(systemName: "arrow.up.left")
                                    .font(.appCaption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)

                        if building.id != vm.searchSuggestions.prefix(6).last?.id {
                            Divider().padding(.leading, 42)
                        }
                    }
                }
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }

        // Search Here button
        if showBuildings && (showSearchHere || vm.isLoading) {
            let searchAreaBg: AnyShapeStyle = showSearchHere ? AnyShapeStyle(AppColors.accent) : AnyShapeStyle(.regularMaterial)
            Button {
                guard !vm.isLoading else { return }
                Task {
                    showSearchHere = false
                    let coord = region.center
                    lastLoadCenter = coord
                    let userId = appState.currentUser?.id.uuidString
                    await vm.load(near: coord, userId: userId)
                }
            } label: {
                HStack(spacing: 6) {
                    if vm.isLoading {
                        ProgressView().scaleEffect(0.7).tint(.primary)
                        Text("Searching…").font(.appFootnoteBold).foregroundStyle(.primary)
                    } else {
                        Image(systemName: "magnifyingglass").font(.appCaptionSemi)
                        Text("Search this area").font(.appFootnoteBold)
                    }
                }
                .foregroundStyle(showSearchHere ? .white : .primary)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(searchAreaBg, in: Capsule())
                .shadow(color: .black.opacity(0.15), radius: 6, x: 0, y: 2)
            }
            .padding(.top, 12)
            .transition(.scale.combined(with: .opacity).animation(.spring(response: 0.3, dampingFraction: 0.7)))
        }

        // GPS / location banner
        if locationService.location == nil {
            Label("Acquiring GPS…", systemImage: "location.slash")
                .font(.appCaption.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.7), in: Capsule())
                .padding(.top, 8)
        }
    }

    /// Block-zoom threshold: span < this value = tactical register (archive
    /// view, layer controls available). Span > this value = strategic register
    /// (clean city-zoom view, Kit's constellation only, no layer noise).
    private var isBlockZoom: Bool { region.span.latitudeDelta < 0.012 }

    @ViewBuilder
    private var bottomAreaView: some View {
        let hasResults = (!vm.searchResults.isEmpty || !vm.poiOnlyItems.isEmpty) && !searchText.isEmpty
        let hasGrok = !vm.grokLiveText.isEmpty || vm.grokLiveStreaming

        VStack(spacing: 8) {
            if hasResults {
                ExploreSearchResultsView(buildings: vm.searchResults, vm: vm, photosByBin: photosByBin, onRecenter: { coord in
                    recenter(to: coord, span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005))
                })
            }

            if hasResults && hasGrok {
                GrokLivePanel(text: vm.grokLiveText, isStreaming: vm.grokLiveStreaming)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Layer controls only at block zoom (tactical register).
            // At city zoom the orb owns the bottom; no layer noise.
            // This is the strategic/tactical register from the design notes.
            if !hasResults && isBlockZoom {
                layerControlsToolbar
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(.bottom, hasResults ? 16 : 48)
        .animation(.easeInOut(duration: 0.25), value: isBlockZoom)
    }

    private var activeLayerCount: Int {
        [showBuildings, showCommunityPosts, vm.showWikipedia, vm.showLoreEvents, vm.showPlaques, vm.showResidentAdvisor]
            .filter { $0 }.count
    }

    @ViewBuilder
    private var layerControlsToolbar: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Expanded layers panel
            if showLayersPanel {
                // Lore category filter chips — topmost, shown when lore layer is active
                if vm.showLoreEvents {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(LoreEvent.Category.allCases, id: \.self) { cat in
                                let active = vm.activeLoreCategories.contains(cat)
                                Button {
                                    if active && vm.activeLoreCategories.count == 1 { return }
                                    if active { vm.activeLoreCategories.remove(cat) }
                                    else { vm.activeLoreCategories.insert(cat) }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(cat.icon).font(.system(size: 11))
                                        Text(cat.label).font(.appMicroSemi)
                                    }
                                    .foregroundStyle(active ? .white : .secondary)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(active ? AnyShapeStyle(Color(hex: "#C00000")) : AnyShapeStyle(.regularMaterial), in: Capsule())
                                    .shadow(color: .black.opacity(0.08), radius: 3, x: 0, y: 1)
                                }
                            }
                        }
                        .padding(.horizontal, 2).padding(.vertical, 2)
                    }
                }

                HStack(spacing: 10) {
                    let buildingsBg: AnyShapeStyle = showBuildings ? AnyShapeStyle(AppColors.accent) : AnyShapeStyle(.regularMaterial)
                    Button { showBuildings.toggle(); showTooltip("Buildings") } label: {
                        Image(systemName: "building.2.fill")
                            .font(.appFootnoteBold)
                            .foregroundStyle(showBuildings ? .white : .secondary)
                            .frame(width: 44, height: 44)
                            .background(buildingsBg, in: Circle())
                            .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                    }
                    let postsBg: AnyShapeStyle = showCommunityPosts ? AnyShapeStyle(Color(hex: "#F5A623").opacity(0.18)) : AnyShapeStyle(.regularMaterial)
                    Button { showCommunityPosts.toggle(); showTooltip("Community") } label: {
                        Image(systemName: "person.2.fill")
                            .font(.appFootnoteBold)
                            .foregroundStyle(showCommunityPosts ? Color(hex: "#F5A623") : .secondary)
                            .frame(width: 44, height: 44)
                            .background(postsBg, in: Circle())
                            .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                    }
                    let wikiBg: AnyShapeStyle = vm.showWikipedia ? AnyShapeStyle(Color(hex: "#1D6FA4")) : AnyShapeStyle(.regularMaterial)
                    Button {
                        vm.showWikipedia.toggle()
                        if vm.showWikipedia { Task { await vm.loadLoreItems(near: region.center) } }
                        else { vm.loreItems = [] }
                        showTooltip("Wikipedia")
                    } label: {
                        Image(systemName: "globe")
                            .font(.appSubheadlineSemi)
                            .foregroundStyle(vm.showWikipedia ? .white : .secondary)
                            .frame(width: 44, height: 44)
                            .background(wikiBg, in: Circle())
                            .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                    }
                    let loreBg: AnyShapeStyle = vm.showLoreEvents ? AnyShapeStyle(Color(hex: "#C00000")) : AnyShapeStyle(.regularMaterial)
                    Button {
                        vm.showLoreEvents.toggle()
                        if vm.showLoreEvents { Task { await vm.loadLoreItems(near: region.center) } }
                        else { vm.loreEvents = [] }
                        showTooltip("Lore Events")
                    } label: {
                        Image(systemName: "flame.fill")
                            .font(.appSubheadlineSemi)
                            .foregroundStyle(vm.showLoreEvents ? .white : .secondary)
                            .frame(width: 44, height: 44)
                            .background(loreBg, in: Circle())
                            .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                    }
                    let plaqueBg: AnyShapeStyle = vm.showPlaques ? AnyShapeStyle(Color(hex: "#7B5C2E").opacity(0.18)) : AnyShapeStyle(.regularMaterial)
                    Button {
                        vm.showPlaques.toggle()
                        if vm.showPlaques { Task { await vm.loadLoreItems(near: region.center) } }
                        else { vm.plaques = [] }
                        showTooltip("Plaques")
                    } label: {
                        Text("🪧")
                            .font(.system(size: 18))
                            .frame(width: 44, height: 44)
                            .background(plaqueBg, in: Circle())
                            .overlay(Circle().strokeBorder(vm.showPlaques ? Color(hex: "#7B5C2E") : Color.clear, lineWidth: 1.5))
                            .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                    }
                    let raBg: AnyShapeStyle = vm.showResidentAdvisor ? AnyShapeStyle(Color.black) : AnyShapeStyle(.regularMaterial)
                    Button {
                        vm.showResidentAdvisor.toggle()
                        if vm.showResidentAdvisor { Task { await vm.loadLoreItems(near: region.center) } }
                        else { vm.raEvents = [] }
                        showTooltip("Music")
                    } label: {
                        Image(systemName: "headphones")
                            .font(.appSubheadlineSemi)
                            .foregroundStyle(vm.showResidentAdvisor ? .white : .secondary)
                            .frame(width: 44, height: 44)
                            .background(raBg, in: Circle())
                            .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                    }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(alignment: .bottom, spacing: 10) {
                // Layers toggle button
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                        showLayersPanel.toggle()
                    }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "square.3.layers.3d")
                            .font(.appSubheadlineSemi)
                            .foregroundStyle(showLayersPanel ? .white : .secondary)
                            .frame(width: 44, height: 44)
                            .background(showLayersPanel ? AnyShapeStyle(AppColors.accent) : AnyShapeStyle(.regularMaterial), in: Circle())
                            .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                        if activeLayerCount > 0 {
                            Text("\(activeLayerCount)")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 16, height: 16)
                                .background(AppColors.accent, in: Circle())
                                .offset(x: 4, y: -4)
                        }
                    }
                }

                // Contribute button — visible when community posts layer is active
                if showCommunityPosts {
                    Button {
                        showContributeFlow = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.appSubheadlineSemi)
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Color(hex: "#F5A623"), in: Circle())
                            .shadow(color: Color(hex: "#F5A623").opacity(0.4), radius: 6, x: 0, y: 3)
                    }
                    .disabled(locationService.location == nil)
                    .transition(.scale.combined(with: .opacity))
                }

                // Location button — kept on the LEFT side so it doesn't
                // collide with the bottom-right Kit orb anchor. Sits next to
                // the layers button.
                Button {
                    let coord = locationService.location?.coordinate ?? CLLocationCoordinate2D(latitude: 40.7549, longitude: -73.9840)
                    recenter(to: coord)
                } label: {
                    Image(systemName: "location.fill")
                        .font(.appSubheadlineSemi)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .background(.regularMaterial, in: Circle())
                        .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                }

                Spacer()
            }
        }
        .padding(.horizontal, 16)
    }

    private func showTooltip(_ label: String) {
        tooltipTask?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { activeTooltip = label }
        tooltipTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.15)) { activeTooltip = nil }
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
            guard let lat = row.lat, let lng = row.lng else { return nil }
            return Building(
                bin: row.bin,
                bbl: nil,
                name: row.building_name,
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

    private func recomputeMapItems() {
        clusterDebounceTask?.cancel()
        clusterDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000) // 100ms debounce
            guard !Task.isCancelled else { return }
            let source = vm.searchResults.isEmpty ? vm.buildings : vm.searchResults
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
            let extraPicks = kitPickBuildings.filter { !sourceBins.contains(cleanBin($0.bin)) }
            let extraGhosts = kitGhostBuildings.filter { !sourceBins.contains(cleanBin($0.bin)) }
            // Wishlist injection — wishlisted buildings must render at every
            // zoom, even if outside the current 2km fetch. Dedup against the
            // source AND injected picks/ghosts so we don't double-insert.
            let injectedBins = sourceBins
                .union(extraPicks.map { cleanBin($0.bin) })
                .union(extraGhosts.map { cleanBin($0.bin) })
            let extraWishlist = showWishlist
                ? wishlistBuildings.filter { !injectedBins.contains(cleanBin($0.bin)) }
                : []
            // Saved-conversation injection — always included so dog-ear pins
            // never flicker when the viewport shifts or the canon reloads.
            // dedupComplexes (with savedBins in protectedBins) handles duplicates.
            let prefiltered = (source + extraPicks + extraGhosts + extraWishlist + savedConversationBuildings)
                .filter { $0.latitude != nil && $0.longitude != nil }
            let span = region.span
            // Pass picks in the order KitCanonService returned them
            // (jink_score DESC) so per-cell dominant-pick selection is
            // deterministic.
            let orderedPicks = kitPickBuildings.map(\.bin)
            let ghostBinSet = kitGhosts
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
            mapItems = result.items
            demotedPickBins = result.demotedPickBins
            labeledBins = result.labeledBins
            lastClusteredSpan = span
        }
    }

    private func recomputeLoreMapItems() {
        loreClusterDebounceTask?.cancel()
        loreClusterDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            let events = vm.filteredLoreEvents
            let span = region.span
            let items = await Task.detached(priority: .userInitiated) {
                computeLoreMapItems(events: events, span: span)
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
        guard showBuildings, vm.searchResults.isEmpty, !vm.isLoading else { return }
        let center = region.center
        if let last = lastLoadCenter {
            let dx = (center.latitude - last.latitude) * 111_000
            let dy = (center.longitude - last.longitude) * 85_000
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance < 600 { return }
        }
        lastLoadCenter = center
        withAnimation { showSearchHere = false }
        let userId = appState.currentUser?.id.uuidString
        baseLoadTask?.cancel()
        baseLoadTask = Task {
            await vm.load(near: center, userId: userId)
            guard !Task.isCancelled else { return }
            recomputeMapItems()
        }
    }

    /// Programmatically move the map. Updates both the camera (what the Map
    /// actually renders) and `region` (the value the fetch/cull/zoom logic
    /// reads), keeping them in sync. Use this for every non-gesture move —
    /// search recenter, tap-to-zoom, focus building, GPS recenter.
    private func recenter(to center: CLLocationCoordinate2D, span: MKCoordinateSpan? = nil, animated: Bool = true) {
        let newSpan = span ?? region.span
        let newRegion = MKCoordinateRegion(center: center, span: newSpan)
        region = newRegion
        if animated {
            withAnimation(.easeInOut(duration: 0.4)) { cameraPosition = .region(newRegion) }
        } else {
            cameraPosition = .region(newRegion)
        }
    }

    private func updateSearchHereVisibility(liveCenter: CLLocationCoordinate2D? = nil) {
        guard let last = lastLoadCenter else { return }
        let centerCoord = liveCenter ?? region.center
        let current = CLLocation(latitude: centerCoord.latitude, longitude: centerCoord.longitude)
        let loaded = CLLocation(latitude: last.latitude, longitude: last.longitude)
        let drifted = current.distance(from: loaded) > 300
        if drifted && !showSearchHere { withAnimation { showSearchHere = true } }
        else if !drifted && showSearchHere { withAnimation { showSearchHere = false } }
    }

    /// Display a Kit bubble for ~5s, then clear. Calls cancel any pending
    /// clear task so back-to-back bubbles don't dismiss each other early.
    /// Provisional copy throughout — final voice pass in Phase 5.
    private func showKitBubble(_ text: String, bin: String? = nil, duration: TimeInterval = 5.0) {
        kitBubbleClearTask?.cancel()
        kitBubbleText = text
        kitBubbleBin = bin
        lastBubbleTime = Date()
        kitBubbleClearTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            kitBubbleText = nil
            kitBubbleBin = nil
        }
    }

    /// Random idle bubble — only fires if enough time has passed since the
    /// last bubble + with a low probability per call site. Keeps Kit's
    /// commentary ephemeral and surprising rather than constant.
    private func maybeShowIdleBubble() {
        // Throttle: never more than one bubble per 30s.
        guard Date().timeIntervalSince(lastBubbleTime) > 30 else { return }
        // ~40% chance per eligible trigger (was 25%).
        guard Double.random(in: 0..<1) < 0.40 else { return }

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
    /// Debounced via `kitCanonCenter` + `kitCanonRefreshMeters` so small pans
    /// don't thrash the RPC.
    private func loadKitCanon() async {
        let center = region.center
        if let last = kitCanonCenter {
            let dx = (center.latitude - last.latitude) * 111_000  // m per deg lat
            let dy = (center.longitude - last.longitude) * 85_000 // ~m per deg lng at NYC lat
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance < kitCanonRefreshMeters { return }
        }

        // Radius = viewport half-diagonal, clamped to [800m, 4000m]. At a
        // typical default zoom (~5km wide viewport) this lands around 2.5 km.
        let halfDiagMeters: Double = {
            let latM = region.span.latitudeDelta * 111_000
            let lngM = region.span.longitudeDelta * 85_000
            return (latM * latM + lngM * lngM).squareRoot() / 2.0
        }()
        let radiusMeters = max(800, min(4000, Int(halfDiagMeters)))

        // Blend the user's archetype vector with the active mood vector before
        // the RPC ranks. No SQL change required — the existing
        // `in_user_vector` parameter handles the cosine-distance bias and
        // mood is just a synthetic point in the same archetype basis.
        let userVector = MoodInterpreter.blend(
            userVector: appState.aestheticProfile?.normalizedVector,
            mood: appState.activeMood
        )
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

        // result.buildings arrives sorted by final_jink_score DESC — preserve
        // that order in kitPickBuildings so the per-cell dominant-pick pass
        // downstream can pick the strongest pick deterministically.
        // Wrap the swap in a short crossfade so the constellation eases in
        // rather than yanking when the user pans across the debounce edge.
        withAnimation(.easeOut(duration: 0.25)) {
            kitPicks = result.picks
            kitGhosts = result.ghosts
            kitPickBuildings = result.buildings.filter { result.picks.contains($0.bin) }
            kitGhostBuildings = result.buildings.filter { result.ghosts.contains($0.bin) }
        }
        // Components live outside the animation — they're metadata, not
        // visual state, and animating a dictionary swap has no effect.
        kitScoreComponents = result.components

        // Client-side re-rank: when a mood is active, re-elect picks from the
        // full pool using merit/surprise/fame/use/aestheticProfile signals.
        // The RPC already biased the pool via the blended archetype vector;
        // this pass makes the visible pick-set respond to mood directly.
        if let mood = appState.activeMood {
            let reranked = MoodReranker.rerank(
                allBuildings: result.buildings,
                components: kitScoreComponents,
                currentPickCount: kitPickBuildings.count,
                mood: mood
            )
            withAnimation(.easeOut(duration: 0.25)) {
                kitPicks = reranked.picks
                kitPickBuildings = result.buildings.filter { reranked.picks.contains($0.bin) }
                kitGhosts = result.ghosts.union(reranked.demoted)
                kitGhostBuildings = result.buildings.filter {
                    kitGhosts.contains($0.bin) && !reranked.picks.contains($0.bin)
                }
            }
        }

        kitCanonCenter = center
        recomputeMapItems()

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
                communityPosts = fetched
            } catch is CancellationError {
                // Expected when the user pans faster than the network.
            } catch {
                print("[MapView] Failed to load community posts: \(error)")
            }
        }
    }
}

// MARK: - Cluster Pin

private struct ClusterPin: View {
    let count: Int
    let dominantAesthetic: String?
    private var color: Color { archetypeColor(for: dominantAesthetic) }
    var body: some View {
        ZStack {
            Circle().fill(color).frame(width: 32, height: 32).overlay(Circle().stroke(.white, lineWidth: 1.5)).shadow(color: .black.opacity(0.3), radius: 3, x: 0, y: 2)
            Text("\(count)").font(.appFootnoteBold).foregroundStyle(.white)
        }
    }
}

// MARK: - Building callout pill

private struct BuildingCallout: View {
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
    /// When non-nil and `hasMemory` is true, the conversation glyph becomes
    /// its own tap target. Tapping it opens the most recent saved
    /// conversation for the building rather than the BuildingDetailSheet.
    var onMemoryTap: (() -> Void)? = nil

    private var color: Color { archetypeColor(for: building.primaryAesthetic ?? building.style) }
    private var label: String { building.name ?? building.address ?? "Building" }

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

    var body: some View {
        switch role {
        case .wantToVisit:
            wishlistStar
        case .pick:
            // Flatten the pill to dot+caption as we cross from city → block.
            // The pill is the strategic-register signal; at block zoom it's
            // noisy on top of the archive. registerStrength does the linear
            // interpolation; below 0.4 we hand off to the dot form so the
            // pill doesn't visually fight with the surrounding density.
            if registerStrength > 0.4 {
                pickCallout.opacity(pickOpacity)
            } else {
                pickDotWithCaption.opacity(pickOpacity)
            }
        case .demotedPick:
            demotedPickDot.opacity(demotedPickOpacity)
        case .ghost:
            ghostDot.opacity(ghostOpacity)
        case .defaultLandmark:
            defaultDot.opacity(defaultOpacity)
        }
    }

    private var wishlistStar: some View {
        VStack(spacing: 2) {
            ZStack {
                Image(systemName: "star.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(AppColors.accent)
                    .shadow(color: .black.opacity(0.35), radius: 2, x: 0, y: 1)
                Image(systemName: "star")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
            }
            .overlay(alignment: .topTrailing) {
                if hasMemory {
                    DogEar(tint: AppColors.accent, onTap: onMemoryTap)
                        .offset(x: 10, y: -10)
                }
            }
            .scaleEffect(isSelected ? 1.15 : 1.0)
            if registerStrength < 0.4, let n = building.name, !n.isEmpty, n != "0" {
                Text(n)
                    .font(.appNano)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }

    private var pickCallout: some View {
        // Scale the whole pill smoothly with registerStrength so the
        // transition into the dot form doesn't jump. At s=1 we're full size;
        // at s=0.4 we're at ~0.7 — visually noticeably shrunken, just before
        // the switch to the dot+caption form.
        let scale = 0.7 + 0.3 * ((registerStrength - 0.4) / 0.6)
        return VStack(spacing: 0) {
            Text(label)
                .font(.appNano)
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: 110)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    ZStack {
                        color
                        if isScanned {
                            DiagonalHatchPattern()
                                .stroke(Color.white.opacity(0.3), lineWidth: 1)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white, lineWidth: isSelected ? 1.5 : 0))
                .overlay(alignment: .topTrailing) {
                    if hasMemory {
                        DogEar(tint: dogEarTint, onTap: onMemoryTap)
                            .offset(x: 8, y: -10)
                    }
                }
                .scaleEffect(isSelected ? 1.08 : 1.0)
            Triangle().fill(color).frame(width: 8, height: 6)
        }
        .scaleEffect(scale)
        .shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 1)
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
            Circle()
                .fill(color)
                .frame(width: 16, height: 16)
                .overlay(Circle().stroke(.white, lineWidth: 2))
                .overlay(alignment: .topTrailing) {
                    if hasMemory {
                        DogEar(tint: dogEarTint, onTap: onMemoryTap)
                            .offset(x: 8, y: -10)
                    }
                }
                .shadow(color: color.opacity(0.55), radius: 5, x: 0, y: 0)
                .shadow(color: .black.opacity(0.30), radius: 1.5, y: 0.5)
                .scaleEffect(isSelected ? 1.15 : 1.0)
                .animation(.easeOut(duration: 0.15), value: isSelected)
            if labelAllowed {
                Text(label)
                    .font(.appNano)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: 96)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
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
        Circle()
            .fill(color)
            .frame(width: 16, height: 16)
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .overlay(alignment: .topTrailing) {
                if hasMemory {
                    DogEar(tint: dogEarTint, onTap: onMemoryTap)
                        .offset(x: 8, y: -10)
                }
            }
            .shadow(color: color.opacity(0.55), radius: 5, x: 0, y: 0)
            .shadow(color: .black.opacity(0.30), radius: 1.5, y: 0.5)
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
            .frame(width: 13, height: 13)
            .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if hasMemory {
                    DogEar(tint: dogEarTint, onTap: onMemoryTap)
                        .offset(x: 8, y: -10)
                }
            }
            .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 0)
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
            .frame(width: 10, height: 10)
            .overlay(Circle().stroke(.white.opacity(0.5), lineWidth: 0.75))
            .overlay(alignment: .topTrailing) {
                if hasMemory {
                    DogEar(tint: dogEarTint, onTap: onMemoryTap)
                        .offset(x: 8, y: -10)
                }
            }
            .shadow(color: color.opacity(0.45), radius: 4, x: 0, y: 0)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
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

// MARK: - Archetype Legend

private struct ArchetypeLegend: View {
    let mapItems: [MapItem]

    private var entries: [(name: String, color: Color)] {
        // Group by resolved color so each archetype color appears once with a canonical label.
        var colorToName: [String: (name: String, color: Color)] = [:]
        func record(_ rawName: String?) {
            guard let raw = rawName, !raw.isEmpty else { return }
            let color = archetypeColor(for: raw)
            let hexKey = color.description
            if colorToName[hexKey] == nil {
                let label = canonicalArchetypeName(for: raw)
                colorToName[hexKey] = (name: label, color: color)
            }
        }
        for item in mapItems {
            switch item {
            case .single(let b): record(b.primaryAesthetic ?? b.style)
            case .cluster(_, _, let dominant): record(dominant)
            }
        }
        return colorToName.values
            .sorted { $0.name < $1.name }
            .map { ($0.name, $0.color) }
    }

    var body: some View {
        if entries.isEmpty { EmptyView() } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(entries, id: \.0) { name, color in
                    HStack(spacing: 6) {
                        Circle().fill(color).frame(width: 8, height: 8)
                        Text(name).font(.appMicroSemi).foregroundStyle(.primary)
                    }
                }
            }.padding(.horizontal, 10).padding(.vertical, 8)
        }
    }
}

// MARK: - Community Post Pin

struct CommunityPostPin: View {
    let post: CommunityPost
    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    Circle()
                        .fill(Color.yellow)
                        .frame(width: 28, height: 28)
                        .overlay(Circle().stroke(.white, lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.3), radius: 3, x: 0, y: 2)
                    Image(systemName: "lightbulb.fill")
                        .font(.appFootnoteBold)
                        .foregroundStyle(.white)
                }
                if post.likeCount > 0 {
                    Text("\(post.likeCount)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(Color.red, in: Capsule())
                        .offset(x: 6, y: -6)
                }
            }
            Triangle().fill(Color.yellow).frame(width: 8, height: 6)
        }
    }
}

// MARK: - Community Post Detail Sheet

struct CommunityPostDetailSheet: View {
    let post: CommunityPost
    @Environment(AppState.self) private var appState
    @State private var showReportConfirm = false
    @State private var reported = false
    @State private var imageExpanded = false
    @State private var isLiked = false
    @State private var likeCount = 0
    @State private var isTogglingLike = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Photo — tap to expand
            let encodedUrl = URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
            ZStack(alignment: .bottomTrailing) {
                CachedAsyncImage(url: encodedUrl, contentMode: .fill)
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .clipped()
                    .cornerRadius(12)
                    .onTapGesture { imageExpanded = true }
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.appCaption)
                    .foregroundStyle(.white)
                    .padding(6)
                    .background(.black.opacity(0.5), in: Circle())
                    .padding(10)
                    .allowsHitTesting(false)
            }

            // Place name + Caption
            if let place = post.placeName, !place.isEmpty {
                Text(place)
                    .font(.appFootnoteBold)
                    .foregroundStyle(AppColors.accent)
            }
            if !post.caption.isEmpty {
                Text(post.caption)
                    .font(.appBody)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Metadata + Like
            HStack(spacing: 12) {
                Image(systemName: "lightbulb.fill")
                    .foregroundStyle(.yellow)
                Text("Community Find")
                    .font(.appCaptionBold)
                    .foregroundStyle(.secondary)
                Spacer()
                if let date = post.createdAt {
                    Text(date, style: .relative)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
            }

            // Like button
            HStack(spacing: 10) {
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
                            .foregroundStyle(isLiked ? .red : .secondary)
                        Text(likeCount > 0 ? "\(likeCount)" : "Like")
                            .font(.appSubheadlineSemi)
                            .foregroundStyle(isLiked ? .red : .secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(.systemGray6), in: Capsule())
                }
                .disabled(isTogglingLike)
                Spacer()
            }

            // Report button
            Button(action: { showReportConfirm = true }) {
                Label(reported ? "Reported" : "Report", systemImage: reported ? "flag.fill" : "flag")
                    .font(.appCaption)
                    .foregroundStyle(reported ? Color.secondary : Color.red)
            }
            .disabled(reported)
            .confirmationDialog("Report this post?", isPresented: $showReportConfirm, titleVisibility: .visible) {
                Button("Report as inappropriate", role: .destructive) {
                    Task {
                        try? await CommunityPostService.shared.flagPost(id: post.id)
                        reported = true
                    }
                }
                Button("Cancel", role: .cancel) { }
            }

            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .sheet(isPresented: $imageExpanded) {
            let encodedUrl = URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
            ExploreFullScreenImageViewer(url: encodedUrl, onDismiss: { imageExpanded = false })
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .task {
            likeCount = post.likeCount
            guard let userId = appState.currentUser?.id.uuidString else { return }
            async let liked = CommunityPostService.shared.hasUserLiked(postId: post.id, userId: userId)
            async let count = CommunityPostService.shared.fetchLikeCount(postId: post.id)
            isLiked = (try? await liked) ?? false
            if let fresh = try? await count { likeCount = fresh }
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

private struct DroppedPinView: View {
    @State private var pulse = false
    var body: some View {
        ZStack {
            Circle()
                .fill(AppColors.accent.opacity(0.2))
                .frame(width: 44, height: 44)
                .scaleEffect(pulse ? 1.4 : 1.0)
                .opacity(pulse ? 0 : 1)
                .animation(.easeOut(duration: 1.0).repeatForever(autoreverses: false), value: pulse)
            Circle()
                .fill(AppColors.accent)
                .frame(width: 20, height: 20)
                .overlay(Circle().stroke(.white, lineWidth: 2))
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
    @Binding var selectedPlaque: PlaqueMark?
    @Binding var selectedRAEvent: RAEvent?
    @Binding var showPinAskMore: Bool
    @Binding var droppedPin: CLLocationCoordinate2D?
    @Binding var droppedPinNearby: [String]
    @Binding var droppedPinAddress: String?
    @Binding var presentedSavedConversation: SavedConversation?
    /// Per-BIN component scores from the most recent canon fetch. Detail
    /// sheet uses this to render Kit's "why this" line.
    var kitScoreComponents: [String: KitCanonService.ScoreComponents]

    func body(content: Content) -> some View {
        content
            .sheet(item: $vm.selectedBuilding) { b in
                BuildingDetailSheet(
                    building: b,
                    vm: vm,
                    kitComponents: kitScoreComponents[b.bin]
                )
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
            .sheet(item: $selectedLoreItem) { item in
                LoreDetailSheet(item: item)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $selectedLoreEvent) { event in
                LoreEventSheet(event: event)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $selectedPlaque) { plaque in
                PlaqueSheet(plaque: plaque)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $selectedRAEvent) { event in
                RAEventSheet(event: event)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showPinAskMore, onDismiss: { droppedPin = nil; droppedPinNearby = []; droppedPinAddress = nil }) {
                if let pin = droppedPin {
                    AskMoreSheet(context: .mapPin(coordinate: pin, nearbyBuildings: droppedPinNearby, resolvedAddress: droppedPinAddress))
                        .environment(appState)
                }
            }
    }
}

private struct ContributePickerWrapper: UIViewControllerRepresentable {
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

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self) else {
                onCancel()
                return
            }
            
            // Try to load the raw data for EXIF extraction
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                var location: CLLocationCoordinate2D? = nil
                if let data = data,
                   let source = CGImageSourceCreateWithData(data as CFData, nil),
                   let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
                   let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any] {
                   
                    if let lat = gps[kCGImagePropertyGPSLatitude as String] as? Double,
                       let latRef = gps[kCGImagePropertyGPSLatitudeRef as String] as? String,
                       let lon = gps[kCGImagePropertyGPSLongitude as String] as? Double,
                       let lonRef = gps[kCGImagePropertyGPSLongitudeRef as String] as? String {
                       
                        let latitude = latRef == "N" ? lat : -lat
                        let longitude = lonRef == "E" ? lon : -lon
                        location = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                    }
                }
                
                provider.loadObject(ofClass: UIImage.self) { [weak self] image, _ in
                    DispatchQueue.main.async {
                        if let image = image as? UIImage {
                            self?.onPick(image, location)
                        } else {
                            self?.onCancel()
                        }
                    }
                }
            }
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

#if DEBUG
// MARK: - Debug HUD

private struct DebugCanonHUD: View {
    let picks: Int
    let ghosts: Int
    let items: Int
    let demoted: Int
    let span: Double
    @State private var hidden = false
    var body: some View {
        if hidden { EmptyView() } else {
            VStack(alignment: .leading, spacing: 2) {
                Text("picks \(picks) · ghosts \(ghosts)")
                Text("demoted \(demoted) · items \(items)")
                Text(String(format: "span %.4f", span))
            }
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
            .onTapGesture { hidden = true }
        }
    }
}

// MARK: - Layer tooltip bubble

private struct TooltipPointer: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

private struct TooltipBubble: View {
    let label: String
    var body: some View {
        VStack(spacing: 0) {
            Text(label)
                .font(.appMicroSemi)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
            TooltipPointer()
                .fill(.ultraThinMaterial)
                .frame(width: 10, height: 5)
        }
        .shadow(color: .black.opacity(0.14), radius: 5, x: 0, y: 2)
    }
}
#endif

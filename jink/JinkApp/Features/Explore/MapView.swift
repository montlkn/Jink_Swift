import Auth
import SwiftUI
import MapKit
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import ImageIO

// MARK: - MapView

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
    @State private var lastLoadCenter: CLLocationCoordinate2D? = nil
    @State private var showSearchHere = false
    @State private var searchText = ""
    @State private var liveSearchText = ""
    @State private var mapItems: [MapItem] = []
    @State private var lastClusteredSpan: MKCoordinateSpan = MKCoordinateSpan(latitudeDelta: 0, longitudeDelta: 0)
    @State private var communityPosts: [CommunityPost] = []
    @State private var selectedPost: CommunityPost? = nil
    @State private var showBuildings = true
    @State private var showCommunityPosts = false  // off by default — opt-in at block zoom
    @State private var selectedLoreItem: LoreItem? = nil
    @State private var selectedLoreEvent: LoreEvent? = nil
    @State private var selectedPlaque: PlaqueMark? = nil
    @State private var selectedRAEvent: RAEvent? = nil
    @State private var loreMapItems: [LoreMapItem] = []
    @State private var loreClusterDebounceTask: Task<Void, Never>? = nil
    @State private var searchDebounceTask: Task<Void, Never>? = nil
    @State private var clusterDebounceTask: Task<Void, Never>? = nil
    @State private var searchWarmedUp = false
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

    // Kit canon state — picks (top jink_score) and ghosts (tourist-fame).
    // BINs are the lookup key. The three-tier visual treatment in
    // buildingCalloutView consults these sets to render each building.
    @State private var kitPicks: Set<String> = []
    @State private var kitGhosts: Set<String> = []
    @State private var kitCanonCenter: CLLocationCoordinate2D? = nil  // last fetch center
    private let kitCanonRefreshMeters: Double = 500  // refresh threshold

    // Kit bubble state — ephemeral editorial line floating above the orb.
    // Cleared after a short window. Triggered by first-launch + random
    // dwell + zoom-threshold cross. Not on every map gesture.
    @State private var kitBubbleText: String? = nil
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
    enum KitRole { case pick, ghost, defaultLandmark }

    private func kitRole(for bin: String) -> KitRole {
        if kitPicks.contains(bin) { return .pick }
        if kitGhosts.contains(bin) { return .ghost }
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
            let role = kitRole(for: b.bin)
            BuildingCallout(
                building: b,
                isSelected: isSelected,
                isScanned: isScanned,
                role: role,
                registerStrength: registerStrength
            )
            .onTapGesture { vm.selectedBuilding = b }
        case .cluster(let n, _, let d):
            ClusterPin(count: n, dominantAesthetic: d)
                .onTapGesture {
                    withAnimation {
                        region.center = item.coordinate
                        region.span = MKCoordinateSpan(
                            latitudeDelta: region.span.latitudeDelta * 0.4,
                            longitudeDelta: region.span.longitudeDelta * 0.4
                        )
                    }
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
                    withAnimation {
                        region.center = item.coordinate
                        region.span = MKCoordinateSpan(
                            latitudeDelta: region.span.latitudeDelta * 0.4,
                            longitudeDelta: region.span.longitudeDelta * 0.4
                        )
                    }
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
                droppedPinAddress: $droppedPinAddress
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
                Task { await loadCommunityPosts() }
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
                Task { await GeminiService.warmUp() }
                let coord = locationService.location?.coordinate ?? CLLocationCoordinate2D(latitude: 40.7549, longitude: -73.9840)
                withAnimation { region.center = coord }
                lastLoadCenter = coord
                let userId = appState.currentUser?.id.uuidString
                await vm.load(near: coord, userId: userId)
                await loadCommunityPosts()
                await loadKitCanon(near: coord)
                recomputeMapItems()
                // First-launch greeting from Kit. Locked copy.
                if !kitHasGreeted {
                    kitHasGreeted = true
                    try? await Task.sleep(nanoseconds: 700_000_000)  // let map settle
                    showKitBubble("Try one of these. We'll get sharper.", duration: 6.0)
                }
                if let building = focusedBuilding {
                    vm.selectedBuilding = building
                    if let lat = building.latitude, let lng = building.longitude {
                        withAnimation {
                            region.center = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                            region.span = MKCoordinateSpan(latitudeDelta: 0.003, longitudeDelta: 0.003)
                        }
                    }
                }
                if let query = initialQuery, !query.isEmpty {
                    searchText = query
                    liveSearchText = query
                    await vm.search(query: query, center: region.center)
                    if let first = vm.searchResults.first, let lat = first.latitude, let lng = first.longitude {
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) {
                            region.center = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                            region.span = MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
                        }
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

        }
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
                bubbleText: kitBubbleText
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
        Map(position: Binding(
            get: { .region(region) },
            set: { if let r = $0.region { region = r } }
        )) {
            mapAnnotations
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .environment(\.colorScheme, .light)
        .ignoresSafeArea(.all, edges: .top)
        .onMapCameraChange { context in
            region = context.region
            updateSearchHereVisibility()
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            Task { await loadCommunityPosts() }
            Task { await loadKitCanon(near: context.region.center) }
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
        .onChange(of: vm.searchResults.count) { _, _ in recomputeMapItems() }
        .onChange(of: vm.loreEvents.count) { _, _ in recomputeLoreMapItems() }
        .onChange(of: vm.activeLoreCategories) { _, _ in recomputeLoreMapItems() }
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
                            withAnimation {
                                region.center = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                                region.span = MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
                            }
                        }
                    }
                }, onTextChange: { newValue in
                    liveSearchText = newValue
                    searchDebounceTask?.cancel()
                    if newValue.isEmpty {
                        vm.searchSuggestions = []
                        vm.searchResults = []
                        return
                    }
                    searchDebounceTask = Task {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        guard !Task.isCancelled else { return }
                        await vm.quickSearch(query: newValue)
                    }
                }, onFocus: {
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
                                withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) {
                                    region.center = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                                    region.span = MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
                                }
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
                ExploreSearchResultsView(buildings: vm.searchResults, vm: vm, region: $region)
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
                    Button { showBuildings.toggle() } label: {
                        Image(systemName: "building.2.fill")
                            .font(.appFootnoteBold)
                            .foregroundStyle(showBuildings ? .white : .secondary)
                            .frame(width: 44, height: 44)
                            .background(buildingsBg, in: Circle())
                            .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                    }
                    let postsBg: AnyShapeStyle = showCommunityPosts ? AnyShapeStyle(Color(hex: "#F5A623").opacity(0.18)) : AnyShapeStyle(.regularMaterial)
                    Button { showCommunityPosts.toggle() } label: {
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
                    withAnimation { region.center = coord }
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

    private func recomputeMapItems() {
        clusterDebounceTask?.cancel()
        clusterDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000) // 100ms debounce
            guard !Task.isCancelled else { return }
            let source = vm.searchResults.isEmpty ? vm.buildings : vm.searchResults
            let filtered = source.filter { $0.latitude != nil && $0.longitude != nil }
            let span = region.span
            let items = await Task.detached(priority: .userInitiated) {
                computeMapItems(buildings: filtered, span: span)
            }.value
            guard !Task.isCancelled else { return }
            mapItems = items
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

    private func updateSearchHereVisibility() {
        guard let last = lastLoadCenter else { return }
        let current = CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)
        let loaded = CLLocation(latitude: last.latitude, longitude: last.longitude)
        let drifted = current.distance(from: loaded) > 300
        if drifted && !showSearchHere { withAnimation { showSearchHere = true } }
        else if !drifted && showSearchHere { withAnimation { showSearchHere = false } }
    }

    /// Display a Kit bubble for ~5s, then clear. Calls cancel any pending
    /// clear task so back-to-back bubbles don't dismiss each other early.
    /// Provisional copy throughout — final voice pass in Phase 5.
    private func showKitBubble(_ text: String, duration: TimeInterval = 5.0) {
        kitBubbleClearTask?.cancel()
        kitBubbleText = text
        lastBubbleTime = Date()
        kitBubbleClearTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            kitBubbleText = nil
        }
    }

    /// Random idle bubble — only fires if enough time has passed since the
    /// last bubble + with a low probability per call site. Keeps Kit's
    /// commentary ephemeral and surprising rather than constant.
    private func maybeShowIdleBubble() {
        // Throttle: never more than one bubble per 45s.
        guard Date().timeIntervalSince(lastBubbleTime) > 45 else { return }
        // ~25% chance per eligible trigger.
        guard Double.random(in: 0..<1) < 0.25 else { return }
        // Provisional Kit-voiced one-liners. Phase 5 will rewrite + add Grok
        // generation against the visible area.
        let lines = [
            "There's a Beaux-Arts banking hall worth a detour from here.",
            "The cornices on this block are why I keep coming back.",
            "Mostly chains here. Don't let them steal the view.",
            "Look up. The good stuff is two floors above the awnings.",
            "Two blocks east — a courtyard nobody photographs.",
            "I'd avoid this strip. Try one street over.",
            "Cast iron, if you stand on the south side of the street.",
            "Quieter than it looks on paper."
        ]
        showKitBubble(lines.randomElement() ?? lines[0])
    }

    /// Fetch Kit's canon picks + ghosts near a coordinate. Cached on
    /// `kitCanonCenter` so we don't refetch on every map gesture — only
    /// when the user has moved > `kitCanonRefreshMeters`.
    private func loadKitCanon(near coord: CLLocationCoordinate2D) async {
        if let last = kitCanonCenter {
            let dx = (coord.latitude - last.latitude) * 111_000  // m per deg lat
            let dy = (coord.longitude - last.longitude) * 85_000 // ~m per deg lng at NYC lat
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance < kitCanonRefreshMeters { return }
        }
        let userVector = appState.aestheticProfile?.normalizedVector
        guard let result = await KitCanonService.shared.fetchCanon(
            near: (lat: coord.latitude, lng: coord.longitude),
            radiusMeters: 4000,
            limit: 200,
            userVector: userVector
        ) else { return }

        kitPicks = result.picks
        kitGhosts = result.ghosts
        kitCanonCenter = coord
    }

    private func loadCommunityPosts() async {
        let span = region.span
        let center = region.center
        do {
            communityPosts = try await CommunityPostService.shared.fetchPosts(
                minLat: center.latitude - span.latitudeDelta / 2,
                maxLat: center.latitude + span.latitudeDelta / 2,
                minLng: center.longitude - span.longitudeDelta / 2,
                maxLng: center.longitude + span.longitudeDelta / 2
            )
        } catch {
            print("[MapView] Failed to load community posts: \(error)")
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
    // Kit role + register interpolation drive the three-tier treatment.
    // role is the building's category under Kit's editorial register;
    // registerStrength is 1.0 at city zoom and 0.0 at block zoom.
    let role: MapView.KitRole
    let registerStrength: Double

    private var color: Color { archetypeColor(for: building.primaryAesthetic ?? building.style) }
    private var label: String { building.name ?? building.address ?? "Building" }

    // Pick label fully visible at city zoom, fades as user zooms in
    // (constellation marks lose their distinction as the archive returns).
    private var pickOpacity: Double { 0.55 + 0.45 * registerStrength }
    // Ghosts visible only at city zoom — vanish as the archive resolves.
    private var ghostOpacity: Double { 0.28 * registerStrength }
    // Default landmarks: faint at city zoom, full strength at block zoom.
    private var defaultOpacity: Double { 0.18 + 0.82 * (1.0 - registerStrength) }

    var body: some View {
        switch role {
        case .pick:
            pickCallout.opacity(pickOpacity)
        case .ghost:
            ghostDot.opacity(ghostOpacity)
        case .defaultLandmark:
            defaultDot.opacity(defaultOpacity)
        }
    }

    private var pickCallout: some View {
        VStack(spacing: 0) {
            Text(label)
                .font(.appNano)
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: 130)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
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
                .scaleEffect(isSelected ? 1.08 : 1.0)
            Triangle().fill(color).frame(width: 8, height: 6)
        }
        .shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 1)
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }

    private var ghostDot: some View {
        Circle()
            .fill(Color.secondary.opacity(0.5))
            .frame(width: 6, height: 6)
    }

    private var defaultDot: some View {
        Circle()
            .fill(color.opacity(0.6))
            .frame(width: 7, height: 7)
            .overlay(Circle().stroke(.white.opacity(0.5), lineWidth: 0.5))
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

    func body(content: Content) -> some View {
        content
            .sheet(item: $vm.selectedBuilding) { b in
                BuildingDetailSheet(building: b, vm: vm)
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

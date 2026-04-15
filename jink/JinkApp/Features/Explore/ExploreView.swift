import Auth
import SwiftUI
import MapKit
import UIKit

// MARK: - ExploreView

struct ExploreView: View {
    @Environment(LocationService.self) private var locationService
    @Environment(AppState.self) private var appState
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
    @State private var showCommunityPosts = true
    @State private var selectedLoreItem: LoreItem? = nil
    @State private var selectedLoreEvent: LoreEvent? = nil
    @State private var selectedPlaque: PlaqueMark? = nil
    @State private var loreMapItems: [LoreMapItem] = []
    @State private var loreClusterDebounceTask: Task<Void, Never>? = nil
    @State private var searchDebounceTask: Task<Void, Never>? = nil
    @State private var clusterDebounceTask: Task<Void, Never>? = nil
    @State private var geminiWarmedUp = false
    @State private var droppedPin: CLLocationCoordinate2D? = nil
    @State private var showPinAskMore = false
    @State private var droppedPinNearby: String? = nil

    var body: some View {
        ZStack(alignment: .top) {
            MapReader { mapProxy in
            Map(position: Binding(
                get: { .region(region) },
                set: { if let r = $0.region { region = r } }
            )) {
                UserAnnotation()
                if showBuildings {
                    ForEach(mapItems) { item in
                        Annotation("", coordinate: item.coordinate) {
                            switch item {
                            case .single(let b):
                                BuildingCallout(building: b, isSelected: vm.selectedBuilding?.bin == b.bin, isScanned: appState.passportVM.scannedBuildings.contains { $0.bin == b.bin })
                                    .onTapGesture { vm.selectedBuilding = b }
                            case .cluster(let n, _, let d):
                                ClusterPin(count: n, dominantAesthetic: d)
                                    .onTapGesture {
                                        withAnimation {
                                            region.center = item.coordinate
                                            region.span = MKCoordinateSpan(latitudeDelta: region.span.latitudeDelta * 0.4, longitudeDelta: region.span.longitudeDelta * 0.4)
                                        }
                                    }
                            }
                        }
                        .annotationTitles(.hidden)
                    }
                }

                // Community post pins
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

                // Wikipedia lore pins
                if vm.showWikipedia && vm.searchResults.isEmpty {
                    ForEach(vm.loreItems) { item in
                        Annotation("", coordinate: item.coordinate) {
                            LorePin(item: item)
                                .onTapGesture { selectedLoreItem = item }
                        }
                        .annotationTitles(.hidden)
                    }
                }

                // Curated lore event pins (crime, pop culture, history, weird, disaster)
                if vm.showLoreEvents && vm.searchResults.isEmpty {
                    ForEach(loreMapItems) { item in
                        Annotation("", coordinate: item.coordinate) {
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
                        .annotationTitles(.hidden)
                    }
                }

                // Historic plaque pins
                if vm.showPlaques && vm.searchResults.isEmpty {
                    ForEach(vm.plaques) { plaque in
                        Annotation("", coordinate: plaque.coordinate) {
                            PlaquePin(plaque: plaque)
                                .onTapGesture { selectedPlaque = plaque }
                        }
                        .annotationTitles(.hidden)
                    }
                }

                // Dropped Ask-More pin
                if let pin = droppedPin {
                    Annotation("", coordinate: pin) {
                        DroppedPinView()
                            .onTapGesture { showPinAskMore = true }
                    }
                    .annotationTitles(.hidden)
                }
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
            .environment(\.colorScheme, .light)
            .ignoresSafeArea(.all, edges: .top)
            .onMapCameraChange { context in
                region = context.region
                updateSearchHereVisibility()
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                Task { await loadCommunityPosts() }
                if vm.showWikipedia || vm.showLoreEvents || vm.showPlaques {
                    Task { await vm.loadLoreItems(near: context.region.center) }
                }
            }
            .onChange(of: region.span.latitudeDelta) { _, _ in recomputeMapItems(); recomputeLoreMapItems() }
            .onChange(of: vm.buildings.count) { _, _ in recomputeMapItems() }
            .onChange(of: vm.searchResults.count) { _, _ in recomputeMapItems() }
            .onChange(of: vm.loreEvents.count) { _, _ in recomputeLoreMapItems() }
            .mapControls { }
            .overlay(
                LongPressLocationOverlay { screenPoint in
                    if let coord = mapProxy.convert(screenPoint, from: .global) {
                        let nearby = vm.buildings
                            .min(by: { a, b in
                                guard let aLat = a.latitude, let aLng = a.longitude,
                                      let bLat = b.latitude, let bLng = b.longitude else { return false }
                                let aDist = abs(aLat - coord.latitude) + abs(aLng - coord.longitude)
                                let bDist = abs(bLat - coord.latitude) + abs(bLng - coord.longitude)
                                return aDist < bDist
                            })
                        var nearbyInfo: String? = nil
                        if let n = nearby,
                           let nLat = n.latitude, let nLng = n.longitude,
                           abs(nLat - coord.latitude) + abs(nLng - coord.longitude) < 0.002 {
                            nearbyInfo = "Nearby: \(n.displayName), \(n.address ?? "")."
                        }
                        droppedPin = coord
                        droppedPinNearby = nearbyInfo
                        showPinAskMore = true
                    }
                }
            )
            } // end MapReader

            // Top gradient banner (de-emphasizes Apple attribution at bottom via visual weight at top)
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color(.systemBackground).opacity(0.72), .clear],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 160)
                .allowsHitTesting(false)
                Spacer()
            }

            VStack(spacing: 0) {
                // TOP BAR
                VStack(spacing: 0) {
                    // Row 1: search bar + dismiss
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
                                try? await Task.sleep(nanoseconds: 500_000_000)
                                guard !Task.isCancelled else { return }
                                await vm.quickSearch(query: newValue)
                            }
                        }, onFocus: {
                            guard !geminiWarmedUp else { return }
                            geminiWarmedUp = true
                            Task { await GeminiService.warmUp() }
                        })
                        DismissButton()
                            .accessibilityLabel("Close map")
                    }
                    .padding(.horizontal, 16).padding(.top, 52)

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
                                    Task {
                                        await vm.search(query: searchText, center: region.center)
                                    }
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

                // Search Here button floating below strip
                if showBuildings && (showSearchHere || vm.isLoading) {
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
                        .background(showSearchHere ? AnyShapeStyle(AppColors.accent) : AnyShapeStyle(.regularMaterial), in: Capsule())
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

                Spacer()

                // BOTTOM AREA
                VStack(spacing: 12) {
                    if !vm.searchResults.isEmpty && !searchText.isEmpty {
                        ExploreSearchResultsView(buildings: vm.searchResults, vm: vm, region: $region)
                    }

                    if showBuildings {
                        HStack(alignment: .bottom) {
                            ArchetypeLegend(mapItems: mapItems)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                                .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                    }

                    HStack(alignment: .bottom, spacing: 10) {
                        // Buildings
                        Button { showBuildings.toggle() } label: {
                            Image(systemName: "building.2.fill")
                                .font(.appFootnoteBold)
                                .foregroundStyle(showBuildings ? .white : .secondary)
                                .frame(width: 44, height: 44)
                                .background(showBuildings ? AnyShapeStyle(AppColors.accent) : AnyShapeStyle(.regularMaterial), in: Circle())
                                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                        }
                        // Community posts
                        Button { showCommunityPosts.toggle() } label: {
                            Image(systemName: "person.2.fill")
                                .font(.appFootnoteBold)
                                .foregroundStyle(showCommunityPosts ? Color(hex: "#F5A623") : .secondary)
                                .frame(width: 44, height: 44)
                                .background(showCommunityPosts ? AnyShapeStyle(Color(hex: "#F5A623").opacity(0.18)) : AnyShapeStyle(.regularMaterial), in: Circle())
                                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                        }
                        // Wikipedia pins
                        Button {
                            vm.showWikipedia.toggle()
                            if vm.showWikipedia { Task { await vm.loadLoreItems(near: region.center) } }
                            else { vm.loreItems = [] }
                        } label: {
                            Image(systemName: "globe")
                                .font(.appSubheadlineSemi)
                                .foregroundStyle(vm.showWikipedia ? .white : .secondary)
                                .frame(width: 44, height: 44)
                                .background(vm.showWikipedia ? AnyShapeStyle(Color(hex: "#1D6FA4")) : AnyShapeStyle(.regularMaterial), in: Circle())
                                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                        }
                        // Curated lore events
                        Button {
                            vm.showLoreEvents.toggle()
                            if vm.showLoreEvents { Task { await vm.loadLoreItems(near: region.center) } }
                            else { vm.loreEvents = [] }
                        } label: {
                            Image(systemName: "flame.fill")
                                .font(.appSubheadlineSemi)
                                .foregroundStyle(vm.showLoreEvents ? .white : .secondary)
                                .frame(width: 44, height: 44)
                                .background(vm.showLoreEvents ? AnyShapeStyle(Color(hex: "#C00000")) : AnyShapeStyle(.regularMaterial), in: Circle())
                                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                        }
                        // Historic plaques
                        Button {
                            vm.showPlaques.toggle()
                            if vm.showPlaques { Task { await vm.loadLoreItems(near: region.center) } }
                            else { vm.plaques = [] }
                        } label: {
                            Text("🪧")
                                .font(.system(size: 18))
                                .frame(width: 44, height: 44)
                                .background(vm.showPlaques ? AnyShapeStyle(Color(hex: "#7B5C2E").opacity(0.18)) : AnyShapeStyle(.regularMaterial), in: Circle())
                                .overlay(Circle().strokeBorder(vm.showPlaques ? Color(hex: "#7B5C2E") : Color.clear, lineWidth: 1.5))
                                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                        }
                        Spacer()
                        // Location button
                        Button {
                            let coord = locationService.location?.coordinate ?? CLLocationCoordinate2D(latitude: 40.7549, longitude: -73.9840)
                            withAnimation { region.center = coord }
                        } label: {
                            Image(systemName: "location.fill").font(.appTitle3).foregroundStyle(.white).frame(width: 48, height: 48).background(AppColors.accent, in: Circle()).shadow(color: AppColors.accent.opacity(0.4), radius: 8, x: 0, y: 4)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 48)
            }
            .zIndex(1)
        }

        .sheet(item: $vm.selectedBuilding) { b in
            BuildingDetailSheet(building: b, vm: vm)
                .environment(appState)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $selectedPost) { post in
            CommunityPostDetailSheet(post: post)
                .presentationDetents([.medium])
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
        .sheet(isPresented: $showPinAskMore, onDismiss: { droppedPin = nil; droppedPinNearby = nil }) {
            if let pin = droppedPin {
                AskMoreSheet(context: .mapPin(coordinate: pin, nearbyInfo: droppedPinNearby))
            }
        }
        .navigationBarHidden(true)
        .task {
            // Pre-warm Gemini connection so first search is fast
            Task { await GeminiService.warmUp() }
            let coord = locationService.location?.coordinate ?? CLLocationCoordinate2D(latitude: 40.7549, longitude: -73.9840)
            withAnimation { region.center = coord }
            lastLoadCenter = coord
            let userId = appState.currentUser?.id.uuidString
            await vm.load(near: coord, userId: userId)
            await loadCommunityPosts()
            recomputeMapItems()
        }
    }

    private func recomputeMapItems() {
        clusterDebounceTask?.cancel()
        clusterDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 100_000_000) // 100ms debounce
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
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            let events = vm.loreEvents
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
            print("[ExploreView] Failed to load community posts: \(error)")
        }
    }
}

// MARK: - Dismiss Button

private struct DismissButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.appCalloutBold)
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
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

    private var color: Color { archetypeColor(for: building.primaryAesthetic ?? building.style) }
    private var label: String { building.address ?? building.name ?? "Building" }
    
    var body: some View {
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
        }.shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 1).animation(.easeOut(duration: 0.15), value: isSelected)
    }
}

// Triangle is defined in ExploreHelpers.swift as internal

// MARK: - Archetype Legend

private struct ArchetypeLegend: View {
    let mapItems: [MapItem]

    private var entries: [(name: String, color: Color)] {
        var seen: [String: Color] = [:]
        for item in mapItems {
            switch item {
            case .single(let b):
                if let rawName = b.primaryAesthetic, !rawName.isEmpty {
                    let mappedName = rawName.capitalized
                    if ArchetypeInfo.all[mappedName] != nil {
                        seen[mappedName] = archetypeColor(for: mappedName)
                    }
                }
            case .cluster(_, _, let dominant):
                if let rawName = dominant, !rawName.isEmpty {
                    let mappedName = rawName.capitalized
                    if ArchetypeInfo.all[mappedName] != nil {
                        seen[mappedName] = archetypeColor(for: mappedName)
                    }
                }
            }
        }
        return seen.map { ($0.key, $0.value) }
            .sorted { $0.0 < $1.0 }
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
            Triangle().fill(Color.yellow).frame(width: 8, height: 6)
        }
    }
}

// MARK: - Community Post Detail Sheet

struct CommunityPostDetailSheet: View {
    let post: CommunityPost
    @State private var showReportConfirm = false
    @State private var reported = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Photo
            let encodedUrl = URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
            CachedAsyncImage(url: encodedUrl, contentMode: .fit)
                .cornerRadius(12)

            // Caption
            Text(post.caption)
                .font(.appBody)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Metadata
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

// MARK: - Long Press Location Overlay

private struct LongPressLocationOverlay: UIViewRepresentable {
    let onLongPress: (CGPoint) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let recognizer = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handle(_:))
        )
        recognizer.minimumPressDuration = 0.5
        view.addGestureRecognizer(recognizer)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onLongPress = onLongPress
    }

    func makeCoordinator() -> Coordinator { Coordinator(onLongPress: onLongPress) }

    class Coordinator: NSObject {
        var onLongPress: (CGPoint) -> Void
        init(onLongPress: @escaping (CGPoint) -> Void) { self.onLongPress = onLongPress }

        @objc func handle(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began else { return }
            // Use window coordinate space so MapProxy.convert(_:from: .global) works correctly
            let window = recognizer.view?.window
            let point = recognizer.location(in: window)
            DispatchQueue.main.async { self.onLongPress(point) }
        }
    }
}

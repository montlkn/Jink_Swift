import SwiftUI
import Supabase
import Auth
import CoreLocation

/// A saved list item resolved to its concrete detail sheet. Lists are mixed
/// containers, so a saved entry can reopen as any of these.
enum SavedDetail: Identifiable {
    case lore(LoreEvent)
    case plaque(PlaqueMark)
    case wiki(LoreItem)
    case place(Place)

    var id: String {
        switch self {
        case .lore(let e):   return "lore:\(e.id)"
        case .plaque(let p): return "plaque:\(p.id)"
        case .wiki(let i):   return "wiki:\(i.id)"
        case .place(let p):  return "place:\(p.id)"
        }
    }
}

struct ListDetailView: View {
    let listId: String
    @Bindable var vm: ListsViewModel

    private var list: DisplayList? { vm.lists.first { $0.id == listId } }
    @State private var showAddBuilding = false
    @State private var isEditing = false
    @State private var presentedDetail: SavedDetail? = nil
    @State private var loadingLoreId: String? = nil
    @State private var describingVenue: StoredVenue? = nil
    @State private var openedVenue: StoredVenue? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    // Edit fields
    @State private var editName = ""
    @State private var editTagline = ""
    @State private var editMood = ""

    var body: some View {
        if let list {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()
            VStack(spacing: 0) {
            TerminalHeader(
                title: list.name,
                count: list.entryCount,
                status: "SYNCED",
                backAction: { dismiss() },
                rightView: {
                    AnyView(
                        Button(action: { showAddBuilding = true }) {
                            Image(systemName: "plus.circle")
                                .font(.appTitle3)
                                .foregroundStyle(AppColors.accent)
                        }
                    )
                }
            )

            List {
                Section {
                    heroCard
                        .listRowInsets(EdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                
                Section {
                    if list.isEmpty {
                        emptyState
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(list.venues) { venue in
                            ListVenueCard(venue: venue,
                                          needsDescriptors: !venue.isDescribed,
                                          onDescribe: { describingVenue = venue })
                                .contentShape(Rectangle())
                                .onTapGesture { openedVenue = venue }
                                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 12, trailing: 20))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        vm.removeVenue(rowId: venue.id, from: list.id)
                                    } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                        }
                        ForEach(list.lore) { lore in
                            ListLoreCard(lore: lore, isLoading: loadingLoreId == lore.loreEventId)
                                .contentShape(Rectangle())
                                .onTapGesture { openLore(lore) }
                                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 12, trailing: 20))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        vm.removeLore(loreId: lore.id, from: list.id)
                                    } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                        }
                        ForEach(Array(list.buildings.enumerated()), id: \.element.id) { index, building in
                            ZStack {
                                NavigationLink(destination: BuildingInfoView(bin: building.bin, name: building.name, address: building.address)) {
                                    EmptyView()
                                }
                                .opacity(0)
                                
                                ListBuildingCard(building: building, index: index)
                            }
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 12, trailing: 20))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    vm.removeBuilding(buildingId: building.id, from: list.id)
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                        }
                        .onMove { from, to in
                            var ids = list.buildings.map { $0.id }
                            ids.move(fromOffsets: from, toOffset: to)
                            vm.reorderBuildings(listId: list.id, orderedIds: ids)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.inactive)) // Keep interactive links
            }
        }
        .terminalHeaderScreenChrome()
        .fullScreenCover(isPresented: $showAddBuilding) {
            AddBuildingSheet(list: list, vm: vm) { building in
                vm.addBuilding(building, to: list.id)
            }
        }
        .sheet(item: $describingVenue) { venue in
            VenueNotesEditorSheet(venue: venue, listName: list.name, required: list.isPublic) { descs, comment in
                vm.updateVenueNotes(rowId: venue.id, in: list.id, descriptors: descs, comment: comment)
            }
        }
        .sheet(item: $openedVenue) { venue in
            VenueDetailSheet(venue: VenueHit(stored: venue)).environment(appState)
        }
        .sheet(item: $presentedDetail) { detail in
            switch detail {
            case .lore(let event):
                LoreEventSheet(event: event).environment(appState)
            case .plaque(let plaque):
                PlaqueSheet(plaque: plaque).environment(appState)
            case .wiki(let item):
                LoreDetailSheet(item: item).environment(appState)
            case .place(let place):
                PlaceDetailSheet(place: place).environment(appState)
            }
        }
        .onAppear {
            editName = list.name
            editTagline = list.tagline
            editMood = list.mood
        }
        } // if let list
    }

    // MARK: - Subviews

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer()
                Button(action: toggleEditing) {
                    Text(isEditing ? "DONE" : "EDIT")
                        .font(.appCaptionBold)
                        .foregroundStyle(isEditing ? AppColors.accent : AppColors.ink.tertiary)
                        .tracking(1)
                }
            }

            if isEditing {
                TextField("List name", text: $editName)
                    .font(.appMonospacedCaption(size: 24, weight: .bold))

                TextField("Tagline", text: $editTagline)
                    .font(.appMonospacedCaption(size: 15))
                    .foregroundStyle(.secondary)
                    .italic()
            } else {
                Text(list?.name ?? "")
                    .font(.appMonospacedCaption(size: 24, weight: .bold))
                    .foregroundStyle(AppColors.ink.primary)

                if !(list?.tagline.isEmpty ?? true) {
                    Text("\"\(list?.tagline ?? "")\"")
                        .font(.appMonospacedCaption(size: 15))
                        .foregroundStyle(AppColors.ink.secondary)
                        .italic()
                }
            }

            Rectangle()
                .fill(AppColors.ink.hairline.opacity(0.45))
                .frame(height: 1)

            Text("\(list?.entryCount ?? 0) ENTRIES")
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .foregroundStyle(AppColors.ink.tertiary)
                .tracking(1.5)

            // Publishing only means something for places: they are what the
            // public list feeds into search.
            if let list, !list.venues.isEmpty || list.isPublic {
                Rectangle()
                    .fill(AppColors.ink.hairline.opacity(0.45))
                    .frame(height: 1)
                ListPublishControl(list: list, vm: vm) { describingVenue = $0 }
            }
        }
        .padding(.vertical, 16)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "building.2")
                .font(.appNumericMD)
                .foregroundStyle(AppColors.ink.tertiary)

            Text("NO BUILDINGS YET")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(AppColors.ink.secondary)

            Text("Tap + to add buildings to this list")
                .font(.appSubheadline)
                .foregroundStyle(AppColors.ink.tertiary)

            Button(action: { showAddBuilding = true }) {
                    HStack(spacing: 8) {
                        Image(systemName: "plus")
                            .font(.appFootnoteBold)
                        Text("ADD BUILDING")
                            .font(.appFootnoteBold)
                            .tracking(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(AppColors.accent)
                    .cornerRadius(8)
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    // MARK: - Actions

    /// Route a saved list item back to its detail sheet by kind. Lore events
    /// refetch from `lore_events` for the full record; plaques and wiki/Atlas
    /// entries (which live in other sources) reconstruct from the stored fields
    /// — hence StoredLore carries sourceURL/imageURL.
    private func openLore(_ lore: DisplayLore) {
        guard loadingLoreId == nil else { return }

        switch lore.kind {
        case .plaque:
            presentedDetail = .plaque(Self.reconstructPlaque(lore))
        case .wiki:
            if let item = Self.reconstructWiki(lore) { presentedDetail = .wiki(item) }
        case .place:
            presentedDetail = .place(Self.reconstructPlace(lore))
        default:
            loadingLoreId = lore.loreEventId
            Task {
                let events: [LoreEvent]? = try? await SupabaseService.shared.client
                    .from("lore_events")
                    .select("id,title,summary,category,lat,lng,address,year,source_url,image_url,status,media,contributed_by")
                    .eq("id", value: lore.loreEventId)
                    .limit(1)
                    .execute()
                    .value
                await MainActor.run {
                    loadingLoreId = nil
                    if let event = events?.first { presentedDetail = .lore(event) }
                }
            }
        }
    }

    private static func reconstructPlaque(_ lore: DisplayLore) -> PlaqueMark {
        PlaqueMark(
            id: lore.loreEventId,
            title: lore.title,
            inscription: lore.summary.isEmpty ? nil : lore.summary,
            lat: lore.latitude ?? 0,
            lng: lore.longitude ?? 0,
            address: lore.address,
            subject: nil,
            year: nil,
            series: nil,
            sourceUrl: lore.sourceURL,
            imageUrl: lore.imageURL
        )
    }

    /// Rebuild a Place from a saved list entry. `category` holds the kind
    /// ("park"/"cemetery"/"landmark"); the Wikipedia slug is recovered from the source URL.
    private static func reconstructPlace(_ lore: DisplayLore) -> Place {
        let kind = Place.Kind(rawValue: lore.category.lowercased()) ?? .park
        var slug: String? = nil
        if let urlStr = lore.sourceURL, let comps = URLComponents(string: urlStr),
           let last = comps.path.split(separator: "/").last {
            slug = last.removingPercentEncoding?.replacingOccurrences(of: "_", with: " ")
        }
        return Place(
            id: lore.loreEventId,
            name: lore.title,
            kind: kind,
            borough: lore.address,
            acres: nil,
            latitude: lore.latitude ?? 0,
            longitude: lore.longitude ?? 0,
            wikipedia: slug,
            distanceMeters: nil
        )
    }

    private static func reconstructWiki(_ lore: DisplayLore) -> LoreItem? {
        guard let urlStr = lore.sourceURL, let pageURL = URL(string: urlStr) else { return nil }
        return LoreItem(
            id: lore.loreEventId,
            source: LoreItem.Source(rawValue: lore.category) ?? .wikipedia,
            title: lore.title,
            summary: lore.summary,
            thumbnailURL: lore.imageURL.flatMap { URL(string: $0) },
            imageURLs: [],
            coordinate: CLLocationCoordinate2D(latitude: lore.latitude ?? 0, longitude: lore.longitude ?? 0),
            pageURL: pageURL
        )
    }

    private func toggleEditing() {
        if isEditing {
            // Save edits
            guard !editName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            ListStorageService.shared.updateMetadata(
                listId: listId,
                name: editName,
                tagline: editTagline,
                mood: editMood
            )
            vm.load()
        } else {
            // Start editing
            editName = list?.name ?? ""
            editTagline = list?.tagline ?? ""
        }
        isEditing.toggle()
    }
}

// MARK: - ListBuildingCard

struct ListBuildingCard: View {
    let building: DisplayBuilding
    let index: Int

    @Environment(AppState.self) private var appState
    @State private var userPhotoUrl: String? = nil
    // Thin DisplayBuildings saved from search carry no architect/borough/coords,
    // so the image provider's architect + Look Around tiers can't win and the
    // thumbnail goes blank. Hydrate the full Building once (shared cache) and feed
    // those enriched params into LookAroundThumb so list rows resolve the SAME
    // cached image the detail sheet does.
    @State private var enriched: Building? = nil

    // Façade thumbnail resolved ONLY from the hydrated Building. Resolving off
    // the thin DisplayBuilding (no coords/architect/name) pins `.unavailable` in
    // the session image cache and can't be upgraded, so the row stayed blank
    // until the detail sheet resolved it. Waiting for `enriched` makes the row's
    // first resolve carry the same params the detail sheet uses.
    @ViewBuilder private var enrichedThumb: some View {
        if let enriched {
            LookAroundThumb(
                bin: enriched.bin.replacingOccurrences(of: ".0", with: ""),
                name: enriched.displayName,
                address: enriched.address,
                borough: enriched.borough,
                lat: enriched.latitude,
                lng: enriched.longitude,
                architect: enriched.architect
            )
        } else {
            Color(.systemGray6).overlay { ProgressView().scaleEffect(0.7) }
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            // Building thumbnail — user photo first when available, else
            // BuildingImageProvider (architect → Wikipedia → Look Around → R2).
            let userUrl = userPhotoUrl.flatMap { URL(string: $0) }
            Group {
                if let userUrl {
                    CachedFirstAvailableImage(urls: [userUrl], contentMode: .fill) {
                        enrichedThumb
                    }
                } else {
                    enrichedThumb
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .task(id: building.bin) {
                // No prefix filter: saved photos are keepers, and the old guard
                // here discarded every one of them (see BuildingInfoViewModel).
                // Cross-user: any confirmed scan photo of this building counts.
                let url = await ScanQueryService.shared.photo(bin: building.bin)
                userPhotoUrl = (url?.isEmpty == true) ? nil : url
            }
            // Hydrate the full Building once so the thumbnail has architect /
            // borough / coords for the provider's higher-priority image tiers.
            // BuildingCacheService is per-BIN cached, so this is cheap and shared.
            .task(id: building.bin) {
                if enriched != nil { return }
                enriched = await BuildingCacheService.shared.fetch(
                    bin: building.bin,
                    name: building.name,
                    latitude: building.latitude,
                    longitude: building.longitude
                )
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(building.name)
                    .font(.appSubheadlineBold)
                    .foregroundStyle(AppColors.ink.primary)
                    .lineLimit(1)
                Text(building.address)
                    .font(.appCaption)
                    .foregroundStyle(AppColors.ink.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Image(systemName: "line.3.horizontal")
                .foregroundStyle(AppColors.ink.tertiary)
        }
        .padding(12)
        .dossierCard()
    }
}

// MARK: - ListLoreCard

struct ListLoreCard: View {
    let lore: DisplayLore
    var isLoading: Bool = false

    private var accentColor: Color {
        switch lore.category {
        case "crime":        return Color(hex: "#8B0000")
        case "popcult":      return Color(hex: "#6B21A8")
        case "history":      return Color(hex: "#1E3A5F")
        case "weird":        return Color(hex: "#065F46")
        case "disaster":     return Color(hex: "#7C2D12")
        case "supernatural": return Color(hex: "#3B0764")
        case "industrial":   return Color(hex: "#7F1D1D")
        case "skybridge":    return Color(hex: "#0E7490")
        default:             return AppColors.accent
        }
    }

    private var categoryIcon: String {
        LoreEvent.Category(rawValue: lore.category)?.icon ?? "📜"
    }
    private var categoryLabel: String {
        LoreEvent.Category(rawValue: lore.category)?.label ?? lore.category.capitalized
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(categoryIcon)
                    .font(.appCaption)
                Text(categoryLabel.uppercased())
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .foregroundStyle(accentColor)
                Spacer()
                if isLoading {
                    ProgressView().scaleEffect(0.7)
                }
            }

            Text(lore.title)
                .font(.appSubheadlineSemi)
                .foregroundStyle(AppColors.ink.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            Text(lore.summary)
                .font(.appCaption)
                .foregroundStyle(AppColors.ink.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if let address = lore.address, !address.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "mappin")
                        .font(.system(size: 9))
                        .foregroundStyle(AppColors.ink.tertiary)
                    Text(address)
                        .font(.appMonospacedCaption(size: 10))
                        .foregroundStyle(AppColors.ink.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dossierCard()
    }
}

// MARK: - Add Building Sheet (Predictive Search + Suggestions)

struct AddBuildingSheet: View {
    let list: DisplayList
    let vm: ListsViewModel
    let onAdd: (StoredBuilding) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var query = ""
    @State private var searchTask: Task<Void, Never>? = nil
    @FocusState private var isSearchFocused: Bool

    // Local state — decoupled from VM to prevent mid-keystroke re-renders
    @State private var searchResults: [StoredBuilding] = []
    @State private var suggestions: [StoredBuilding] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Search field
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(AppColors.ink.tertiary)
                    TextField("Search by name or address…", text: $query)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($isSearchFocused)
                        .onChange(of: query) { _, newValue in
                            searchTask?.cancel()
                            if newValue.count < 2 { searchResults = []; return }
                            searchTask = Task {
                                // Debounce — wait 300ms for user to pause typing
                                try? await Task.sleep(nanoseconds: 150_000_000)
                                guard !Task.isCancelled else { return }
                                let results = await vm.searchBuildings(query: newValue)
                                guard !Task.isCancelled else { return }
                                searchResults = results
                            }
                        }
                    if !query.isEmpty {
                        Button { query = ""; searchResults = [] } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(AppColors.ink.tertiary)
                        }
                    }
                }
                .padding(10)
                .background(AppColors.paper.inset, in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1)
                )
                .padding(.horizontal)
                .padding(.top, 12)
                .padding(.bottom, 8)

                Rectangle()
                    .fill(AppColors.ink.hairline.opacity(0.45))
                    .frame(height: 1)

                if query.count >= 2 && searchResults.isEmpty {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "building.2")
                            .font(.appLargeTitle)
                            .foregroundStyle(AppColors.ink.tertiary)
                        Text("No results for \"\(query)\"")
                            .foregroundStyle(AppColors.ink.secondary)
                    }
                    Spacer()
                } else if !searchResults.isEmpty {
                    buildingList(searchResults)
                } else {
                    // Empty state — show suggestions or hint
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if !suggestions.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    DossierSectionLabel(text: "SUGGESTED FOR THIS LIST")
                                        .padding(.horizontal)
                                        .padding(.top, 16)

                                    ForEach(suggestions, id: \.id) { building in
                                        Button {
                                            onAdd(building)
                                            dismiss()
                                        } label: {
                                            HStack(spacing: 12) {
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(building.name)
                                                        .font(.appSubheadlineBold)
                                                        .foregroundStyle(AppColors.ink.primary)
                                                        .lineLimit(1)
                                                    if !building.address.isEmpty {
                                                        Text(building.address)
                                                            .font(.appCaption)
                                                            .foregroundStyle(AppColors.ink.secondary)
                                                            .lineLimit(1)
                                                    }
                                                }
                                                Spacer()
                                                Image(systemName: "plus.circle")
                                                    .foregroundStyle(AppColors.accent)
                                            }
                                            .padding(12)
                                            .dossierCard()
                                        }
                                        .buttonStyle(.plain)
                                        .padding(.horizontal)
                                    }
                                }
                            } else {
                                Spacer(minLength: 40)
                                HStack {
                                    Spacer()
                                    Text("Type to search buildings")
                                        .foregroundStyle(AppColors.ink.tertiary)
                                    Spacer()
                                }
                            }
                        }
                    }
                }
            }
            .background(AppColors.paper.background.ignoresSafeArea())
            .navigationTitle("Add Building")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
            }
            .onAppear {
                // Delay focus until fullScreenCover presentation animation completes
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    isSearchFocused = true
                }
                Task {
                    let results = await vm.fetchSuggestions(for: list, userId: appState.currentUser?.id.uuidString)
                    suggestions = results
                }
            }
            .onDisappear {
                searchTask?.cancel()
            }
        }
    }

    @ViewBuilder
    private func buildingList(_ buildings: [StoredBuilding]) -> some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(buildings, id: \.id) { building in
                    Button {
                        onAdd(building)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(building.name)
                                    .font(.appSubheadlineBold)
                                    .foregroundStyle(AppColors.ink.primary)
                                    .lineLimit(1)
                                if !building.address.isEmpty {
                                    Text(building.address)
                                        .font(.appCaption)
                                        .foregroundStyle(AppColors.ink.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Image(systemName: "plus.circle")
                                .foregroundStyle(AppColors.accent)
                        }
                        .padding(12)
                        .dossierCard()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }
}

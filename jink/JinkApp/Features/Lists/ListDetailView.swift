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
    @State private var saveCount: Int? = nil
    @State private var showAddBuilding = false
    @State private var isEditing = false
    @State private var presentedDetail: SavedDetail? = nil
    @State private var loadingLoreId: String? = nil
    @State private var describing: DescribeTarget? = nil
    /// Bumped after every change made from this screen. Rebuilding the List
    /// on it is what makes the change show at once: without it a publish or
    /// an add only appeared after leaving and reopening the list.
    @State private var refreshTick = 0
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
                // Your public list, kept by others: how many. Never who.
                status: (saveCount ?? 0) > 0 ? "SAVED BY \(saveCount!)" : "SYNCED",
                backAction: { dismiss() },
                rightView: {
                    AnyView(
                        HStack(spacing: 14) {
                            // Only public lists can be opened by someone else.
                            if list.isPublic, let ownerId = appState.currentUser?.id.uuidString,
                               let cloudId = ListStorageService.shared.cloudListId(for: list.id) {
                                Button {
                                    PostHogService.shared.capture("list_shared")
                                    SharePresenter.present([JinkLink.list(ownerId: ownerId, listId: cloudId)])
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                        .font(.appTitle3)
                                        .foregroundStyle(AppColors.accent)
                                }
                            }
                            Button(action: { showAddBuilding = true }) {
                                Image(systemName: "plus.circle")
                                    .font(.appTitle3)
                                    .foregroundStyle(AppColors.accent)
                            }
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
                                          onDescribe: { describing = DescribeTarget(venue: venue) })
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    // A spot opens its post on the map.
                                    if let postId = venue.spotPostId {
                                        appState.requestedTab = "map"
                                        appState.focusPostId = postId
                                    } else {
                                        openedVenue = venue
                                    }
                                }
                                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 12, trailing: 20))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        vm.removeVenue(rowId: venue.id, from: list.id)
                                        refreshTick += 1
                                    } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                        }
                        ForEach(list.lore) { lore in
                            ListLoreCard(lore: lore, isLoading: loadingLoreId == lore.loreEventId,
                                         onDescribe: describeAction(for: lore))
                                .contentShape(Rectangle())
                                .onTapGesture { openLore(lore) }
                                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 12, trailing: 20))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        vm.removeLore(loreId: lore.id, from: list.id)
                                        refreshTick += 1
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
                                
                                ListBuildingCard(building: building, index: index,
                                                 onDescribe: { describing = DescribeTarget(building: building) })
                            }
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 12, trailing: 20))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    vm.removeBuilding(buildingId: building.id, from: list.id)
                                        refreshTick += 1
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
            .id(refreshTick)
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.inactive)) // Keep interactive links
            }
        }
        .terminalHeaderScreenChrome()
        .fullScreenCover(isPresented: $showAddBuilding, onDismiss: { vm.load(); refreshTick += 1 }) {
            ListSearchAddSheet(list: list, vm: vm) { add($0, to: list) }
        }
        .sheet(item: $describing, onDismiss: { refreshTick += 1 }) { target in
            VenueNotesEditorSheet(target: target, listName: list.name, required: list.isPublic) { descs, comment in
                vm.updateNotes(target, in: list.id, descriptors: descs, comment: comment)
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
        .task(id: list.isPublic) {
            guard list.isPublic, let cloudId = ListStorageService.shared.cloudListId(for: list.id) else { return }
            saveCount = await SocialService.shared.listSaveCount(cloudId)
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

            if let list {
                Rectangle()
                    .fill(AppColors.ink.hairline.opacity(0.45))
                    .frame(height: 1)
                ListPublishControl(list: list, vm: vm, onChanged: { refreshTick += 1 }) { describing = $0 }
                RouteListButton(stops: RouteStop.stops(for: list))
            }
        }
        .padding(.vertical, 16)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "building.2")
                .font(.appNumericMD)
                .foregroundStyle(AppColors.ink.tertiary)

            Text("NOTHING HERE YET")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(AppColors.ink.secondary)

            Text("Tap + to add places, buildings, parks and more")
                .font(.appSubheadline)
                .foregroundStyle(AppColors.ink.tertiary)

            Button(action: { showAddBuilding = true }) {
                    HStack(spacing: 8) {
                        Image(systemName: "plus")
                            .font(.appFootnoteBold)
                        Text("ADD")
                            .font(.appFootnoteBold)
                            .tracking(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(AppColors.accent)
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    // MARK: - Actions

    /// Only places take descriptors; lore, plaques and wiki entries get none.
    private func describeAction(for lore: DisplayLore) -> (() -> Void)? {
        guard lore.takesDescriptors else { return nil }
        return { describing = DescribeTarget(lore: lore) }
    }

    /// Stores a pick from the add sheet. On a public list a describable entry
    /// opens the descriptor editor right after, since it blocks search until
    /// described.
    private func add(_ addition: ListAddition, to list: DisplayList) {
        var target: DescribeTarget? = nil
        switch addition {
        case .building(let b):
            vm.addBuilding(b, to: list.id)
            if let d = vm.lists.first(where: { $0.id == list.id })?.buildings.first(where: { $0.bin == b.bin }) {
                target = DescribeTarget(building: d)
            }
        case .venue(let v):
            vm.addVenue(v, to: list.id)
            target = DescribeTarget(venue: v)
        case .lore(let l):
            vm.addLore(l, to: list.id)
            if l.takesDescriptors,
               let d = vm.lists.first(where: { $0.id == list.id })?.lore.first(where: { $0.loreEventId == l.loreEventId }) {
                target = DescribeTarget(lore: d)
            }
        }
        guard list.isPublic, let target else { return }
        // Wait for the cover to finish dismissing before presenting the editor.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { describing = target }
    }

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
    var onDescribe: (() -> Void)? = nil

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
                architect: enriched.architect,
                heroURL: enriched.heroImageUrl
            )
        } else {
            Color(.systemGray6).overlay { ProgressView().scaleEffect(0.7) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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
            .clipShape(Rectangle())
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
        if let onDescribe {
            ListDescriptorStrip(descriptors: building.descriptors, comment: building.comment,
                                onDescribe: onDescribe)
        }
        }
        .padding(12)
        .dossierCard()
    }
}

// MARK: - ListLoreCard

struct ListLoreCard: View {
    let lore: DisplayLore
    var isLoading: Bool = false
    var onDescribe: (() -> Void)? = nil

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
        HStack(alignment: .top, spacing: 12) {
        ListEntryThumb(name: lore.title, photoURL: lore.imageURL, lat: lore.latitude, lng: lore.longitude)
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

            if let onDescribe {
                ListDescriptorStrip(descriptors: lore.descriptors, comment: lore.comment,
                                    onDescribe: onDescribe)
            }
        }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dossierCard()
    }
}

// MARK: - Add to List Sheet (everything search finds + building suggestions)

/// One thing picked in the add sheet, already shaped for storage.
enum ListAddition {
    case building(StoredBuilding)
    case venue(StoredVenue)
    case lore(StoredLore)

    /// Maps a unified search hit onto what a list stores. Wikipedia and
    /// contributions are left out.
    init?(hit: UnifiedHit) {
        switch hit.type {
        case "building":
            guard let bin = hit.cleanBin, !bin.isEmpty else { return nil }
            self = .building(StoredBuilding(bin: bin, name: hit.name, address: hit.snippet ?? "",
                                            latitude: hit.lat, longitude: hit.lng))
        case "venue", UnifiedHit.appleType:
            self = .venue(StoredVenue(venue: VenueHit(hit: hit)))
        case "place":
            guard let p = hit.standInPlace else { return nil }
            self = .lore(StoredLore(loreEventId: p.id, title: p.name, summary: hit.snippet ?? "",
                                    category: p.kind.rawValue, latitude: p.latitude, longitude: p.longitude,
                                    imageURL: hit.photoUrl))
        case "plaque":
            self = .lore(StoredLore(loreEventId: hit.id, title: hit.name, summary: hit.snippet ?? "",
                                    category: "plaque", latitude: hit.lat, longitude: hit.lng,
                                    imageURL: hit.photoUrl))
        case "lore":
            self = .lore(StoredLore(loreEventId: hit.id, title: hit.name, summary: hit.snippet ?? "",
                                    category: hit.category ?? "history", latitude: hit.lat, longitude: hit.lng,
                                    imageURL: hit.photoUrl))
        default:
            return nil
        }
    }

    /// What the descriptor editor edits, or nil for lore, plaques and wiki.
    var describeTarget: DescribeTarget? {
        switch self {
        case .building(let b): return DescribeTarget(building: b)
        case .venue(let v):    return DescribeTarget(venue: v)
        case .lore(let l):     return l.takesDescriptors ? DescribeTarget(storedLore: l) : nil
        }
    }

    /// The same item carrying descriptors and a comment, cleaned the way
    /// storage stores them.
    func described(_ descriptors: [String], _ comment: String?) -> ListAddition {
        let (d, c) = ListDescriptor.clean(descriptors, comment)
        switch self {
        case .building(var b): b.descriptors = d; b.comment = c; return .building(b)
        case .venue(var v):    v.descriptors = d; v.comment = c; return .venue(v)
        case .lore(var l):     l.descriptors = d; l.comment = c; return .lore(l)
        }
    }

    var dedupeKey: String {
        switch self {
        case .building(let b): return "b:\(b.bin)"
        case .venue(let v):    return "v:\(v.venueId)"
        case .lore(let l):     return "l:\(l.loreEventId)"
        }
    }

    func isOn(_ list: DisplayList) -> Bool {
        switch self {
        case .building(let b): return list.buildings.contains { $0.bin == b.bin }
        case .venue(let v):    return list.venues.contains { $0.venueId == v.venueId }
        case .lore(let l):     return list.lore.contains { $0.loreEventId == l.loreEventId }
        }
    }
}

struct ListSearchAddSheet: View {
    let list: DisplayList
    let vm: ListsViewModel
    let onAdd: (ListAddition) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var query = ""
    @State private var searchTask: Task<Void, Never>? = nil
    @State private var isSearching = false
    @FocusState private var isSearchFocused: Bool

    // Local state, decoupled from the VM to prevent mid-keystroke re-renders.
    @State private var results: [Row] = []
    @State private var suggestions: [StoredBuilding] = []

    struct Row: Identifiable {
        let id: String
        let title: String
        let subtitle: String?
        let kindLabel: String
        let addition: ListAddition
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            searchField
            Rectangle()
                .fill(AppColors.ink.hairline.opacity(0.45))
                .frame(height: 1)

            if query.count >= 2 && results.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    if isSearching {
                        ProgressView()
                    } else {
                        Text("NO RESULTS FOR \"\(query.uppercased())\"")
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(AppColors.ink.secondary)
                    }
                }
                Spacer()
            } else if !results.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(results) { rowView($0) }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if !suggestions.isEmpty {
                            DossierSectionLabel(text: "SUGGESTED FOR THIS LIST")
                                .padding(.top, 16)
                            ForEach(suggestions, id: \.id) { b in
                                rowView(Row(id: b.id, title: b.name,
                                            subtitle: b.address.isEmpty ? nil : b.address,
                                            kindLabel: "BUILDING", addition: .building(b)))
                            }
                        } else {
                            Text("Search buildings, bars, restaurants, parks, shops, lore and more.")
                                .font(.appCaption)
                                .foregroundStyle(AppColors.ink.tertiary)
                                .frame(maxWidth: .infinity)
                                .multilineTextAlignment(.center)
                                .padding(.top, 40)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
        .background(AppColors.paper.background.ignoresSafeArea())
        .onAppear {
            // Delay focus until the cover's presentation animation completes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { isSearchFocused = true }
            Task {
                suggestions = await vm.fetchSuggestions(for: list, userId: appState.currentUser?.id.uuidString)
            }
        }
        .onDisappear { searchTask?.cancel() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button(action: { dismiss() }) {
                Image(systemName: "xmark")
                    .font(.appHeadline.bold())
                    .foregroundStyle(AppColors.accent)
                    .frame(width: 32, height: 32, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            Text("ADD_TO \(list.name.uppercased())")
                .font(.appMonospacedCaption(size: 14, weight: .bold))
                .foregroundStyle(AppColors.ink.primary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AppColors.ink.tertiary)
            TextField("Search anything…", text: $query)
                .font(.appMonospacedCaption(size: 14))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($isSearchFocused)
                .onChange(of: query) { _, newValue in runSearch(newValue) }
            if !query.isEmpty {
                Button { query = ""; results = [] } label: {
                    Image(systemName: "xmark")
                        .font(.appCaptionBold)
                        .foregroundStyle(AppColors.ink.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .overlay(Rectangle().stroke(AppColors.ink.primary.opacity(0.85), lineWidth: 1))
        .padding(.horizontal)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private func rowView(_ row: Row) -> some View {
        let onList = row.addition.isOn(list)
        return Button {
            guard !onList else { return }
            onAdd(row.addition)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.kindLabel)
                        .font(.appMonospacedCaption(size: 9, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(AppColors.accent)
                    Text(row.title)
                        .font(.appSubheadlineBold)
                        .foregroundStyle(onList ? AppColors.ink.tertiary : AppColors.ink.primary)
                        .lineLimit(1)
                    if let sub = row.subtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.appCaption)
                            .foregroundStyle(AppColors.ink.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: onList ? "checkmark" : "plus")
                    .font(.appCaptionBold)
                    .foregroundStyle(onList ? AppColors.ink.tertiary : AppColors.accent)
            }
            .padding(12)
            .dossierCard()
        }
        .buttonStyle(.plain)
        .disabled(onList)
    }

    /// Our unified backend and Apple Maps, the same two corpora Explore
    /// searches, with no location or radius. Apple answers in a few hundred ms and
    /// the backend can take seconds, so each shows as soon as it lands.
    private func runSearch(_ text: String) {
        searchTask?.cancel()
        guard text.count >= 2 else { results = []; isSearching = false; return }
        isSearching = true
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            var unified: [UnifiedHit]? = nil
            var apple: [UnifiedHit] = []
            var holdOver = false
            var appleDone = false
            // 0 = backend, 1 = Apple, 2 = hold timer. Apple rows wait for the
            // backend (up to the hold) so a place both know is added under
            // our venue id, the one its page and search use. Added early
            // under Apple's id, the list entry never matched the venue page.
            await withTaskGroup(of: (Int, [UnifiedHit]?).self) { group in
                group.addTask {
                    // No location at all: a list isn't "near me", so a name
                    // should find the place wherever it is.
                    let r = await SearchService.shared.unifiedSearch(query: text, limit: 30)
                    return (0, r?.hits)
                }
                group.addTask {
                    (1, await AppleSearchService.shared.search(query: text, center: nil, limit: 10))
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    return (2, nil)
                }
                for await (source, hits) in group {
                    guard !Task.isCancelled else { return }
                    switch source {
                    case 0: unified = hits ?? []
                    case 1: apple = hits ?? []; appleDone = true
                    default: holdOver = true
                    }
                    if unified != nil || holdOver {
                        results = merge(unified ?? [], apple, [])
                    }
                    // Both answered: stop the hold timer.
                    if unified != nil, appleDone { group.cancelAll() }
                }
            }
            guard !Task.isCancelled else { return }
            // Direct DB text search only when the backend returned nothing.
            if unified?.isEmpty ?? true {
                let fallback = await vm.searchBuildings(query: text)
                guard !Task.isCancelled else { return }
                results = merge(unified ?? [], apple, fallback)
            }
            isSearching = false
        }
    }

    /// Backend hits first, then Apple places the backend didn't have, then
    /// fallback buildings, one row per stored item.
    private func merge(_ unified: [UnifiedHit], _ apple: [UnifiedHit], _ fallback: [StoredBuilding]) -> [Row] {
        var candidates: [Row] = []
        let names = Set(unified.map { $0.name.lowercased() })
        for hit in unified {
            guard let add = ListAddition(hit: hit) else { continue }
            candidates.append(Row(id: hit.id, title: hit.name, subtitle: hit.snippet ?? hit.why,
                                  kindLabel: Self.kindLabel(hit), addition: add))
        }
        for hit in apple where !names.contains(hit.name.lowercased()) {
            guard let add = ListAddition(hit: hit) else { continue }
            candidates.append(Row(id: hit.id, title: hit.name, subtitle: hit.snippet,
                                  kindLabel: Self.kindLabel(hit), addition: add))
        }
        for bldg in fallback {
            candidates.append(Row(id: bldg.id, title: bldg.name,
                                  subtitle: bldg.address.isEmpty ? nil : bldg.address,
                                  kindLabel: "BUILDING", addition: .building(bldg)))
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.addition.dedupeKey).inserted }
    }

    private static func kindLabel(_ hit: UnifiedHit) -> String {
        switch hit.type {
        case "venue", UnifiedHit.appleType:
            return (hit.category ?? "Place").uppercased()
        case "place":
            return (hit.category ?? "place").uppercased()
        default:
            return hit.type.uppercased()
        }
    }
}


// MARK: - Route this list

/// Builds a walk from a list's entries and hands it to the map. Shared by
/// your own lists and other people's public ones.
struct RouteListButton: View {
    let stops: [RouteStop]
    @Environment(AppState.self) private var appState
    @State private var failure: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: route) {
                Text("ROUTE THIS LIST")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(AppColors.accent)
            }
            .buttonStyle(.plain)
            .disabled(stops.isEmpty)
            .opacity(stops.isEmpty ? 0.4 : 1)
            if let failure {
                Text(failure)
                    .font(.appCaption)
                    .foregroundStyle(AppColors.ink.secondary)
            }
        }
    }

    private func route() {
        // Last known fix is enough to pick an anchor; no need to wait on GPS.
        let user = CLLocationManager().location?.coordinate
        guard let result = ListRouteService.build(stops: stops, from: user) else {
            failure = "Nothing on this list has a location yet."
            return
        }
        PostHogService.shared.capture("list_route_started", properties: [
            "stops": result.route.stops.count, "left_out": result.leftOut
        ])
        appState.startListRoute(result)
    }
}

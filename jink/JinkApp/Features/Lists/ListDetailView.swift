import SwiftUI
import Supabase
import Auth

struct ListDetailView: View {
    let listId: String
    @Bindable var vm: ListsViewModel

    private var list: DisplayList? { vm.lists.first { $0.id == listId } }
    @State private var showAddBuilding = false
    @State private var isEditing = false
    @Environment(\.dismiss) private var dismiss

    // Edit fields
    @State private var editName = ""
    @State private var editTagline = ""
    @State private var editMood = ""

    var body: some View {
        if let list {
        VStack(spacing: 0) {
            TerminalHeader(
                title: list.name,
                count: list.buildings.count,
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
                    if list.buildings.isEmpty {
                        emptyState
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } else {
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
            .background(Color(uiColor: .systemBackground))
            .environment(\.editMode, .constant(.inactive)) // Keep interactive links
        }
        .terminalHeaderScreenChrome()
        .fullScreenCover(isPresented: $showAddBuilding) {
            AddBuildingSheet(list: list, vm: vm) { building in
                vm.addBuilding(building, to: list.id)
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
                        .foregroundStyle(isEditing ? AppColors.accent : .secondary)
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

                if !(list?.tagline.isEmpty ?? true) {
                    Text("\"\(list?.tagline ?? "")\"")
                        .font(.appMonospacedCaption(size: 15))
                        .foregroundStyle(.secondary)
                        .italic()
                }
            }

            Divider()

            Text("\(list?.buildings.count ?? 0) Buildings")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .foregroundStyle(.secondary)
                .tracking(1)
        }
        .padding(.vertical, 16)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "building.2")
                .font(.appNumericMD)
                .foregroundStyle(.secondary)
            
            Text("NO BUILDINGS YET")
                .font(.appCalloutBold)
                .tracking(1)
            
            Text("Tap + to add buildings to this list")
                .font(.appSubheadline)
                .foregroundStyle(.secondary)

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

    var body: some View {
        HStack(spacing: 12) {
            // Building thumbnail — user photo first when available, else
            // BuildingImageProvider (architect → Wikipedia → Look Around → R2).
            let cleanBin = building.bin.replacingOccurrences(of: ".0", with: "")
            let userUrl = userPhotoUrl.flatMap { URL(string: $0) }
            let thumbLat = enriched?.latitude ?? building.latitude
            let thumbLng = enriched?.longitude ?? building.longitude
            Group {
                if let userUrl {
                    CachedFirstAvailableImage(urls: [userUrl], contentMode: .fill) {
                        LookAroundThumb(bin: cleanBin, name: building.name, address: building.address, borough: enriched?.borough, lat: thumbLat, lng: thumbLng, architect: enriched?.architect)
                    }
                } else {
                    LookAroundThumb(bin: cleanBin, name: building.name, address: building.address, borough: enriched?.borough, lat: thumbLat, lng: thumbLng, architect: enriched?.architect)
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .task(id: building.bin) {
                guard let userId = appState.currentUser?.id.uuidString else { return }
                let cleanBinTask = building.bin.replacingOccurrences(of: ".0", with: "")
                struct ScanRow: Decodable {
                    let userPhotoUrl: String?
                    enum CodingKeys: String, CodingKey { case userPhotoUrl = "user_photo_url" }
                }
                let rows: [ScanRow]? = try? await SupabaseService.shared.buildingsClient
                    .from("scans")
                    .select("user_photo_url")
                    .eq("user_id", value: userId)
                    .eq("confirmed_bin", value: cleanBinTask)
                    .not("user_photo_url", operator: .is, value: "null")
                    .order("created_at", ascending: false)
                    .limit(1)
                    .execute()
                    .value
                let url = rows?.first?.userPhotoUrl
                userPhotoUrl = url?.contains("/scans/") == true ? nil : url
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
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(building.address)
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground))
        .cornerRadius(12)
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
                        .foregroundStyle(.secondary)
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
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
                .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal)
                .padding(.top, 12)
                .padding(.bottom, 8)

                Divider()

                if query.count >= 2 && searchResults.isEmpty {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "building.2")
                            .font(.appLargeTitle)
                            .foregroundStyle(.secondary)
                        Text("No results for \"\(query)\"")
                            .foregroundStyle(.secondary)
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
                                    Text("SUGGESTED FOR THIS LIST")
                                        .font(.appMonospacedCaption(size: 11, weight: .bold))
                                        .foregroundStyle(.secondary)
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
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                    if !building.address.isEmpty {
                                                        Text(building.address)
                                                            .font(.appCaption)
                                                            .foregroundStyle(.secondary)
                                                            .lineLimit(1)
                                                    }
                                                }
                                                Spacer()
                                                Image(systemName: "plus.circle")
                                                    .foregroundStyle(AppColors.accent)
                                            }
                                            .padding(12)
                                            .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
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
                                        .foregroundStyle(.tertiary)
                                    Spacer()
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add Building")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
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
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if !building.address.isEmpty {
                                    Text(building.address)
                                        .font(.appCaption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Image(systemName: "plus.circle")
                                .foregroundStyle(AppColors.accent)
                        }
                        .padding(12)
                        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }
}

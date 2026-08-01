import SwiftUI
import Auth
import Supabase
import PostgREST

// Every field-level contribution the user has filed, as a ledger: what kind of
// information it was, the information itself, and the subject it was committed
// to. Editing or deleting here writes straight through to the shared record, so
// anyone else opening that building sees the change immediately — these rows
// ARE the community layer, not a copy of it.
struct MyContributionsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    private var service: CommunityContributionService { .shared }

    @State private var selectedField: String? = nil
    @State private var editing: CommunityContributionService.MyContribution? = nil
    @State private var toDelete: CommunityContributionService.MyContribution? = nil
    @State private var openSubject: CommunityContributionService.MyContribution? = nil
    @State private var presentedDetail: SavedDetail? = nil
    @State private var resolvingSubjectId: String? = nil
    @State private var loading = false

    private var items: [CommunityContributionService.MyContribution] { service.mine }

    /// Field types actually present in the ledger — derived, never hardcoded.
    private var fieldKeys: [String] {
        var seen: [String] = []
        for item in items where !seen.contains(item.contribution.fieldKey) {
            seen.append(item.contribution.fieldKey)
        }
        return seen
    }

    private var filtered: [CommunityContributionService.MyContribution] {
        guard let selectedField else { return items }
        return items.filter { $0.contribution.fieldKey == selectedField }
    }

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: "Contributions",
                    count: items.count,
                    backAction: { dismiss() }
                )

                if items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "square.and.pencil")
                            .font(.appLargeTitle)
                            .foregroundStyle(.secondary)
                        Text(loading ? "Loading…" : "No contributions yet")
                            .foregroundStyle(.secondary)
                        if !loading {
                            Text("Add a fact, a date or a photo on any building and it lands here — and earns XP.")
                                .font(.appCaption)
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 40)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        if fieldKeys.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 14) {
                                    Button { selectedField = nil } label: {
                                        ArchetypeSwatchLabel(
                                            name: "All",
                                            color: AppColors.ink.secondary,
                                            isSelected: selectedField == nil
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    ForEach(fieldKeys, id: \.self) { key in
                                        Button {
                                            selectedField = selectedField == key ? nil : key
                                        } label: {
                                            ArchetypeSwatchLabel(
                                                name: ContributableFields.label(forKey: key).capitalized,
                                                color: AppColors.accent,
                                                isSelected: selectedField == key
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal)
                                .padding(.vertical, 10)
                            }
                        }

                        LazyVStack(spacing: 10) {
                            ForEach(filtered) { item in
                                ContributionLedgerCard(
                                    item: item,
                                    onOpenSubject: { routeToSubject(item) },
                                    onEdit: { editing = item },
                                    onDelete: { toDelete = item },
                                    onDeletePhoto: { photo in
                                        Task { await service.deleteMyPhoto(photo, parent: item.contribution) }
                                    }
                                )
                            }
                        }
                        .padding(.horizontal)
                        .padding(.top, 4)
                        .padding(.bottom, 12)
                    }
                }
            }
        }
        // Only terminalHeaderScreenChrome(), matching StampsView/ListsView.
        // Stacking the legacy navigationBarHidden(true) on top of the modern
        // toolbar(.hidden) it already applies is what the working screens avoid.
        .terminalHeaderScreenChrome()
        .task {
            guard let uid = appState.currentUser?.id.uuidString else { return }
            loading = true
            await service.loadMine(userId: uid)
            loading = false
        }
        // Tapping the card body opens the subject's own sheet — the same
        // building page anyone else sees, with this contribution live on it.
        .sheet(item: $openSubject) { item in
            BuildingInfoView(
                bin: item.contribution.entityId,
                name: item.subjectDisplay,
                address: item.subjectAddress ?? "",
                latitude: item.subjectLat,
                longitude: item.subjectLng,
                preloadedBuilding: BuildingCacheService.shared.cachedBuilding(for: item.contribution.entityId)
            )
            .presentationDetents([.large])
        }
        .sheet(item: $editing) { item in
            EditContributionSheet(item: item)
                .environment(appState)
                .presentationDetents([.medium])
        }
        .alert("Delete this contribution?",
               isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } })) {
            Button("Cancel", role: .cancel) { toDelete = nil }
            Button("Delete", role: .destructive) {
                if let item = toDelete {
                    Task { await service.deleteMine(item.contribution) }
                }
                toDelete = nil
            }
        } message: {
            Text("It disappears from the building for everyone, and the XP it earned is returned.")
        }
        .sheet(item: $presentedDetail) { detail in
            switch detail {
            case .lore(let event):    LoreEventSheet(event: event).environment(appState)
            case .plaque(let plaque): PlaqueSheet(plaque: plaque).environment(appState)
            case .wiki(let wikiItem): LoreDetailSheet(item: wikiItem).environment(appState)
            case .place(let place):   PlaceDetailSheet(place: place).environment(appState)
            }
        }
    }

    /// Open whatever the contribution was filed against. Buildings are the
    /// common case and go straight to the building sheet; lore/plaque/wiki and
    /// places refetch their record so the sheet is the real one, not a stub.
    private func routeToSubject(_ item: CommunityContributionService.MyContribution) {
        guard resolvingSubjectId == nil else { return }
        switch item.kind {
        case .building, .none:
            openSubject = item
        case .lore, .plaque, .wiki:
            resolvingSubjectId = item.id
            Task {
                let events: [LoreEvent]? = try? await SupabaseService.shared.client
                    .from("lore_events")
                    .select("id,title,summary,category,lat,lng,address,year,source_url,image_url,status,media,contributed_by")
                    .eq("id", value: item.contribution.entityId)
                    .limit(1)
                    .execute()
                    .value
                await MainActor.run {
                    resolvingSubjectId = nil
                    if let event = events?.first { presentedDetail = .lore(event) }
                }
            }
        case .place:
            resolvingSubjectId = item.id
            Task {
                let places: [Place]? = try? await SupabaseService.shared.client
                    .from("places")
                    .select()
                    .eq("id", value: item.contribution.entityId)
                    .limit(1)
                    .execute()
                    .value
                await MainActor.run {
                    resolvingSubjectId = nil
                    if let place = places?.first { presentedDetail = .place(place) }
                }
            }
        case .venue, .raEvent:
            break
        }
    }
}

// MARK: - Ledger card

/// Type of information · the information · the subject it was filed against.
/// A building card that leads with the contribution rather than the building.
struct ContributionLedgerCard: View {
    let item: CommunityContributionService.MyContribution
    let onOpenSubject: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onDeletePhoto: (CommunityContributionPhoto) -> Void

    private var accent: Color {
        guard let kind = item.kind else { return AppColors.accent }
        return SavedRefStyle.color(kind)
    }

    private var dateLine: String? {
        guard let d = item.contribution.createdAt else { return nil }
        return d.formatted(.dateTime.month(.abbreviated).day().year()).uppercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Field type reading + row actions.
            HStack(spacing: 6) {
                ArchetypeSwatchLabel(name: item.fieldLabel, color: accent, isSelected: true)
                Spacer(minLength: 8)
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.appCaption)
                        .foregroundStyle(AppColors.ink.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.appCaption)
                        .foregroundStyle(AppColors.error)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            // The information itself.
            if item.isPhoto {
                if !item.photos.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(item.photos) { photo in
                                ZStack(alignment: .topTrailing) {
                                    CachedAsyncImage(url: URL(string: photo.imageUrl), contentMode: .fill)
                                        .frame(width: 96, height: 96)
                                        .clipped()
                                    Button {
                                        onDeletePhoto(photo)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.appCaption)
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.55))
                                            .padding(4)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                if item.contribution.value != "Photo" {
                    Text(item.contribution.value)
                        .font(.appCaption)
                        .foregroundStyle(AppColors.ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(item.contribution.value)
                    .font(.appSubheadline)
                    .foregroundStyle(AppColors.ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // The subject it was committed to — tap to open its page.
            Button(action: onOpenSubject) {
                HStack(spacing: 8) {
                    Image(systemName: item.kind.map { SavedRefStyle.glyph($0) } ?? "building.2")
                        .font(.appCaption2)
                        .foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.subjectDisplay)
                            .font(.appCaptionBold)
                            .foregroundStyle(AppColors.ink.primary)
                            .lineLimit(1)
                        if let addr = item.subjectAddress, !addr.isEmpty, addr != item.subjectDisplay {
                            Text(addr)
                                .font(.appMonospacedCaption(size: 10))
                                .foregroundStyle(AppColors.ink.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.appCaption2)
                        .foregroundStyle(AppColors.ink.tertiary)
                }
                .padding(.top, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let dateLine {
                Text(dateLine)
                    .font(.appMonospacedCaption(size: 10))
                    .foregroundStyle(AppColors.ink.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dossierCard()
    }
}

// MARK: - Edit sheet

/// Edit the value of one contribution. Writes through `updateMine`, which RLS
/// gates to the owner, so the corrected value is what every other user reads.
struct EditContributionSheet: View {
    let item: CommunityContributionService.MyContribution

    @Environment(\.dismiss) private var dismiss
    @State private var value: String
    @State private var saving = false
    @State private var error: String? = nil
    @FocusState private var focused: Bool

    init(item: CommunityContributionService.MyContribution) {
        self.item = item
        _value = State(initialValue: item.isPhoto ? item.contribution.value : item.contribution.value)
    }

    private var isMultiline: Bool {
        item.contribution.fieldKey == ContributableFields.note.key || item.isPhoto
    }

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                TerminalHeader(title: "EDIT", backAction: { dismiss() })

                VStack(alignment: .leading, spacing: 10) {
                    Text(item.fieldLabel)
                        .font(.appMonospacedCaption(size: 11, weight: .bold))
                        .tracking(1.4)
                        .foregroundStyle(AppColors.ink.tertiary)

                    if isMultiline {
                        TextEditor(text: $value)
                            .font(.appSubheadline)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 120)
                            .focused($focused)
                    } else {
                        TextField("", text: $value)
                            .font(.appSubheadline)
                            .focused($focused)
                    }

                    Rectangle()
                        .fill(AppColors.ink.hairline.opacity(0.45))
                        .frame(height: 1)

                    Text("Filed on \(item.subjectDisplay). Saving updates it for everyone.")
                        .font(.appMonospacedCaption(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let error {
                        Text(error)
                            .font(.appMonospacedCaption(size: 11, weight: .medium))
                            .foregroundStyle(AppColors.error)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)

                Spacer()

                Button(action: save) {
                    HStack(spacing: 8) {
                        if saving { ProgressView().tint(.white) }
                        Text(saving ? "SAVING…" : "SAVE")
                            .font(.appMonospacedCaption(size: 15, weight: .bold))
                            .tracking(2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .foregroundStyle(.white)
                    .background(canSave ? AppColors.accent : Color.gray.opacity(0.4))
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
        .navigationBarHidden(true)
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { focused = true } }
    }

    private var canSave: Bool {
        !saving && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value != item.contribution.value
    }

    private func save() {
        saving = true
        error = nil
        Task {
            let ok = await CommunityContributionService.shared.updateMine(item.contribution, newValue: value)
            await MainActor.run {
                saving = false
                if ok {
                    CommunityContributionService.shared.applyEditToMine(id: item.contribution.id, newValue: value)
                    dismiss()
                } else {
                    error = "Couldn't save the edit. Check your connection and try again."
                }
            }
        }
    }
}

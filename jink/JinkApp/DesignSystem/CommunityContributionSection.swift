import SwiftUI
import Auth

// The community layer for any entity that speaks SavedRef.Kind. Renders BELOW
// the canonical DB info (the host already shows that), clearly marked as
// community, and lets a signed-in user add/correct.
//
// Per structured field: the FRESHEST contribution is the shown value; if others
// exist, a tappable superscript count expands the alternates (each with author +
// age). Freeform "note" contributions render as their own list of cards.
//
// No leading-edge accent bars anywhere (house rule).
struct CommunityContributionSection: View {
    let kind: SavedRef.Kind
    let entityId: String
    /// Title + subtitle threaded into the contribute sheet header.
    let entityTitle: String
    var entitySubtitle: String? = nil
    let accent: Color
    /// When true the section shows its own "＋ ADD INFO" entry point. Set false on
    /// surfaces where DossierActionStrip already provides CONTRIBUTE.
    var showAddButton: Bool = true

    @Environment(AppState.self) private var appState
    private var service: CommunityContributionService { .shared }

    @State private var contributeField: ContributableField? = nil
    @State private var showContribute = false
    /// Whether this section is rendered inside a NavigationStack, which decides
    /// push vs. self-hosted stack for the contribute screen.
    @State private var insideNavigationStack = false

    /// One flag, routed to whichever presentation this host supports.
    private var pushBinding: Binding<Bool> {
        Binding(get: { showContribute && insideNavigationStack },
                set: { if !$0 { showContribute = false } })
    }
    private var modalBinding: Binding<Bool> {
        Binding(get: { showContribute && !insideNavigationStack },
                set: { if !$0 { showContribute = false } })
    }

    @ViewBuilder
    private var contributeScreen: some View {
        ContributeSheet(
            kind: kind,
            entityId: entityId,
            entityTitle: entityTitle,
            entitySubtitle: entitySubtitle,
            accent: accent,
            preselected: contributeField
        )
        .environment(appState)
    }

    private var entityType: String { kind.rawValue }
    private var rows: [CommunityContribution] {
        service.contributions(entityType: entityType, entityId: entityId)
    }
    private var noteRows: [CommunityContribution] {
        rows.filter { $0.fieldKey == ContributableFields.note.key }
    }
    private var linkRows: [CommunityContribution] {
        rows.filter { $0.fieldKey == ContributableFields.link.key }
    }
    private var photos: [CommunityContributionPhoto] {
        service.photos(entityType: entityType, entityId: entityId)
    }
    /// Structured field groups, freshest-first within each, in registry order.
    private var fieldGroups: [(key: String, items: [CommunityContribution])] {
        let grouped = service.grouped(entityType: entityType, entityId: entityId)
        let order = ContributableFields.fields(for: kind).map(\.key)
        // Registry-ordered known fields first, then any stragglers (excluding notes + links).
        // note/link/photo all render as their own components above — photo in
        // particular has no textual value worth showing (the parent row stores
        // the placeholder "Photo"), which is why it was surfacing as a
        // "PHOTO — Photo²" line next to the real fields.
        let ownRenderer: Set<String> = [
            ContributableFields.note.key,
            ContributableFields.link.key,
            ContributableFields.photo.key
        ]
        let knownKeys = order.filter { grouped[$0] != nil && !ownRenderer.contains($0) }
        let extraKeys = grouped.keys
            .filter { !ownRenderer.contains($0) && !order.contains($0) }
            .sorted()
        return (knownKeys + extraKeys).compactMap { k in
            grouped[k].map { (k, $0) }
        }
    }

    var body: some View {
        Group {
            if rows.isEmpty && !showAddButton {
                EmptyView()
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    if !photos.isEmpty {
                        PhotoStripRow(
                            photos: photos,
                            photoContributions: Dictionary(uniqueKeysWithValues: rows
                                .filter { $0.fieldKey == ContributableFields.photo.key }
                                .map { ($0.id, $0) }),
                            entityTitle: entityTitle,
                            entitySubtitle: entitySubtitle,
                            accent: accent
                        )
                    }
                    ForEach(fieldGroups, id: \.key) { group in
                        FieldRow(group: group.items, accent: accent)
                    }
                    if !noteRows.isEmpty {
                        ForEach(noteRows) { note in
                            NoteRow(contribution: note, accent: accent)
                        }
                    }
                    if !linkRows.isEmpty {
                        ForEach(linkRows) { link in
                            LinkRow(contribution: link, accent: accent)
                        }
                    }
                    if rows.isEmpty {
                        Text("Nothing from the community yet. Know something? Add it.")
                            .font(.appMonospacedCaption(size: 11, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: entityId) {
            await service.load(entityType: entityType, entityId: entityId)
            await service.loadPhotos(entityType: entityType, entityId: entityId)
        }
        // Push into the host sheet's own NavigationStack when it has one
        // (BuildingInfoView, LoreEventSheet) so back is a real pop over real
        // parent content. Hosts without a stack get one wrapped around the
        // pushed screen instead, so the chevron still pops rather than
        // dismissing a modal layer.
        .background(NavigationStackProbe { insideNavigationStack = $0 })
        .navigationDestination(isPresented: pushBinding) { contributeScreen }
        .sheet(isPresented: modalBinding) {
            NavigationStack { contributeScreen }
        }
    }

    private var header: some View {
        HStack {
            Text("FROM THE COMMUNITY")
                .font(.appMonospacedCaption(size: 10, weight: .bold))
                .tracking(2)
                .foregroundStyle(.secondary)
            Spacer()
            if showAddButton {
                Button {
                    contributeField = nil
                    showContribute = true
                } label: {
                    Text("＋ ADD INFO")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Structured field row (primary + expandable alternates)

private struct FieldRow: View {
    /// Freshest-first contributions for one field_key (non-empty).
    let group: [CommunityContribution]
    let accent: Color

    @State private var expanded = false

    private var primary: CommunityContribution { group[0] }
    private var alternates: [CommunityContribution] { Array(group.dropFirst()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(ContributableFields.label(forKey: primary.fieldKey))
                    .font(.appMonospacedCaption(size: 10, weight: .semibold))
                    .tracking(1)
                    .foregroundStyle(.secondary)
                    .frame(width: 78, alignment: .leading)

                // Value + superscript "^others" count. Tapping the whole line
                // (when there are alternates) expands the others.
                Button {
                    if !alternates.isEmpty { withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() } }
                } label: {
                    HStack(alignment: .top, spacing: 2) {
                        Text(primary.value)
                            .font(.appBody)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        if !alternates.isEmpty {
                            Text("\(alternates.count)")
                                .font(.appMonospacedCaption(size: 9, weight: .bold))
                                .foregroundStyle(accent)
                                .baselineOffset(7)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(alternates.isEmpty)
            }

            // Provenance of the shown value.
            ContributionMeta(contribution: primary, accent: accent)

            if expanded {
                ForEach(alternates) { alt in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(alt.value)
                            .font(.appBody)
                            .foregroundStyle(.primary.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                        ContributionMeta(contribution: alt, accent: accent)
                    }
                    .padding(.leading, 86)
                }
            }
        }
    }
}

// MARK: - Community photo strip

private struct PhotoStripRow: View {
    let photos: [CommunityContributionPhoto]
    /// contributionId → the parent CommunityContribution (caption/author/date).
    let photoContributions: [String: CommunityContribution]
    let entityTitle: String
    let entitySubtitle: String?
    let accent: Color
    @State private var expandedIndex: Int? = nil

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { i, photo in
                    Button { expandedIndex = i } label: {
                        CachedAsyncImage(url: URL(string: photo.imageUrl), contentMode: .fill)
                            .frame(width: 84, height: 84)
                            .clipped()
                            .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .fullScreenCover(item: Binding(
            get: { expandedIndex.map { PhotoFeedIndex(value: $0) } },
            set: { expandedIndex = $0?.value }
        )) { start in
            CommunityPhotoFeed(
                photos: photos,
                photoContributions: photoContributions,
                entityTitle: entityTitle,
                entitySubtitle: entitySubtitle,
                startIndex: start.value,
                accent: accent,
                onDismiss: { expandedIndex = nil }
            )
        }
    }
}

private struct PhotoFeedIndex: Identifiable { let value: Int; var id: Int { value } }

/// Horizontal photo viewer — tap a thumbnail, swipe left/right between the
/// entity's photos. Same interaction as ArchivalPhotoSection's tax-photo
/// viewer: one image full-screen at a time, native paging, no rotation hacks.
struct CommunityPhotoFeed: View {
    let photos: [CommunityContributionPhoto]
    let photoContributions: [String: CommunityContribution]
    let entityTitle: String
    let entitySubtitle: String?
    let startIndex: Int
    let accent: Color
    let onDismiss: () -> Void

    @State private var page: Int = 0

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                Color.black.ignoresSafeArea()
                TabView(selection: $page) {
                    ForEach(Array(photos.enumerated()), id: \.element.id) { i, photo in
                        CachedAsyncImage(url: URL(string: photo.imageUrl), contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: photos.count > 1 ? .automatic : .never))
                .indexViewStyle(.page(backgroundDisplayMode: .always))

                if photos.indices.contains(page), let contribution = photoContributions[photos[page].contributionId] {
                    let caption = (contribution.value != "Photo" && !contribution.value.isEmpty) ? contribution.value : nil
                    VStack(alignment: .leading, spacing: 4) {
                        if let caption {
                            Text(caption)
                                .font(.appBody)
                                .foregroundStyle(.white)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 6) {
                            Text(contribution.authorLabel)
                                .font(.appCaption2)
                                .foregroundStyle(.white.opacity(0.7))
                            if let d = contribution.createdAt {
                                Text("· \(ContributionMeta.relative(d))")
                                    .font(.appCaption2)
                                    .foregroundStyle(.white.opacity(0.7))
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                }
            }
            .navigationTitle(entityTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done", action: onDismiss)
                        .foregroundStyle(.white)
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .onAppear { page = startIndex }
    }
}

// MARK: - Freeform note row

private struct NoteRow: View {
    let contribution: CommunityContribution
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(contribution.value)
                .font(.appBody)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            ContributionMeta(contribution: contribution, accent: accent)
        }
    }
}

// MARK: - Freeform link row

private struct LinkRow: View {
    let contribution: CommunityContribution
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let url = URL(string: contribution.value) {
                Link(destination: url) {
                    Text(contribution.value)
                        .font(.appBody)
                        .foregroundStyle(accent)
                        .underline()
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(contribution.value)
                    .font(.appBody)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ContributionMeta(contribution: contribution, accent: accent)
        }
    }
}

// MARK: - Attribution + owner/flag actions

private struct ContributionMeta: View {
    let contribution: CommunityContribution
    let accent: Color

    @Environment(AppState.self) private var appState
    private var service: CommunityContributionService { .shared }

    @State private var showEdit = false
    @State private var editText = ""
    @State private var flagged = false

    private var isMine: Bool {
        appState.currentUser?.id.uuidString.lowercased() == contribution.userId.lowercased()
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(contribution.authorLabel)
                .font(.appMonospacedCaption(size: 9, weight: .medium))
                .foregroundStyle(.tertiary)
            if let d = contribution.createdAt {
                Text("· \(Self.relative(d))")
                    .font(.appMonospacedCaption(size: 9, weight: .regular))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            if flagged {
                Text("FLAGGED")
                    .font(.appMonospacedCaption(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
            } else {
                Menu {
                    if isMine {
                        Button { editText = contribution.value; showEdit = true } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            Task { await service.deleteMine(contribution) }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    } else {
                        Button(role: .destructive) {
                            guard let uid = appState.currentUser?.id.uuidString else { return }
                            Task {
                                let r = await service.flag(contribution, userId: uid, reason: nil)
                                if r != .alreadyFlagged { flagged = true }
                            }
                        } label: {
                            Label("Flag as wrong", systemImage: "flag")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 4)
                        .contentShape(Rectangle())
                }
            }
        }
        .alert("Edit contribution", isPresented: $showEdit) {
            TextField("Value", text: $editText)
            Button("Save") {
                Task { await service.updateMine(contribution, newValue: editText) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private static let rel: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()
    static func relative(_ d: Date) -> String {
        rel.localizedString(for: d, relativeTo: Date())
    }
}

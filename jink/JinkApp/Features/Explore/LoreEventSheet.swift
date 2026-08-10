import SwiftUI
import Supabase
import Auth
import PostgREST

// MARK: - LoreEventSheet

struct LoreEventSheet: View {
    let event: LoreEvent
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var liveURLs: Set<URL> = []
    @State private var probed = false
    @State private var showFlagConfirm = false
    @State private var flagState: FlagUIState = .idle

    // Owner (author) controls
    @State private var showEditor = false
    @State private var showDeleteConfirm = false
    @State private var ownerState: OwnerUIState = .idle
    /// Locally-applied edit so the sheet reflects a save without a refetch.
    @State private var localSummary: String? = nil

    private enum FlagUIState { case idle, flagging, flagged, pulled }
    private enum OwnerUIState { case idle, deleting, deleted }

    /// True when the signed-in user is the author of this contributed event.
    /// Compare as UUIDs: Postgres renders uuid lowercase, `.uuidString` is
    /// uppercase, so string equality would never hold (see ContributionsView).
    private var isOwner: Bool {
        guard let raw = event.contributedBy, let mine = appState.currentUser?.id else { return false }
        return UUID(uuidString: raw) == mine
    }

    /// Summary to render — the locally-edited value if the author just saved,
    /// else the value the event was loaded with.
    private var displaySummary: String { localSummary ?? event.summary }

    private var storedLore: StoredLore {
        StoredLore(loreEventId: event.id, title: event.title, summary: displaySummary,
                   category: event.category.rawValue, address: event.address,
                   latitude: event.lat, longitude: event.lng,
                   sourceURL: event.pageURL?.absoluteString, imageURL: event.imageUrl)
    }

    /// Every external URL the sheet could render: hero image, primary source /
    /// page link, and each media item. Deduped.
    private var probeURLs: [URL] {
        var seen: Set<URL> = []
        var out: [URL] = []
        func add(_ url: URL?) {
            guard let url, seen.insert(url).inserted else { return }
            out.append(url)
        }
        add(event.imageUrl.flatMap { URL(string: $0) })
        add(event.pageURL)
        for item in event.media { add(URL(string: item.url)) }
        return out
    }

    /// A URL is OK to render when probing hasn't finished yet (optimistic) or
    /// the probe confirmed it live. Once probed, dead URLs are suppressed.
    private func isLive(_ url: URL) -> Bool {
        !probed || liveURLs.contains(url)
    }

    private var categoryLabel: String {
        switch event.category {
        case .crime:        return "DARK HISTORY"
        case .popcult:      return "POP CULTURE"
        case .history:      return "HISTORY"
        case .weird:        return "WEIRD NYC"
        case .disaster:     return "DISASTER"
        case .supernatural: return "SUPERNATURAL"
        case .industrial:   return "INDUSTRIAL"
        case .skybridge:    return "SKYBRIDGE"
        }
    }

    private var categoryIcon: String {
        switch event.category {
        case .crime:        return "🔪"
        case .popcult:      return "🎬"
        case .history:      return "📜"
        case .weird:        return "👁"
        case .disaster:     return "🔥"
        case .supernatural: return "👻"
        case .industrial:   return "⚙️"
        case .skybridge:    return "🌉"
        }
    }

    private var accentColor: Color {
        switch event.category {
        case .crime:        return Color(hex: "#8B0000")
        case .popcult:      return Color(hex: "#6B21A8")
        case .history:      return Color(hex: "#1E3A5F")
        case .weird:        return Color(hex: "#065F46")
        case .disaster:     return Color(hex: "#7C2D12")
        case .supernatural: return Color(hex: "#3B0764")
        case .industrial:   return Color(hex: "#7F1D1D")
        case .skybridge:    return Color(hex: "#0E7490")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {

                // ── Hero image (if available) ────────────────────────
                if let imgURL = event.imageUrl.flatMap({ URL(string: $0) }), isLive(imgURL) {
                    CachedAsyncImage(url: imgURL, contentMode: .fill)
                        .frame(height: 200)
                        .containerRelativeFrame(.horizontal) { w, _ in w - 40 }
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .padding(.top, 20)
                        .padding(.horizontal, 20)
                }

                VStack(alignment: .leading, spacing: 14) {

                    // ── Category + status badges ─────────────────────
                    HStack(spacing: 6) {
                        Text(categoryIcon)
                            .font(.appFootnote)
                        Text(categoryLabel)
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .foregroundStyle(accentColor)
                        if let year = event.year {
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(String(year))
                                .font(.appMonospacedCaption(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        if let badge = event.status.badge {
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(badge)
                                .font(.appMonospacedCaption(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule().fill(Color.primary.opacity(0.75))
                                )
                        }
                    }

                    // ── Title ────────────────────────────────────────
                    Text(event.title)
                        .font(.appTitle2)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    // ── Address ──────────────────────────────────────
                    if let address = event.address {
                        HStack(spacing: 5) {
                            Image(systemName: "mappin")
                                .font(.appCaption2)
                                .foregroundStyle(.secondary)
                            Text(address)
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // ── Community attribution ────────────────────────
                    if event.isCommunityContributed {
                        HStack(spacing: 5) {
                            Image(systemName: isOwner ? "person.fill.checkmark" : "person.crop.circle.badge.checkmark")
                                .font(.appCaption2)
                                .foregroundStyle(accentColor)
                            Text(isOwner ? "Your contribution" : "Contributed by a Jink explorer")
                                .font(.appMonospacedCaption(size: 10, weight: .bold))
                                .tracking(1)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // ── Divider ──────────────────────────────────────
                    Rectangle()
                        .fill(accentColor.opacity(0.3))
                        .frame(height: 1)

                    // ── Summary ──────────────────────────────────────
                    // narrativeAttributed: native bold/italic, inline
                    // [[n]](url) citation tokens stripped, no raw asterisks.
                    Text(narrativeAttributed(displaySummary))
                        .font(.appBody)
                        .foregroundStyle(.primary.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)

                    // ── Media strip ─────────────────────────────────
                    // Only show media whose URL probed live (or isn't yet probed).
                    let liveMedia = event.media.filter { item in
                        guard let url = URL(string: item.url) else { return false }
                        return isLive(url)
                    }
                    if !liveMedia.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(liveMedia, id: \.url) { item in
                                    MediaItemView(item: item, accentColor: accentColor)
                                }
                            }
                            .padding(.horizontal, 2)
                        }
                    }

                    // ── Sources list ────────────────────────────────
                    SourcesSection(event: event, accentColor: accentColor, isLive: isLive)

                    // ── Ask More ─────────────────────────────────────
                    AskMoreButton(context: .loreEvent(
                        title: event.title,
                        summary: event.summary,
                        year: event.year.map { String($0) },
                        address: event.address
                    ))

                    // ── Action strip ─────────────────────────────────
                    DossierActionStrip(
                        lore: storedLore,
                        kind: .lore,
                        accent: accentColor,
                        sourceURL: event.pageURL.flatMap { isLive($0) ? $0 : nil },
                        shareSubtitle: categoryLabel,
                        shareImageURL: event.imageUrl.flatMap { URL(string: $0) }
                    )
                    .environment(appState)

                    // ── Owner controls / Flag ────────────────────────
                    // The author manages their own entry (edit / delete);
                    // everyone else gets the flag affordance. Flagging your
                    // own contribution never made sense — that's what left the
                    // sheet feeling orphaned from its author.
                    if isOwner {
                        ownerControls
                    } else if event.isCommunityContributed {
                        flagRow
                    }

                    Spacer(minLength: 32)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .task(id: event.id) {
            // Opening a lore card is the cheapest lore signal there is, and
            // until it is recorded there is no per-user evidence about lore at
            // all — which is what forces the lore-vs-building coefficient to
            // be guessed. Weighted server-side (0.05, the weakest positive:
            // opening is close to free) and scored into the lore subspace only,
            // so it never touches the architectural archetypes.
            if let userId = appState.currentUser?.id.uuidString {
                try? await AestheticService.shared.record(
                    userId: userId,
                    entity: .loreEvent,
                    entityId: event.id,
                    eventType: "lore_open",
                    payload: ["category": event.category.rawValue]
                )
            }

            let urls = probeURLs
            guard !urls.isEmpty else { probed = true; return }
            var live: Set<URL> = []
            await withTaskGroup(of: (URL, Bool).self) { group in
                for url in urls {
                    group.addTask { (url, await SourceLivenessCache.shared.isLive(url)) }
                }
                for await (url, ok) in group where ok { live.insert(url) }
            }
            liveURLs = live
            probed = true
        }
    }

    // MARK: - Flag

    @ViewBuilder
    private var flagRow: some View {
        switch flagState {
        case .idle:
            Button { showFlagConfirm = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "flag")
                        .font(.appCaption2)
                    Text("Something wrong? Flag this entry")
                        .font(.appCaption)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
            }
            .buttonStyle(.plain)
            .confirmationDialog(
                "Flag this entry as inaccurate?",
                isPresented: $showFlagConfirm,
                titleVisibility: .visible
            ) {
                Button("Flag as wrong", role: .destructive) { Task { await flag() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Community-contributed lore. Flagging helps us pull inaccurate entries.")
            }
        case .flagging:
            ProgressView().frame(maxWidth: .infinity).padding(.top, 10)
        case .flagged:
            label("Thanks — we'll take a look.", icon: "checkmark")
        case .pulled:
            label("Pulled from the map. Thanks for the catch.", icon: "checkmark")
        }
    }

    // MARK: - Owner controls

    @ViewBuilder
    private var ownerControls: some View {
        switch ownerState {
        case .deleting:
            ProgressView().frame(maxWidth: .infinity).padding(.top, 12)
        case .deleted:
            label("Removed from the map.", icon: "checkmark")
        case .idle:
            VStack(spacing: 10) {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 1)
                    .padding(.top, 4)
                HStack(spacing: 10) {
                    Button { showEditor = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "pencil")
                            Text("Edit")
                        }
                        .font(.appMonospacedCaption(size: 12, weight: .bold))
                        .foregroundStyle(accentColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
                    }
                    .buttonStyle(.plain)

                    Button { showDeleteConfirm = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "trash")
                            Text("Delete")
                        }
                        .font(.appMonospacedCaption(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 11))
                    }
                    .buttonStyle(.plain)
                }
            }
            .sheet(isPresented: $showEditor) {
                LoreOwnerEditSheet(
                    eventId: event.id,
                    isPublished: !(event.contributedBy ?? "").isEmpty,
                    initialSummary: displaySummary
                ) { saved in
                    localSummary = saved
                    appState.passportRefreshTrigger += 1
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            .confirmationDialog(
                "Remove this from the map?",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { Task { await deleteOwn() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This is your contribution and will be removed for everyone.")
            }
        }
    }

    private func deleteOwn() async {
        ownerState = .deleting
        let ok = await LoreContributionService.deleteOwnedEvent(eventId: event.id)
        guard ok else { ownerState = .idle; return }
        ownerState = .deleted
        // Repaint the map so the pulled pin disappears, then close the sheet.
        appState.passportRefreshTrigger += 1
        try? await Task.sleep(nanoseconds: 500_000_000)
        dismiss()
    }

    private func label(_ text: String, icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.appCaption2)
            Text(text).font(.appCaption)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
    }

    private func flag() async {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        flagState = .flagging
        let result = await LoreContributionService.flag(
            eventId: event.id, userId: userId, reason: nil
        )
        switch result {
        case .unpublished:
            flagState = .pulled
            // Repaint the map so the pulled event disappears from the overlay.
            appState.passportRefreshTrigger += 1
        case .recorded, .alreadyFlagged:
            flagState = .flagged
        }
    }

}

// MARK: - LoreOwnerEditSheet
//
// In-place editor for the author of a live lore pin. Edits the public
// `lore_events` summary (and mirrors onto the linked submission) via
// LoreContributionService.updateOwnedEvent. Mirrors the editor in
// ContributionsView so both entry points read the same.

private struct LoreOwnerEditSheet: View {
    let eventId: String
    let isPublished: Bool
    let initialSummary: String
    let onSaved: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var narrative = ""
    @State private var isSaving = false
    @State private var failed = false

    private var trimmed: String { narrative.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(isPublished
                         ? "Live on the map — edits update it for everyone."
                         : "Pending review — edits update your submission.")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $narrative)
                        .font(.appBody)
                        .frame(minHeight: 260)
                        .padding(8)
                        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
                    if failed {
                        Text("Couldn't save that. Try again.")
                            .font(.appCaption)
                            .foregroundStyle(.red)
                    }
                }
                .padding()
            }
            .navigationTitle("Edit lore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Save") { Task { await save() } }
                        .disabled(isSaving || trimmed.count < 120)
                }
            }
        }
        .onAppear { narrative = initialSummary }
    }

    private func save() async {
        isSaving = true
        failed = false
        let ok = await LoreContributionService.updateOwnedEvent(eventId: eventId, narrative: trimmed)
        isSaving = false
        if ok {
            onSaved(trimmed)
            dismiss()
        } else {
            failed = true
        }
    }
}

// MARK: - MediaItemView

private struct MediaItemView: View {
    let item: LoreMedia
    let accentColor: Color

    var body: some View {
        switch item.type {
        case "image":
            if let url = URL(string: item.url) {
                CachedAsyncImage(url: url, contentMode: .fill)
                .frame(width: 160, height: 110)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .bottomLeading) {
                    if !item.caption.isEmpty {
                        Text(item.caption)
                            .font(.appCaption2)
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.55))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .padding(6)
                    }
                }
            }
        case "quote":
            // Trusted-domain extras (NYT, Atlas Obscura, Brownstoner, etc.)
            // are stored as type="quote" by enrich_curated.py. They MUST be
            // tappable — that's the whole point of the extras pass.
            if let url = URL(string: item.url) {
                Link(destination: url) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "\u{201C}")
                            .font(.system(size: 28, weight: .black))
                            .foregroundStyle(accentColor.opacity(0.5))
                            .offset(y: 4)
                        Text(item.caption)
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                    }
                    .frame(width: 160, height: 110)
                    .padding(10)
                    .background(accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        case "pdf":
            if let url = URL(string: item.url) {
                Link(destination: url) {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(accentColor)
                        Text(item.caption)
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                    }
                    .frame(width: 160, height: 110)
                    .padding(10)
                    .background(accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        default:
            EmptyView()
        }
    }
}

// MARK: - SourcesSection
//
// Lists every external link attached to a LoreEvent: the primary `source_url`,
// the `image_url` if present and distinct, and every `media[]` item. Rendered
// as compact tappable rows so a single tap takes the user to the original
// article / archive / news story.
//
// Skipped entirely when the only source is the primary `source_url` AND the
// "Read more" button below covers that case — no point showing the link twice.

private struct SourcesSection: View {
    let event: LoreEvent
    let accentColor: Color
    /// Liveness predicate from the parent sheet — suppresses dead/404 source
    /// links so only verified URLs render. Optimistic until the probe lands.
    let isLive: (URL) -> Bool

    private struct Source: Identifiable {
        let id = UUID()
        let url: URL
        let caption: String
    }

    /// Collect, dedupe, and prefer the most descriptive caption per URL.
    private var sources: [Source] {
        var seen: Set<String> = []
        var out: [Source] = []

        func add(_ rawURL: String?, caption: String) {
            guard let raw = rawURL, !raw.isEmpty,
                  let u = URL(string: raw), isLive(u) else { return }
            // Normalize on the absolute URL string — captions can differ but
            // the link is what matters for dedup.
            let key = u.absoluteString
            if seen.contains(key) { return }
            seen.insert(key)
            out.append(Source(url: u, caption: caption))
        }

        // image_url first so its host shows up as a Wikipedia / R2 / etc. tag
        add(event.imageUrl, caption: "Image")

        for item in event.media {
            add(item.url, caption: item.caption.isEmpty ? hostLabel(item.url) : item.caption)
        }

        // Skip the primary source_url here — it's already rendered as the
        // "Read more" button at the bottom of the sheet.
        return out
    }

    private func hostLabel(_ rawURL: String) -> String {
        guard let host = URL(string: rawURL)?.host else { return "Source" }
        return host.replacingOccurrences(of: "www.", with: "")
    }

    var body: some View {
        if sources.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("SOURCES")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)

                ForEach(sources) { src in
                    Link(destination: src.url) {
                        HStack(spacing: 10) {
                            Image(systemName: "link")
                                .font(.appCaption.weight(.semibold))
                                .foregroundStyle(accentColor)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(src.caption)
                                    .font(.appSubheadlineSemi)
                                    .foregroundStyle(.primary)
                                Text(hostLabel(src.url.absoluteString))
                                    .font(.appCaption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right.square")
                                .font(.appCaption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 12)
                        .background(
                            accentColor.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

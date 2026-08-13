import SwiftUI
import UIKit
import Auth

// Shared two-row action strip for lore-family detail sheets (lore events,
// plaques, wiki / Atlas Obscura). Mirrors BuildingInfoView's inked utility
// register so every detail sheet speaks the same vocabulary.
//
//   Row 1 :  DIRECTIONS │ SAVE │ SOURCE
//   Row 2 :  CONTRIBUTE │ WANT │ SHARE
//
// SAVE  → opens the list picker (LoreAddToListSheet) exactly like a building's
//         SAVE. Lists are containers for lore as well as buildings.
// WANT  → unified WishlistService toggle — the exact same store + proximity
//         push notifications buildings use, via SavedRef.
// SHARE → renders a LoreShareCard and hands it to the same ShareSheet buildings
//         use ("Discover more on jink.quest").
// CONTRIBUTE → placeholder for now (wired up later); optional handler.
struct DossierActionStrip: View {
    /// Drives SAVE (list picker) + DIRECTIONS coordinate.
    let lore: StoredLore
    /// Which kind of place this is — routes the WANT SavedRef.
    let kind: SavedRef.Kind
    let accent: Color
    /// External "read the original" link. Hidden when nil.
    var sourceURL: URL? = nil
    /// Category / source / "HISTORIC PLAQUE" — the share card eyebrow.
    let shareSubtitle: String
    /// Hero image for the share card + wishlist affordance. Optional.
    var shareImageURL: URL? = nil
    /// Wired up later. When nil the button still renders (per spec) but no-ops.
    var onContribute: (() -> Void)? = nil

    @Environment(AppState.self) private var appState
    @State private var showAddToList = false
    @State private var shareImage: UIImage? = nil
    @State private var showShare = false
    @State private var showContribute = false
    /// Whether this strip sits inside a NavigationStack (push) or not (own stack).
    @State private var insideNavigationStack = false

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
            entityId: lore.loreEventId,
            entityTitle: lore.title,
            entitySubtitle: lore.address,
            accent: accent
        )
        .environment(appState)
    }

    private var savedRef: SavedRef {
        SavedRef(
            kind: kind,
            refId: lore.loreEventId,
            title: lore.title,
            address: lore.address,
            lat: lore.latitude,
            lng: lore.longitude,
            imageURL: shareImageURL?.absoluteString
        )
    }

    private var isSaved: Bool {
        ListStorageService.shared.isLoreSavedAnywhere(loreEventId: lore.loreEventId)
    }

    var body: some View {
        let isWanted = WishlistService.shared.contains(savedRef)

        VStack(alignment: .leading, spacing: 16) {
        // Community layer sits above the action register. Add entry point is the
        // strip's own CONTRIBUTE button, so this display carries no add button.
        CommunityContributionSection(
            kind: kind,
            entityId: lore.loreEventId,
            entityTitle: lore.title,
            entitySubtitle: lore.address,
            accent: accent,
            showAddButton: false
        )
        .environment(appState)

        VStack(spacing: 0) {
            // ── Row 1 : DIRECTIONS · SAVE · SOURCE ───────────────────
            HStack(spacing: 0) {
                cell(glyph: AnyView(Image(systemName: "arrow.triangle.turn.up.right.circle")
                        .font(.appSubheadline)),
                     label: "DIRECTIONS", active: false) {
                    openDirections()
                }

                divider

                cell(glyph: AnyView(DossierGlyphs.Postmark(stamped: isSaved)
                        .frame(width: 16, height: 16)),
                     label: isSaved ? "SAVED" : "SAVE", active: isSaved) {
                    showAddToList = true
                }

                if let sourceURL {
                    divider
                    Link(destination: sourceURL) {
                        cellBody(glyph: AnyView(Image(systemName: "arrow.up.right.square")
                                    .font(.appSubheadline)),
                                 label: "SOURCE", active: false)
                    }
                    .buttonStyle(.plain)
                }
            }

            hRule

            // ── Row 2 : CONTRIBUTE · WANT · SHARE ────────────────────
            HStack(spacing: 0) {
                cell(glyph: AnyView(Image(systemName: "plus.bubble")
                        .font(.appSubheadline)),
                     label: "CONTRIBUTE", active: false) {
                    onContribute?()
                    showContribute = true
                }

                divider

                cell(glyph: AnyView(DossierGlyphs.Diamond(filled: isWanted)
                        .frame(width: 16, height: 16)),
                     label: isWanted ? "WANTED" : "WANT", active: isWanted) {
                    // Saving is the first thing that genuinely needs an account:
                    // a wishlist has to outlive the session to be worth anything.
                    // A guest gets the prompt here rather than a dead button.
                    guard appState.requireAccount(toDo: "save places"),
                          let userId = appState.currentUser?.id.uuidString else { return }
                    Task {
                        let wasWanted = WishlistService.shared.contains(savedRef)
                        await WishlistService.shared.toggle(savedRef, userId: userId)
                        // Only the save direction is a taste signal, and only if
                        // it actually persisted — `toggle` rolls back its
                        // optimistic insert on a failed write, so re-reading
                        // membership afterwards is what distinguishes a save
                        // from a save that silently didn't happen.
                        guard !wasWanted, WishlistService.shared.contains(savedRef) else { return }
                        await AestheticService.shared.recordAction(
                            userId: userId, kind: kind, entityId: lore.loreEventId,
                            eventType: kind.saveEventType, category: lore.category
                        )
                    }
                }

                divider

                cell(glyph: AnyView(DossierGlyphs.Route()
                        .stroke(Color.primary, lineWidth: 1.6)
                        .frame(width: 16, height: 16)),
                     label: "SHARE", active: false) {
                    Task { await shareLore() }
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
        .sheet(isPresented: $showAddToList) {
            LoreAddToListSheet(lore: lore)
                .environment(appState)
        }
        .sheet(isPresented: $showShare) {
            if let img = shareImage {
                ShareSheet(items: [img, "Discover more on jink.quest"])
            }
        }
        // Push into the host sheet's NavigationStack when it has one, else host
        // a stack for the pushed screen. Never another modal layer over the
        // dossier — that is what produced the pull-down artifact.
        .background(NavigationStackProbe { insideNavigationStack = $0 })
        .navigationDestination(isPresented: pushBinding) { contributeScreen }
        .sheet(isPresented: modalBinding) {
            NavigationStack { contributeScreen }
        }
        }
    }

    // MARK: - Cell chrome

    private var divider: some View {
        Rectangle().fill(Color.primary.opacity(0.85)).frame(width: 1)
    }
    private var hRule: some View {
        Rectangle().fill(Color.primary.opacity(0.85)).frame(height: 1)
    }

    private func cell(glyph: AnyView, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { cellBody(glyph: glyph, label: label, active: active) }
            .buttonStyle(.plain)
    }

    private func cellBody(glyph: AnyView, label: String, active: Bool) -> some View {
        VStack(spacing: 6) {
            glyph.foregroundStyle(active ? accent : .primary)
            Text(label)
                .font(.appMonospacedCaption(size: 10, weight: .semibold))
                .tracking(1)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(active ? accent : .primary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
        .background(active ? accent.opacity(0.07) : Color.clear)
        .contentShape(Rectangle())
    }

    // MARK: - Actions

    private func openDirections() {
        guard let lat = lore.latitude, let lng = lore.longitude else { return }
        if let url = URL(string: "maps://?daddr=\(lat),\(lng)&dirflg=w") {
            UIApplication.shared.open(url)
        }
    }

    @MainActor
    private func shareLore() async {
        var hero: UIImage? = nil
        if let url = shareImageURL,
           let (data, _) = try? await URLSession.shared.data(from: url) {
            hero = UIImage(data: data)
        }
        let card = LoreShareCard(
            title: lore.title,
            subtitle: shareSubtitle,
            address: lore.address,
            summary: lore.summary,
            heroImage: hero,
            accent: accent
        )
        let renderer = ImageRenderer(content: card)
        renderer.scale = UIScreen.main.scale
        guard let img = renderer.uiImage else { return }
        shareImage = img
        showShare = true

        // Recorded when the share sheet is raised, not when the system reports
        // a completed share. iOS gives no reliable completion for every target,
        // and the intent is the signal we want: choosing to hand this to
        // someone is a statement about it either way.
        if let userId = appState.currentUser?.id.uuidString {
            await AestheticService.shared.recordAction(
                userId: userId, kind: kind, entityId: lore.loreEventId,
                eventType: kind.shareEventType, category: lore.category
            )
        }
    }
}

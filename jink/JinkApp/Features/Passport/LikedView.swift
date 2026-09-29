import SwiftUI
import Auth
import Supabase
import PostgREST
import CoreLocation

// Everything the user has saved, in one page that reads exactly like ScansView:
// terminal header, a horizontal swatch filter, a stack of dossier cards. The
// wishlist is a mixed container (buildings, lore, plaques, wiki, places), so the
// filter row is by KIND rather than by archetype — the kinds are derived from
// what's actually saved, never a hand-kept list.
struct LikedView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    /// Which store this page shows. Liked is buildings you gave a thumbs up
    /// (LikesService); Wishlist is everything you tapped Want on
    /// (WishlistService), the fixed folder on the Lists page.
    enum Source { case liked, wishlist }

    var title: String = "Liked"
    var source: Source = .liked

    /// Another user's liked items, already loaded. Nil shows your own, with
    /// the unlike action.
    var profileRefs: [SavedRef]? = nil

    private var wishlist: WishlistService { .shared }
    private var likes: LikesService { .shared }

    @State private var selectedKind: SavedRef.Kind? = nil
    @State private var presentedPage: SavedRefPage? = nil
    @State private var loadingRefKey: String? = nil
    @State private var loading = false

    private var saved: [SavedRef] {
        if let profileRefs { return profileRefs }
        return source == .liked ? likes.liked : wishlist.wishlisted
    }

    /// Kinds present in the user's own saves, in the canonical order.
    private var kinds: [SavedRef.Kind] {
        let present = Set(saved.map(\.kind))
        var seenLabels = Set<String>()
        return [.building, .lore, .plaque, .wiki, .place, .venue, .raEvent, .culturalEvent]
            .filter { present.contains($0) }
            .filter { seenLabels.insert(SavedRefStyle.label($0)).inserted }
    }

    private var filtered: [SavedRef] {
        guard let selectedKind else { return saved }
        let label = SavedRefStyle.label(selectedKind)
        return saved.filter { SavedRefStyle.label($0.kind) == label }
    }

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: title,
                    count: saved.count,
                    backAction: { dismiss() }
                )

                if saved.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: source == .liked ? "hand.thumbsup" : "star")
                            .font(.appLargeTitle)
                            .foregroundStyle(.secondary)
                        Text(loading ? "Loading…" : (source == .liked ? "Nothing liked yet" : "Nothing wanted yet"))
                            .foregroundStyle(.secondary)
                        if !loading && profileRefs == nil {
                            Text(source == .liked
                                 ? "Tap Like on a building, a story, a plaque or a park and it lands here."
                                 : "Tap Want on a building, a story or an event and it lands here.")
                                .font(.appCaption)
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 40)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        // Kind filter — same swatch + mono label read as Scans.
                        if kinds.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 14) {
                                    Button { selectedKind = nil } label: {
                                        ArchetypeSwatchLabel(
                                            name: "All",
                                            color: AppColors.ink.secondary,
                                            isSelected: selectedKind == nil
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    ForEach(kinds, id: \.self) { kind in
                                        let isSelected = selectedKind.map { SavedRefStyle.label($0) == SavedRefStyle.label(kind) } ?? false
                                        Button {
                                            selectedKind = isSelected ? nil : kind
                                        } label: {
                                            ArchetypeSwatchLabel(
                                                name: SavedRefStyle.label(kind),
                                                color: SavedRefStyle.color(kind),
                                                isSelected: isSelected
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
                            ForEach(filtered) { ref in
                                Button {
                                    open(ref)
                                } label: {
                                    SavedRefCard(ref: ref, isLoading: loadingRefKey == ref.key)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    if profileRefs == nil {
                                        Button(role: .destructive) {
                                            unlike(ref)
                                        } label: {
                                            Label(source == .liked ? "Remove from liked" : "Remove from wishlist",
                                                  systemImage: source == .liked ? "minus.circle" : "star.slash")
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal)
                        .padding(.top, 4)
                        .padding(.bottom, 12)
                    }
                }
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .task {
            guard profileRefs == nil, let uid = appState.currentUser?.id.uuidString else { return }
            loading = true
            switch source {
            case .liked:    await likes.loadAll(userId: uid)
            case .wishlist: await wishlist.loadAll(userId: uid)
            }
            loading = false
        }
        .savedRefSheet($presentedPage)
    }

    // MARK: - Actions

    /// Every kind opens its in-app sheet first. Kinds that need a fetch show
    /// a spinner on the card until the page is ready.
    private func open(_ ref: SavedRef) {
        guard loadingRefKey == nil else { return }
        loadingRefKey = ref.key
        Task {
            let page = await SavedRefResolver.page(for: ref)
            loadingRefKey = nil
            presentedPage = page
        }
    }

    private func unlike(_ ref: SavedRef) {
        guard let uid = appState.currentUser?.id.uuidString else { return }
        Task {
            switch source {
            case .liked:    await likes.remove(ref, userId: uid)
            case .wishlist: await wishlist.remove(ref, userId: uid)
            }
        }
    }
}

// MARK: - Kind styling

/// Label + accent for a saved kind. Colours come from the archetype palette so
/// the page keeps the same ink as every other list.
enum SavedRefStyle {
    static func label(_ kind: SavedRef.Kind) -> String {
        switch kind {
        case .building: return "Buildings"
        case .lore:     return "Lore"
        case .plaque:   return "Plaques"
        case .wiki:     return "Atlas"
        case .place:    return "Places"
        case .venue:    return "Venues"
        case .raEvent, .culturalEvent: return "Events"
        }
    }

    static func glyph(_ kind: SavedRef.Kind) -> String {
        switch kind {
        case .building: return "building.2"
        case .lore:     return "book.closed"
        case .plaque:   return "square.text.square"
        case .wiki:     return "globe"
        case .place:    return "leaf"
        case .venue:    return "music.note.house"
        case .raEvent, .culturalEvent: return "ticket"
        }
    }

    static func color(_ kind: SavedRef.Kind) -> Color {
        switch kind {
        case .building: return AppColors.archetypeColor(for: "Modernist")
        case .lore:     return AppColors.archetypeColor(for: "Romantic")
        case .plaque:   return AppColors.archetypeColor(for: "Classicist")
        case .wiki:     return AppColors.archetypeColor(for: "Stylist")
        case .place:    return AppColors.archetypeColor(for: "Vernacularist")
        case .venue:    return AppColors.archetypeColor(for: "Industrialist")
        case .raEvent, .culturalEvent: return AppColors.archetypeColor(for: "Pop Culturalist")
        }
    }
}

// MARK: - Card

/// The liked-list row. Same anatomy as ScannedBuildingCard — kind reading on
/// top, thumbnail beside the title block, mono meta line underneath.
struct SavedRefCard: View {
    let ref: SavedRef
    var isLoading: Bool = false

    private var accent: Color { SavedRefStyle.color(ref.kind) }

    private var address: String? {
        guard let a = ref.address?.trimmingCharacters(in: .whitespacesAndNewlines),
              !a.isEmpty, a != ref.title else { return nil }
        return a
    }

    private var metaLine: String? {
        guard ref.kind == .building else { return nil }
        let bin = ref.refId.replacingOccurrences(of: ".0", with: "")
        return bin.isEmpty ? nil : "BIN \(bin)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ArchetypeSwatchLabel(
                    name: SavedRefStyle.label(ref.kind),
                    color: accent,
                    isSelected: true
                )
                Spacer(minLength: 8)
                if isLoading {
                    ProgressView().scaleEffect(0.6)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.appCaption2)
                        .foregroundStyle(AppColors.ink.tertiary)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                thumbnail

                VStack(alignment: .leading, spacing: 4) {
                    Text(ref.title.isEmpty ? "Untitled" : ref.title)
                        .font(.appSubheadlineSemi)
                        .foregroundStyle(AppColors.ink.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let address {
                        Text(address)
                            .font(.appCaption)
                            .foregroundStyle(AppColors.ink.secondary)
                            .lineLimit(2)
                    }
                }
            }

            if let metaLine {
                Text(metaLine)
                    .font(.appMonospacedCaption(size: 10))
                    .foregroundStyle(AppColors.ink.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dossierCard()
    }

    private var thumbnail: some View {
        Group {
            if let urlStr = ref.imageURL, let url = URL(string: urlStr) {
                CachedFirstAvailableImage(urls: [url], contentMode: .fill) { glyphPlaceholder }
            } else if ref.coordinate != nil {
                // Any saved thing with coordinates can resolve a real picture —
                // the provider takes an empty bin and synthesizes a geo cache
                // key, so a story or a plaque gets the same Look Around /
                // Wikipedia chain a building does instead of a glyph. The name
                // is passed so the Wikipedia tier can win on title.
                LookAroundThumb(
                    bin: ref.kind == .building ? ref.refId.replacingOccurrences(of: ".0", with: "") : "",
                    name: ref.title.isEmpty ? nil : ref.title,
                    address: ref.address,
                    lat: ref.lat,
                    lng: ref.lng
                )
            } else {
                glyphPlaceholder
            }
        }
        .frame(width: 64, height: 64)
        .clipped()
    }

    private var glyphPlaceholder: some View {
        ZStack {
            accent.opacity(0.10)
            Image(systemName: SavedRefStyle.glyph(ref.kind))
                .font(.appTitle3)
                .foregroundStyle(accent.opacity(0.65))
        }
    }
}

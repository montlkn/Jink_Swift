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

    /// Header title. The same page is the Passport "Liked" stat and the fixed
    /// Wishlist folder on the Lists page — one store, two doors.
    var title: String = "Liked"

    /// Another user's liked items, already loaded. Nil shows your own, with
    /// the unlike action.
    var profileRefs: [SavedRef]? = nil

    private var wishlist: WishlistService { .shared }

    @State private var selectedKind: SavedRef.Kind? = nil
    @State private var selectedBuilding: SavedRef? = nil
    @State private var presentedDetail: SavedDetail? = nil
    @State private var presentedVenue: VenueHit? = nil
    @State private var loadingRefKey: String? = nil
    @State private var loading = false

    private var saved: [SavedRef] { profileRefs ?? wishlist.wishlisted }

    /// Kinds present in the user's own saves, in the canonical order.
    private var kinds: [SavedRef.Kind] {
        let present = Set(saved.map(\.kind))
        var seenLabels = Set<String>()
        return [.building, .lore, .plaque, .wiki, .place, .venue, .raEvent]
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
                        Image(systemName: "heart")
                            .font(.appLargeTitle)
                            .foregroundStyle(.secondary)
                        Text(loading ? "Loading…" : "Nothing liked yet")
                            .foregroundStyle(.secondary)
                        if !loading && profileRefs == nil {
                            Text("Tap the heart on a building, a story or a plaque and it lands here.")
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
                                            Label("Remove from liked", systemImage: "heart.slash")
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
            await wishlist.loadAll(userId: uid)
            loading = false
        }
        .sheet(item: $selectedBuilding) { ref in
            BuildingInfoView(
                bin: ref.refId,
                name: ref.title,
                address: ref.address ?? "",
                latitude: ref.lat,
                longitude: ref.lng,
                preloadedBuilding: BuildingCacheService.shared.cachedBuilding(for: ref.refId)
            )
            .presentationDetents([.large])
        }
        .sheet(item: $presentedVenue) { venue in
            VenueDetailSheet(venue: venue)
                .environment(appState)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $presentedDetail) { detail in
            switch detail {
            case .lore(let event):   LoreEventSheet(event: event).environment(appState)
            case .plaque(let plaque): PlaqueSheet(plaque: plaque).environment(appState)
            case .wiki(let item):    LoreDetailSheet(item: item).environment(appState)
            case .place(let place):  PlaceDetailSheet(place: place).environment(appState)
            }
        }
    }

    // MARK: - Actions

    /// Route a saved entry back to its detail sheet. Buildings and lore have a
    /// real record to reopen; plaques and places rebuild from the saved fields.
    /// Wiki entries can't be reconstructed — the wishlist row doesn't carry the
    /// page URL a LoreItem needs — so those open on the map coordinate instead.
    private func open(_ ref: SavedRef) {
        guard loadingRefKey == nil else { return }
        switch ref.kind {
        case .building:
            selectedBuilding = ref
        case .plaque:
            presentedDetail = .plaque(PlaqueMark(
                id: ref.refId, title: ref.title, inscription: nil,
                lat: ref.lat ?? 0, lng: ref.lng ?? 0, address: ref.address,
                subject: nil, year: nil, series: nil, sourceUrl: nil, imageUrl: ref.imageURL
            ))
        case .place:
            presentedDetail = .place(Place(
                id: ref.refId, name: ref.title, kind: .landmark, borough: ref.address,
                acres: nil, latitude: ref.lat ?? 0, longitude: ref.lng ?? 0,
                wikipedia: nil, distanceMeters: nil
            ))
        case .lore, .wiki:
            // Both live in `lore_events` when they were saved from the map.
            loadingRefKey = ref.key
            Task {
                let events: [LoreEvent]? = try? await SupabaseService.shared.client
                    .from("lore_events")
                    .select("id,title,summary,category,lat,lng,address,year,source_url,image_url,status,media,contributed_by")
                    .eq("id", value: ref.refId)
                    .limit(1)
                    .execute()
                    .value
                await MainActor.run {
                    loadingRefKey = nil
                    if let event = events?.first { presentedDetail = .lore(event) }
                }
            }
        case .venue:
            // Same stored-fields venue page a list opens.
            presentedVenue = VenueHit(saved: ref)
        case .raEvent:
            // An RA event carries too little in a SavedRef to rebuild its
            // card, so the tap opens walking directions to it instead.
            guard let lat = ref.lat, let lng = ref.lng,
                  let url = URL(string: "maps://?daddr=\(lat),\(lng)&dirflg=w") else { return }
            UIApplication.shared.open(url)
        }
    }

    private func unlike(_ ref: SavedRef) {
        guard let uid = appState.currentUser?.id.uuidString else { return }
        Task { await wishlist.remove(ref, userId: uid) }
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
        case .venue, .raEvent: return "Venues & Events"
        }
    }

    static func glyph(_ kind: SavedRef.Kind) -> String {
        switch kind {
        case .building: return "building.2"
        case .lore:     return "book.closed"
        case .plaque:   return "square.text.square"
        case .wiki:     return "globe"
        case .place:    return "leaf"
        case .venue, .raEvent: return "music.note.house"
        }
    }

    static func color(_ kind: SavedRef.Kind) -> Color {
        switch kind {
        case .building: return AppColors.archetypeColor(for: "Modernist")
        case .lore:     return AppColors.archetypeColor(for: "Romantic")
        case .plaque:   return AppColors.archetypeColor(for: "Classicist")
        case .wiki:     return AppColors.archetypeColor(for: "Stylist")
        case .place:    return AppColors.archetypeColor(for: "Vernacularist")
        case .venue, .raEvent: return AppColors.archetypeColor(for: "Industrialist")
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

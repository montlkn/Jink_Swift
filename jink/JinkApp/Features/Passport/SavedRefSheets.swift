import SwiftUI
import CoreLocation
import Supabase
import PostgREST

// One route from a saved thing to its in-app page. Liked (yours and someone
// else's) and public lists all open through here, so every kind lands on a
// sheet first. Nothing jumps straight out to Maps.

/// The page a SavedRef resolves to.
enum SavedRefPage: Identifiable {
    case building(SavedRef)
    case detail(SavedDetail)
    case venue(VenueHit)
    case raEvent(RAEvent)
    case eventGroup(CulturalEventGroup)
    /// The record is gone or couldn't be fetched: show what was saved.
    case fallback(SavedRef)

    var id: String {
        switch self {
        case .building(let r): return "b:\(r.key)"
        case .detail(let d):   return "d:\(d.id)"
        case .venue(let v):    return "v:\(v.fsqId)"
        case .raEvent(let e):  return "ra:\(e.id)"
        case .eventGroup(let g): return "ev:\(g.id)"
        case .fallback(let r): return "f:\(r.key)"
        }
    }
}

@MainActor
enum SavedRefResolver {
    static func page(for ref: SavedRef) async -> SavedRefPage {
        switch ref.kind {
        case .building:
            return .building(ref)
        case .plaque:
            return .detail(.plaque(PlaqueMark(
                id: ref.refId, title: ref.title, inscription: nil,
                lat: ref.lat ?? 0, lng: ref.lng ?? 0, address: ref.address,
                subject: nil, year: nil, series: nil, sourceUrl: nil, imageUrl: ref.imageURL
            )))
        case .place:
            return .detail(.place(Place(
                id: ref.refId, name: ref.title, kind: .landmark, borough: ref.address,
                acres: nil, latitude: ref.lat ?? 0, longitude: ref.lng ?? 0,
                wikipedia: nil, distanceMeters: nil
            )))
        case .lore, .wiki:
            // Both live in `lore_events` when they were saved from the map.
            let events: [LoreEvent]? = try? await SupabaseService.shared.client
                .from("lore_events")
                .select("id,title,summary,category,lat,lng,address,year,source_url,image_url,status,media,contributed_by")
                .eq("id", value: ref.refId)
                .limit(1)
                .execute()
                .value
            if let event = events?.first { return .detail(.lore(event)) }
            return .fallback(ref)
        case .venue:
            return .venue(VenueHit(saved: ref))
        case .raEvent:
            if let event = await RAService.shared.fetchEvent(id: ref.refId) { return .raEvent(event) }
            return .raEvent(RAEvent(saved: ref))
        case .culturalEvent:
            // Listings are pruned after they end, so a past event falls back.
            let rows: [CulturalEvent]? = try? await SupabaseService.shared.client
                .from("cultural_events")
                .select("id,kind,title,subtitle,description,venue_slug,venue_name,starts_at,starts_at_has_time,ends_at,url,image_url,lat,lng,bin")
                .eq("id", value: ref.refId)
                .limit(1)
                .execute()
                .value
            if let event = rows?.first {
                return .eventGroup(CulturalEventGroup(
                    id: "saved_\(event.id)",
                    venueName: event.venueName ?? event.title,
                    coordinate: event.coordinate,
                    events: [event]
                ))
            }
            return .fallback(ref)
        }
    }
}

extension RAEvent {
    /// Rebuilt from what the wishlist row keeps: title, venue name, spot.
    /// Used when RA can't be reached; the sheet still opens with tickets.
    init(saved ref: SavedRef) {
        self.init(
            id: ref.refId,
            title: ref.title,
            date: "Saved",
            startTime: nil,
            contentUrl: ref.refId.allSatisfy(\.isNumber) ? "/events/\(ref.refId)" : nil,
            flyerFront: ref.imageURL,
            images: [],
            venue: RAVenue(
                name: ref.address ?? "",
                address: nil,
                location: ref.coordinate.map { RALocation(latitude: $0.latitude, longitude: $0.longitude) }
            ),
            artists: []
        )
    }
}

extension View {
    /// Presents whichever sheet a resolved SavedRef calls for.
    func savedRefSheet(_ page: Binding<SavedRefPage?>) -> some View {
        modifier(SavedRefSheetModifier(page: page))
    }
}

private struct SavedRefSheetModifier: ViewModifier {
    @Binding var page: SavedRefPage?
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content.sheet(item: $page) { page in
            switch page {
            case .building(let ref):
                BuildingInfoView(
                    bin: ref.refId,
                    name: ref.title,
                    address: ref.address ?? "",
                    latitude: ref.lat,
                    longitude: ref.lng,
                    preloadedBuilding: BuildingCacheService.shared.cachedBuilding(for: ref.refId)
                )
                .presentationDetents([.large])
            case .detail(let detail):
                switch detail {
                case .lore(let event):    LoreEventSheet(event: event).environment(appState)
                case .plaque(let plaque): PlaqueSheet(plaque: plaque).environment(appState)
                case .wiki(let item):     LoreDetailSheet(item: item).environment(appState)
                case .place(let place):   PlaceDetailSheet(place: place).environment(appState)
                }
            case .venue(let venue):
                VenueDetailSheet(venue: venue)
                    .environment(appState)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            case .raEvent(let event):
                RAEventSheet(event: event)
                    .environment(appState)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            case .eventGroup(let group):
                CulturalEventSheet(group: group)
                    .environment(appState)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            case .fallback(let ref):
                SavedRefFallbackSheet(ref: ref)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }
}

/// What was saved, when the full record can't be loaded.
private struct SavedRefFallbackSheet: View {
    let ref: SavedRef

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(title: SavedRefStyle.label(ref.kind), context: .sheet)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let url = ref.imageURL.flatMap(URL.init(string:)) {
                        CachedAsyncImage(url: url, contentMode: .fill)
                            .frame(maxWidth: .infinity)
                            .frame(height: 180)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }

                    Text(ref.title)
                        .font(.appTitle2)
                        .foregroundStyle(AppColors.ink.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let address = ref.address, !address.isEmpty {
                        Text(address)
                            .font(.appCaption)
                            .foregroundStyle(AppColors.ink.secondary)
                    }

                    if let c = ref.coordinate {
                        Button {
                            if let url = URL(string: "maps://?daddr=\(c.latitude),\(c.longitude)&dirflg=w") {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.triangle.turn.up.right.circle")
                                    .font(.appFootnote)
                                Text("Directions")
                                    .font(.appSubheadlineSemi)
                            }
                            .foregroundStyle(AppColors.ink.primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(AppColors.ink.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .scrollContentBackground(.hidden)
        }
        .background(AppColors.paper.background)
    }
}

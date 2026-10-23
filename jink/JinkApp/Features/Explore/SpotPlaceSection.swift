import SwiftUI
import CoreLocation

/// Ties a spot to real space: the building it shows, and the stories that
/// happened there, each a card that opens its own page.
///
/// The building is the one stored on the post. Older posts never stored one,
/// so those fall back to the building the spot was posted from (in it, or a
/// wall within 40 m). A spot in a park links to nothing, and the section hides.
struct SpotPlaceSection: View {
    let post: CommunityPost
    var accent: Color = AppColors.accent

    @Environment(AppState.self) private var appState
    @State private var building: Building? = nil
    @State private var lore: [LoreEvent] = []
    @State private var openBuilding: Building? = nil
    @State private var openLore: LoreEvent? = nil

    /// Stories this close to the building count as its own.
    private static let loreRadiusM = 60.0

    var body: some View {
        Group {
            if building != nil || !lore.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    DossierEyebrow(text: "In this spot", color: accent)
                    if let building {
                        Button { openBuilding = building } label: { buildingCard(building) }
                            .buttonStyle(.plain)
                    }
                    ForEach(lore) { event in
                        Button { openLore = event } label: { loreCard(event) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
        .task(id: post.id) { await load() }
        .sheet(item: $openBuilding) { b in
            BuildingInfoView(
                bin: b.bin,
                name: b.displayName,
                address: b.address ?? "",
                latitude: b.latitude,
                longitude: b.longitude,
                preloadedBuilding: b
            )
            .environment(appState)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $openLore) { event in
            LoreEventSheet(event: event)
                .environment(appState)
                .presentationDetents([.medium, .large])
        }
    }

    private func buildingCard(_ b: Building) -> some View {
        HStack(spacing: 12) {
            CachedAsyncImage(url: b.heroImageUrl.flatMap(URL.init(string:)))
                .frame(width: 64, height: 64)
                .clipped()
            VStack(alignment: .leading, spacing: 4) {
                Text(b.displayName)
                    .font(.appSubheadlineSemi)
                    .foregroundStyle(AppColors.ink.primary)
                    .lineLimit(2)
                let meta = [b.yearBuilt.map { String($0.prefix(4)) }, b.style]
                    .compactMap { $0 }.filter { !$0.isEmpty }
                if !meta.isEmpty {
                    Text(meta.joined(separator: " · ").uppercased())
                        .font(.appMonospacedCaption(size: 10, weight: .semibold))
                        .foregroundStyle(AppColors.archetypeColor(for: b.style ?? ""))
                        .lineLimit(1)
                }
                if let address = b.address, address != b.displayName {
                    Text(address)
                        .font(.appCaption)
                        .foregroundStyle(AppColors.ink.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.right")
                .font(.appCaption)
                .foregroundStyle(accent)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.paper.card, in: Rectangle())
        .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))
        .contentShape(Rectangle())
        .accessibilityLabel("Open \(b.displayName)")
    }

    private func loreCard(_ e: LoreEvent) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(([e.category.label] + [e.year.map(String.init), e.status.badge].compactMap { $0 })
                .joined(separator: " · ").uppercased())
                .font(.appMonospacedCaption(size: 10, weight: .bold))
                .foregroundStyle(accent)
                .lineLimit(1)
            Text(e.title)
                .font(.appSubheadlineSemi)
                .foregroundStyle(AppColors.ink.primary)
                .lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.paper.card, in: Rectangle())
        .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))
        .contentShape(Rectangle())
    }

    private func load() async {
        let spot = post.latitude.flatMap { lat in post.longitude.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } }
        var bin = post.buildingBin?.replacingOccurrences(of: ".0", with: "")
        if bin?.isEmpty != false, let spot {
            bin = await SpotAimResolver.bin(for: .init(coordinate: spot))
        }
        if let bin, !bin.isEmpty {
            building = BuildingCacheService.shared.cachedBuilding(for: bin)
            if building == nil {
                building = await SearchService.shared.hydrateBuildings(bins: [bin])[bin]
            }
        }
        // Stories at the building, or at the spot when there is none.
        let anchor = building.flatMap { b in
            b.latitude.flatMap { lat in b.longitude.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } }
        } ?? spot
        guard let anchor else { return }
        let here = CLLocation(latitude: anchor.latitude, longitude: anchor.longitude)
        // Default radius on purpose: the cache is keyed by place, not radius,
        // so a small fetch here would leave the map's lore layer half empty.
        let events = await LoreService.shared.fetchLoreEvents(near: anchor)
        lore = events
            .map { ($0, here.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lng))) }
            .filter { $0.1 <= Self.loreRadiusM }
            .sorted { $0.1 < $1.1 }
            .prefix(3)
            .map(\.0)
    }
}

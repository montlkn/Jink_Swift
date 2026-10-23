import SwiftUI
import CoreLocation
import Auth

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
    @State private var fixing = false
    @State private var reported = false

    private var isMine: Bool {
        post.userId.lowercased() == appState.currentUser?.id.uuidString.lowercased()
    }

    /// Stories this close to the building count as its own.
    private static let loreRadiusM = 60.0

    var body: some View {
        // A VStack, not a Group: with nothing loaded yet a Group is an empty
        // view, and SwiftUI never runs .task on it, so nothing ever loaded.
        VStack(alignment: .leading, spacing: 0) {
            if building != nil || !lore.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    DossierEyebrow(text: "In this spot", color: accent)
                    if let building {
                        Button { openBuilding = building } label: { buildingCard(building) }
                            .buttonStyle(.plain)
                        fixButton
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
        .sheet(isPresented: $fixing) {
            SpotBuildingFixSheet(post: post, current: building, isMine: isMine) { picked in
                if isMine {
                    building = picked
                    lore = []
                    Task { await loadLore() }
                } else {
                    reported = true
                }
            }
            .environment(appState)
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $openLore) { event in
            LoreEventSheet(event: event)
                .environment(appState)
                .presentationDetents([.medium, .large])
        }
    }

    /// Owners fix the link; anyone else reports it.
    private var fixButton: some View {
        Button {
            guard appState.requireAccount(toDo: "fix a spot's building") else { return }
            fixing = true
        } label: {
            Text(reported ? "THANKS, WE'LL CHECK IT" : (isMine ? "WRONG BUILDING? CHANGE IT" : "WRONG BUILDING?"))
                .font(.appMonospacedCaption(size: 10, weight: .bold))
                .foregroundStyle(AppColors.ink.tertiary)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(reported)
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
        if let bin, !bin.isEmpty, let spot {
            building = await SpotAimResolver.displayBuilding(bin: bin, near: spot)
        }
        // Last resort, for spots posted before buildings were linked: the
        // archive's nearest building to the spot (150 m), the lookup posting
        // itself used. Shot from across an avenue, the 40 m wall test above
        // finds nothing; Alwyn Court from the far side of 7th Ave did not.
        if building == nil, let spot {
            building = await ExploreViewModel().nearestBuilding(lat: spot.latitude, lng: spot.longitude)
        }
        print("[SpotPlace] post \(post.id) bin=\(post.buildingBin ?? "nil") resolved=\(building?.bin ?? "none")")
        await loadLore()
    }

    private func loadLore() async {
        let spot = post.latitude.flatMap { lat in post.longitude.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } }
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


/// The buildings around a spot, to fix its link. The owner's pick saves; anyone
/// else's is sent as a report.
struct SpotBuildingFixSheet: View {
    let post: CommunityPost
    let current: Building?
    let isMine: Bool
    let onDone: (Building?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var options: [Building] = []
    @State private var loading = true
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TerminalHeader(
                title: isMine ? "SPOT // CHANGE BUILDING" : "SPOT // WRONG BUILDING",
                count: options.count,
                status: loading ? "LOADING" : "NEARBY",
                backAction: { dismiss() },
                context: .sheet
            )
            Text(isMine ? "Pick the building this spot shows."
                        : "Which building is it? We'll check and fix it.")
                .font(.appCaption)
                .foregroundStyle(AppColors.ink.secondary)
            if failed {
                Text("Couldn't save. Try again in a moment.")
                    .font(.appCaption)
                    .foregroundStyle(AppColors.error)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(options) { b in
                        Button { pick(b) } label: { row(b.displayName, sub: b.address, selected: b.bin == current?.bin) }
                            .buttonStyle(.plain)
                    }
                    Button { pick(nil) } label: { row("No building", sub: "A park, the water, the sky", selected: false) }
                        .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(AppColors.paper.background)
        .disabled(saving)
        .task { await load() }
    }

    private func row(_ title: String, sub: String?, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.appSubheadlineSemi).foregroundStyle(AppColors.ink.primary).lineLimit(1)
            if let sub, sub != title {
                Text(sub).font(.appCaption).foregroundStyle(AppColors.ink.tertiary).lineLimit(1)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.paper.card, in: Rectangle())
        .overlay(Rectangle().stroke(selected ? AppColors.accent : AppColors.ink.hairline.opacity(0.45), lineWidth: selected ? 2 : 1))
        .contentShape(Rectangle())
    }

    private func load() async {
        defer { loading = false }
        guard let lat = post.latitude, let lng = post.longitude else { return }
        let aim = SpotAimResolver.Aim(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng))
        let bins = await SpotAimResolver.bins(for: aim, limit: 12, withinM: 120)
        // Every building in reach, archive or not: an ordinary building
        // with no archive row is still a valid answer.
        let found = await withTaskGroup(of: (Int, Building?).self) { group in
            for (i, bin) in bins.enumerated() {
                group.addTask { (i, await SpotAimResolver.displayBuilding(bin: bin, near: aim.coordinate)) }
            }
            var out: [(Int, Building)] = []
            for await (i, b) in group { if let b { out.append((i, b)) } }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        options = found
    }

    private func pick(_ b: Building?) {
        saving = true
        failed = false
        Task {
            let ok = isMine
                ? await CommunityPostService.shared.setPostBuilding(id: post.id, bin: b?.bin, bbl: b?.bbl)
                : await CommunityPostService.shared.reportPostBuilding(id: post.id, suggestedBin: b?.bin)
            saving = false
            if ok {
                onDone(b)
                dismiss()
            } else {
                failed = true
            }
        }
    }
}

// MARK: - Spots near a search result

/// The spots the map has loaded, for search rows to ask "who posted here?".
/// MapView keeps it current; rows read it and never fetch.
@MainActor
@Observable
final class NearbySpots {
    static let shared = NearbySpots()
    private(set) var posts: [CommunityPost] = []

    func update(_ posts: [CommunityPost]) {
        self.posts = posts.filter { !$0.isFlagged && !$0.isPastEvent && $0.latitude != nil && $0.longitude != nil }
    }

    /// Newest first, within `radiusM` of the place.
    func near(_ c: CLLocationCoordinate2D, radiusM: Double = 60) -> [CommunityPost] {
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        return posts
            .filter { here.distance(from: CLLocation(latitude: $0.latitude!, longitude: $0.longitude!)) <= radiusM }
            .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }
}

/// "3 SPOTS HERE" with the newest few as small squares, under a result.
/// Nothing at all when nobody has posted there. Spots you haven't walked to
/// yet stay blurred here too, as their map pins are.
struct SpotsNearStrip: View {
    let coordinate: CLLocationCoordinate2D

    var body: some View {
        let spots = NearbySpots.shared.near(coordinate)
        if !spots.isEmpty {
            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    ForEach(spots.prefix(3)) { post in
                        CachedAsyncImage(url: URL(string: post.imageUrl))
                            .frame(width: 22, height: 22)
                            .blur(radius: SpotReveal.shared.lockedIds.contains(post.id) ? 5 : 0)
                            .clipped()
                    }
                }
                Text("\(spots.count) SPOT\(spots.count == 1 ? "" : "S") HERE")
                    .font(.appMonospacedCaption(size: 9, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(AppColors.accent)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(spots.count) spots posted here")
        }
    }
}

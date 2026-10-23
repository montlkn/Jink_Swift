import SwiftUI
import MapKit

// MARK: - Grok Live Panel

struct KitLivePanel: View {
    let text: String
    let isStreaming: Bool
    /// Places the text may cite as `[[n]]`. Each renders as its name, tappable.
    var places: [UnifiedHit] = []
    var onOpenPlace: ((UnifiedHit) -> Void)? = nil

    /// Text with `[[n]]` markers swapped for linked place names. A marker
    /// still arriving mid-stream ("[[", "[[3") is held back until complete.
    private var rendered: AttributedString {
        // Not InlineCitations.stripStreaming: that deletes every `[[n]]` as a
        // web citation, which blanked each place name out of the sentence.
        var raw = text
        if isStreaming, let open = raw.range(of: "[", options: .backwards),
           !raw[open.lowerBound...].contains("]]") {
            raw = String(raw[..<open.lowerBound])
        }
        guard !places.isEmpty, raw.contains("[[") else { return narrativeAttributed(raw) }
        var out = AttributedString()
        var rest = Substring(raw)
        while let open = rest.range(of: "[["),
              let close = rest.range(of: "]]", range: open.upperBound..<rest.endIndex) {
            out += narrativeAttributed(String(rest[..<open.lowerBound]))
            let token = rest[open.upperBound..<close.lowerBound]
            if let n = Int(token), places.indices.contains(n) {
                var name = AttributedString(places[n].name)
                name.link = URL(string: "jinkplace://\(n)")
                name.foregroundColor = AppColors.accent
                name.underlineStyle = .single
                out += name
            }
            rest = rest[close.upperBound...]
        }
        out += narrativeAttributed(String(rest))
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(rendered)
                .font(.appCallout)
                .foregroundStyle(AppColors.ink.primary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)
                .tint(AppColors.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Tapping a cited place opens it, like its row in the list.
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "jinkplace", let n = Int(url.host ?? ""),
                  places.indices.contains(n) else { return .systemAction }
            onOpenPlace?(places[n])
            return .handled
        })
    }
}

// MARK: - Results List (unified, interleaved — used by KitSearchSurface)
//
// ONE list driven by `vm.unifiedHits` order — no more mutually-exclusive
// building/venue/POI buckets. Each hit renders as the row matching its `type`.
// Falls back to the legacy `searchResults` (ILIKE path) when unifiedHits is
// empty but the backend was unreachable.

/// Tap dispatch for a unified hit — shared by every detent of the one
/// `KitSearchSurface` sheet. A row tap recentres the map on the pin AND opens
/// its detail sheet in the same tap — recentering alone (no detail) read as a
/// dead tap, since the sheet closing and the map panning is the only visible
/// feedback. A hit with no coordinate (nothing to fly to) still opens its
/// detail directly.
func handleUnifiedHitTap(
    _ hit: UnifiedHit,
    vm: ExploreViewModel,
    onSelect: (Building) -> Void,
    onRecenter: (CLLocationCoordinate2D) -> Void,
    /// Marks the hit as the selected map pin, so tapping a ROW highlights the
    /// same pin that tapping the pin would.
    onSelectPin: ((UnifiedHit) -> Void)? = nil
) {
    // The tap is the ranking label. Only the old fallback list recorded it,
    // so app_events had zero search taps in two weeks of searches.
    ChoiceEventService.shared.recordChoice(
        surface: .search,
        chosenId: ChoiceEventService.searchKey(type: hit.type, id: hit.cleanBin ?? hit.id)
    )
    vm.requestVenue(hit)
    onSelectPin?(hit)
    let building = hit.type == "building" ? hit.cleanBin.flatMap { vm.buildingsByBin[$0] } : nil
    let coordinate = hit.coordinate ?? building.flatMap { b in
        b.latitude.flatMap { lat in b.longitude.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } }
    }
    if let coordinate {
        onRecenter(coordinate)
    }
    switch hit.type {
    case "building":
        if let building { onSelect(building) }
    case "venue", "apple":
        vm.selectedVenue = VenueHit(hit: hit)
    case "wiki":
        vm.pendingLoreItem = hit.wikiLoreItem
    case "place":
        vm.openPlace(hit)
    default:
        break
    }
}

struct KitResultsList: View {
    let vm: ExploreViewModel
    @Environment(AppState.self) private var appState

    private func openCulturalEvent(_ event: CulturalEvent) {
        onRecenter(event.coordinate)
        vm.pendingEventGroup = vm.eventGroup(for: event)
    }
    var photosByBin: [String: String] = [:]
    let onSelect: (Building) -> Void
    let onRecenter: (CLLocationCoordinate2D) -> Void
    /// Marks the tapped hit as the selected map pin (see handleUnifiedHitTap).
    var onSelectPin: ((UnifiedHit) -> Void)? = nil

    var body: some View {
        LazyVStack(spacing: 8) {
            // "What's on tonight": the events ARE the answer, so they lead.
            if vm.eventsLead {
                ForEach(vm.searchedCulturalEvents.prefix(10)) { event in
                    CulturalEventResultRow(event: event) { openCulturalEvent(event) }
                }
                ForEach(vm.searchedRAEvents.prefix(8)) { event in
                    RAEventResultRow(event: event) {
                        if let c = event.coordinate { onRecenter(c) }
                    }
                }
            }
            if !vm.unifiedHits.isEmpty {
                // List order is the ranking. Only the venues trailing after
                // the last story or building get the PLACES INSIDE block; a
                // venue the query named leads, where the ranking put it.
                let cut = (vm.unifiedHits.lastIndex { $0.type != "venue" }).map { $0 + 1 } ?? 0
                let stories = Array(vm.unifiedHits[..<cut])
                let places = Array(vm.unifiedHits[cut...])
                ForEach(stories) { hit in
                    UnifiedHitRow(hit: hit, vm: vm, photosByBin: photosByBin) {
                        handleUnifiedHitTap(hit, vm: vm, onSelect: onSelect, onRecenter: onRecenter, onSelectPin: onSelectPin)
                    }
                }
                // Places inside buildings: each row leads with its building.
                if !places.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PLACES INSIDE")
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(AppColors.ink.tertiary)
                        Text("Read through the building they're in.")
                            .font(.appCaption)
                            .foregroundStyle(AppColors.ink.tertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                    ForEach(places) { hit in
                        UnifiedHitRow(hit: hit, vm: vm, photosByBin: photosByBin) {
                            handleUnifiedHitTap(hit, vm: vm, onSelect: onSelect, onRecenter: onRecenter, onSelectPin: onSelectPin)
                        }
                    }
                }
            } else {
                // Backend-down ILIKE fallback — plain building rows only.
                ForEach(vm.searchResults) { building in
                    let cleanBin = building.bin.replacingOccurrences(of: ".0", with: "")
                    Button {
                        if let lat = building.latitude, let lng = building.longitude {
                            onRecenter(CLLocationCoordinate2D(latitude: lat, longitude: lng))
                        }
                        onSelect(building)
                    } label: {
                        DossierBuildingRow(
                            building: building,
                            distanceM: distanceMeters(to: building, from: vm.loadCenter),
                            userPhotoUrl: photosByBin[cleanBin],
                            prominent: true,
                            onDirections: buildingDirections(building)
                        )
                        .padding(8)
                        .background(AppColors.paper.card, in: Rectangle())
            .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.55), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Spots that match: what locals pinned, after the places.
            if !vm.spotHits.isEmpty {
                Text("SPOTS")
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(AppColors.ink.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                ForEach(vm.spotHits) { post in
                    SpotResultRow(post: post) {
                        if let lat = post.latitude, let lng = post.longitude {
                            onRecenter(CLLocationCoordinate2D(latitude: lat, longitude: lng))
                        }
                        appState.focusPostId = post.id
                    }
                }
            }

            // RA events render AFTER the unified hits, capped at 3 — they
            // supplement real venue/building results, never bury them.
            // A show, film or artist named in the query, after the places.
            if !vm.eventsLead {
                ForEach(vm.searchedCulturalEvents.prefix(3)) { event in
                    CulturalEventResultRow(event: event) { openCulturalEvent(event) }
                }
            }
            if !vm.eventsLead && !vm.searchedRAEvents.isEmpty {
                ForEach(vm.searchedRAEvents.prefix(3)) { event in
                    RAEventResultRow(event: event) {
                        if let c = event.coordinate { onRecenter(c) }
                    }
                }
            }
        }
        // When the full answer replaces the first pass, rows glide to their
        // new places and new ones fade in, instead of the list jumping.
        .animation(.spring(response: 0.45, dampingFraction: 0.9), value: vm.unifiedHits.map(\.id))
    }
}

/// One row in the unified list, dispatching on `hit.type`.
struct UnifiedHitRow: View {
    let hit: UnifiedHit
    let vm: ExploreViewModel
    let photosByBin: [String: String]
    let action: () -> Void

    var body: some View {
        switch hit.type {
        case "building":
            if let bin = hit.cleanBin, let building = vm.buildingsByBin[bin] {
                Button(action: action) {
                    VStack(alignment: .leading, spacing: 6) {
                        DossierBuildingRow(
                            building: building,
                            whyLine: vm.writeupTeaserByBin[bin] ?? hit.why,
                            distanceM: hit.distM,
                            badgePct: hit.matchPct,
                            badgeLabel: "MATCH",
                            userPhotoUrl: photosByBin[bin],
                            prominent: true,
                            onDirections: buildingDirections(building)
                        )
                        if let lat = building.latitude, let lng = building.longitude {
                            SpotsNearStrip(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng))
                        }
                    }
                    .padding(8)
                    .background(AppColors.paper.card, in: Rectangle())
            .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.55), lineWidth: 1))
                }
                .buttonStyle(.plain)
            } else {
                UnifiedFallbackRow(hit: hit, action: action)
            }
        case "venue", "apple":
            // Apple results reuse the venue row wholesale — same shape, same
            // thumb strategy — and are marked as Apple-sourced by their
            // accent line rather than a different-looking card.
            VenueResultRow(hit: hit, action: action)
        default:
            LoreHitRow(hit: hit, action: action)
        }
    }
}

// MARK: - Query facet chips

/// Removable chips showing how the query parsed (backend-computed, e.g.
/// style/material/year/borough). Tapping ✕ re-runs search without that facet.
struct SearchFacetChips: View {
    let vm: ExploreViewModel
    let center: CLLocationCoordinate2D?

    /// User-applied filters (from the "add filter" sheet) rendered as removable
    /// chips alongside server-parsed facets. Distinguished only by a small
    /// slider icon per spec — same thinMaterial capsule styling.
    private var userFilterChips: [(param: String, label: String)] {
        let f = vm.activeFilters
        var chips: [(String, String)] = []
        if let yf = f.yearFrom, let yt = f.yearTo {
            chips.append(("year_from", "\(yf)–\(yt)"))
        } else if let yf = f.yearFrom {
            chips.append(("year_from", "from \(yf)"))
        } else if let yt = f.yearTo {
            chips.append(("year_to", "to \(yt)"))
        }
        if let v = f.styleFamily { chips.append(("style_family", v)) }
        if let v = f.borough { chips.append(("borough", v)) }
        if let v = f.material { chips.append(("material", v)) }
        if let v = f.loreStatus { chips.append(("lore_status", v)) }
        if f.landmark == "true" { chips.append(("landmark", "Landmark")) }
        return chips
    }

    var body: some View {
        // The auto-parsed backend facets (one chip per style found among the
        // results — "Contemporary / Deconstructivism / Modern / Post...")
        // were pure noise for a semantic query: they just restate what's
        // already on each row's meta line, aren't a real filter (removing one
        // just re-runs the same query per `removeFacet`'s doc comment), and
        // multiply into an unreadable row for a broad query. Dropped — only
        // the user's OWN applied filters (from the "add filter" sheet, which
        // genuinely narrow the query) still show as removable chips.
        if !userFilterChips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(userFilterChips, id: \.param) { chip in
                        HStack(spacing: 4) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 8, weight: .bold))
                            Text(chip.label)
                                .font(.appMonospacedCaption(size: 10, weight: .bold))
                                .lineLimit(1)
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(AppColors.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(AppColors.paper.card, in: Rectangle())
                        .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.6), lineWidth: 1))
                        .contentShape(Rectangle())
                        .onTapGesture { vm.clearFilter(param: chip.param, center: center) }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

// MARK: - List rows (full-width)
//
// Building hits render via the shared `DossierBuildingRow` (BuildingDossierShared.swift)
// so search results match SimilarBuildings/FilteredBuildings visually.

/// Straight-line metres from `center` to `building`, for the DossierBuildingRow
/// metadata line — used by the ILIKE-fallback path, which has no `dist_m` from
/// the backend the way unified hits do.
func distanceMeters(to building: Building, from center: CLLocationCoordinate2D?) -> Double? {
    guard let center, let lat = building.latitude, let lng = building.longitude else { return nil }
    return CLLocation(latitude: lat, longitude: lng)
        .distance(from: CLLocation(latitude: center.latitude, longitude: center.longitude))
}

/// Shared skeleton for every non-building hit row — same 64×64 thumb, title,
/// dot+mono meta line, optional why-line, and trailing chevron that
/// `DossierBuildingRow` uses, so the whole results list reads as one family
/// regardless of hit type.
/// Tells the row its thumb has no picture.
struct NoThumbAction {
    let run: () -> Void
}

private struct NoThumbKey: EnvironmentKey {
    static let defaultValue = NoThumbAction {}
}

extension EnvironmentValues {
    var noThumb: NoThumbAction {
        get { self[NoThumbKey.self] }
        set { self[NoThumbKey.self] = newValue }
    }
}

/// What a row shows where a photo would be when there isn't one: nothing.
/// It tells the row, which drops the thumb box so the text takes the width.
struct NoThumb: View {
    @Environment(\.noThumb) private var noThumb
    var body: some View {
        Color.clear.onAppear { noThumb.run() }
    }
}

struct CompactHitRow<Thumb: View>: View {
    let title: String
    var metaDotColor: Color? = nil
    var metaText: String? = nil
    var accentLine: String? = nil
    var whyLine: String? = nil
    /// Shows a directions button beside the title when set.
    var coordinate: CLLocationCoordinate2D? = nil
    /// A live line under the text ("OPEN · CLOSES 11PM").
    var footer: AnyView? = nil
    @ViewBuilder let thumb: () -> Thumb
    let action: () -> Void
    /// Set by a `NoThumb` inside the thumb: no picture, so no box either and
    /// the text takes the row.
    @State private var thumbGone = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                if !thumbGone {
                    thumb()
                        .frame(width: 72, height: 72)
                        .clipShape(Rectangle())
                        .environment(\.noThumb, NoThumbAction { thumbGone = true })
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.appBodyBold)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if metaDotColor != nil || metaText != nil {
                        HStack(spacing: 5) {
                            if let metaDotColor {
                                Rectangle().fill(metaDotColor).frame(width: 6, height: 6)
                            }
                            if let metaText {
                                Text(metaText)
                                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                                    .tracking(0.5)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    if let accentLine {
                        Text(accentLine)
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .tracking(0.5)
                            .foregroundStyle(AppColors.accent)
                            .lineLimit(1)
                    }
                    if let whyLine, !whyLine.isEmpty {
                        Text(whyLine)
                            .font(.appFootnote)
                            .foregroundStyle(.primary.opacity(0.72))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let footer { footer }
                    if let coordinate { SpotsNearStrip(coordinate: coordinate).padding(.top, 2) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let coordinate {
                    RowDirectionsButton { openWalkingDirections(to: coordinate) }
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 28)
                }
            }
            .padding(8)
            .background(AppColors.paper.card, in: Rectangle())
            .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.55), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

/// A "building" hit the backend returned but hydration didn't resolve (should
/// be rare — network/DB hiccup). Renders directly from the hit fields.
struct UnifiedFallbackRow: View {
    let hit: UnifiedHit
    let action: () -> Void

    var body: some View {
        CompactHitRow(title: hit.name, whyLine: hit.why, coordinate: hit.coordinate) {
            NoThumb()
        } action: {
            action()
        }
    }
}

struct VenueResultRow: View {
    let hit: UnifiedHit
    let action: () -> Void

    private var metaText: String? {
        var parts: [String] = []
        if let cat = hit.category, !cat.isEmpty { parts.append(cat.uppercased()) }
        if let year = hit.year { parts.append("\(year)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Apple-sourced results are labelled, so a result the app knows nothing
    /// about doesn't read as a gap in our own data. "On N lists" is how many
    /// public lists hold it; the venue page shows which.
    private var accentLine: String? {
        if hit.isApple { return "APPLE MAPS" }
        let lists = (hit.listCount ?? 0) > 0
            ? "ON \(hit.listCount!) LIST\(hit.listCount == 1 ? "" : "S")" : nil
        let parts = [hit.pick == true ? "TOP PICK" : nil, lists].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        CompactHitRow(
            title: hit.name,
            metaDotColor: VenueCategory.color(for: hit.category),
            metaText: metaText,
            accentLine: accentLine,
            // The backend's why is evidence now ("In the Seagram Building ·
            // 1958 international style"), never a repeat of the year, so it
            // is shown whenever it is non-empty.
            whyLine: hit.why,
            coordinate: hit.coordinate,
            footer: hit.coordinate.map { AnyView(VenueHoursLine(name: hit.name, coordinate: $0, appleId: hit.appleId)) }
        ) {
            venueThumb
        } action: {
            action()
        }
    }

    @ViewBuilder
    private var venueThumb: some View {
        // The place's own storefront or nothing. A street-level shot of the
        // coordinate, or of the building the venue was joined to, showed a
        // park, a street or the building next door, and a wrong picture is
        // worse than none: the card then reads as a different place.
        if let photo = hit.photoUrl, let url = URL(string: photo) {
            CachedFirstAvailableImage(urls: [url], contentMode: .fill) { NoThumb() }
        } else if let lat = hit.lat, let lng = hit.lng {
            VenueStorefrontThumb(name: hit.name, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng)) {
                NoThumb()
            }
        } else {
            NoThumb()
        }
    }
}

/// Row for lore / plaque / contribution hits. Shows a status badge
/// (DEMOLISHED/UNBUILT/TRANSFORMED) when the lore status isn't extant, and the
/// lore's own photo when the backend supplies one, before falling back to a
/// category glyph tile.
struct LoreHitRow: View {
    let hit: UnifiedHit
    let action: () -> Void

    private var statusBadge: String? {
        guard let status = hit.loreStatus?.lowercased(), status != "extant", !status.isEmpty else { return nil }
        return status.uppercased()
    }

    private var glyph: String {
        switch hit.type {
        case "plaque": return "seal"
        case "contribution": return "person.crop.circle.badge.plus"
        case "wiki": return "text.book.closed"
        case "place": return "leaf"
        default: return "book.closed"
        }
    }

    private var metaText: String? {
        var parts: [String] = []
        if let badge = statusBadge { parts.append(badge) }
        if let year = hit.year { parts.append("\(year)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        CompactHitRow(title: hit.name, metaText: metaText, whyLine: hit.why, coordinate: hit.coordinate) {
            glyphThumb
        } action: {
            action()
        }
    }

    @ViewBuilder
    private var glyphThumb: some View {
        if let photo = hit.photoUrl, let url = URL(string: photo) {
            CachedFirstAvailableImage(urls: [url], contentMode: .fill) { placeThumb }
        } else {
            placeThumb
        }
    }

    /// No photo of its own: the street where it happened, from Look Around.
    /// No name is passed, so the provider can't swap in some other place's
    /// picture by name; the spot itself is the honest image.
    @ViewBuilder
    private var placeThumb: some View {
        if hit.coordinate != nil {
            LookAroundThumb(bin: "", name: nil, address: nil, borough: nil, lat: hit.lat, lng: hit.lng) {
                glyphTile
            }
        } else {
            glyphTile
        }
    }

    /// No picture: no tile.
    private var glyphTile: some View { NoThumb() }
}

// MARK: - Events layer row

/// A listing from the Events layer. Opens the same venue sheet the map pin
/// does, so a result and a pin never disagree about what is on there.
struct CulturalEventResultRow: View {
    let event: CulturalEvent
    let action: () -> Void

    var body: some View {
        CompactHitRow(
            title: event.title,
            metaText: "\(event.kind.badge) · \(event.whenLabel().uppercased())",
            accentLine: event.venueName?.uppercased(),
            whyLine: event.subtitle,
            coordinate: event.coordinate
        ) {
            if let s = event.imageUrl, let url = URL(string: s) {
                CachedFirstAvailableImage(urls: [url], contentMode: .fill) { glyph }
            } else {
                glyph
            }
        } action: {
            action()
        }
    }

    private var glyph: some View { NoThumb() }
}

// MARK: - Directions

/// Walking directions in Apple Maps, same URL form as DossierActionStrip.
func openWalkingDirections(to c: CLLocationCoordinate2D) {
    guard let url = URL(string: "maps://?daddr=\(c.latitude),\(c.longitude)&dirflg=w") else { return }
    UIApplication.shared.open(url)
}

/// Directions action for a building row, nil when it has no coordinates.
func buildingDirections(_ b: Building) -> (() -> Void)? {
    guard let lat = b.latitude, let lng = b.longitude else { return nil }
    return { openWalkingDirections(to: CLLocationCoordinate2D(latitude: lat, longitude: lng)) }
}

/// Round directions button that sits beside a result's title.
struct RowDirectionsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.turn.up.right")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(AppColors.accent)
                .frame(width: 34, height: 34)
                .overlay(Rectangle().stroke(AppColors.accent.opacity(0.5), lineWidth: 1))
        }
        .buttonStyle(.plain)
        // Its own trailing column, top-aligned with the row, with a fixed gap
        // to the text column so a long title never runs into it.
        .padding(.leading, 4)
        .accessibilityLabel("Directions")
    }
}

// MARK: - RA event row (real Resident Advisor event matching the search)

struct RAEventResultRow: View {
    let event: RAEvent
    let action: () -> Void

    var body: some View {
        CompactHitRow(
            title: event.title,
            metaText: event.venue.name.uppercased(),
            accentLine: "RESIDENT ADVISOR",
            coordinate: event.coordinate
        ) {
            NoThumb()
        } action: {
            action()
        }
    }
}

// MARK: - Venue tile placeholder
//
// Shown when neither a venue photo nor a building Look Around is available.
// A designed, category-tinted tile so a no-coverage venue reads as intentional.

struct VenueTilePlaceholder: View {
    let category: String?
    var glyphSize: CGFloat = 22

    private var tint: Color { VenueCategory.color(for: category) }
    private var glyph: String { VenueCategory.glyph(for: category) }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [tint.opacity(0.22), tint.opacity(0.08)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            Color(.systemGray6).opacity(0.4)
            Image(systemName: glyph)
                .font(.system(size: glyphSize, weight: .light))
                .foregroundStyle(tint.opacity(0.85))
        }
    }
}

/// Category → color/glyph mapping for venues. Derived from the FSQ category
/// string; no hardcoded venue list. Shared by rows and the detail sheet.
enum VenueCategory {
    static func glyph(for category: String?) -> String {
        let c = (category ?? "").lowercased()
        if c.contains("bar") || c.contains("speakeasy") || c.contains("lounge") || c.contains("wine") || c.contains("pub") || c.contains("cocktail") { return "wineglass" }
        if c.contains("coffee") || c.contains("café") || c.contains("cafe") { return "cup.and.saucer" }
        if c.contains("book") { return "books.vertical" }
        if c.contains("restaurant") || c.contains("food") || c.contains("dining") { return "fork.knife" }
        if c.contains("club") || c.contains("music") { return "music.note" }
        if c.contains("theater") || c.contains("theatre") || c.contains("cinema") || c.contains("movie") { return "theatermasks" }
        if c.contains("gallery") || c.contains("museum") || c.contains("art") { return "paintpalette" }
        if c.contains("retail") || c.contains("shop") || c.contains("store") { return "bag" }
        return "mappin.and.ellipse"
    }

    static func color(for category: String?) -> Color {
        let c = (category ?? "").lowercased()
        if c.contains("bar") || c.contains("speakeasy") || c.contains("lounge") || c.contains("wine") || c.contains("pub") || c.contains("cocktail") { return AppColors.accent }
        if c.contains("coffee") || c.contains("café") || c.contains("cafe") { return Color(hex: "#8B5E34") }
        if c.contains("restaurant") || c.contains("food") || c.contains("dining") { return Color(hex: "#C0392B") }
        if c.contains("club") || c.contains("music") { return Color(hex: "#8E44AD") }
        if c.contains("theater") || c.contains("theatre") || c.contains("cinema") || c.contains("movie") { return Color(hex: "#2C3E50") }
        if c.contains("gallery") || c.contains("museum") || c.contains("art") { return Color(hex: "#16A085") }
        if c.contains("retail") || c.contains("shop") || c.contains("store") { return Color(hex: "#2980B9") }
        return AppColors.accent
    }
}


/// A spot in search results: photo, caption, place and tag.
struct SpotResultRow: View {
    let post: CommunityPost
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                CachedAsyncImage(url: URL(string: post.imageUrl), contentMode: .fill)
                    .frame(width: 56, height: 56)
                    .blur(radius: SpotReveal.shared.lockedIds.contains(post.id) ? 8 : 0)
                    .clipShape(Rectangle())
                VStack(alignment: .leading, spacing: 3) {
                    if let tagLabel = SpotTag.label(for: post.tag) {
                        Text(tagLabel.uppercased())
                            .font(.appMonospacedCaption(size: 9, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(AppColors.accent)
                    }
                    Text(post.caption.isEmpty ? (post.placeName ?? "Spot") : post.caption)
                        .font(.appSubheadlineSemi)
                        .foregroundStyle(AppColors.ink.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let place = post.placeName, !place.isEmpty, !post.caption.isEmpty {
                        Text(place)
                            .font(.appCaption)
                            .foregroundStyle(AppColors.ink.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(AppColors.paper.card, in: Rectangle())
            .overlay(Rectangle().stroke(AppColors.ink.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}


/// The venue's own storefront, not its building's portrait. Venue rows used
/// to borrow the photo of the building they were joined to, and that join is
/// a nearest-footprint guess: Brooklyn Diner (212 W 57th) showed the Rodin
/// Studios on the corner. Apple Maps knows the business itself; its Look
/// Around scene for that place is aimed at the shop front, which is what the
/// Apple-sourced rows already showed and why they looked better.
/// What Apple Maps knows about one venue: its storefront still, its place id
/// and, through that id, its hours. One lookup per venue per launch, hit or
/// miss, shared by the row's photo and its "open till" line.
@MainActor
@Observable
final class VenuePlaceStore {
    static let shared = VenuePlaceStore()
    private(set) var images: [String: UIImage?] = [:]
    private(set) var appleIds: [String: String] = [:]
    private(set) var hours: [String: VenueHoursService.Hours] = [:]
    private var hoursAsked: Set<String> = []

    static func key(_ name: String, _ c: CLLocationCoordinate2D) -> String {
        "\(name.lowercased())|\(Int(c.latitude * 1e4))|\(Int(c.longitude * 1e4))"
    }

    func setStorefront(_ key: String, image: UIImage?, appleId: String?) {
        images[key] = image
        if let appleId { appleIds[key] = appleId }
    }

    /// Hours for a place, once its Apple id is known. Silent when Apple has
    /// none: nil means "say nothing", never "closed".
    func loadHours(_ key: String, appleId: String?) async {
        guard let id = appleId ?? appleIds[key], hoursAsked.insert(key).inserted else { return }
        if let h = await VenueHoursService.shared.hours(forAppleIds: [id])[id] { hours[key] = h }
    }
}

/// "OPEN · CLOSES 11PM" under a venue result, from Apple's hours. Nothing when
/// Apple doesn't know them.
struct VenueHoursLine: View {
    let name: String
    let coordinate: CLLocationCoordinate2D
    var appleId: String? = nil

    private var key: String { VenuePlaceStore.key(name, coordinate) }

    var body: some View {
        let store = VenuePlaceStore.shared
        Group {
            if let h = store.hours[key], let open = h.openNow {
                Text(([open ? "OPEN" : "CLOSED"] + [h.phrase?.uppercased()].compactMap { $0 }).joined(separator: " · "))
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(open ? AppColors.ink.secondary : AppColors.ink.tertiary)
                    .lineLimit(1)
            }
        }
        // Waits for the storefront lookup to find the Apple id, then asks once.
        .task(id: "\(key)|\(store.appleIds[key] ?? appleId ?? "")") {
            await store.loadHours(key, appleId: appleId)
        }
    }
}

struct VenueStorefrontThumb<Fallback: View>: View {
    let name: String
    let coordinate: CLLocationCoordinate2D
    @ViewBuilder var fallback: () -> Fallback

    @State private var image: UIImage?
    @State private var failed = false

    private var key: String { VenuePlaceStore.key(name, coordinate) }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else if failed {
                fallback()
            } else {
                Color(.systemGray6)
            }
        }
        .task(id: key) { await load() }
    }

    private func load() async {
        if let hit = VenuePlaceStore.shared.images[key] {
            if let hit { image = hit } else { failed = true }
            return
        }
        let found = await Self.storefront(name: name, near: coordinate)
        VenuePlaceStore.shared.setStorefront(key, image: found.image, appleId: found.appleId)
        if let img = found.image { image = img } else { failed = true }
    }

    /// The Apple Maps place with this name within 150 m, and its Look Around
    /// still. Nil when Apple doesn't know it or has no imagery there.
    private static func storefront(name: String, near c: CLLocationCoordinate2D) async -> (image: UIImage?, appleId: String?) {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = name
        request.resultTypes = .pointOfInterest
        request.region = MKCoordinateRegion(center: c, latitudinalMeters: 600, longitudinalMeters: 600)
        guard let items = try? await MKLocalSearch(request: request).start().mapItems else { return (nil, nil) }
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        let target = name.lowercased()
        guard let item = items
            .filter({ ($0.name ?? "").lowercased().contains(target) || target.contains(($0.name ?? "").lowercased()) })
            .map({ ($0, $0.placemark.location?.distance(from: here) ?? .infinity) })
            .filter({ $0.1 <= 150 })
            .min(by: { $0.1 < $1.1 })?.0 else { return (nil, nil) }
        var appleId: String? = nil
        if #available(iOS 18.0, *) { appleId = item.identifier?.rawValue }
        guard let scene = try? await MKLookAroundSceneRequest(mapItem: item).scene else { return (nil, appleId) }
        let opts = MKLookAroundSnapshotter.Options()
        opts.size = CGSize(width: 400, height: 400)
        return (try? await MKLookAroundSnapshotter(scene: scene, options: opts).snapshot.image, appleId)
    }
}

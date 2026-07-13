import SwiftUI
import MapKit

// MARK: - Grok Live Panel

struct GrokLivePanel: View {
    let text: String
    let isStreaming: Bool

    private var richText: Text {
        var result = Text("")
        var remaining = text
        while let boldStart = remaining.range(of: "**") {
            let plain = String(remaining[..<boldStart.lowerBound])
            if !plain.isEmpty {
                result = result + Text(plain).font(.appCaption)
            }
            remaining = String(remaining[boldStart.upperBound...])
            if let boldEnd = remaining.range(of: "**") {
                let boldContent = String(remaining[..<boldEnd.lowerBound])
                result = result + Text(boldContent).font(.appCaption).bold()
                remaining = String(remaining[boldEnd.upperBound...])
            } else {
                result = result + Text(remaining).font(.appCaption)
                remaining = ""
            }
        }
        if !remaining.isEmpty {
            result = result + Text(remaining).font(.appCaption)
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            richText
                .foregroundStyle(.primary.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Results List (unified, interleaved — used by KitResultsSheet)
//
// ONE list driven by `vm.unifiedHits` order — no more mutually-exclusive
// building/venue/POI buckets. Each hit renders as the row matching its `type`.
// Falls back to the legacy `searchResults` (ILIKE path) when unifiedHits is
// empty but the backend was unreachable.

struct KitResultsList: View {
    let vm: ExploreViewModel
    var photosByBin: [String: String] = [:]
    let onSelect: (Building) -> Void
    let onRecenter: (CLLocationCoordinate2D) -> Void

    var body: some View {
        LazyVStack(spacing: 8) {
            if !vm.unifiedHits.isEmpty {
                ForEach(vm.unifiedHits) { hit in
                    UnifiedHitRow(hit: hit, vm: vm, photosByBin: photosByBin) {
                        handleTap(hit)
                    }
                }
            } else {
                // Backend-down ILIKE fallback — plain building rows only.
                ForEach(vm.searchResults) { building in
                    let cleanBin = building.bin.replacingOccurrences(of: ".0", with: "")
                    BuildingResultRow(building: building, vm: vm, userPhotoUrl: photosByBin[cleanBin]) {
                        if let lat = building.latitude, let lng = building.longitude {
                            onRecenter(CLLocationCoordinate2D(latitude: lat, longitude: lng))
                        }
                        onSelect(building)
                    }
                }
            }

            // RA events render AFTER the unified hits, capped at 3 — they
            // supplement real venue/building results, never bury them.
            if !vm.searchedRAEvents.isEmpty {
                ForEach(vm.searchedRAEvents.prefix(3)) { event in
                    RAEventResultRow(event: event) {
                        if let c = event.coordinate { onRecenter(c) }
                    }
                }
            }
        }
    }

    private func handleTap(_ hit: UnifiedHit) {
        switch hit.type {
        case "building":
            if let bin = hit.cleanBin, let building = vm.buildingsByBin[bin] {
                if let c = hit.coordinate { onRecenter(c) }
                onSelect(building)
            } else if let c = hit.coordinate {
                onRecenter(c)
            }
        case "venue":
            vm.selectedVenue = VenueHit(hit: hit)
        default:
            // lore / plaque / contribution — recenter only (no dedicated
            // detail-sheet wiring keyed by unified-hit id yet).
            if let c = hit.coordinate { onRecenter(c) }
        }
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
                BuildingResultRow(building: building, vm: vm, why: hit.why, userPhotoUrl: photosByBin[bin], action: action)
            } else {
                UnifiedFallbackRow(hit: hit, action: action)
            }
        case "venue":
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
        if !vm.searchFacets.isEmpty || !userFilterChips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(vm.searchFacets) { facet in
                        HStack(spacing: 4) {
                            Text(facet.label)
                                .font(.appMonospacedCaption(size: 10, weight: .bold))
                                .lineLimit(1)
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.thinMaterial, in: Capsule())
                        .contentShape(Capsule())
                        .onTapGesture { vm.removeFacet(facet, center: center) }
                    }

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
                        .background(.thinMaterial, in: Capsule())
                        .contentShape(Capsule())
                        .onTapGesture { vm.clearFilter(param: chip.param, center: center) }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

// MARK: - List rows (full-width)

struct BuildingResultRow: View {
    let building: Building
    let vm: ExploreViewModel
    var why: String? = nil
    let userPhotoUrl: String?
    let action: () -> Void

    private var color: Color { archetypeColor(for: building.primaryAesthetic ?? building.style) }
    private var caption: String? {
        why ?? building.style ?? building.primaryAesthetic
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                let userUrl = userPhotoUrl.flatMap { URL(string: $0) }
                Group {
                    if let userUrl {
                        CachedFirstAvailableImage(urls: [userUrl], contentMode: .fill) {
                            LookAroundThumb(bin: building.bin, name: building.name, address: building.address, borough: building.borough, lat: building.latitude, lng: building.longitude, architect: building.architect)
                        }
                    } else {
                        LookAroundThumb(bin: building.bin, name: building.name, address: building.address, borough: building.borough, lat: building.latitude, lng: building.longitude, architect: building.architect)
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 3) {
                    if let poi = building.poiName {
                        Text(poi).font(.appFootnoteBold).foregroundStyle(.primary).lineLimit(1)
                        Text(building.displayName).font(.appCaption2).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        HStack(spacing: 4) {
                            Text(building.displayName).font(.appFootnoteBold).foregroundStyle(.primary).lineLimit(1)
                            if let yearStr = building.yearBuilt, let year = Int(yearStr.prefix(while: { $0.isNumber })), year > 0 {
                                Text("· \(year)").font(.appCaption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    HStack(spacing: 4) {
                        Circle().fill(color).frame(width: 5, height: 5)
                        if let caption, !caption.isEmpty {
                            Text(caption)
                                .font(.appCaption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let center = vm.loadCenter {
                            let dist = CLLocation(latitude: building.latitude ?? 0, longitude: building.longitude ?? 0)
                                .distance(from: CLLocation(latitude: center.latitude, longitude: center.longitude))
                            Text("·").foregroundStyle(.tertiary)
                            Text(dist < 1000 ? String(format: "%.0fm", dist) : String(format: "%.1fkm", dist / 1000))
                                .font(.appMonospacedCaption(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(8)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onAppear {
            if let lat = building.latitude, let lng = building.longitude {
                BuildingImageProvider.shared.prime(bin: building.bin, name: building.name, address: building.address, borough: building.borough, lat: lat, lng: lng, architect: building.architect)
            }
        }
    }
}

/// A "building" hit the backend returned but hydration didn't resolve (should
/// be rare — network/DB hiccup). Renders directly from the hit fields.
struct UnifiedFallbackRow: View {
    let hit: UnifiedHit
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color(.systemGray5))
                    Image(systemName: "building.columns").font(.system(size: 22)).foregroundStyle(AppColors.accent.opacity(0.6))
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(hit.name).font(.appFootnoteBold).foregroundStyle(.primary).lineLimit(1)
                    if let why = hit.why, !why.isEmpty {
                        Text(why).font(.appCaption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}

struct VenueResultRow: View {
    let hit: UnifiedHit
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                venueThumb
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 3) {
                    Text(hit.name).font(.appFootnoteBold).foregroundStyle(.primary).lineLimit(1)
                    if let cat = hit.category, !cat.isEmpty {
                        Text(cat).font(.appCaption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let year = hit.year {
                        Label("\(String(year)) building", systemImage: "building.columns")
                            .font(.appMonospacedCaption(size: 9, weight: .bold))
                            .foregroundStyle(AppColors.accent).lineLimit(1)
                    } else if let why = hit.why, !why.isEmpty {
                        Text(why).font(.appCaption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var venueThumb: some View {
        if let photo = hit.photoUrl, let url = URL(string: photo) {
            CachedFirstAvailableImage(urls: [url], contentMode: .fill) { buildingBorrowThumb }
        } else {
            buildingBorrowThumb
        }
    }

    private var buildingBorrowThumb: some View {
        LookAroundThumb(bin: hit.bin ?? "", name: hit.name, address: nil, borough: nil, lat: hit.lat, lng: hit.lng) {
            VenueTilePlaceholder(category: hit.category, glyphSize: 22)
        }
    }
}

/// Compact row for lore / plaque / contribution hits. Shows a status badge
/// (DEMOLISHED/UNBUILT/TRANSFORMED) when the lore status isn't extant. No
/// leading accent bar — status reads as a small mono caption tag.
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
        default: return "book.closed"
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color(.systemGray5))
                    Image(systemName: glyph).font(.system(size: 20)).foregroundStyle(AppColors.accent.opacity(0.7))
                }
                .frame(width: 64, height: 64)

                VStack(alignment: .leading, spacing: 3) {
                    Text(hit.name).font(.appFootnoteBold).foregroundStyle(.primary).lineLimit(1)
                    HStack(spacing: 6) {
                        if let badge = statusBadge {
                            Text(badge)
                                .font(.appMonospacedCaption(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        if let year = hit.year {
                            if statusBadge != nil { Text("·").foregroundStyle(.tertiary) }
                            Text(String(year)).font(.appMonospacedCaption(size: 9)).foregroundStyle(.tertiary)
                        }
                    }
                    if let why = hit.why, !why.isEmpty {
                        Text(why).font(.appCaption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - RA event row (real Resident Advisor event matching the search)

struct RAEventResultRow: View {
    let event: RAEvent
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color.black)
                    Image(systemName: "headphones").font(.system(size: 20)).foregroundStyle(.white)
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(event.title).font(.appFootnoteBold).foregroundStyle(.primary).lineLimit(2)
                    Text(event.venue.name).font(.appCaption2).foregroundStyle(.secondary).lineLimit(1)
                    Text("RESIDENT ADVISOR").font(.appMonospacedCaption(size: 9, weight: .bold)).foregroundStyle(AppColors.accent)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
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

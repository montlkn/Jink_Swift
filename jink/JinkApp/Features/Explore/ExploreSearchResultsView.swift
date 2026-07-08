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
            // The "JINK AI" masthead is now owned by the host (KitResultsSheet's
            // collapsible header), so the panel itself is just the prose. When
            // used standalone it still reads fine — no header is required.
            richText
                .foregroundStyle(.primary.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Results Carousel (legacy horizontal — kept for any inline use)

struct ExploreSearchResultsView: View {
    let buildings: [Building]
    let vm: ExploreViewModel
    /// Pre-fetched user photos keyed by clean BIN — avoids N+1 Supabase queries.
    var photosByBin: [String: String] = [:]
    /// Move the map camera (and the parent's region mirror) to this coordinate.
    let onRecenter: (CLLocationCoordinate2D) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if buildings.isEmpty && !vm.venueHits.isEmpty {
                    ForEach(vm.venueHits) { venue in
                        VenueResultCard(venue: venue) {
                            vm.selectedVenue = venue
                        }
                    }
                } else if buildings.isEmpty && !vm.poiOnlyItems.isEmpty {
                    ForEach(vm.poiOnlyItems, id: \.self) { item in
                        POIResultCard(item: item) {
                            onRecenter(item.placemark.coordinate)
                        }
                    }
                } else {
                    ForEach(buildings) { building in
                        let cleanBin = building.bin.replacingOccurrences(of: ".0", with: "")
                        SearchResultCard(building: building, vm: vm, userPhotoUrl: photosByBin[cleanBin]) {
                            if let lat = building.latitude, let lng = building.longitude {
                                onRecenter(CLLocationCoordinate2D(latitude: lat, longitude: lng))
                                vm.selectedBuilding = building
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: - Results List (vertical — used by KitResultsSheet)
//
// Maps-style scrollable list. Tapping a row recenters AND opens detail (via the
// host's onSelect). Venues / POI-only fall back to recenter only (no DB row to
// open). Reuses the same image + provenance treatment as the cards.

struct KitResultsList: View {
    let vm: ExploreViewModel
    var photosByBin: [String: String] = [:]
    let onSelect: (Building) -> Void
    let onRecenter: (CLLocationCoordinate2D) -> Void

    var body: some View {
        LazyVStack(spacing: 8) {
            // RA events matching the query lead the list — tonight's real,
            // dated programming is the most concrete answer to a nightlife query.
            // Tapping recenters the map onto the event's pin.
            if !vm.searchedRAEvents.isEmpty {
                ForEach(vm.searchedRAEvents) { event in
                    RAEventResultRow(event: event) {
                        if let c = event.coordinate { onRecenter(c) }
                    }
                }
            }
            // NB: the Grok-blurb lead for thin/empty results is rendered by the
            // host's `aiBlock` (KitSearchSheet), which already shows GrokLivePanel
            // whenever grokLiveText is non-empty. The VM now fires that writeup
            // when searchResults.count < 2, so a dead-end query ("neil denari
            // buildings") reads as an answer instead of a blank list — no extra
            // panel needed here (would double-show).
            if vm.searchResults.isEmpty && !vm.venueHits.isEmpty {
                ForEach(vm.venueHits) { venue in
                    VenueResultRow(venue: venue) {
                        vm.selectedVenue = venue
                    }
                }
            } else if vm.searchResults.isEmpty && !vm.poiOnlyItems.isEmpty {
                ForEach(vm.poiOnlyItems, id: \.self) { item in
                    POIResultRow(item: item) {
                        onRecenter(item.placemark.coordinate)
                    }
                }
            } else {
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
        }
        // Refining shimmer — results are on screen from the instant S+D paint;
        // while the interpreter-dependent merge sharpens them, pulse the list
        // so it reads as alive rather than stalled.
        .opacity(vm.isRefining ? 0.55 : 1)
        .animation(vm.isRefining
            ? .easeInOut(duration: 0.7).repeatForever(autoreverses: true)
            : .easeOut(duration: 0.2), value: vm.isRefining)
    }
}

// MARK: - Query facet chips

/// Removable chips showing how the prose query parsed (architect / style /
/// material / year / place). Tapping ✕ re-runs the search without that facet.
struct SearchFacetChips: View {
    let vm: ExploreViewModel
    let center: CLLocationCoordinate2D?

    var body: some View {
        if !vm.searchFacets.isEmpty {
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
    let userPhotoUrl: String?
    let action: () -> Void

    private var score: Double { vm.matchScore(for: building) }
    private var color: Color { archetypeColor(for: building.primaryAesthetic ?? building.style) }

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
                        Text(building.displayName).font(.appFootnoteBold).foregroundStyle(.primary).lineLimit(1)
                        if let style = building.style ?? building.primaryAesthetic {
                            Text(style).font(.appCaption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    HStack(spacing: 4) {
                        Circle().fill(color).frame(width: 5, height: 5)
                        Text("\(Int(score * 100))% MATCH")
                            .font(.appMonospacedCaption(size: 9, weight: .bold))
                            .foregroundStyle(color)
                        // Provenance badge — why this row matched (name / architect
                        // / style / semantic). Plain caption tag, no accent bar.
                        if let src = vm.resultProvenance[building.bin.replacingOccurrences(of: ".0", with: "")] {
                            Text("·").foregroundStyle(.tertiary)
                            Text(src.badge.uppercased())
                                .font(.appMonospacedCaption(size: 9))
                                .foregroundStyle(.tertiary)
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
        // Prime the image as the row scrolls into view so the thumbnail is ready
        // without opening detail. Provider de-dupes by BIN, so this is cheap.
        .onAppear {
            if let lat = building.latitude, let lng = building.longitude {
                BuildingImageProvider.shared.prime(bin: building.bin, name: building.name, address: building.address, borough: building.borough, lat: lat, lng: lng, architect: building.architect)
            }
        }
    }
}

struct VenueResultRow: View {
    let venue: VenueHit
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                venueThumb
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 3) {
                    Text(venue.name).font(.appFootnoteBold).foregroundStyle(.primary).lineLimit(1)
                    if let cat = venue.category, !cat.isEmpty {
                        Text(cat).font(.appCaption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let year = venue.buildingYear {
                        Label("\(String(year)) building", systemImage: "building.columns")
                            .font(.appMonospacedCaption(size: 9, weight: .bold))
                            .foregroundStyle(AppColors.accent).lineLimit(1)
                    } else {
                        Text("NEARBY").font(.appMonospacedCaption(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    // Real FSQ venue photo when the backend provides one, else borrow the host
    // building's façade via LookAroundThumb, else the category SF-Symbol.
    @ViewBuilder
    private var venueThumb: some View {
        if let photo = venue.photoUrl, let url = URL(string: photo) {
            CachedFirstAvailableImage(urls: [url], contentMode: .fill) { buildingBorrowThumb }
        } else {
            buildingBorrowThumb
        }
    }

    private var buildingBorrowThumb: some View {
        LookAroundThumb(bin: venue.bin ?? "", name: venue.name, address: nil, borough: nil, lat: venue.lat, lng: venue.lng) {
            iconPlaceholder(size: 22)
        }
    }

    private func iconPlaceholder(size: CGFloat) -> some View {
        VenueTilePlaceholder(venue: venue, glyphSize: size)
    }
}

struct POIResultRow: View {
    let item: MKMapItem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color(.systemGray5))
                    Image(systemName: "wineglass").font(.system(size: 22)).foregroundStyle(AppColors.accent.opacity(0.6))
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name ?? "Venue").font(.appFootnoteBold).foregroundStyle(.primary).lineLimit(1)
                    if let addr = item.placemark.thoroughfare {
                        Text(addr).font(.appCaption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text("APPLE MAPS").font(.appMonospacedCaption(size: 9, weight: .bold)).foregroundStyle(.secondary)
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

// MARK: - POI-only card (Apple Maps venue with no DB building match)

struct POIResultCard: View {
    let item: MKMapItem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(.systemGray5))
                    Image(systemName: "wineglass")
                        .font(.system(size: 28))
                        .foregroundStyle(AppColors.accent.opacity(0.6))
                }
                .frame(width: 148, height: 88)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name ?? "Venue")
                        .font(.appFootnoteBold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let addr = item.placemark.thoroughfare {
                        Text(addr)
                            .font(.appCaption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text("APPLE MAPS")
                        .font(.appMonospacedCaption(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .frame(width: 148)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Venue Result Card (FSQ venue + host-building provenance — the moat)

struct VenueResultCard: View {
    let venue: VenueHit
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                venueThumb
                .frame(width: 148, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 3) {
                    Text(venue.name)
                        .font(.appFootnoteBold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let cat = venue.category, !cat.isEmpty {
                        Text(cat)
                            .font(.appCaption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let year = venue.buildingYear {
                        Label("\(String(year)) building", systemImage: "building.columns")
                            .font(.appMonospacedCaption(size: 9, weight: .bold))
                            .foregroundStyle(AppColors.accent)
                            .lineLimit(1)
                            .padding(.top, 2)
                    } else {
                        Text("NEARBY")
                            .font(.appMonospacedCaption(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .frame(width: 148)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .onAppear {
            if let bin = venue.bin, let lat = venue.lat, let lng = venue.lng {
                BuildingImageProvider.shared.prime(bin: bin, name: venue.name, address: nil, borough: nil, lat: lat, lng: lng)
            }
        }
    }

    @ViewBuilder
    private var venueThumb: some View {
        if let photo = venue.photoUrl, let url = URL(string: photo) {
            CachedFirstAvailableImage(urls: [url], contentMode: .fill) { buildingBorrowThumb }
        } else {
            buildingBorrowThumb
        }
    }

    private var buildingBorrowThumb: some View {
        LookAroundThumb(bin: venue.bin ?? "", name: venue.name, address: nil, borough: nil, lat: venue.lat, lng: venue.lng) {
            VenueTilePlaceholder(venue: venue, glyphSize: 28)
        }
    }
}

// MARK: - Venue tile placeholder
//
// Shown when neither a venue photo nor a building Look Around is available.
// A designed, category-tinted tile (not the bare flat wine-glass) so a
// no-coverage venue reads as intentional. The free FSQ data carries no photos,
// so for many neighborhood bars this tile is the honest end state.

struct VenueTilePlaceholder: View {
    let venue: VenueHit
    var glyphSize: CGFloat = 22

    private var tint: Color { VenueCategory.color(for: venue.category) }
    private var glyph: String { VenueCategory.glyph(for: venue.category) }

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
/// string; no hardcoded venue list. Shared by row, card, and detail.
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

// MARK: - Search Result Card (DB building, optionally with POI match)

struct SearchResultCard: View {
    let building: Building
    let vm: ExploreViewModel
    let userPhotoUrl: String?
    let action: () -> Void

    private var score: Double { vm.matchScore(for: building) }
    private var color: Color { archetypeColor(for: building.primaryAesthetic ?? building.style) }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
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
                .frame(width: 148, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 3) {
                    if let poi = building.poiName {
                        Text(poi)
                            .font(.appFootnoteBold)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(building.displayName)
                            .font(.appCaption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(building.displayName)
                            .font(.appFootnoteBold)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let style = building.style ?? building.primaryAesthetic {
                            Text(style)
                                .font(.appCaption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    HStack(spacing: 4) {
                        Circle()
                            .fill(color)
                            .frame(width: 5, height: 5)
                        Text("\(Int(score * 100))% MATCH")
                            .font(.appMonospacedCaption(size: 9, weight: .bold))
                            .foregroundStyle(color)
                        if let center = vm.loadCenter {
                            let dist = CLLocation(latitude: building.latitude ?? 0, longitude: building.longitude ?? 0)
                                .distance(from: CLLocation(latitude: center.latitude, longitude: center.longitude))
                            Text("·").foregroundStyle(.tertiary)
                            Text(dist < 1000 ? String(format: "%.0fm", dist) : String(format: "%.1fkm", dist / 1000))
                                .font(.appMonospacedCaption(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .frame(width: 148)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .onAppear {
            if let lat = building.latitude, let lng = building.longitude {
                BuildingImageProvider.shared.prime(bin: building.bin, name: building.name, address: building.address, borough: building.borough, lat: lat, lng: lng, architect: building.architect)
            }
        }
    }
}

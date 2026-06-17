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
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.appCaptionSemi)
                    .foregroundStyle(AppColors.accent)
                Text("JINK AI")
                    .font(.appMicroBold)
                    .foregroundStyle(AppColors.accent)
                    .kerning(1.5)
                Spacer()
                if isStreaming {
                    ProgressView()
                        .scaleEffect(0.65)
                        .tint(.secondary)
                }
            }

            richText
                .foregroundStyle(.primary.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: AppColors.accent.opacity(0.08), radius: 8, y: 3)
    }
}

// MARK: - Results Carousel

struct ExploreSearchResultsView: View {
    let buildings: [Building]
    let vm: ExploreViewModel
    /// Pre-fetched user photos keyed by clean BIN — avoids N+1 Supabase queries.
    var photosByBin: [String: String] = [:]
    /// Move the map camera (and the parent's region mirror) to this coordinate.
    /// Replaces a raw region binding — the Map is now camera-driven, so writing
    /// region alone no longer moves it.
    let onRecenter: (CLLocationCoordinate2D) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                // Semantic venues lead — real places with building provenance.
                if buildings.isEmpty && !vm.venueHits.isEmpty {
                    ForEach(vm.venueHits) { venue in
                        VenueResultCard(venue: venue) {
                            if let c = venue.coordinate { onRecenter(c) }
                        }
                    }
                // Else if no building matches but Apple found POIs directly, show those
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

// MARK: - POI-only card (Apple Maps venue with no DB building match)

struct POIResultCard: View {
    let item: MKMapItem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                // Category icon stand-in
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
                    Text("NEARBY")
                        .font(.appMonospacedCaption(size: 9, weight: .bold))
                        .foregroundStyle(AppColors.accent)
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
                // Look Around at the venue's own coordinate (the storefront),
                // falling back to the host building's BIN imagery, then a
                // category glyph. VenueHit already carries lat/lng + host bin.
                LookAroundThumb(
                    bin: venue.bin ?? "",
                    name: venue.name,
                    address: nil,
                    borough: nil,
                    lat: venue.lat,
                    lng: venue.lng
                ) {
                    ZStack {
                        Color(.systemGray5)
                        Image(systemName: iconName)
                            .font(.system(size: 28))
                            .foregroundStyle(AppColors.accent.opacity(0.6))
                    }
                }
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
                    // Provenance — the differentiator. Only when the venue
                    // geo-joined to a curated building with a known year.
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
    }

    private var iconName: String {
        let c = (venue.category ?? "").lowercased()
        if c.contains("bar") || c.contains("speakeasy") || c.contains("lounge") || c.contains("wine") { return "wineglass" }
        if c.contains("coffee") || c.contains("café") || c.contains("cafe") { return "cup.and.saucer" }
        if c.contains("book") { return "books.vertical" }
        if c.contains("restaurant") || c.contains("food") { return "fork.knife" }
        if c.contains("club") || c.contains("music") { return "music.note" }
        return "mappin.and.ellipse"
    }
}

// MARK: - Search Result Card (DB building, optionally with POI match)

struct SearchResultCard: View {
    let building: Building
    let vm: ExploreViewModel
    /// Pre-fetched from batch query — nil if user hasn't scanned this building.
    let userPhotoUrl: String?
    let action: () -> Void

    private var score: Double { vm.matchScore(for: building) }
    private var color: Color { archetypeColor(for: building.primaryAesthetic ?? building.style) }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                // User photo first when we have one (it's specific to this
                // user's scan), then fall through to BuildingImageProvider
                // (Look Around → R2) via LookAroundThumb.
                let userUrl = userPhotoUrl.flatMap { URL(string: $0) }
                Group {
                    if let userUrl {
                        CachedFirstAvailableImage(urls: [userUrl], contentMode: .fill) {
                            LookAroundThumb(bin: building.bin, name: building.name, address: building.address, borough: building.borough, lat: building.latitude, lng: building.longitude)
                        }
                    } else {
                        LookAroundThumb(bin: building.bin, name: building.name, address: building.address, borough: building.borough, lat: building.latitude, lng: building.longitude)
                    }
                }
                .frame(width: 148, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 3) {
                    // POI: venue name is headline, building is context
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
    }
}

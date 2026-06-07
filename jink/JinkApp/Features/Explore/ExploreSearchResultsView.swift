import SwiftUI
import MapKit
import Supabase
import Auth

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
    @Binding var region: MKCoordinateRegion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                // If no building matches but Apple found POIs directly, show those
                if buildings.isEmpty && !vm.poiOnlyItems.isEmpty {
                    ForEach(vm.poiOnlyItems, id: \.self) { item in
                        POIResultCard(item: item) {
                            withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) {
                                region.center = item.placemark.coordinate
                                region.span = MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
                            }
                        }
                    }
                } else {
                    ForEach(buildings) { building in
                        SearchResultCard(building: building, vm: vm) {
                            if let lat = building.latitude, let lng = building.longitude {
                                withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) {
                                    region.center = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                                    region.span = MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
                                }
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

// MARK: - Search Result Card (DB building, optionally with POI match)

struct SearchResultCard: View {
    let building: Building
    let vm: ExploreViewModel
    let action: () -> Void

    @Environment(AppState.self) private var appState
    @State private var userPhotoUrl: String? = nil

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
                .task(id: building.bin) {
                    guard let userId = appState.currentUser?.id.uuidString else { return }
                    userPhotoUrl = await fetchUserPhotoUrl(userId: userId, bin: building.bin)
                }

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

    private func fetchUserPhotoUrl(userId: String, bin: String) async -> String? {
        struct ScanRow: Decodable {
            let userPhotoUrl: String?
            enum CodingKeys: String, CodingKey { case userPhotoUrl = "user_photo_url" }
        }
        let cleanBin = bin.replacingOccurrences(of: ".0", with: "")
        let rows: [ScanRow]? = try? await SupabaseService.shared.buildingsClient
            .from("scans")
            .select("user_photo_url")
            .eq("user_id", value: userId)
            .eq("confirmed_bin", value: cleanBin)
            .not("user_photo_url", operator: .is, value: "null")
            .order("created_at", ascending: false)
            .limit(1)
            .execute()
            .value
        let url = rows?.first?.userPhotoUrl
        return url?.contains("/scans/") == true ? nil : url
    }
}

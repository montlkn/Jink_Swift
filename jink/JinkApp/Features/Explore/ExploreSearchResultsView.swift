import SwiftUI
import MapKit
import Supabase
import Auth

struct ExploreSearchResultsView: View {
    let buildings: [Building]
    let vm: ExploreViewModel
    @Binding var region: MKCoordinateRegion
    
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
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
            .padding(.horizontal, 16)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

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
            HStack(spacing: 12) {
                // Thumbnail — cached for instant revisit, no scroll blanking
                let r2Pitch40 = URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(building.bin)/0deg_40pitch.jpg")
                let r2Flat   = URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(building.bin)/0deg_0pitch.jpg")
                let userUrl  = userPhotoUrl.flatMap { URL(string: $0) }
                let fallbackUrls = [r2Pitch40, r2Flat, userUrl].compactMap { $0 }

                CachedFirstAvailableImage(urls: fallbackUrls, contentMode: .fill) {
                    Rectangle().fill(Color(.systemGray6)).overlay(Image(systemName: "building.2").foregroundStyle(.secondary))
                }
                .frame(width: 50, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .task(id: building.bin) {
                    guard let userId = appState.currentUser?.id.uuidString else { return }
                    userPhotoUrl = await fetchUserPhotoUrl(userId: userId, bin: building.bin)
                }
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(building.name ?? building.address ?? "Building")
                        .font(.appFootnoteBold)
                        .lineLimit(1)
                        .foregroundStyle(.primary)

                    if let poi = building.poiName {
                        Text(poi)
                            .font(.appCaption2Semi)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 4) {
                        Text("\(Int(score * 100))% MATCH")
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .foregroundStyle(color)
                        
                        if let center = vm.loadCenter {
                            let bLoc = CLLocation(latitude: building.latitude ?? 0, longitude: building.longitude ?? 0)
                            let cLoc = CLLocation(latitude: center.latitude, longitude: center.longitude)
                            let dist = bLoc.distance(from: cLoc) / 1000.0
                            Text("•")
                                .font(.appCaption2)
                                .foregroundStyle(.tertiary)
                            Text(String(format: "%.1fkm", dist))
                                .font(.appMonospacedCaption(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 140, alignment: .leading)
            }
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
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

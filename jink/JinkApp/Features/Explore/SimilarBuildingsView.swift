import SwiftUI
import Supabase

@Observable
final class SimilarBuildingsViewModel {
    var buildings: [Building] = []
    var isLoading = false
    var errorMessage: String? = nil

    func loadSimilar(to building: Building) async {
        isLoading = true
        defer { isLoading = false }

        // Try RPC vector search across full DB if building has a profile
        if let profile = building.aestheticProfile {
            let vec = profile.all.map(\.score)
            let params: [String: AnyJSON] = [
                "query_vector": .array(vec.map { .double($0) }),
                "match_count": .integer(20),
                "exclude_bin": .string(building.bin)
            ]
            if let results: [Building] = try? await SupabaseService.shared.buildingsClient
                .rpc("match_buildings_by_aesthetic", params: params)
                .execute()
                .value,
               !results.isEmpty {
                buildings = results
                return
            }
        }

        // Fallback: category match + client-side cosine sort
        guard let aesthetic = building.primaryAesthetic else { return }
        do {
            let data = try await SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select("bin, building_name, address, primary_aesthetic, year_built, geocoded_lat, geocoded_lng, normalized_profile")
                .eq("primary_aesthetic", value: aesthetic)
                .neq("bin", value: building.bin)
                .limit(50)
                .execute()
            let candidates = try JSONDecoder().decode([Building].self, from: data.data)
                .filter { $0.name != nil && $0.name != "0" }
            if let sourceVec = building.aestheticProfile?.all.map(\.score) {
                buildings = candidates
                    .sorted { a, b in
                        cosineSimilarity(sourceVec, a.aestheticProfile?.all.map(\.score) ?? []) >
                        cosineSimilarity(sourceVec, b.aestheticProfile?.all.map(\.score) ?? [])
                    }
                    .prefix(20).map { $0 }
            } else {
                buildings = Array(candidates.prefix(20))
            }
        } catch {
            errorMessage = error.localizedDescription
            print("[SimilarBuildingsViewModel] Error: \(error)")
        }
    }

    private func cosineSimilarity(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        let dot = zip(a, b).reduce(0.0) { $0 + $1.0 * $1.1 }
        let magA = sqrt(a.reduce(0.0) { $0 + $1 * $1 })
        let magB = sqrt(b.reduce(0.0) { $0 + $1 * $1 })
        guard magA > 0, magB > 0 else { return 0 }
        return dot / (magA * magB)
    }
}

struct SimilarBuildingsView: View {
    let building: Building
    @State private var vm = SimilarBuildingsViewModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                Group {
                    if vm.isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let error = vm.errorMessage {
                        Text(error).foregroundStyle(.red)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if vm.buildings.isEmpty {
                        Text("No similar buildings found.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(vm.buildings) { building in
                            NavigationLink(destination: BuildingInfoView(
                                bin: building.bin,
                                name: building.name ?? "",
                                address: building.address ?? "",
                                latitude: building.latitude,
                                longitude: building.longitude
                            )) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(building.name ?? "Unclassified Structure")
                                        .font(.appHeadline)
                                    if let address = building.address {
                                        Text(address)
                                            .font(.appSubheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .listStyle(.plain)
                    }
                }
                .navigationBarHidden(true)
                .task {
                    await vm.loadSimilar(to: building)
                }

                // Pill header
                HStack {
                    Button(action: { dismiss() }) {
                        Image(systemName: "chevron.left")
                            .font(.appBodyBold)
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .accessibilityLabel("Back")

                    Spacer()

                    Text("SIMILAR STRUCTURES")
                        .font(.appMonospacedCaption(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                }
                .padding(.horizontal, 16)
                .padding(.top, (UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .first?.windows.first?.safeAreaInsets.top ?? 56) + 4)
            }
        }
    }
}
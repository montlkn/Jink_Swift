import SwiftUI

/// Maps a raw style string (e.g. "Romanesque Revival") to an archetype name,
/// mirroring the keyword logic in ExploreHelpers.archetypeColor(for:).
func styleToArchetype(_ style: String?) -> String? {
    let s = style?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    guard !s.isEmpty else { return nil }
    if s.contains("vernacular") || s.contains("local") || s.contains("rooted") || s.contains("colonial") || s.contains("revival") || s.contains("neighborhood") || s.contains("garden") { return "Vernacularist" }
    if s.contains("classic") || s.contains("renaissance") || s.contains("beaux") || s.contains("greek") { return "Classicist" }
    if s.contains("modern") || s.contains("international") { return "Modernist" }
    if s.contains("brutalist") || s.contains("minimal") { return "Austerist" }
    if s.contains("gothic") || s.contains("tudor") || s.contains("romantic") || s.contains("queen anne") { return "Romantic" }
    if s.contains("deco") || s.contains("nouveau") { return "Stylist" }
    if s.contains("industrial") || s.contains("factory") || s.contains("warehouse") { return "Industrialist" }
    return nil
}

/// Swatch + uppercase mono label, the same read used by BuildingInfoView's
/// "Reading" section. Selection is carried by weight and ink, not a pill.
struct ArchetypeSwatchLabel: View {
    let name: String
    let color: Color
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 5) {
            Rectangle()
                .fill(color)
                .frame(width: 8, height: 8)
                .opacity(isSelected ? 1 : 0.55)
            Text(name.uppercased())
                .font(.appMonospacedCaption(size: 10, weight: isSelected ? .bold : .regular))
                .tracking(0.8)
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
    }
}

/// Every building the user has scanned, as a pushed page.
struct ScansView: View {
    @Environment(BuildingCacheService.self) private var buildingCache
    @Environment(\.dismiss) private var dismiss
    @State private var selectedBuilding: ScannedBuilding? = nil
    @State private var selectedArchetype: String? = nil

    private var buildings: [ScannedBuilding] { buildingCache.scannedBuildings }

    /// Archetype names come from the canonical profile, never a hand-kept list.
    private var archetypeNames: [String] { AestheticProfile.default.all.map(\.name) }

    private var filtered: [ScannedBuilding] {
        guard let arch = selectedArchetype else { return buildings }
        return buildings.filter { styleToArchetype($0.style) == arch }
    }

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: "Buildings",
                    count: buildings.count,
                    backAction: { dismiss() }
                )

                if buildings.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "building.2")
                            .font(.appLargeTitle)
                            .foregroundStyle(.secondary)
                        Text("No scanned buildings yet")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        // Archetype filter — swatch + name, same read as a dossier.
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                Button {
                                    selectedArchetype = nil
                                } label: {
                                    ArchetypeSwatchLabel(
                                        name: "All",
                                        color: AppColors.ink.secondary,
                                        isSelected: selectedArchetype == nil
                                    )
                                }
                                .buttonStyle(.plain)

                                ForEach(archetypeNames, id: \.self) { arch in
                                    Button {
                                        selectedArchetype = selectedArchetype == arch ? nil : arch
                                    } label: {
                                        ArchetypeSwatchLabel(
                                            name: arch,
                                            color: AppColors.archetypeColor(for: arch),
                                            isSelected: selectedArchetype == arch
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                            .padding(.vertical, 10)
                        }

                        LazyVStack(spacing: 10) {
                            ForEach(filtered) { building in
                                Button {
                                    selectedBuilding = building
                                } label: {
                                    ScannedBuildingCard(building: building)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.top, 4)
                        .padding(.bottom, 12)
                    }
                }
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .sheet(item: $selectedBuilding) { building in
            BuildingInfoView(
                bin: building.bin,
                name: building.displayName,
                address: building.address ?? "",
                latitude: building.latitude,
                longitude: building.longitude,
                preloadedBuilding: BuildingCacheService.shared.cachedBuilding(for: building.bin)
            )
            .presentationDetents([.large])
        }
    }
}

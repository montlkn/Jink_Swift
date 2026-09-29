import SwiftUI

/// The archetype to show for a scanned building.
///
/// This reads `primary_aesthetic` — the value the pipeline already computed and
/// the one the building info sheet shows — so the two surfaces can't disagree.
///
/// It replaces a `styleToArchetype` keyword table that guessed from the style
/// string. Measured against the 35k corpus that guess was right 21.7% of the
/// time: 45% fell through to "unread" and 33% named the wrong archetype. One
/// token did most of the damage — `revival` was tested before everything else,
/// so "renaissance revival" (5,140 buildings, classicist) and "romanesque
/// revival" (2,093, romantic) both read as Vernacularist. The whole "not
/// determined" class (4,375) showed "unread" while the DB held a real value.
func scannedArchetype(_ building: ScannedBuilding) -> String? {
    guard let raw = building.primaryAesthetic?.trimmingCharacters(in: .whitespacesAndNewlines),
          !raw.isEmpty, raw != "0" else { return nil }
    // DB codes are snake_case (`pop_culturalist`); the palette and the filter
    // chips both speak display case ("Pop Culturalist").
    return raw.styleDisplayLabel()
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

    /// Another user's scans, already loaded. Nil shows your own.
    var profileBuildings: [ScannedBuilding]? = nil

    private var buildings: [ScannedBuilding] { profileBuildings ?? buildingCache.scannedBuildings }

    /// Archetype names come from the canonical profile, never a hand-kept list.
    private var archetypeNames: [String] { AestheticProfile.default.all.map(\.name) }

    private var filtered: [ScannedBuilding] {
        guard let arch = selectedArchetype else { return buildings }
        return buildings.filter { scannedArchetype($0) == arch }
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

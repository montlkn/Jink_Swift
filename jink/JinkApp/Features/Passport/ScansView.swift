import SwiftUI
import MapKit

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

    /// NYC BINs open with a borough digit (1 Manhattan ... 5 Staten Island),
    /// so the borough comes from the building's own id, not a lookup.
    static func borough(forBin bin: String) -> String {
        switch bin.first {
        case "1": return "Manhattan"
        case "2": return "Bronx"
        case "3": return "Brooklyn"
        case "4": return "Queens"
        case "5": return "Staten Island"
        default: return "Elsewhere"
        }
    }

    private var boroughGroups: [(name: String, buildings: [ScannedBuilding])] {
        Dictionary(grouping: filtered) { Self.borough(forBin: $0.bin) }
            .map { (name: $0.key, buildings: $0.value) }
            .sorted { $0.buildings.count > $1.buildings.count }
    }

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: "Collected",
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

                        // v1 redesign: the collection is a sticker book of
                        // cutouts, not a list of cards.
                        // Grouped by borough, biggest first, each with its count.
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(boroughGroups, id: \.name) { group in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("\(group.name.uppercased()) · \(group.buildings.count)")
                                        .font(.appMonospacedCaption(size: 10, weight: .black))
                                        .tracking(1.5)
                                        .foregroundStyle(.tertiary)
                                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                                        GridItem(.flexible(), spacing: 12),
                                                        GridItem(.flexible(), spacing: 12)],
                                              spacing: 14) {
                                        ForEach(group.buildings) { building in
                                            Button {
                                                selectedBuilding = building
                                            } label: {
                                                StickerTile(building: building)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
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


// MARK: - Sticker tile

/// One collected building as a sticker: the building lifted out of its photo
/// with a white die-cut edge. Falls back to the plain photo when subject
/// lifting finds no clean building, and to a glyph when there is no photo.
struct StickerTile: View {
    let building: ScannedBuilding

    @State private var cutout: UIImage? = nil
    @State private var photo: UIImage? = nil
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(AppColors.paper.card)
                if let cutout {
                    Image(uiImage: cutout)
                        .resizable()
                        .scaledToFit()
                        .padding(8)
                        // Stacked white shadows read as a die-cut sticker edge.
                        .shadow(color: .white, radius: 0.8)
                        .shadow(color: .white, radius: 0.8)
                        .shadow(color: .white, radius: 0.8)
                        .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 2)
                } else if let photo {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFill()
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .padding(6)
                } else {
                    Image(systemName: "building.2")
                        .font(.appTitle3)
                        .foregroundStyle(AppColors.ink.tertiary)
                        .opacity(loaded ? 1 : 0.4)
                }
            }
            .aspectRatio(0.8, contentMode: .fit)
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))

            Text(building.displayName)
                .font(.appMonospacedCaption(size: 10, weight: .medium))
                .foregroundStyle(AppColors.ink.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .task(id: building.bin) { await load() }
    }

    private func load() async {
        let result = await BuildingImageProvider.shared.image(
            for: building.bin,
            name: building.name,
            address: building.address,
            lat: building.latitude,
            lng: building.longitude,
            architect: building.architect,
            heroURL: building.heroImageUrl
        )
        var source: UIImage? = nil
        switch result {
        case .bytes(let image):
            source = image
        case .lookAround(let scene):
            source = try? await MKLookAroundSnapshotter(scene: scene, options: .init()).snapshot.image
        case .unavailable:
            source = nil
        }
        guard let source else { loaded = true; return }
        photo = source
        cutout = await CutoutService.shared.cutout(bin: building.bin, from: source)
        loaded = true
    }
}


// MARK: - Collected strip (Passport)

/// The Passport preview of the sticker book: a label row and the six most
/// recent cutouts. Hidden when nothing is collected yet.
struct CollectedStrip: View {
    let onAll: () -> Void
    private var buildingCache: BuildingCacheService { .shared }

    private var buildings: [ScannedBuilding] { buildingCache.scannedBuildings }

    var body: some View {
        if !buildings.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("COLLECTED · \(buildings.count)")
                        .font(.appMonospacedCaption(size: 10, weight: .black))
                        .tracking(1.5)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button(action: onAll) {
                        Text("ALL ›")
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(AppColors.accent)
                    }
                    .buttonStyle(.plain)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                    GridItem(.flexible(), spacing: 12),
                                    GridItem(.flexible(), spacing: 12)],
                          spacing: 14) {
                    ForEach(Array(buildings.prefix(6))) { building in
                        Button(action: onAll) { StickerTile(building: building) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal)
        }
    }
}

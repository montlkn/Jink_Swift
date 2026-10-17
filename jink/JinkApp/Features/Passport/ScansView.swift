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
    /// A tapped set narrows the grid to its stickers. Tap again to clear.
    @State private var selectedSet: CollectionStatsService.CollectionSet? = nil

    /// Another user's scans, already loaded. Nil shows your own.
    var profileBuildings: [ScannedBuilding]? = nil

    private var buildings: [ScannedBuilding] { profileBuildings ?? buildingCache.scannedBuildings }

    /// Archetype names come from the canonical profile, never a hand-kept list.
    private var archetypeNames: [String] { AestheticProfile.default.all.map(\.name) }

    private var filtered: [ScannedBuilding] {
        if let set = selectedSet {
            return buildings.filter { CollectionStatsService.shared.isMember($0, of: set) }
        }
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
            .sorted { ($0.buildings.count, $1.name) > ($1.buildings.count, $0.name) }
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

                        // Sets you've started: a historic district or an
                        // architect, with progress when the total is known.
                        let sets = CollectionStatsService.shared.sets(for: buildings)
                        if !sets.isEmpty, selectedArchetype == nil {
                            CollectionSetsSection(
                                sets: Array(sets.prefix(6)),
                                selectedId: selectedSet?.id,
                                onSelect: { set in
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        selectedSet = selectedSet?.id == set.id ? nil : set
                                    }
                                }
                            )
                                .padding(.horizontal)
                                .padding(.bottom, 8)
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
                                                StickerTile(building: building, isOwn: profileBuildings == nil)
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
        // Block-anomaly bands feed sticker rarity; collection stats feed
        // collector counts and sets. Batched, once per change in size.
        .task(id: buildings.count) {
            await AnomalyBandService.shared.load(bins: buildings.map(\.bin))
            await CollectionStatsService.shared.load(collected: buildings)
        }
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
    /// False on someone else's profile: "only you" would be about them.
    var isOwn: Bool = true

    private var rarity: StampRarity {
        StickerRarity.of(
            yearBuilt: building.yearBuilt,
            anomalyBand: AnomalyBandService.shared.rawBand(for: building.bin)
        )
    }

    @State private var cutout: UIImage? = nil
    @State private var photo: UIImage? = nil
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Rectangle()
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
                        .clipShape(Rectangle())
                        .padding(6)
                } else {
                    Image(systemName: "building.2")
                        .font(.appTitle3)
                        .foregroundStyle(AppColors.ink.tertiary)
                        .opacity(loaded ? 1 : 0.4)
                }
            }
            .aspectRatio(0.8, contentMode: .fit)
            .overlay(StickerFrame(rarity: rarity))
            .overlay(alignment: .topLeading) {
                if rarity != .common {
                    Text(rarity.displayName.uppercased())
                        .font(.appMonospacedCaption(size: 8, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(rarity == .legendary ? .white : AppColors.paper.card)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(rarity == .legendary ? AppColors.accent : AppColors.ink.primary, in: Rectangle())
                        .padding(5)
                }
            }

            Text(building.displayName)
                .font(.appMonospacedCaption(size: 10, weight: .medium))
                .foregroundStyle(AppColors.ink.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            // "ONLY 3 HAVE THIS": scarcity from real collectors, shown only
            // when it is actually scarce.
            if let n = CollectionStatsService.shared.collectors[CollectionStatsService.clean(building.bin)], n <= 10 {
                Text(n > 1 ? "ONLY \(n) HAVE THIS" : isOwn ? "ONLY YOU HAVE THIS" : "ONE OF A KIND")
                    .font(.appMonospacedCaption(size: 8, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(AppColors.accent)
                    .lineLimit(1)
            }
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
    /// Someone else's collection. Nil shows your own.
    var profileBuildings: [ScannedBuilding]? = nil
    private var buildingCache: BuildingCacheService { .shared }

    private var buildings: [ScannedBuilding] { profileBuildings ?? buildingCache.scannedBuildings }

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
                        Button(action: onAll) { StickerTile(building: building, isOwn: profileBuildings == nil) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal)
            .task(id: buildings.count) {
                await AnomalyBandService.shared.load(bins: buildings.prefix(6).map(\.bin))
            }
        }
    }
}


// MARK: - Sticker rarity

/// Rarity for a collected building: how unusual it is for its block plus
/// how old it is. Either alone is not enough. Old is not better by itself (a
/// row of 1890 brownstones is ordinary), and an odd building on a new block
/// is a find. Block anomaly is the same band that makes map pins pulse.
///
/// Points: anomaly high 2 / mid 1; built before 1850 2 / before 1900 1.
/// Total 4 legendary, 3 epic, 2 rare, else common.
enum StickerRarity {
    static func of(yearBuilt: String?, anomalyBand: String?) -> StampRarity {
        var points = 0
        switch anomalyBand {
        case "high": points += 2
        case "mid":  points += 1
        default: break
        }
        if let year = year(from: yearBuilt) {
            if year < 1850 { points += 2 } else if year < 1900 { points += 1 }
        }
        switch points {
        case 4...: return .legendary
        case 3:    return .epic
        case 2:    return .rare
        default:   return .common
        }
    }

    /// First plausible 4-digit year in the field ("1887", "c. 1887", "1887.0").
    static func year(from raw: String?) -> Int? {
        guard let raw,
              let r = raw.range(of: "1[5-9][0-9]{2}|20[0-9]{2}", options: .regularExpression),
              let y = Int(raw[r]), y > 1600 else { return nil }
        return y
    }
}

/// Hard-cornered sticker border. Heavier with rarity; legendary is orange.
struct StickerFrame: View {
    let rarity: StampRarity

    var body: some View {
        switch rarity {
        case .common:
            Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1)
        case .rare:
            Rectangle().stroke(AppColors.ink.primary, lineWidth: 1.5)
        case .epic:
            ZStack {
                Rectangle().stroke(AppColors.ink.primary, lineWidth: 1.5)
                Rectangle().stroke(AppColors.ink.primary, lineWidth: 1).padding(3)
            }
        case .legendary:
            ZStack {
                Rectangle().stroke(AppColors.accent, lineWidth: 2)
                Rectangle().stroke(AppColors.accent, lineWidth: 1).padding(3)
            }
        }
    }
}


// MARK: - Collection sets

/// Sets in progress, as hard-cornered rows with a bar when the total is known.
struct CollectionSetsSection: View {
    let sets: [CollectionStatsService.CollectionSet]
    var selectedId: String? = nil
    var onSelect: (CollectionStatsService.CollectionSet) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SETS")
                    .font(.appMonospacedCaption(size: 10, weight: .black))
                    .tracking(1.5)
                    .foregroundStyle(.tertiary)
                Spacer()
                if selectedId != nil {
                    Text("SHOWING ONE SET · TAP TO CLEAR")
                        .font(.appMonospacedCaption(size: 9, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(AppColors.accent)
                }
            }
            ForEach(sets) { set in
                let isOn = selectedId == set.id
                Button { onSelect(set) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(set.kind == .district ? "DISTRICT" : "ARCHITECT")
                                .font(.appMonospacedCaption(size: 8, weight: .medium))
                                .tracking(1)
                                .foregroundStyle(AppColors.ink.tertiary)
                            Text(CollectionStatsService.displayName(set.name))
                                .font(.appSubheadlineSemi)
                                .foregroundStyle(AppColors.ink.primary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(set.total.map { "\(set.collected) / \($0)" } ?? "\(set.collected)")
                            .font(.appMonospacedCaption(size: 12, weight: .bold))
                            .foregroundStyle(AppColors.ink.secondary)
                    }
                    if let total = set.total, total > 0 {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(AppColors.ink.hairline.opacity(0.4))
                                Rectangle().fill(AppColors.accent)
                                    .frame(width: geo.size.width * min(1, Double(set.collected) / Double(total)))
                            }
                        }
                        .frame(height: 4)
                    }
                }
                .padding(10)
                .background(AppColors.paper.card, in: Rectangle())
                .overlay(Rectangle().stroke(isOn ? AppColors.accent : AppColors.ink.hairline.opacity(0.45), lineWidth: isOn ? 2 : 1))
                .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

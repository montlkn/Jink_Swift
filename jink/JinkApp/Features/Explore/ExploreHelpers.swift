import SwiftUI
import MapKit

// MARK: - Triangle shape (shared by map pins)

struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.closeSubpath()
        }
    }
}

// MARK: - Archetype color helper

struct DiagonalHatchPattern: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let spacing: CGFloat = 6
        let offset = rect.height + rect.width
        
        for i in stride(from: 0, through: offset, by: spacing) {
            path.move(to: CGPoint(x: 0, y: i))
            path.addLine(to: CGPoint(x: i, y: 0))
        }
        return path
    }
}

func archetypeColor(for name: String?) -> Color {
    let lowerName = name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    if lowerName.isEmpty { return AppColors.accent }
    
    switch lowerName {
    case "classicist":      return AppColors.archetypes.classicist
    case "romantic":        return AppColors.archetypes.romantic
    case "stylist":         return AppColors.archetypes.stylist
    case "modernist":       return AppColors.archetypes.modernist
    case "industrialist":   return AppColors.archetypes.industrialist
    case "visionary":       return AppColors.archetypes.visionary
    case "pop culturalist": return AppColors.archetypes.popCulturalist
    case "vernacularist":   return AppColors.archetypes.vernacularist
    case "austerist":       return AppColors.archetypes.austerist
    default:
        // Priority 1: Vernacularist (Neighborly, Local, Colonial, Revival)
        if lowerName.contains("vernacular") || lowerName.contains("local") || lowerName.contains("rooted") || lowerName.contains("colonial") || lowerName.contains("revival") || lowerName.contains("neighborhood") || lowerName.contains("garden") {
            return AppColors.archetypes.vernacularist
        }
        // Priority 2: Classicist
        if lowerName.contains("classic") || lowerName.contains("renaissance") || lowerName.contains("beaux") || lowerName.contains("greek") {
            return AppColors.archetypes.classicist
        }
        // Priority 3: Modernist / Austerist
        if lowerName.contains("modern") || lowerName.contains("international") { return AppColors.archetypes.modernist }
        if lowerName.contains("brutalist") || lowerName.contains("austerist") || lowerName.contains("minimal") { return AppColors.archetypes.austerist }
        
        // Priority 4: Romantic
        if lowerName.contains("gothic") || lowerName.contains("tudor") || lowerName.contains("romantic") || lowerName.contains("queen anne") {
            return AppColors.archetypes.romantic
        }
        // Priority 5: Stylist
        if lowerName.contains("deco") || lowerName.contains("nouveau") || lowerName.contains("stylist") {
            return AppColors.archetypes.stylist
        }
        // Priority 6: Industrialist
        if lowerName.contains("industrial") || lowerName.contains("factory") || lowerName.contains("warehouse") {
            return AppColors.archetypes.industrialist
        }
        
        return AppColors.accent
    }
}

func canonicalArchetypeName(for name: String?) -> String {
    let lower = name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    switch lower {
    case "classicist":      return "Classicist"
    case "romantic":        return "Romantic"
    case "stylist":         return "Stylist"
    case "modernist":       return "Modernist"
    case "industrialist":   return "Industrialist"
    case "visionary":       return "Visionary"
    case "pop culturalist": return "Pop Culturalist"
    case "vernacularist":   return "Vernacularist"
    case "austerist":       return "Austerist"
    default:
        if lower.contains("vernacular") || lower.contains("colonial") || lower.contains("revival") || lower.contains("garden") { return "Vernacularist" }
        if lower.contains("classic") || lower.contains("renaissance") || lower.contains("beaux") || lower.contains("greek") { return "Classicist" }
        if lower.contains("modern") || lower.contains("international") { return "Modernist" }
        if lower.contains("brutalist") || lower.contains("minimal") { return "Austerist" }
        if lower.contains("gothic") || lower.contains("tudor") || lower.contains("romantic") { return "Romantic" }
        if lower.contains("deco") || lower.contains("nouveau") { return "Stylist" }
        if lower.contains("industrial") || lower.contains("warehouse") { return "Industrialist" }
        return name?.capitalized ?? "Unknown"
    }
}

// MARK: - MapItem

enum MapItem: Identifiable {
    case single(Building)
    case cluster(count: Int, coordinate: CLLocationCoordinate2D, dominantAesthetic: String?)

    var id: String {
        switch self {
        case .single(let b):
            return "s_\(b.bin)"
        case .cluster(let n, let c, _):
            return "c_\(n)_\(String(format: "%.4f", c.latitude))_\(String(format: "%.4f", c.longitude))"
        }
    }

    var coordinate: CLLocationCoordinate2D {
        switch self {
        case .single(let b):
            return CLLocationCoordinate2D(latitude: b.latitude ?? 0, longitude: b.longitude ?? 0)
        case .cluster(_, let c, _):
            return c
        }
    }
}

// MARK: - Clustering

/// Snap a continuous zoom span to a discrete bucket so the cluster grid only
/// changes when the user crosses a real zoom threshold — not on every camera
/// frame. Without this, panning at a borderline zoom causes clusters to
/// constantly reshuffle as `cellSize` drifts continuously.
nonisolated func clusterZoomBucket(_ latitudeDelta: Double) -> Double {
    let base = 0.001
    let raw = max(latitudeDelta / base, 1.0)
    let bucket = pow(2.0, (log2(raw)).rounded(.down))
    return bucket * base
}

/// Result of the clustering pass. `items` is what to render on the map.
/// `demotedPickBins` is the set of pick BINs that lost the dominant-in-cell
/// contest at city zoom and should render as small dots instead of labeled
/// pills.
/// `labeledBins` is consulted at block zoom: it caps captions to ~3 per ~80m
/// cell so the tactical-register screen doesn't become a wall of overlapping
/// text. BINs not in this set still render their tier visual but skip the
/// caption. (At city zoom the set is empty — every pick renders with its
/// pill label as before.)
struct MapItemsResult: Sendable {
    let items: [MapItem]
    let demotedPickBins: Set<String>
    let labeledBins: Set<String>
}

/// Per-cell dominant-pick clustering.
///
/// At city zoom (`registerStrength > 0.2`), the editorial framing is: at most
/// ONE labeled pick per ~500m neighborhood. Other picks in the cell render as
/// dots so the user can still see them and tap through, but only the headliner
/// gets the pill. Ghosts and defaults always render as dots, and at city zoom
/// only one default per cell survives (so empty-cell defaults don't crowd).
///
/// At block zoom (`registerStrength < 0.2`), bypass the demote step — everything
/// renders at full visual weight. Block zoom is the tactical archive; pill
/// collision becomes a non-issue because the user can read individual
/// buildings.
///
/// `orderedPicks` must be sorted by jink_score DESC — the first pick in a cell
/// wins. `ghostBins` and (implicitly) the rest of `buildings` are dots.
nonisolated func computeMapItems(
    buildings: [Building],
    span: MKCoordinateSpan,
    orderedPicks: [String] = [],
    ghostBins: Set<String> = []
) -> MapItemsResult {
    // Cell size: aim for ~500m at city zoom, shrinks at block zoom so the
    // per-cell dominant rule effectively turns off at high zoom.
    // ~350m cells at city zoom (was 500m) so more neighborhood headliners
    // surface as the user pans — the felt sparseness came partly from a cell
    // grid coarse enough to hide adjacent landmarks under one pill.
    let cellSize = clusterZoomBucket(span.latitudeDelta) / 5.5
    guard cellSize > 0 else {
        return MapItemsResult(items: buildings.map { .single($0) }, demotedPickBins: [], labeledBins: [])
    }

    // Decide register mode (city vs block) the same way registerStrength does
    // in MapView, but as a hard threshold: at block zoom we skip the demote
    // pass so every annotation renders at full weight.
    let isBlockZoom = span.latitudeDelta <= 0.005

    let pickRank: [String: Int] = Dictionary(uniqueKeysWithValues:
        orderedPicks.enumerated().map { ($0.element, $0.offset) })
    let pickBins = Set(orderedPicks)

    // Bucket every building into a cell so we can pick a per-cell headliner.
    var cells: [CellKey: [Building]] = [:]
    for b in buildings {
        guard let lat = b.latitude, let lng = b.longitude else { continue }
        let key = CellKey(row: Int(floor(lat / cellSize)), col: Int(floor(lng / cellSize)))
        cells[key, default: []].append(b)
    }

    var items: [MapItem] = []
    var demoted: Set<String> = []
    var labeled: Set<String> = []

    // At city zoom the default-landmark tier is background texture, not content
    // — it's tappable only at block zoom. Cap defaults per cell so a pathologically
    // dense cell can't emit hundreds of annotations; picks and ghosts are never
    // capped. NOTE: the pan lag we chased was a per-frame render feedback loop
    // (region state driving the Map), not raw annotation count — so this cap is
    // generous and exists only to bound the extremes. ~350m cell × 14 reads as a
    // full neighborhood without flooding.
    let maxDefaultsPerCell = 40

    // Block-zoom label budget: run a finer ~80m grid and let at most N picks
    // (then demoted picks) carry a caption per cell. Ghosts and defaults
    // never caption at block zoom — their identity comes from the tap. This
    // caps the ~150–400 marks-per-viewport problem to ~30–60 labels max
    // without hiding any annotation.
    if isBlockZoom {
        let labelCellSize = cellSize / 6.0  // ≈ 80m given 500m city cell
        let maxLabelsPerCell = 3
        var labelCells: [CellKey: [Building]] = [:]
        for b in buildings {
            guard let lat = b.latitude, let lng = b.longitude else { continue }
            let key = CellKey(row: Int(floor(lat / labelCellSize)), col: Int(floor(lng / labelCellSize)))
            labelCells[key, default: []].append(b)
        }
        for group in labelCells.values {
            // Priority: picks (by jink_score rank) first, then unranked picks,
            // then everything else stays uncaptioned. Demoted-pick logic only
            // applies at city zoom, so at block zoom every pick is equally
            // eligible to caption.
            let sorted = group.sorted { lhs, rhs in
                let lp = pickBins.contains(lhs.bin)
                let rp = pickBins.contains(rhs.bin)
                if lp != rp { return lp }  // picks first
                return (pickRank[lhs.bin] ?? .max) < (pickRank[rhs.bin] ?? .max)
            }
            for b in sorted.prefix(maxLabelsPerCell) where pickBins.contains(b.bin) {
                labeled.insert(b.bin)
            }
        }
        // Render picks + ghosts always; cap defaults per ~80m label cell so a
        // wide fetch radius can't flood the tactical view with annotations.
        let maxDefaultsPerLabelCell = 40
        for group in labelCells.values {
            for b in group where pickBins.contains(b.bin) || ghostBins.contains(b.bin) {
                items.append(.single(b))
            }
            var budget = maxDefaultsPerLabelCell
            for b in group where !pickBins.contains(b.bin) && !ghostBins.contains(b.bin) {
                guard budget > 0 else { break }
                items.append(.single(b)); budget -= 1
            }
        }
        return MapItemsResult(items: items, demotedPickBins: demoted, labeledBins: labeled)
    }

    // City zoom: per-cell dominant pick. Sort each cell's picks by their
    // global jink_score rank; the first is the headliner, the rest get
    // demoted to dot-style. Non-pick buildings in a cell that contains a
    // pick get rendered as dots. Cells with no pick get their highest-
    // priority building rendered as a single — ghost beats default.
    for group in cells.values {
        let picksInCell = group
            .filter { pickBins.contains($0.bin) }
            .sorted { (pickRank[$0.bin] ?? .max) < (pickRank[$1.bin] ?? .max) }

        if !picksInCell.isEmpty {
            // Up to THREE labeled picks per ~350m cell. Manhattan grid density
            // means a tighter cap was hiding obvious headliners (Grand Central
            // + Chrysler, Morgan Library + Empire State, etc.) under a single
            // pill. Three labels in the now-smaller cell reads as editorial
            // density, not noise.
            let headliners = picksInCell.prefix(3)
            for h in headliners { items.append(.single(h)) }
            // Remaining picks in the cell render as dots; mark them demoted.
            for p in picksInCell.dropFirst(3) {
                items.append(.single(p))
                demoted.insert(p.bin)
            }
            // Ghosts always render; defaults are capped (background texture).
            for b in group where ghostBins.contains(b.bin) {
                items.append(.single(b))
            }
            var defaultBudget = maxDefaultsPerCell
            for b in group where !pickBins.contains(b.bin) && !ghostBins.contains(b.bin) {
                guard defaultBudget > 0 else { break }
                items.append(.single(b)); defaultBudget -= 1
            }
            continue
        }

        // No pick in cell — let ghosts (if any) render, then capped defaults.
        let ghostsInCell = group.filter { ghostBins.contains($0.bin) }
        if !ghostsInCell.isEmpty {
            for b in ghostsInCell { items.append(.single(b)) }
            // Defaults in a cell that has ghosts: keep some texture, capped.
            var defaultBudget = maxDefaultsPerCell
            for b in group where !ghostBins.contains(b.bin) && !pickBins.contains(b.bin) {
                guard defaultBudget > 0 else { break }
                items.append(.single(b)); defaultBudget -= 1
            }
            continue
        }

        // Only defaults in this cell. Render up to the per-cell cap.
        for b in group.prefix(maxDefaultsPerCell) { items.append(.single(b)) }
    }

    return MapItemsResult(items: items, demotedPickBins: demoted, labeledBins: labeled)
}

private struct CellKey: Hashable, Sendable {
    let row: Int; let col: Int
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(row); hasher.combine(col) }
    nonisolated static func == (lhs: CellKey, rhs: CellKey) -> Bool { lhs.row == rhs.row && lhs.col == rhs.col }
}

// MARK: - Complex dedup
//
// Many NYC architectural complexes (Phipps Garden Apartments, Sunnyside
// Gardens, Stuyvesant Town, Knickerbocker Village, etc.) share a single
// `building_name` across dozens of BINs, one per address. Without dedup
// the map stacks 8–30 identical labelled pills directly on top of each
// other. This pass collapses any group of buildings that share the same
// normalized displayName and sit within ~25m of each other into a single
// representative — picked by tier priority (pick > ghost > other), then
// canon rank.

private struct ComplexCluster {
    let key: String
    var members: [Building] = []
}

nonisolated func dedupComplexes(
    _ buildings: [Building],
    pickBins: Set<String>,
    ghostBins: Set<String>,
    pickRank: [String: Int],
    wishlistBins: Set<String> = []
) -> [Building] {
    // Cluster size: ~25m. Lat 0.00023 deg ≈ 25m; we use a coarser grid that
    // catches near-neighbors without merging across-the-street pairs.
    let cellDeg: Double = 0.0003
    var clusters: [String: ComplexCluster] = [:]

    for b in buildings {
        guard let lat = b.latitude, let lng = b.longitude else { continue }
        let displayName = (b.name?.trimmingCharacters(in: .whitespaces).lowercased()) ?? ""
        // Only collapse rows that carry a non-empty name — unnamed BINs would
        // all share the empty-string key and incorrectly merge.
        guard !displayName.isEmpty, displayName != "0", displayName != "building" else {
            continue
        }
        let row = Int(floor(lat / cellDeg))
        let col = Int(floor(lng / cellDeg))
        let key = "\(displayName)|\(row)|\(col)"
        clusters[key, default: ComplexCluster(key: key)].members.append(b)
    }

    // Build the survivor set. Named rows that got clustered keep one
    // representative each (the highest-priority object); unnamed rows and
    // wishlist-protected rows pass through from the original array.
    var representativeByBin: [String: Building] = [:]
    for cluster in clusters.values {
        let best = cluster.members.max { lhs, rhs in
            tierPriority(lhs, pickBins: pickBins, ghostBins: ghostBins, pickRank: pickRank)
                < tierPriority(rhs, pickBins: pickBins, ghostBins: ghostBins, pickRank: pickRank)
        }
        if let best { representativeByBin[best.bin] = best }
    }

    // Pass through unnamed/wishlist-protected buildings from the original array;
    // for clustered named buildings, emit the representative object (not any
    // same-bin duplicate) so the richer Building (with BBL/name/bbl) wins.
    var seen = Set<String>()
    var result: [Building] = []
    for b in buildings {
        guard b.latitude != nil, b.longitude != nil else { continue }
        if wishlistBins.contains(b.bin) {
            if seen.insert(b.bin).inserted { result.append(b) }
            continue
        }
        let displayName = (b.name?.trimmingCharacters(in: .whitespaces).lowercased()) ?? ""
        if displayName.isEmpty || displayName == "0" || displayName == "building" {
            result.append(b)
            continue
        }
        if let rep = representativeByBin[b.bin] {
            if seen.insert(b.bin).inserted { result.append(rep) }
        }
    }
    return result
}

// Higher = better representative for the cluster.
private nonisolated func tierPriority(
    _ b: Building,
    pickBins: Set<String>,
    ghostBins: Set<String>,
    pickRank: [String: Int]
) -> Int {
    if pickBins.contains(b.bin) {
        // Picks: 10000 - rank, so the highest-jink-score pick wins.
        return 10_000 - (pickRank[b.bin] ?? 9999)
    }
    if ghostBins.contains(b.bin) { return 100 }
    return 0
}

// MARK: - LoreMapItem

enum LoreMapItem: Identifiable {
    case single(LoreEvent)
    case cluster(count: Int, coordinate: CLLocationCoordinate2D, dominantCategory: LoreEvent.Category?)

    var id: String {
        switch self {
        case .single(let e):
            return "ls_\(e.id)"
        case .cluster(let n, let c, _):
            return "lc_\(n)_\(String(format: "%.4f", c.latitude))_\(String(format: "%.4f", c.longitude))"
        }
    }

    var coordinate: CLLocationCoordinate2D {
        switch self {
        case .single(let e): return CLLocationCoordinate2D(latitude: e.lat, longitude: e.lng)
        case .cluster(_, let c, _): return c
        }
    }
}

nonisolated func computeLoreMapItems(events: [LoreEvent], span: MKCoordinateSpan) -> [LoreMapItem] {
    let cellSize = clusterZoomBucket(span.latitudeDelta) / 12.0
    guard cellSize > 0 else { return events.map { .single($0) } }

    var cells: [CellKey: [LoreEvent]] = [:]
    for e in events {
        let key = CellKey(row: Int(floor(e.lat / cellSize)), col: Int(floor(e.lng / cellSize)))
        cells[key, default: []].append(e)
    }

    return cells.values.flatMap { group -> [LoreMapItem] in
        if group.count == 1 { return [.single(group[0])] }
        let lat = group.map { $0.lat }.reduce(0, +) / Double(group.count)
        let lng = group.map { $0.lng }.reduce(0, +) / Double(group.count)
        let counts = group.map { $0.category }.reduce(into: [LoreEvent.Category: Int]()) { $0[$1, default: 0] += 1 }
        return [.cluster(count: group.count,
                         coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                         dominantCategory: counts.max(by: { $0.value < $1.value })?.key)]
    }
}

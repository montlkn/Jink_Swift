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

// MARK: - Map label shortening

/// Strip a name down to what a map pill should show.
///
/// Deliberately holds NO vocabulary — no list of words to abbreviate, no
/// curated set of suffixes to drop. An earlier version carried one ("Building",
/// "of New York", "Avenue" → "Ave"); measured against the scored buildings it
/// rescued 73 names out of 3,914 that would otherwise have been too long, which
/// is not worth a hand-maintained table of English and NYC vocabulary sitting
/// in the render path. Fitting is handled by measurement instead: the label
/// scales down to fit (`BuildingCallout.labelMinScale`), and a name that still
/// doesn't fit is dropped rather than truncated.
///
/// What remains is structural, not editorial: a trailing parenthetical is
/// punctuation, and it means the same thing in every name that has one.
///
/// Never returns empty — if the rule fires, the original comes back.
nonisolated func shortMapLabel(_ name: String) -> String {
    let s = name.trimmingCharacters(in: .whitespaces)
    guard !s.isEmpty else { return name }

    // Trailing parenthetical disambiguator — "Metropolitan Opera House (39th
    // Street)". Wikipedia-sourced titles carry these to separate same-named
    // articles; on a pin, the pin's own location already does that job.
    guard s.hasSuffix(")"), let open = s.lastIndex(of: "(") else { return s }
    let trimmed = String(s[s.startIndex..<open]).trimmingCharacters(in: .whitespaces)
    return trimmed.count >= 3 ? trimmed : s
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

    // Per-cell cap on default-landmark dots at city zoom. Picks/demoted/ghosts
    // are never capped (editorial signal); this bounds the ambient-texture tier
    // so the city-zoom map reads as a SPARSE colored-dot scatter behind the
    // pills — not a wall of dots. Kept low so the annotation count stays small
    // and stable (no churn) for a high-end feel.
    let maxDefaultsPerCell = 5
    // Ghosts are editorial but not unlimited — a dense cell could otherwise
    // contribute a dozen, which is how the "wall of dots" reappears from a tier
    // that was exempted from every cap.
    let maxGhostsPerCell = 3

    // Block-zoom label budget: run a finer ~80m grid and let at most N picks
    // (then demoted picks) carry a caption per cell. Ghosts and defaults
    // never caption at block zoom — their identity comes from the tap. This
    // caps the ~150–400 marks-per-viewport problem to ~30–60 labels max
    // without hiding any annotation.
    if isBlockZoom {
        let labelCellSize = cellSize / 6.0  // ≈ 80m given 500m city cell
        let maxLabelsPerCell = 3
        /// Ambient dots per ~80m cell at block zoom. Editorial tiers are exempt.
        let maxAmbientPerLabelCell = 4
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
                let lr = pickRank[lhs.bin] ?? .max
                let rr = pickRank[rhs.bin] ?? .max
                if lr != rr { return lr < rr }
                // Total order. Without this, equal-rank buildings tie and the
                // sort falls back on arrival order, so which of them earns the
                // caption changed between identical recomputes.
                return lhs.bin < rhs.bin
            }
            for b in sorted.prefix(maxLabelsPerCell) where pickBins.contains(b.bin) {
                labeled.insert(b.bin)
            }
        }
        // Editorial tiers always emit. The ambient tier is capped on the same
        // ~80m grid the captions use: "CALayer dots are cheap" was true about
        // rendering cost and false about legibility — an uncapped block in
        // Midtown emitted every fetched building and read as a wall.
        var blockAmbientBudget: [CellKey: Int] = [:]
        for b in buildings {
            let isEditorial = pickBins.contains(b.bin) || ghostBins.contains(b.bin)
            if isEditorial {
                items.append(.single(b))
                continue
            }
            guard let lat = b.latitude, let lng = b.longitude else { continue }
            let key = CellKey(row: Int(floor(lat / labelCellSize)), col: Int(floor(lng / labelCellSize)))
            let used = blockAmbientBudget[key] ?? 0
            guard used < maxAmbientPerLabelCell else { continue }
            blockAmbientBudget[key] = used + 1
            items.append(.single(b))
        }
        return MapItemsResult(items: items, demotedPickBins: demoted, labeledBins: labeled)
    }

    // City zoom: per-cell dominant pick. Sort each cell's picks by their
    // global jink_score rank; the first is the headliner, the rest get
    // demoted to dot-style. Non-pick buildings in a cell that contains a
    // pick get rendered as dots. Cells with no pick get their highest-
    // priority building rendered as a single — ghost beats default.
    // Iterate cells in a fixed order. `cells` is a Dictionary, so `.values` is
    // hash-ordered; that leaked into `items` order, and from there into
    // `deriveLegendEntries` and the pin-set impression log, both of which then
    // drifted between identical recomputes.
    for key in cells.keys.sorted(by: { ($0.row, $0.col) < ($1.row, $1.col) }) {
        let group = cells[key] ?? []
        let picksInCell = group
            .filter { pickBins.contains($0.bin) }
            .sorted { (pickRank[$0.bin] ?? .max) < (pickRank[$1.bin] ?? .max) }

        // Editorial tiers emit as their own `.single` — picks and demoted picks
        // must never vanish. Picks, demoted picks and ghosts render at
        // `.required` in the renderer so MapKit cannot cull them.
        //
        // Default-landmark dots are ambient texture: capped per cell here AND
        // rendered at `.defaultLow` so MapKit culls whatever still collides.
        // This comment used to claim the renderer "hands the survivors to
        // MapKit-native clustering" — it never did. Every annotation view set
        // `clusteringIdentifier = nil`, so nothing clustered, and the cap below
        // was sized for a clusterer that does not run. That mistaken assumption
        // is why the map was oversaturated.
        if !picksInCell.isEmpty {
            // Headliner pills per ~350m cell — the highest jink-score picks
            // win, the rest demote to dots (and return as full pills at block
            // zoom). Two per cell is right in the mid range, but at wide city
            // zoom the cells are small on screen and two-per-cell filled the
            // viewport with a dozen overlapping pills. Scale the budget with the
            // span so the map thins out as you pull back.
            let headlinerBudget = span.latitudeDelta > 0.010 ? 1 : 2
            for h in picksInCell.prefix(headlinerBudget) { items.append(.single(h)) }
            for p in picksInCell.dropFirst(headlinerBudget) {
                items.append(.single(p))
                demoted.insert(p.bin)
            }
        }
        // Ghosts are editorial signal, but "always emit" was unbounded: a dense
        // cell could contribute a dozen. Capped and deterministically ordered
        // for the same reason the ambient tier is.
        let ghostsInCell = group
            .filter { ghostBins.contains($0.bin) }
            .sorted { lhs, rhs in
                let lm = ambientMerit(lhs), rm = ambientMerit(rhs)
                if lm != rm { return lm > rm }
                return lhs.bin < rhs.bin
            }
        for b in ghostsInCell.prefix(maxGhostsPerCell) { items.append(.single(b)) }
        // Defaults: cap per cell so a dense block can't emit dozens.
        //
        // This used to take the first N in arrival order, which was Dictionary
        // order all the way up from GPSGridCacheService — so the same cell kept
        // a different five buildings on each load. Sorting first makes the
        // survivors a deterministic function of the data: canon rank, then a
        // merit proxy derived from the row itself, then BIN as a total order.
        //
        // BIN, never `hashValue`: Swift seeds its hasher per process, so a hash
        // tiebreak is stable within a session and different across launches —
        // the same bug wearing a disguise.
        let ambient = group
            .filter { !pickBins.contains($0.bin) && !ghostBins.contains($0.bin) }
            .sorted { lhs, rhs in
                let lr = pickRank[lhs.bin] ?? .max
                let rr = pickRank[rhs.bin] ?? .max
                if lr != rr { return lr < rr }
                let lm = ambientMerit(lhs), rm = ambientMerit(rhs)
                if lm != rm { return lm > rm }
                return lhs.bin < rhs.bin
            }
        for b in ambient.prefix(maxDefaultsPerCell) { items.append(.single(b)) }
    }

    return MapItemsResult(items: items, demotedPickBins: demoted, labeledBins: labeled)
}

/// Ambient-tier ranking proxy, derived entirely from the row — no curated list,
/// no hardcoded names. Used only to decide which default dots survive a
/// per-cell cap, so it needs to be stable and roughly meritocratic, not
/// precise. Deliberately NOT the real ranking: that lives server-side and is
/// never shipped to the client.
private func ambientMerit(_ b: Building) -> Int {
    var score = 0
    if let l = b.landmark, !l.isEmpty, l != "0" { score += 4 }
    if let d = b.description, !d.isEmpty { score += 2 }
    if let h = b.heroImageUrl, !h.isEmpty { score += 1 }
    if let n = b.name, !n.isEmpty, n != "0" { score += 1 }
    return score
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

// MARK: - Lens lore picks
//
// Cross-layer picks: in lens mode (archive + lore layers off) Kit promotes a
// handful of strong lore entries to pick status alongside the building canon.
// No server-side lore scoring exists yet, so this is a client heuristic over
// row data the user can verify: media richness, summary depth, and the
// forgotten-city statuses (demolished/unbuilt/transformed) that are Jink's
// differentiated stock. Spatial spread is enforced so lore picks scatter
// across the viewport instead of stacking on one block, and never crowd a
// building pick pill's cell.

nonisolated func selectLensLorePicks(
    events: [LoreEvent],
    buildingPickCoords: [CLLocationCoordinate2D],
    limit: Int = 5
) -> [LoreEvent] {
    guard !events.isEmpty, limit > 0 else { return [] }

    // Day-seeded jitter: the ranking reshuffles daily (stable within a day —
    // djb2, NOT hashValue, which is randomized per process) so opening the
    // app each morning surfaces a slightly different set of stories from the
    // same pool. Weight is a tiebreaker among strong entries, not enough to
    // promote weak ones past the quality floor.
    let daySeed: UInt64 = {
        var h: UInt64 = 5381
        for b in ISO8601DateFormatter.string(
            from: Date(), timeZone: .current, formatOptions: [.withFullDate]
        ).utf8 { h = h &* 33 &+ UInt64(b) }
        return h
    }()
    func dayJitter(_ id: String) -> Double {
        var h = daySeed
        for b in id.utf8 { h = h &* 33 &+ UInt64(b) }
        return Double(h % 1000) / 1000.0 * 1.5
    }

    func score(_ e: LoreEvent) -> Double {
        var s = 0.0
        if e.imageUrl != nil { s += 2.0 }
        s += Double(min(e.media.count, 3))             // richer entries win
        if e.summary.count > 200 { s += 1.0 }
        if e.status.isGhost { s += 1.5 }               // the forgotten city
        if e.year != nil { s += 0.5 }                  // dated = better grounded
        return s
    }

    // ~300m minimum separation between lore picks, and from building pills.
    let minSepDeg = 0.0027
    func tooClose(_ e: LoreEvent, to coords: [CLLocationCoordinate2D]) -> Bool {
        coords.contains {
            abs($0.latitude - e.lat) < minSepDeg && abs($0.longitude - e.lng) < minSepDeg
        }
    }

    var picked: [LoreEvent] = []
    var occupied = buildingPickCoords
    for e in events.sorted(by: { score($0) + dayJitter($0.id) > score($1) + dayJitter($1.id) }) {
        guard picked.count < limit else { break }
        // Quality floor on the RAW score — jitter reshuffles order, so a
        // weak entry can appear mid-list; skip it rather than stopping.
        guard score(e) >= 2.0 else { continue }
        guard !tooClose(e, to: occupied) else { continue }
        picked.append(e)
        occupied.append(e.coordinate)
    }
    return picked
}

// MARK: - LoreMapItem

enum LoreMapItem: Identifiable {
    case single(LoreEvent)
    case cluster(count: Int, coordinate: CLLocationCoordinate2D, dominantCategory: LoreEvent.Category?, cellKey: String)
    /// Multiple events at the SAME physical location (within STACK_MAX_SPREAD_M).
    /// Renders as a single pin with a count badge and opens an expandable list
    /// on tap — different from `.cluster`, which is a zoom-level grouping that
    /// resolves when the user zooms in.
    case stack(events: [LoreEvent], coordinate: CLLocationCoordinate2D, stackKey: String)

    var id: String {
        switch self {
        case .single(let e):
            return "ls_\(e.id)"
        case .cluster(_, _, _, let cellKey):
            // Stable on the cell grid — does NOT drift with the centroid
            // of group members. Without this, cluster IDs changed every pan
            // as edge events joined/left, causing remove/add flicker.
            return "lc_\(cellKey)"
        case .stack(_, _, let stackKey):
            return "lstk_\(stackKey)"
        }
    }

    var coordinate: CLLocationCoordinate2D {
        switch self {
        case .single(let e): return CLLocationCoordinate2D(latitude: e.lat, longitude: e.lng)
        case .cluster(_, let c, _, _): return c
        case .stack(_, let c, _): return c
        }
    }
}

/// Grid used for stack IDENTITY only, not for membership. ~55m at NYC latitude.
private let STACK_GRID_DEG: Double = 0.0005

nonisolated func computeLoreMapItems(events: [LoreEvent], span: MKCoordinateSpan) -> [LoreMapItem] {
    // ── Pass 1: stack genuinely co-located events ────────────────────────
    // Co-location is *zoom-independent* — Hotel Chelsea has 50+ notable
    // residents whether you're zoomed to the city or the building. We
    // collapse them into a single .stack pin that opens an expandable list.
    //
    // Membership is by DISTANCE, not by grid cell. A grid snap got this wrong
    // in both directions: two events 10m apart either side of a cell boundary
    // did not stack, while two events ~78m apart inside one cell did. The cell
    // was also ~55m north-south but only ~42m east-west, so the threshold
    // depended on which way the addresses happened to run.
    //
    // Radius comes from LoreProximity.coincidentMeters, the same calibrated
    // number the "right here" phrasing and the lore_context_at RPC use, so the
    // three cannot drift apart again.
    let sortedEvents = events.sorted { $0.id < $1.id }   // deterministic anchors
    var groups: [[LoreEvent]] = []
    var anchors: [CLLocationCoordinate2D] = []
    for e in sortedEvents {
        var placed = false
        for (i, anchor) in anchors.enumerated() {
            let dLat = (e.lat - anchor.latitude) * 111_320
            let dLng = (e.lng - anchor.longitude) * 111_320 * cos(anchor.latitude * .pi / 180)
            if (dLat * dLat + dLng * dLng).squareRoot() <= LoreProximity.coincidentMeters {
                groups[i].append(e)
                placed = true
                break
            }
        }
        if !placed {
            groups.append([e])
            anchors.append(e.coordinate)
        }
    }

    // Singles after stacking — these proceed to the zoom-level cluster pass.
    var stackedItems: [LoreMapItem] = []
    var unstackedSingles: [LoreEvent] = []
    for (i, group) in groups.enumerated() {
        if group.count == 1 {
            unstackedSingles.append(group[0])
        } else {
            let lat = group.map { $0.lat }.reduce(0, +) / Double(group.count)
            let lng = group.map { $0.lng }.reduce(0, +) / Double(group.count)
            // Identity is keyed on the ANCHOR's grid cell, not the centroid.
            // The centroid moves as members join or leave the viewport, which
            // caused remove/add flicker; the anchor's cell does not.
            let anchor = anchors[i]
            let row = Int(floor(anchor.latitude / STACK_GRID_DEG))
            let col = Int(floor(anchor.longitude / STACK_GRID_DEG))
            stackedItems.append(.stack(
                events: group.sorted { ($0.year ?? 0) < ($1.year ?? 0) },
                coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                stackKey: "\(row)_\(col)"
            ))
        }
    }

    // ── Pass 2: zoom-dependent clustering of the remaining singles ───────
    let cellSize = clusterZoomBucket(span.latitudeDelta) / 12.0
    guard cellSize > 0 else {
        return stackedItems + unstackedSingles.map { .single($0) }
    }

    var cells: [CellKey: [LoreEvent]] = [:]
    for e in unstackedSingles {
        let key = CellKey(row: Int(floor(e.lat / cellSize)), col: Int(floor(e.lng / cellSize)))
        cells[key, default: []].append(e)
    }

    let clusterItems: [LoreMapItem] = cells.map { (key, group) in
        if group.count == 1 { return .single(group[0]) }
        let lat = group.map { $0.lat }.reduce(0, +) / Double(group.count)
        let lng = group.map { $0.lng }.reduce(0, +) / Double(group.count)
        let counts = group.map { $0.category }.reduce(into: [LoreEvent.Category: Int]()) { $0[$1, default: 0] += 1 }
        return .cluster(
            count: group.count,
            coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng),
            dominantCategory: counts.max(by: { $0.value < $1.value })?.key,
            cellKey: "\(key.row)_\(key.col)"
        )
    }

    return stackedItems + clusterItems
}

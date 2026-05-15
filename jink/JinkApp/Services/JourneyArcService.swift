import CoreLocation

// MARK: - JourneyArcService

/// Sequences walk stops into a geographically efficient route with a narrative arc shape.
///
/// Step 1 — Geographic coherence: nearest-neighbor pass from origin produces a chain
///           ordered by proximity (no backtracking).
///
/// Step 2 — Arc role assignment: identify hook, climax, cooldown, and middle stops
///           from within the chain based on aesthetic score.
///
/// Step 3 — Route the assigned stops: fix hook at position 0 and climax at ~60%,
///           then slot remaining stops in a greedy nearest-neighbor order between
///           those anchors. Preserves arc shape while minimising total walking distance.
///
///   • Stop 1 (Hook):       high scorer, geographically close — immediate reward
///   • Middle (Rollercoaster): dip/peak interleave, routed efficiently between anchors
///   • Climax (~60% mark):  best building overall
///   • Cool-down (final stops): mid-tier, nearest-neighbor routed from climax
enum JourneyArcService {
    static func sequence(
        candidates: [(BuildingStop, Double)],
        count: Int,
        origin: CLLocationCoordinate2D
    ) -> [BuildingStop] {
        guard !candidates.isEmpty else { return [] }
        let n = min(count, candidates.count)
        guard n >= 2 else { return candidates.prefix(n).map { $0.0 } }

        // Step 1: nearest-neighbor chain for geographic coherence
        var remaining = candidates
        var chain: [(BuildingStop, Double)] = []
        var cursor = origin
        while !remaining.isEmpty && chain.count < n {
            let idx = remaining.indices.min(by: {
                cursor.distance(to: remaining[$0].0.coordinate) <
                cursor.distance(to: remaining[$1].0.coordinate)
            })!
            chain.append(remaining[idx])
            cursor = remaining[idx].0.coordinate
            remaining.remove(at: idx)
        }

        // For very short walks, proximity order is the arc — nearest first
        if n <= 3 {
            return chain.map { $0.0 }
        }

        // Step 2: assign arc roles from the chain

        // Climax: best scorer overall
        let climaxIdx = chain.indices.max(by: { chain[$0].1 < chain[$1].1 })!
        let climax = chain[climaxIdx]
        var pool = chain
        pool.remove(at: climaxIdx)

        // Hook: among the two geographically closest (chain[0] and chain[1]), pick higher scorer
        let hookCandidates = pool.prefix(2).sorted { $0.1 > $1.1 }
        let hook = hookCandidates[0]
        pool.removeAll { $0.0.id == hook.0.id }

        // Climax position ~60% through the walk
        let climaxPosition = max(1, Int((Double(n) * 0.6).rounded()))
        let coolDownCount = n - 1 - climaxPosition

        // Cool-down: mid-tier scorers (not weakest, not best)
        pool.sort { $0.1 < $1.1 }
        let coolDownStops: [(BuildingStop, Double)]
        if coolDownCount > 0 && pool.count >= coolDownCount {
            let midStart = max(0, pool.count / 2 - coolDownCount / 2)
            coolDownStops = Array(pool[midStart ..< min(midStart + coolDownCount, pool.count)])
            pool.removeAll { stop in coolDownStops.contains { $0.0.id == stop.0.id } }
        } else {
            coolDownStops = []
        }

        // Middle: interleave low/high scorers for rollercoaster feel
        pool.sort { $0.1 < $1.1 }
        let mid = pool.count / 2
        var lows  = Array(pool.prefix(mid))
        var highs = Array(pool.dropFirst(mid))
        var middleRoles: [(BuildingStop, Double)] = []
        var li = 0, hi = 0, takeLow = true
        while li < lows.count || hi < highs.count {
            if takeLow && li < lows.count       { middleRoles.append(lows[li]);  li += 1 }
            else if hi < highs.count            { middleRoles.append(highs[hi]); hi += 1 }
            else if li < lows.count             { middleRoles.append(lows[li]);  li += 1 }
            takeLow.toggle()
        }

        // Step 3: route middle stops between hook and climax using greedy nearest-neighbor.
        // This preserves the arc shape while keeping the physical route efficient.
        let middleCount = climaxPosition - 1  // slots between hook and climax
        var routedMiddle: [(BuildingStop, Double)] = []
        var unrouted = middleRoles
        var routeCursor = hook.0.coordinate
        for _ in 0 ..< min(middleCount, unrouted.count) {
            let idx = unrouted.indices.min(by: {
                routeCursor.distance(to: unrouted[$0].0.coordinate) <
                routeCursor.distance(to: unrouted[$1].0.coordinate)
            })!
            routedMiddle.append(unrouted[idx])
            routeCursor = unrouted[idx].0.coordinate
            unrouted.remove(at: idx)
        }

        // Route cool-down stops from climax, nearest-neighbor
        var routedCoolDown: [(BuildingStop, Double)] = []
        var coolUnrouted = coolDownStops
        routeCursor = climax.0.coordinate
        while !coolUnrouted.isEmpty {
            let idx = coolUnrouted.indices.min(by: {
                routeCursor.distance(to: coolUnrouted[$0].0.coordinate) <
                routeCursor.distance(to: coolUnrouted[$1].0.coordinate)
            })!
            routedCoolDown.append(coolUnrouted[idx])
            routeCursor = coolUnrouted[idx].0.coordinate
            coolUnrouted.remove(at: idx)
        }

        let result = ([hook] + routedMiddle + [climax] + routedCoolDown).map { $0.0 }
        print("[JourneyArcService] Route: \(result.map { "\($0.displayName) (\(Int(origin.distance(to: $0.coordinate)))m)" }.joined(separator: " → "))")
        return result
    }
}

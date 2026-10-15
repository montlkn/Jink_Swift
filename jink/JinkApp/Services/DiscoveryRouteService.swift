import Foundation
import CoreLocation

/// Builds Kit's discovery route: on a qualifying app-open (moved since the
/// last ping, or the last ping has gone stale) it gathers recommendable
/// content near the user — Kit-canon buildings, lore events, wiki entries —
/// and orders the best of it into a short walkable chain. When the immediate
/// area is thin it hunts for the nearest cluster dense enough to be worth
/// the detour.
@MainActor
final class DiscoveryRouteService {
    static let shared = DiscoveryRouteService()
    private init() {}

    // MARK: - Tunables

    private let pingCooldown: TimeInterval = 3600        // re-offer after 1h in place
    private let pingMoveThreshold: Double = 600          // …or a 600m move
    private let fetchRadiusMeters = 2000                 // one wide fetch feeds everything
    private let localRadius: Double = 800                // "in the area" ≈ 10-min walk
    private let clusterRadius: Double = 500              // sparse-fallback cluster size
    private let gridCellMeters = 300.0
    private let targetStops = 6
    private let minStops = 3
    private let maxTourMinutes = 12
    private let walkMetersPerMinute = 80.0
    private let dedupeRadius: Double = 25
    /// Seats reserved for the source the user actually asked for.
    private let preferredSeats = 3
    /// Seats each remaining source may claim before the open fill.
    private let perSourceSeats = 2
    /// How close an Apple POI must sit to a canon building to inherit its
    /// story. A block. Beyond that the venue is just a venue, and ranking
    /// venues is not what this dataset is for.
    private let venueAnchorRadius: Double = 90

    private enum PingKey {
        static let lat = "discovery_last_ping_lat"
        static let lng = "discovery_last_ping_lng"
        static let ts = "discovery_last_ping_ts"
        /// False from the moment an offer is made until the user acts on it
        /// (opens preview, starts the walk, or dismisses the bubble). An
        /// unconsumed offer re-offers on relaunch regardless of cooldown —
        /// the route only lives in memory, so a kill would otherwise mute it
        /// for a full hour.
        static let consumed = "discovery_offer_consumed"
    }

    // MARK: - Ping gate

    /// True when a route should be offered for this location. This is the
    /// spam/credit throttle: a new offer only when the user has moved, or
    /// enough time has passed in place.
    func qualifies(at coord: CLLocationCoordinate2D) -> Bool {
        let defaults = UserDefaults.standard
        guard let ts = defaults.object(forKey: PingKey.ts) as? Date else {
            print("[DiscoveryRoute] gate: no prior ping → qualify")
            return true
        }
        let lastCoord = CLLocationCoordinate2D(
            latitude: defaults.double(forKey: PingKey.lat),
            longitude: defaults.double(forKey: PingKey.lng)
        )
        let age = Date().timeIntervalSince(ts)
        let moved = coord.distance(to: lastCoord)
        let ok = age > pingCooldown || moved > pingMoveThreshold
        print("[DiscoveryRoute] gate: age=\(Int(age))s moved=\(Int(moved))m → \(ok ? "qualify" : "muted")")
        return ok
    }

    /// Record the ping after an offer attempt (built or not) so a failed
    /// build doesn't retry on every location tick.
    func recordPing(at coord: CLLocationCoordinate2D) {
        let defaults = UserDefaults.standard
        defaults.set(coord.latitude, forKey: PingKey.lat)
        defaults.set(coord.longitude, forKey: PingKey.lng)
        defaults.set(Date(), forKey: PingKey.ts)
        // Consumed until an offer is actually shown — a failed build must not
        // re-qualify every launch forever.
        defaults.set(true, forKey: PingKey.consumed)
    }

    /// An offer was shown — arm the re-offer-until-acted-on behavior.
    func markOfferShown() {
        UserDefaults.standard.set(false, forKey: PingKey.consumed)
    }

    /// The user acted on the offer (preview opened, walk started, or bubble
    /// dismissed) — normal cooldown applies from here.
    func markOfferConsumed() {
        UserDefaults.standard.set(true, forKey: PingKey.consumed)
    }

    // MARK: - Pending-route cache

    /// The built route is cached on disk so a quit walk or an app kill
    /// doesn't lose it — it comes back until a new area builds a new one or
    /// the walk completes.
    private let pendingRouteKey = "discovery_pending_route_v1"

    func savePending(_ route: DiscoveryRoute) {
        if let data = try? JSONEncoder().encode(route) {
            UserDefaults.standard.set(data, forKey: pendingRouteKey)
        }
    }

    func loadPending() -> DiscoveryRoute? {
        UserDefaults.standard.data(forKey: pendingRouteKey)
            .flatMap { try? JSONDecoder().decode(DiscoveryRoute.self, from: $0) }
    }

    func clearPending() {
        UserDefaults.standard.removeObject(forKey: pendingRouteKey)
    }

    // MARK: - Route building

    /// A candidate with a selection priority — lower is better. Route quality
    /// lives here: editorial picks and illustrated lore beat wiki stubs.
    private struct Candidate {
        let stop: RouteStop
        let priority: Int
    }

    /// Build a route for what the user said they want.
    ///
    /// `intent` is the wheel's detent. It does two things: it reprioritises the
    /// candidate pool that was already being gathered, and for the two
    /// activity intents it adds Apple POI — which is free, keyless, and adds no
    /// Google dependency.
    ///
    /// The differentiator is the JOIN, not the listings. Apple supplies
    /// existence, not quality; a POI is only worth a stop when it sits inside
    /// or beside a building the canon already vouches for. Ranking bars on
    /// their own merits is a thing a hundred apps do better. "The bar in the
    /// 1908 banking hall" is a thing only this dataset can say.
    func buildRoute(
        near coord: CLLocationCoordinate2D,
        intent: JinkIntent? = nil,
        userVector: [Double]? = nil,
        /// Stop ids this build must not return. A reroll passes everything the
        /// user just rejected, so "give me another" means another — not the
        /// same six shuffled, which is what an unfiltered rebuild produces
        /// when the candidate pool has not moved.
        excluding: Set<String> = [],
        /// Stops the user paid to keep. Seated before selection runs and
        /// protected from the time-cap trim: a kept stop that a later
        /// heuristic quietly drops is a charge for nothing.
        pinned: [RouteStop] = [],
        /// Narrates each stage as it happens. The build takes seconds and does
        /// several distinct things; a single frozen "Looking around…" makes the
        /// wait feel like a hang and tells the user nothing about what they are
        /// waiting for.
        progress: (@MainActor (String) -> Void)? = nil
    ) async -> DiscoveryRoute? {
        @MainActor func say(_ line: String) { progress?(line) }
        await say("Reading the block.")
        async let canonFetch = KitCanonService.shared.fetchCanon(
            near: (lat: coord.latitude, lng: coord.longitude),
            radiusMeters: fetchRadiusMeters,
            userVector: userVector
        )
        async let eventsFetch = LoreService.shared.fetchLoreEvents(near: coord, radiusKm: Double(fetchRadiusMeters) / 1000.0)
        async let itemsFetch = LoreService.shared.fetchLoreItems(near: coord, radiusMeters: fetchRadiusMeters)
        let (canon, events, items) = await (canonFetch, eventsFetch, itemsFetch)
        await say("\(candidateCountLine(canon: canon?.buildings.count ?? 0, lore: events.count + items.count))")

        var candidates: [Candidate] = []
        if let canon {
            for building in canon.buildings {
                guard let stop = RouteStop(building: building) else { continue }
                if canon.picks.contains(building.bin) {
                    candidates.append(Candidate(stop: stop, priority: 0))
                } else if canon.ghosts.contains(building.bin) {
                    candidates.append(Candidate(stop: stop, priority: 2))
                } else {
                    candidates.append(Candidate(stop: stop, priority: 4))
                }
            }
        }
        for event in events where event.status == .extant {
            let hasImage = !(event.imageUrl ?? "").isEmpty
            candidates.append(Candidate(stop: RouteStop(loreEvent: event), priority: hasImage ? 1 : 2))
        }
        for item in items {
            let hasWriteup = !item.summary.isEmpty
            candidates.append(Candidate(stop: RouteStop(loreItem: item), priority: hasWriteup ? 3 : 5))
        }

        // Activity intents pull in Apple POI, then keep only those close enough
        // to a canon building to inherit its story.
        if let intent, intent == .drink || intent == .food {
            // Our own Foursquare corpus first. Every row was geo-joined to its
            // host building at ingest, so bin / building_year / building_style
            // arrive attached — the join this code used to approximate on
            // device by pairing an Apple POI with whatever canon building sat
            // within 90m.
            //
            // Categories come from the CLOCK, in New York, not the device.
            // "a drink" at 7am means coffee; at 11pm it means a cocktail bar.
            // That is a statement about the hour, not about any venue's hours,
            // which we do not have from any source. Nothing is excluded for
            // being open late: Diner stays in the food list at every hour.
            let clock = TimeContext()
            let cats = clock.categories(for: intent)
            let owned = await VenueNearbyService.shared.nearby(
                categories: cats, near: coord, radiusMeters: 900, limit: 30
            )

            var venueHits: [UnifiedHit] = []
            var venueAppleIdByStopId: [String: String] = [:]
            var consumedAnchors = Set<String>()
            var seenVenues = Set<String>()

            if !owned.isEmpty {
                await say("\(owned.count) \(intent == .drink ? "places pouring" : "places serving") \(clock.daypart.phrase).")
                for v in owned {
                    guard let vc = v.coordinate else { continue }
                    guard seenVenues.insert(v.fsqId).inserted else { continue }
                    // The venue already knows its building; prefer that anchor
                    // and only fall back to proximity when the join is absent.
                    let anchor = candidates.first {
                        $0.stop.source == .building && $0.stop.bin == v.bin
                    } ?? candidates
                        .filter { $0.stop.source == .building }
                        .min { $0.stop.coordinate.distance(to: vc) < $1.stop.coordinate.distance(to: vc) }
                    guard let anchor,
                          anchor.stop.bin == v.bin
                            || anchor.stop.coordinate.distance(to: vc) <= venueAnchorRadius
                    else { continue }
                    guard consumedAnchors.insert(anchor.stop.id).inserted else { continue }
                    candidates.append(Candidate(
                        stop: RouteStop(ownedVenue: v, anchoredTo: anchor.stop),
                        priority: 0
                    ))
                }
                print("[DiscoveryRoute] fsq=\(owned.count) owned venues, \(consumedAnchors.count) anchored")
            }

            // Apple only when our own corpus came back empty — a thin block, or
            // the backend down. Second choice, never the default.
            if consumedAnchors.isEmpty {
                let queries = intent == .drink
                ? ["bar", "cocktail bar", "wine bar", "pub"]
                : ["restaurant", "cafe", "bakery", "diner"]
            let allowed: Set<String> = intent == .drink
                ? ["nightlife", "brewery", "winery"]
                : ["restaurant", "cafe", "bakery", "food market"]
            await say(intent == .drink ? "Asking who is open." : "Looking for somewhere to eat.")
            var venues: [UnifiedHit] = []
            for q in queries {
                venues += await AppleSearchService.shared.search(query: q, center: coord, limit: 8)
            }
            let anchors = candidates.filter { $0.stop.source == .building }
            for v in venues {
                guard let vc = v.coordinate else { continue }
                guard seenVenues.insert(v.id).inserted else { continue }
                let cat = (v.category ?? "").lowercased()
                guard allowed.contains(cat) else { continue }
                guard let anchor = anchors.min(by: {
                    $0.stop.coordinate.distance(to: vc) < $1.stop.coordinate.distance(to: vc)
                }), anchor.stop.coordinate.distance(to: vc) <= venueAnchorRadius else { continue }
                guard consumedAnchors.insert(anchor.stop.id).inserted else { continue }
                let stop = RouteStop(venue: v, anchoredTo: anchor.stop)
                if let appleId = v.appleId { venueAppleIdByStopId[stop.id] = appleId }
                venueHits.append(v)
                candidates.append(Candidate(stop: stop, priority: 0))
            }
            print("[DiscoveryRoute] apple fallback: \(venues.count) raw, \(consumedAnchors.count) anchored")
            }

            // No hours lookup. Apple's Server API does not return opening
            // hours — verified 2026-08-24 against live responses, which carry
            // only id, coordinate, name and address — and the iOS SDK exposes
            // none either. VenueHoursService and the Worker route survive as a
            // provider-agnostic seam, but calling them today is a round trip
            // for a guaranteed empty answer.
            //
            // So the app cannot say whether a place is open, and does not try.
            // The venue rows link into Apple Maps, where the hours ARE shown.

            let kept = candidates.filter { $0.stop.source == .venue }.count
            await say(kept == 0
                      ? "Nothing nearby sits in a building worth the trip."
                      : "\(kept) of them sit in something worth the trip.")
            print("[DiscoveryRoute] intent=\(intent.rawValue) cats=\(cats.joined(separator: "/")) -> \(kept) venue stops")
        }

        // Reweight what is already here toward the intent. Not a filter — a
        // route of nothing but bars is a bar crawl, and the point is the city
        // around them.
        if let intent {
            candidates = candidates.map { c in
                var p = c.priority
                switch (intent, c.stop.source) {
                case (.lore, .lore):           p -= 3
                case (.lore, .wiki):           p -= 1
                case (.buildings, .building):  p -= 3
                case (.drink, .venue), (.food, .venue): p -= 2
                case (.drink, .building), (.food, .building): p -= 1
                default: break
                }
                // Not clamped at zero. Canon picks already arrive at priority
                // 0, so clamping meant a boosted venue tied with every pick
                // instead of outranking it — the boost existed but did nothing.
                return Candidate(stop: c.stop, priority: p)
            }
        }

        candidates = dedupe(candidates)

        // Drop what the user rejected and what they kept. The kept stops are
        // re-added by hand below; leaving them in the pool would let selection
        // spend one of its own seats on a stop that is already seated.
        let pinnedIds = Set(pinned.map(\.id))
        if !excluding.isEmpty || !pinnedIds.isEmpty {
            candidates = candidates.filter {
                !excluding.contains($0.stop.id) && !pinnedIds.contains($0.stop.id)
            }
        }
        print("[DiscoveryRouteService] candidates: \(canon?.buildings.count ?? 0) canon, \(events.count) lore, \(items.count) wiki → \(candidates.count) after dedupe")
        // Pinned stops count toward the minimum: rerolling a five-stop route
        // with four kept should not fail because only two fresh candidates
        // survived the exclusion list.
        guard candidates.count + pinned.count >= minStops else { return nil }

        // Local first: enough within a ~10-min-walk radius of the user?
        let local = candidates.filter { $0.stop.coordinate.distance(to: coord) <= localRadius }
        let chosen: [RouteStop]
        let isLocal: Bool
        if local.count >= targetStops {
            chosen = selectBest(from: local, near: coord, intent: intent)
            isLocal = true
        } else if let cluster = densestCluster(in: candidates, near: coord, intent: intent) {
            chosen = cluster
            isLocal = false
        } else if local.count >= minStops {
            // Thin but workable right here — better than nothing remote.
            chosen = selectBest(from: local, near: coord, intent: intent)
            isLocal = true
        } else {
            return nil
        }
        // Kept stops take their seats first, then as many fresh ones as fit.
        // Ordering happens over the union, so a kept stop lands wherever the
        // chain wants it rather than being stapled to the front.
        let freshSeats = max(0, targetStops - pinned.count)
        let merged = pinned + chosen.filter { !pinnedIds.contains($0.id) }.prefix(freshSeats)
        guard merged.count >= minStops else { return nil }

        await say("Putting them in order.")
        // Order into a chain and trim to the time cap.
        var ordered = nearestNeighborOrder(merged, from: coord)
        while tourMinutes(of: ordered) > maxTourMinutes && ordered.count > minStops {
            let trimmed = dropCostliestStop(from: ordered, protecting: pinnedIds)
            // Everything left is protected — stop rather than spin. A route
            // over the time cap is a worse answer than no route only if the
            // user did not choose the stops that made it long. Here they did.
            if trimmed.count == ordered.count { break }
            ordered = trimmed
        }
        ordered = leadWithIntent(ordered, intent: intent)

        let center = centroid(of: ordered.map(\.coordinate))
        let radius = ordered.map { $0.coordinate.distance(to: center) }.max() ?? 0
        // Trimming for the time cap can, in principle, leave nothing.
        guard let firstStop = ordered.first else { return nil }
        let walkMinutes = max(1, Int((coord.distance(to: firstStop.coordinate) / walkMetersPerMinute).rounded(.up)))

        return DiscoveryRoute(
            stops: ordered,
            centerLatitude: center.latitude,
            centerLongitude: center.longitude,
            radiusMeters: radius + 60,
            isLocal: isLocal,
            walkMinutesFromUser: walkMinutes,
            tourMinutes: max(1, tourMinutes(of: ordered)),
            tourMeters: chainDistance(of: ordered)
        )
    }

    /// Kit's line for what the sweep turned up. Plain counts, no adjectives:
    /// the user is waiting, not reading marketing.
    private func candidateCountLine(canon: Int, lore: Int) -> String {
        if canon == 0 && lore == 0 { return "Quiet here." }
        if lore == 0 { return "\(canon) buildings on file." }
        return "\(canon) buildings, \(lore) things that happened."
    }

    // MARK: - Selection helpers

    /// Collapse near-duplicate coordinates (a lore event pinned on a canon
    /// building, wiki article for the same landmark) keeping the best source.
    private func dedupe(_ candidates: [Candidate]) -> [Candidate] {
        let sorted = candidates.sorted { $0.priority < $1.priority }
        var kept: [Candidate] = []
        for candidate in sorted {
            let isDupe = kept.contains {
                $0.stop.coordinate.distance(to: candidate.stop.coordinate) < dedupeRadius
            }
            if !isDupe { kept.append(candidate) }
        }
        return kept
    }

    /// Best `targetStops` by priority, distance as tiebreak — but every source
    /// that has candidates gets up to 2 seats first, so a pick-dense block
    /// doesn't produce an all-building route. Remaining seats fill by global
    /// rank.
    private func selectBest(
        from candidates: [Candidate],
        near anchor: CLLocationCoordinate2D,
        intent: JinkIntent? = nil
    ) -> [RouteStop] {
        func ranked(_ list: [Candidate]) -> [Candidate] {
            list.sorted {
                if $0.priority != $1.priority { return $0.priority < $1.priority }
                return $0.stop.coordinate.distance(to: anchor) < $1.stop.coordinate.distance(to: anchor)
            }
        }

        // Seat allocation, derived — NOT a hardcoded source list.
        //
        // This loop used to read `[.building, .lore, .wiki]`. When `.venue` was
        // added it was silently excluded: two seats each for three sources
        // already filled the six-stop target, so every bar the anchoring step
        // had just found was structurally unreachable. Asking for a drink
        // returned five theatres because the selector could not see venues at
        // all. Enumerate the cases instead, so a new source is a compile-time
        // concern rather than a silent omission.
        //
        // The intent's own source is seated FIRST and gets a wider allowance,
        // which is what makes "a drink" a route with drinks in it rather than a
        // route that merely permits them.
        let preferred = intent?.preferredSource
        let others = RouteStopSource.allCases.filter { $0 != preferred }
        var chosen: [Candidate] = []
        var chosenIds = Set<String>()

        if let preferred {
            for c in ranked(candidates.filter { $0.stop.source == preferred }).prefix(preferredSeats)
            where chosenIds.insert(c.stop.id).inserted {
                chosen.append(c)
            }
        }
        for source in others {
            for c in ranked(candidates.filter { $0.stop.source == source }).prefix(perSourceSeats)
            where chosen.count < targetStops && chosenIds.insert(c.stop.id).inserted {
                chosen.append(c)
            }
        }
        for c in ranked(candidates) where chosen.count < targetStops {
            if chosenIds.insert(c.stop.id).inserted { chosen.append(c) }
        }
        return chosen.prefix(targetStops).map(\.stop)
    }

    /// Sparse fallback: grid the candidates into cells, score each cell
    /// centroid by how much sits within the cluster radius, and take the
    /// qualifying cluster nearest the user.
    private func densestCluster(in candidates: [Candidate], near coord: CLLocationCoordinate2D, intent: JinkIntent? = nil) -> [RouteStop]? {
        let latPerMeter = 1.0 / 111_000.0
        let lngPerMeter = 1.0 / (111_000.0 * cos(coord.latitude * .pi / 180))

        var cells: [String: [Candidate]] = [:]
        for candidate in candidates {
            let row = Int((candidate.stop.latitude / (gridCellMeters * latPerMeter)).rounded(.down))
            let col = Int((candidate.stop.longitude / (gridCellMeters * lngPerMeter)).rounded(.down))
            cells["\(row):\(col)", default: []].append(candidate)
        }

        struct Cluster {
            let centroid: CLLocationCoordinate2D
            let members: [Candidate]
        }
        let clusters: [Cluster] = cells.values.compactMap { members in
            let c = centroid(of: members.map(\.stop.coordinate))
            let inRange = candidates.filter { $0.stop.coordinate.distance(to: c) <= clusterRadius }
            guard inRange.count >= minStops else { return nil }
            return Cluster(centroid: c, members: inRange)
        }
        guard !clusters.isEmpty else { return nil }

        // Prefer full clusters nearest the user; fall back to the biggest.
        let full = clusters.filter { $0.members.count >= targetStops }
        let pick = (full.isEmpty ? clusters : full).min {
            if full.isEmpty { return $0.members.count > $1.members.count }
            return $0.centroid.distance(to: coord) < $1.centroid.distance(to: coord)
        }
        guard let pick else { return nil }
        return selectBest(from: pick.members, near: pick.centroid, intent: intent)
    }

    // MARK: - Ordering & trimming

    /// Make the first stop answer the question that was asked.
    ///
    /// Nearest-neighbour ordering is geometrically right and conversationally
    /// wrong: asked for coffee, it opened a route with a lore plaque because
    /// the plaque happened to be 100 ft closer. The rest of the chain is the
    /// city around the errand and belongs wherever it falls, but stop one is
    /// the promise the dial made. Promote the nearest stop of the intent's own
    /// source to the front; leave the chain otherwise intact, and leave routes
    /// with no such stop alone rather than inventing one.
    private func leadWithIntent(_ stops: [RouteStop], intent: JinkIntent?) -> [RouteStop] {
        guard let preferred = intent?.preferredSource,
              stops.first?.source != preferred,
              let idx = stops.firstIndex(where: { $0.source == preferred })
        else { return stops }
        var out = stops
        out.insert(out.remove(at: idx), at: 0)
        return out
    }

    private func nearestNeighborOrder(_ stops: [RouteStop], from origin: CLLocationCoordinate2D) -> [RouteStop] {
        var remaining = stops
        var ordered: [RouteStop] = []
        var cursor = origin
        while !remaining.isEmpty {
            let nextIndex = remaining.indices.min {
                remaining[$0].coordinate.distance(to: cursor) < remaining[$1].coordinate.distance(to: cursor)
            }!
            let next = remaining.remove(at: nextIndex)
            ordered.append(next)
            cursor = next.coordinate
        }
        return ordered
    }

    private func chainDistance(of stops: [RouteStop]) -> Double {
        guard stops.count > 1 else { return 0 }
        return zip(stops, stops.dropFirst())
            .reduce(0) { $0 + $1.0.coordinate.distance(to: $1.1.coordinate) }
    }

    private func tourMinutes(of stops: [RouteStop]) -> Int {
        Int((chainDistance(of: stops) / walkMetersPerMinute).rounded(.up))
    }

    /// Remove the stop whose removal shortens the chain the most, never
    /// touching one the user paid to keep.
    private func dropCostliestStop(
        from stops: [RouteStop],
        protecting protectedIds: Set<String> = []
    ) -> [RouteStop] {
        guard stops.count > 1 else { return stops }
        let base = chainDistance(of: stops)
        let droppable = stops.indices.filter { !protectedIds.contains(stops[$0].id) }
        guard !droppable.isEmpty else { return stops }
        let bestIndex = droppable.max { a, b in
            var withoutA = stops; withoutA.remove(at: a)
            var withoutB = stops; withoutB.remove(at: b)
            return (base - chainDistance(of: withoutA)) < (base - chainDistance(of: withoutB))
        }!
        var trimmed = stops
        trimmed.remove(at: bestIndex)
        return trimmed
    }

    private func centroid(of coords: [CLLocationCoordinate2D]) -> CLLocationCoordinate2D {
        guard !coords.isEmpty else { return .init(latitude: 0, longitude: 0) }
        let lat = coords.map(\.latitude).reduce(0, +) / Double(coords.count)
        let lng = coords.map(\.longitude).reduce(0, +) / Double(coords.count)
        return .init(latitude: lat, longitude: lng)
    }
}

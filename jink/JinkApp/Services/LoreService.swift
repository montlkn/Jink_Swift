import Foundation
import CoreLocation
import Supabase

@MainActor
final class LoreService {
    static let shared = LoreService()
    private init() {}

    private let workerBase = "https://jink-lore-proxy.archivalimages.workers.dev/lore"

    // Grid-snap cache: 2 decimal places ≈ 1.1 km cells
    private var loreCache: [String: [LoreItem]] = [:]
    private var redditCache: [String: [RedditPost]] = [:]
    private var eventCache: [String: [LoreEvent]] = [:]
    private var plaqueCache: [String: [PlaqueMark]] = [:]

    // MARK: - Lore Items (Wikipedia)

    /// Fetches Wikipedia geo-items near a coordinate at a given radius.
    /// Radius defaults to 600m for backwards-compat; callers that know their
    /// viewport size pass a derived value so the firehose actually fills the
    /// visible map. Cache keys include radius so 350m and 2000m queries don't
    /// collide.
    func fetchLoreItems(
        near coord: CLLocationCoordinate2D,
        radiusMeters: Int = 600
    ) async -> [LoreItem] {
        let key = cacheKey(for: coord, radius: radiusMeters)
        if let cached = loreCache[key] { return cached }
        let items = await fetchWikipedia(near: coord, radiusMeters: radiusMeters)
        // Only cache non-empty results — a transient fetch failure (network
        // error, worker hiccup) returning [] must not be cached, or the cell
        // is permanently blank for the entire session.
        if !items.isEmpty { loreCache[key] = items }
        return items
    }

    // MARK: - Lore Events (Supabase curated table)

    // MARK: - Whole-city archive

    /// Every visible lore event in the city, fetched once per session.
    ///
    /// This layer used to be fetched as a moving 8km box around the map centre
    /// and then pruned client-side to whatever was nearest that centre. Both
    /// halves are circles pretending to be a viewport: the corners of a wide
    /// screen fall outside the box, and the distance prune drops corner pins
    /// before it drops off-screen ones. The result was an archive that was
    /// never quite all there and rearranged itself as you panned.
    ///
    /// The whole table is **1,803 rows / 952 kB**. At that size the moving
    /// window is not an optimisation, it is the entire bug: one fetch holds the
    /// city, and "what is on screen" becomes a filter rather than a request.
    /// Revisit only if this grows past roughly 20k rows.
    private var allEvents: [LoreEvent]? = nil
    private var allEventsTask: Task<[LoreEvent], Never>? = nil

    func fetchAllLoreEvents() async -> [LoreEvent] {
        if let allEvents { return allEvents }
        // Coalesce: several layers switch on at once and would otherwise each
        // pull the same megabyte.
        if let allEventsTask { return await allEventsTask.value }
        let task = Task { () -> [LoreEvent] in
            do {
                let events: [LoreEvent] = try await SupabaseService.shared.client
                    .from("lore_events")
                    .select("id,title,summary,category,lat,lng,address,year,source_url,image_url,status,contributed_by")
                    .is("hidden_at", value: nil)
                    // PostgREST caps responses at 1000 rows unless asked
                    // otherwise, and 1,803 rows silently truncated is exactly
                    // the "half the map is missing" symptom this replaces.
                    .limit(20000)
                    .execute()
                    .value
                return events
            } catch {
                print("[LoreService] All lore events fetch failed: \(error)")
                return []
            }
        }
        allEventsTask = task
        let result = await task.value
        // Only keep a non-empty result: caching a failed fetch would leave the
        // archive layer permanently empty for the rest of the session.
        if !result.isEmpty { allEvents = result }
        allEventsTask = nil
        return result
    }

    /// Every plaque in the city (105 rows). Same reasoning as above; the old
    /// 2km radius covered a fraction of a city-zoom screen.
    private var allPlaques: [PlaqueMark]? = nil
    private var allPlaquesTask: Task<[PlaqueMark], Never>? = nil

    func fetchAllPlaques() async -> [PlaqueMark] {
        if let allPlaques { return allPlaques }
        if let allPlaquesTask { return await allPlaquesTask.value }
        let task = Task { () -> [PlaqueMark] in
            do {
                let plaques: [PlaqueMark] = try await SupabaseService.shared.client
                    .from("plaques")
                    .select("id,title,inscription,lat,lng,address,subject,year,series,source_url,image_url")
                    .limit(20000)
                    .execute()
                    .value
                return plaques
            } catch {
                print("[LoreService] All plaques fetch failed: \(error)")
                return []
            }
        }
        allPlaquesTask = task
        let result = await task.value
        if !result.isEmpty { allPlaques = result }
        allPlaquesTask = nil
        return result
    }

    func fetchLoreEvents(near coord: CLLocationCoordinate2D, radiusKm: Double = 8.0) async -> [LoreEvent] {
        let key = cacheKey(for: coord)
        if let cached = eventCache[key] { return cached }

        // Simple bounding box query — fast, no PostGIS needed.
        // 8 km default covers Midtown↔Bushwick / Midtown↔UWS in one fetch so
        // the user doesn't see the map "fill in" as they pan within Manhattan.
        // The render layer (MapKitView + computeLoreMapItems) stacks/clusters
        // the volume, so larger fetches don't hurt UX.
        let latDelta = radiusKm / 111.0
        let lngDelta = radiusKm / (111.0 * cos(coord.latitude * .pi / 180))
        let minLat = coord.latitude - latDelta
        let maxLat = coord.latitude + latDelta
        let minLng = coord.longitude - lngDelta
        let maxLng = coord.longitude + lngDelta

        do {
            let events: [LoreEvent] = try await SupabaseService.shared.client
                .from("lore_events")
                .select("id,title,summary,category,lat,lng,address,year,source_url,image_url,status,contributed_by")
                .gte("lat", value: minLat)
                .lte("lat", value: maxLat)
                .gte("lng", value: minLng)
                .lte("lng", value: maxLng)
                // Hide entries pulled by the flag loop. Curated rows have a NULL
                // hidden_at and stay visible; only an explicit timestamp hides one.
                .is("hidden_at", value: nil)
                .limit(4000)
                .execute()
                .value
            eventCache[key] = events
            return events
        } catch {
            print("[LoreService] Lore events fetch failed: \(error)")
            return []
        }
    }

    // MARK: - Plaques

    func fetchPlaques(near coord: CLLocationCoordinate2D, radiusKm: Double = 2.0) async -> [PlaqueMark] {
        let key = cacheKey(for: coord)
        if let cached = plaqueCache[key] { return cached }

        let latDelta = radiusKm / 111.0
        let lngDelta = radiusKm / (111.0 * cos(coord.latitude * .pi / 180))

        do {
            let plaques: [PlaqueMark] = try await SupabaseService.shared.client
                .from("plaques")
                .select("id,title,inscription,lat,lng,address,subject,year,series,source_url,image_url")
                .gte("lat", value: coord.latitude - latDelta)
                .lte("lat", value: coord.latitude + latDelta)
                .gte("lng", value: coord.longitude - lngDelta)
                .lte("lng", value: coord.longitude + lngDelta)
                .execute()
                .value
            plaqueCache[key] = plaques
            return plaques
        } catch {
            print("[LoreService] Plaques fetch failed: \(error)")
            return []
        }
    }

    // MARK: - Reddit Posts
    // Uses multireddit + restrict_sr — searches curated subs simultaneously
    // Called directly from app (Cloudflare Worker IPs are blocked by Reddit)

    // Focused subs for NYC architecture/history — broad subs (nyc, nycpics, urbanplanning) removed
    // to avoid off-topic top posts matching addresses loosely
    private let redditMulti = "nychistory+lost_architecture+ArchitecturalRevival+historicpreservation+OldPhotosInRealLife+AbandonedPorn+HistoryPorn+AskHistorians"

    func fetchRedditPosts(for building: Building) async -> [RedditPost] {
        let binKey = building.bin
        if let cached = redditCache[binKey] { return cached }

        // Prefer named buildings; fall back to address
        let primaryQ = building.name.flatMap { n in
            (n.isEmpty || n == "0" || n == "Building") ? nil : n
        } ?? building.address ?? ""
        guard !primaryQ.isEmpty else { return [] }

        // Use title: operator to match post titles only (not body text)
        var posts = await fetchMultiReddit(query: "title:\"\(primaryQ)\"", limit: 10)

        // Fallback: unquoted title: search
        if posts.count < 2 {
            posts = await fetchMultiReddit(query: "title:\(primaryQ)", limit: 10)
        }

        // Thin results? Try address as a secondary title: query
        if posts.count < 2, let addr = building.address, addr != primaryQ {
            let extra = await fetchMultiReddit(query: "title:\"\(addr)\"", limit: 8)
            let existing = Set(posts.map(\.id))
            posts += extra.filter { !existing.contains($0.id) }
        }

        // Post-filter: title must contain at least one meaningful token from the query
        let queryTokens = primaryQ.lowercased().components(separatedBy: .whitespaces).filter { $0.count >= 4 }
        if !queryTokens.isEmpty {
            posts = posts.filter { post in
                let titleLower = post.title.lowercased()
                return queryTokens.contains(where: { titleLower.contains($0) })
            }
        }

        let sorted = posts.sorted { $0.score > $1.score }
        let top = Array(sorted.prefix(3))
        redditCache[binKey] = top
        return top
    }

    private func fetchMultiReddit(query: String, limit: Int) async -> [RedditPost] {
        guard let encodedQ = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return [] }
        let urlStr = "https://www.reddit.com/r/\(redditMulti)/search.json?q=\(encodedQ)&restrict_sr=1&sort=top&t=all&limit=\(limit)"
        guard let url = URL(string: urlStr) else { return [] }
        var request = URLRequest(url: url)
        request.setValue("JinkApp/1.0 (architecture; contact@jinkapp.co)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            struct Listing: Decodable {
                struct Data: Decodable {
                    struct Child: Decodable {
                        struct ChildData: Decodable {
                            let id: String
                            let title: String
                            let selftext: String?
                            let score: Int
                            let subreddit: String
                            let permalink: String
                            let stickied: Bool?
                        }
                        let data: ChildData
                    }
                    let children: [Child]
                }
                let data: Data
            }
            let listing = try JSONDecoder().decode(Listing.self, from: data)
            return listing.data.children.compactMap { child in
                let d = child.data
                guard !(d.stickied ?? false), d.score >= 50 else { return nil }
                guard let url = URL(string: "https://www.reddit.com\(d.permalink)") else { return nil }
                return RedditPost(
                    id: d.id,
                    title: d.title,
                    body: String((d.selftext ?? "").prefix(600)).trimmingCharacters(in: .whitespacesAndNewlines),
                    score: d.score,
                    subreddit: d.subreddit,
                    url: url
                )
            }
        } catch {
            print("[LoreService] Reddit multireddit search failed (\(query)): \(error)")
            return []
        }
    }

    // MARK: - Private

    private func fetchWikipedia(
        near coord: CLLocationCoordinate2D,
        radiusMeters: Int
    ) async -> [LoreItem] {
        var comps = URLComponents(string: "\(workerBase)")!
        comps.queryItems = [
            URLQueryItem(name: "source", value: "wikipedia"),
            URLQueryItem(name: "lat", value: String(coord.latitude)),
            URLQueryItem(name: "lng", value: String(coord.longitude)),
            // Radius is supplied by the caller from the viewport half-diagonal
            // so the firehose actually fills the visible map at the current
            // zoom (350m used to be hard-coded — fine at block zoom, empty at
            // city zoom). The wikipedia layer is the "everything Wikipedia
            // has near you" experience: undirected, noisy, indiscriminate.
            // Thematic curated content lives in the separate `lore` layer.
            URLQueryItem(name: "radius", value: String(radiusMeters))
        ]
        guard let url = comps.url else { return [] }
        let items = await fetchLoreItems(from: url)
        // Only filter empty summaries — anything Wikipedia actually returned
        // for this coordinate is fair game (bus stops, hydrants, infrastructure
        // stubs included; the firehose is the point).
        return items.filter { !$0.summary.isEmpty }
    }

    private func fetchLoreItems(from url: URL) async -> [LoreItem] {
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let wires = try JSONDecoder().decode([LoreItem.Wire].self, from: data)
            return wires.compactMap { LoreItem(wire: $0) }
        } catch {
            print("[LoreService] Fetch failed (\(url)): \(error)")
            return []
        }
    }

    /// Cache key for lore_events / plaques (no radius).
    private func cacheKey(for coord: CLLocationCoordinate2D) -> String {
        let lat = (coord.latitude * 100).rounded() / 100
        let lng = (coord.longitude * 100).rounded() / 100
        return "\(lat),\(lng)"
    }

    /// Cache key for wiki — includes radius bucket since a 350m fetch is not
    /// the same content as a 2000m fetch at the same center. Radius is
    /// bucketed to 250m steps so tiny zoom wiggles still cache-hit.
    private func cacheKey(for coord: CLLocationCoordinate2D, radius: Int) -> String {
        let lat = (coord.latitude * 1000).rounded() / 1000  // ~110m cell
        let lng = (coord.longitude * 1000).rounded() / 1000
        let bucket = (radius / 250) * 250
        return "\(lat),\(lng),r\(bucket)"
    }

}

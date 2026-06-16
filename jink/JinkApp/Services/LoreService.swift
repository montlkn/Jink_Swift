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

    func fetchLoreItems(near coord: CLLocationCoordinate2D) async -> [LoreItem] {
        let key = cacheKey(for: coord)
        if let cached = loreCache[key] { return cached }
        let items = await fetchWikipedia(near: coord)
        loreCache[key] = items
        return items
    }

    // MARK: - Lore Events (Supabase curated table)

    func fetchLoreEvents(near coord: CLLocationCoordinate2D, radiusKm: Double = 5.0) async -> [LoreEvent] {
        let key = cacheKey(for: coord)
        if let cached = eventCache[key] { return cached }

        // Simple bounding box query — fast, no PostGIS needed
        let latDelta = radiusKm / 111.0
        let lngDelta = radiusKm / (111.0 * cos(coord.latitude * .pi / 180))
        let minLat = coord.latitude - latDelta
        let maxLat = coord.latitude + latDelta
        let minLng = coord.longitude - lngDelta
        let maxLng = coord.longitude + lngDelta

        do {
            let events: [LoreEvent] = try await SupabaseService.shared.client
                .from("lore_events")
                .select("id,title,summary,category,lat,lng,address,year,source_url,image_url,status")
                .gte("lat", value: minLat)
                .lte("lat", value: maxLat)
                .gte("lng", value: minLng)
                .lte("lng", value: maxLng)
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

    // Summary phrases that indicate a generic operational/infrastructure stub with no lore value.
    // Abandoned/historic stations pass because their summaries mention closure, history, architecture.
    private let genericSummaryPhrases = [
        "is a bus stop", "is a bus station", "is a bus terminal",
        "is a street in", "is an avenue in", "is a road in", "is a boulevard in",
        "is a parking", "is a fire hydrant",
        "serves the following", "stop on the", "station on the",
        "trains stop here", "local and express"
    ]

    private func fetchWikipedia(near coord: CLLocationCoordinate2D) async -> [LoreItem] {
        var comps = URLComponents(string: "\(workerBase)")!
        comps.queryItems = [
            URLQueryItem(name: "source", value: "wikipedia"),
            URLQueryItem(name: "lat", value: String(coord.latitude)),
            URLQueryItem(name: "lng", value: String(coord.longitude)),
            // 1500m (was 600) — Midtown grid density is fine, but at 600m a
            // viewport centered on one block could miss the synagogue, theater,
            // or landmark two blocks over. 1500m covers a typical block-zoom
            // viewport without flooding the map.
            URLQueryItem(name: "radius", value: "1500")
        ]
        guard let url = comps.url else { return [] }
        let items = await fetchLoreItems(from: url)
        return items.filter { item in
            // Drop items with no summary — nothing to show
            guard !item.summary.isEmpty else { return false }
            let summaryLower = item.summary.lowercased()
            return !genericSummaryPhrases.contains(where: { summaryLower.contains($0) })
        }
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

    private func cacheKey(for coord: CLLocationCoordinate2D) -> String {
        let lat = (coord.latitude * 100).rounded() / 100
        let lng = (coord.longitude * 100).rounded() / 100
        return "\(lat),\(lng)"
    }

}

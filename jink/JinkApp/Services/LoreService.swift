import Foundation
import CoreLocation

@MainActor
final class LoreService {
    static let shared = LoreService()
    private init() {}

    private let workerBase = "https://jink-lore-proxy.archivalimages.workers.dev/lore"

    // Grid-snap cache: 2 decimal places ≈ 1.1 km cells
    private var loreCache: [String: [LoreItem]] = [:]
    private var redditCache: [String: [RedditPost]] = [:]

    // MARK: - Lore Items (Wikipedia + Atlas Obscura)

    func fetchLoreItems(near coord: CLLocationCoordinate2D) async -> [LoreItem] {
        let key = cacheKey(for: coord)
        if let cached = loreCache[key] { return cached }

        // Wikipedia via Cloudflare Worker proxy
        let items = await fetchWikipedia(near: coord)
        loreCache[key] = items
        return items
    }

    // MARK: - Reddit Posts (per building, called directly — Cloudflare IPs are blocked by Reddit)

    private let redditSubs = ["nyc", "AskNYC", "urbanplanning", "ArchitecturalRevival",
                               "historicpreservation", "lost_architecture", "nychistory"]

    func fetchRedditPosts(for building: Building) async -> [RedditPost] {
        let binKey = building.bin
        if let cached = redditCache[binKey] { return cached }

        let query = building.displayName
        guard !query.isEmpty, query != "Building" else { return [] }
        let encodedQ = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query

        // Fetch top 3 most relevant subs in parallel (limit to avoid rate limiting)
        let targetSubs = Array(redditSubs.prefix(4))
        let results = await withTaskGroup(of: [RedditPost].self) { group in
            for sub in targetSubs {
                group.addTask {
                    await self.fetchRedditSubSearch(sub: sub, query: encodedQ)
                }
            }
            var all: [RedditPost] = []
            for await posts in group { all += posts }
            return all
        }

        let deduped = Array(Dictionary(grouping: results, by: \.id).values.compactMap(\.first))
        let sorted = deduped.filter { !$0.title.isEmpty }.sorted { $0.score > $1.score }
        let top = Array(sorted.prefix(8))
        redditCache[binKey] = top
        return top
    }

    private func fetchRedditSubSearch(sub: String, query: String) async -> [RedditPost] {
        let urlStr = "https://www.reddit.com/r/\(sub)/search.json?q=\(query)&restrict_sr=1&sort=top&t=all&limit=5"
        guard let url = URL(string: urlStr) else { return [] }
        var request = URLRequest(url: url)
        request.setValue("JinkApp/1.0 (architecture exploration; contact@jinkapp.co)", forHTTPHeaderField: "User-Agent")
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
                guard !(d.stickied ?? false), d.score >= 2 else { return nil }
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
            print("[LoreService] Reddit sub \(sub) failed: \(error)")
            return []
        }
    }

    // MARK: - Private

    private func fetchWikipedia(near coord: CLLocationCoordinate2D) async -> [LoreItem] {
        var comps = URLComponents(string: "\(workerBase)")!
        comps.queryItems = [
            URLQueryItem(name: "source", value: "wikipedia"),
            URLQueryItem(name: "lat", value: String(coord.latitude)),
            URLQueryItem(name: "lng", value: String(coord.longitude)),
            URLQueryItem(name: "radius", value: "600")
        ]
        guard let url = comps.url else { return [] }
        return await fetchLoreItems(from: url)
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

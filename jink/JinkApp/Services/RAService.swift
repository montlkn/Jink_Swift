import Foundation
import CoreLocation

@MainActor
final class RAService {
    static let shared = RAService()
    private init() {}

    private let endpoint = "https://ra.co/graphql"
    private var eventCache: [String: [RAEvent]] = [:]

    func fetchEvents(near coord: CLLocationCoordinate2D) async -> [RAEvent] {
        let nycCenter = CLLocation(latitude: 40.7128, longitude: -74.0060)
        let userLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        guard userLoc.distance(from: nycCenter) < 50000 else { return [] }

        let cacheKey = getCacheKey()
        if let cached = eventCache[cacheKey] { return cached }

        let events = await fetchRAEvents(areaId: 8)
        eventCache[cacheKey] = events
        return events
    }

    private func fetchRAEvents(areaId: Int) async -> [RAEvent] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let today = formatter.string(from: Date())
        let tomorrow = formatter.string(from: Date().addingTimeInterval(48 * 3600))

        let query = """
        query {
          eventListings(
            filters: { areas: { any: [\(areaId)] }, listingDate: { gte: "\(today)", lte: "\(tomorrow)" } }
            pageSize: 50
            page: 1
          ) {
            data {
              id
              event {
                id
                title
                date
                startTime
                contentUrl
                flyerFront
                images { filename }
                venue {
                  name
                  address
                  location { latitude longitude }
                }
                artists { name }
              }
            }
          }
        }
        """

        let payload: [String: Any] = ["query": query]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: endpoint) else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://ra.co", forHTTPHeaderField: "Origin")
        request.setValue("https://ra.co/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        request.httpBody = jsonData

        do {
            let (data, _) = try await URLSession.shared.data(for: request)

            struct ListingWrapper: Decodable {
                let event: RAEvent
            }
            struct EventListings: Decodable {
                let data: [ListingWrapper]
            }
            struct DataNode: Decodable {
                let eventListings: EventListings
            }
            struct RAResponse: Decodable {
                let data: DataNode
            }

            let response = try JSONDecoder().decode(RAResponse.self, from: data)
            return response.data.eventListings.data.map { $0.event }.filter { $0.coordinate != nil }
        } catch {
            print("[RAService] Fetch failed: \(error)")
            return []
        }
    }

    /// One event by id, for reopening a saved event. Checks today's listings
    /// first, then asks RA directly. Nil if RA doesn't answer.
    func fetchEvent(id: String) async -> RAEvent? {
        if let hit = eventCache.values.lazy.flatMap({ $0 }).first(where: { $0.id == id }) { return hit }
        guard id.allSatisfy(\.isNumber), !id.isEmpty else { return nil }

        let query = """
        query {
          event(id: "\(id)") {
            id
            title
            date
            startTime
            contentUrl
            flyerFront
            images { filename }
            venue {
              name
              address
              location { latitude longitude }
            }
            artists { name }
          }
        }
        """
        guard let jsonData = try? JSONSerialization.data(withJSONObject: ["query": query]),
              let url = URL(string: endpoint) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://ra.co", forHTTPHeaderField: "Origin")
        request.setValue("https://ra.co/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        request.httpBody = jsonData

        struct DataNode: Decodable { let event: RAEvent? }
        struct RAResponse: Decodable { let data: DataNode? }
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let response = try? JSONDecoder().decode(RAResponse.self, from: data) else { return nil }
        return response.data?.event
    }

    private func getCacheKey() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd-HH"
        return fmt.string(from: Date())
    }
}

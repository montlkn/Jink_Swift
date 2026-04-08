import Foundation
import CoreLocation

struct LoreEvent: Identifiable, Decodable, Sendable {
    let id: String
    let title: String
    let summary: String
    let category: Category
    let lat: Double
    let lng: Double
    let address: String?
    let year: Int?
    let sourceUrl: String?
    let imageUrl: String?

    enum Category: String, Decodable, Sendable {
        case crime, popcult, history, weird, disaster
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    var pageURL: URL? {
        sourceUrl.flatMap { URL(string: $0) }
    }

    enum CodingKeys: String, CodingKey {
        case id, title, summary, category, lat, lng, address, year
        case sourceUrl = "source_url"
        case imageUrl = "image_url"
    }
}

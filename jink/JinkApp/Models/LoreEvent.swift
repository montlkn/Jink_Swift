import Foundation
import CoreLocation

struct LoreMedia: Decodable, Sendable {
    let type: String   // "image" | "pdf" | "quote" | "audio"
    let url: String
    let caption: String
}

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
    let media: [LoreMedia]

    enum Category: String, Decodable, Sendable {
        case crime, popcult, history, weird, disaster, supernatural, industrial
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
        case media
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id        = try c.decode(String.self, forKey: .id)
        title     = try c.decode(String.self, forKey: .title)
        summary   = try c.decode(String.self, forKey: .summary)
        category  = try c.decode(Category.self, forKey: .category)
        lat       = try c.decode(Double.self, forKey: .lat)
        lng       = try c.decode(Double.self, forKey: .lng)
        address   = try c.decodeIfPresent(String.self, forKey: .address)
        year      = try c.decodeIfPresent(Int.self, forKey: .year)
        sourceUrl = try c.decodeIfPresent(String.self, forKey: .sourceUrl)
        imageUrl  = try c.decodeIfPresent(String.self, forKey: .imageUrl)
        media     = (try? c.decodeIfPresent([LoreMedia].self, forKey: .media)) ?? []
    }
}

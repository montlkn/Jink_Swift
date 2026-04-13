import Foundation
import CoreLocation

struct PlaqueMark: Identifiable, Decodable, Sendable {
    let id: String
    let title: String
    let inscription: String?
    let lat: Double
    let lng: Double
    let address: String?
    let subject: String?
    let year: Int?
    let series: String?
    let sourceUrl: String?
    let imageUrl: String?

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    var pageURL: URL? {
        sourceUrl.flatMap { URL(string: $0) }
    }

    enum CodingKeys: String, CodingKey {
        case id, title, inscription, lat, lng, address, subject, year, series
        case sourceUrl = "source_url"
        case imageUrl  = "image_url"
    }
}

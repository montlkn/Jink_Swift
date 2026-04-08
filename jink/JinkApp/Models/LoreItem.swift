import Foundation
import CoreLocation

struct LoreItem: Identifiable, Sendable {
    enum Source: String, Sendable {
        case wikipedia
        case atlasobscura
    }

    let id: String
    let source: Source
    let title: String
    let summary: String
    let thumbnailURL: URL?
    let imageURLs: [URL]
    let coordinate: CLLocationCoordinate2D
    let pageURL: URL
}

// MARK: - Decodable wire type

extension LoreItem {
    struct Wire: Decodable {
        let id: String
        let source: String
        let title: String
        let summary: String
        let thumbnailUrl: String?
        let imageUrls: [String]
        let lat: Double
        let lng: Double
        let pageUrl: String
    }

    init?(wire: Wire) {
        guard let src = Source(rawValue: wire.source),
              let pageURL = URL(string: wire.pageUrl) else { return nil }
        self.id = wire.id
        self.source = src
        self.title = wire.title
        self.summary = wire.summary
        self.thumbnailURL = wire.thumbnailUrl.flatMap { URL(string: $0) }
        self.imageURLs = wire.imageUrls.compactMap { URL(string: $0) }
        self.coordinate = CLLocationCoordinate2D(latitude: wire.lat, longitude: wire.lng)
        self.pageURL = pageURL
    }
}

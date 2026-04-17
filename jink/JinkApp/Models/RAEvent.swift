import Foundation
import CoreLocation

struct RAImage: Decodable, Sendable {
    let filename: String

    var url: String {
        if filename.hasPrefix("http") { return filename }
        return "https://images.ra.co/\(filename)"
    }
}

struct RALocation: Decodable, Sendable {
    let latitude: Double
    let longitude: Double
}

struct RAVenue: Decodable, Sendable {
    let name: String
    let address: String?
    let location: RALocation?
}

struct RAArtist: Decodable, Sendable {
    let name: String
}

struct RAEvent: Identifiable, Decodable, Sendable {
    let id: String
    let title: String
    let date: String
    let startTime: String?
    let contentUrl: String?
    let flyerFront: String?
    let images: [RAImage]
    let venue: RAVenue
    let artists: [RAArtist]

    var coordinate: CLLocationCoordinate2D? {
        guard let loc = venue.location, loc.latitude != 0 || loc.longitude != 0 else { return nil }
        return CLLocationCoordinate2D(latitude: loc.latitude, longitude: loc.longitude)
    }

    var imageUrl: String? {
        if let front = flyerFront, !front.isEmpty { return front }
        return images.first?.url
    }

    var lineupString: String {
        artists.map { $0.name }.joined(separator: ", ")
    }

    var fullUrl: URL? {
        guard let path = contentUrl else { return nil }
        if path.hasPrefix("http") { return URL(string: path) }
        return URL(string: "https://ra.co\(path)")
    }
}

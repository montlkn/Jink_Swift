import Foundation
import CoreLocation

// MARK: - RouteStop

/// Where a discovery-route stop came from. Buildings keep the camera-verify
/// walk path; lore/wiki stops complete on proximity alone.
enum RouteStopSource: String, Sendable {
    case building, lore, wiki

    var badgeLabel: String {
        switch self {
        case .building: return "BUILDING"
        case .lore: return "LORE"
        case .wiki: return "WIKI"
        }
    }
}

/// A single stop on a Kit discovery route — a unified wrapper over the three
/// recommendable content sources (Kit-canon buildings, lore events, Wikipedia
/// geo-items) so the preview card and walk flow can treat them uniformly.
struct RouteStop: Identifiable, Sendable {
    let id: String                 // "b:<bin>" / "l:<loreId>" / "w:<pageId>"
    let source: RouteStopSource
    let title: String
    let writeup: String?
    let imageURL: URL?
    let latitude: Double
    let longitude: Double
    let bin: String?               // building only — enables camera verify + scan XP
    let bbl: String?
    let sourceURL: URL?
    let primaryAesthetic: String?  // building only — drives pin/badge tint

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

extension RouteStop {
    init?(building: Building) {
        guard let lat = building.latitude, let lng = building.longitude else { return nil }
        self.init(
            id: "b:\(building.bin)",
            source: .building,
            title: building.displayName,
            writeup: building.description,
            imageURL: building.heroImageUrl.flatMap { URL(string: $0) },
            latitude: lat,
            longitude: lng,
            bin: building.bin,
            bbl: building.bbl,
            sourceURL: nil,
            primaryAesthetic: building.primaryAesthetic
        )
    }

    init(loreEvent: LoreEvent) {
        self.init(
            id: "l:\(loreEvent.id)",
            source: .lore,
            title: loreEvent.title,
            writeup: loreEvent.summary,
            imageURL: loreEvent.imageUrl.flatMap { URL(string: $0) },
            latitude: loreEvent.lat,
            longitude: loreEvent.lng,
            bin: nil,
            bbl: nil,
            sourceURL: loreEvent.pageURL,
            primaryAesthetic: nil
        )
    }

    init(loreItem: LoreItem) {
        self.init(
            id: "w:\(loreItem.id)",
            source: .wiki,
            title: loreItem.title,
            writeup: loreItem.summary,
            imageURL: loreItem.thumbnailURL ?? loreItem.imageURLs.first,
            latitude: loreItem.coordinate.latitude,
            longitude: loreItem.coordinate.longitude,
            bin: nil,
            bbl: nil,
            sourceURL: loreItem.pageURL,
            primaryAesthetic: nil
        )
    }
}

// MARK: - DiscoveryRoute

/// A ready-made mini-route Kit offers on a qualifying app-open: up to 10
/// nearby stops ordered into a short walkable chain. Built locally when the
/// immediate area is rich, or around the nearest dense cluster when sparse.
struct DiscoveryRoute: Sendable {
    let stops: [RouteStop]         // ordered; starts at the stop nearest the user
    let center: CLLocationCoordinate2D
    let radiusMeters: Double       // bounding radius for the dotted preview circle
    let isLocal: Bool              // false → "not much here, but…" greeting
    let walkMinutesFromUser: Int   // user → first stop at walking pace
    let tourMinutes: Int           // chained stop-to-stop estimate at walking pace

    /// Deterministic Kit greeting — templated on purpose, no LLM call.
    var greeting: String {
        if isLocal {
            return "Found \(stops.count) things worth a look within a short wander. Want the route?"
        }
        return "Not much right here — but \(walkMinutesFromUser) min away I found \(stops.count) things. Want the route?"
    }
}

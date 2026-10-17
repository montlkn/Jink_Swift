import Foundation
import CoreLocation

/// Turns a list into a walkable route. A list can span the whole city, so
/// only the stops near one anchor make it in; the rest are counted, not
/// silently lost.
enum ListRouteService {
    /// Stops farther than this from the anchor are left out.
    static let maxRadiusMeters = 1_500.0
    static let maxStops = 10
    static let maxTourMinutes = 90
    private static let walkMetersPerMinute = 80.0

    struct Result {
        let route: DiscoveryRoute
        /// Stops with a location that did not fit this walk.
        let leftOut: Int
        /// Stops with no location at all.
        let unplaced: Int

        /// "6 of 14 stops. 8 are too far for one walk."
        var note: String? {
            let total = route.stops.count + leftOut
            guard leftOut > 0 else { return nil }
            return "\(route.stops.count) of \(total) stops. \(leftOut) \(leftOut == 1 ? "is" : "are") too far for one walk."
        }
    }

    /// Anchors on the user when they are near the list, otherwise on the
    /// stop with the most neighbours inside the radius.
    static func build(stops all: [RouteStop], from user: CLLocationCoordinate2D?) -> Result? {
        let placed = all.filter { $0.latitude != 0 || $0.longitude != 0 }
        guard !placed.isEmpty else { return nil }

        func near(_ c: CLLocationCoordinate2D) -> [RouteStop] {
            placed.filter { $0.coordinate.distance(to: c) <= maxRadiusMeters }
        }
        let densest = placed.max { near($0.coordinate).count < near($1.coordinate).count }!.coordinate
        let anchor: CLLocationCoordinate2D
        let isLocal: Bool
        if let user, near(user).count >= min(2, placed.count) {
            anchor = user; isLocal = true
        } else {
            anchor = densest; isLocal = false
        }

        var chosen = near(anchor)
            .sorted { $0.coordinate.distance(to: anchor) < $1.coordinate.distance(to: anchor) }
        chosen = Array(chosen.prefix(maxStops))
        var ordered = nearestNeighbor(chosen, from: anchor)
        while minutes(ordered) > maxTourMinutes && ordered.count > 1 { ordered.removeLast() }
        guard let first = ordered.first else { return nil }

        let center = CLLocationCoordinate2D(
            latitude: ordered.map(\.latitude).reduce(0, +) / Double(ordered.count),
            longitude: ordered.map(\.longitude).reduce(0, +) / Double(ordered.count))
        let radius = ordered.map { $0.coordinate.distance(to: center) }.max() ?? 0
        let fromUser = user.map { Int(($0.distance(to: first.coordinate) / walkMetersPerMinute).rounded(.up)) } ?? 0

        let route = DiscoveryRoute(
            stops: ordered,
            centerLatitude: center.latitude,
            centerLongitude: center.longitude,
            radiusMeters: radius + 60,
            isLocal: isLocal,
            walkMinutesFromUser: max(1, fromUser),
            tourMinutes: max(1, minutes(ordered)),
            tourMeters: distance(ordered)
        )
        return Result(route: route, leftOut: placed.count - ordered.count, unplaced: all.count - placed.count)
    }

    private static func nearestNeighbor(_ stops: [RouteStop], from origin: CLLocationCoordinate2D) -> [RouteStop] {
        var remaining = stops, ordered: [RouteStop] = [], cursor = origin
        while let i = remaining.indices.min(by: {
            remaining[$0].coordinate.distance(to: cursor) < remaining[$1].coordinate.distance(to: cursor)
        }) {
            let next = remaining.remove(at: i)
            ordered.append(next); cursor = next.coordinate
        }
        return ordered
    }

    private static func distance(_ s: [RouteStop]) -> Double {
        zip(s, s.dropFirst()).reduce(0) { $0 + $1.0.coordinate.distance(to: $1.1.coordinate) }
    }

    private static func minutes(_ s: [RouteStop]) -> Int {
        Int((distance(s) / walkMetersPerMinute).rounded(.up))
    }
}

struct ListRouteRequest: Equatable {
    let id = UUID()
    let note: String?
}

// MARK: - List entries as stops

extension RouteStop {
    /// A list entry on someone's public list.
    init?(listItem i: ProfileListItem) {
        guard let lat = i.lat, let lng = i.lng else { return nil }
        let source: RouteStopSource
        let id: String
        switch i.itemType {
        case "building": source = .building; id = "b:\(i.refId)"
        case "venue":    source = .venue;    id = "v:\(i.refId)"
        case "spot":     source = .venue;    id = "v:spot:\(i.refId)"
        default:         source = .lore;     id = "l:\(i.refId)"
        }
        let bin = source == .building ? i.refId.replacingOccurrences(of: ".0", with: "") : nil
        self.init(id: id, source: source, title: i.title ?? "", writeup: i.comment ?? i.summary,
                  imageURL: i.imageUrl.flatMap(URL.init(string:)), latitude: lat, longitude: lng,
                  bin: bin, bbl: nil, sourceURL: nil, primaryAesthetic: nil,
                  address: source == .building ? i.subtitle : nil, architect: nil)
    }

    /// Every placeable entry on one of your own lists.
    static func stops(for list: DisplayList) -> [RouteStop] {
        let buildings: [RouteStop] = list.buildings.compactMap { b in
            guard let lat = b.latitude, let lng = b.longitude else { return nil }
            let bin = b.bin.replacingOccurrences(of: ".0", with: "")
            return RouteStop(id: "b:\(bin)", source: .building, title: b.name, writeup: b.comment,
                             imageURL: nil, latitude: lat, longitude: lng, bin: bin, bbl: nil,
                             sourceURL: nil, primaryAesthetic: nil, address: b.address, architect: nil)
        }
        let lore: [RouteStop] = list.lore.compactMap { l in
            guard let lat = l.latitude, let lng = l.longitude else { return nil }
            return RouteStop(id: "l:\(l.loreEventId)", source: .lore, title: l.title, writeup: l.summary,
                             imageURL: l.imageURL.flatMap(URL.init(string:)), latitude: lat, longitude: lng, bin: nil, bbl: nil,
                             sourceURL: nil, primaryAesthetic: nil, address: l.address, architect: nil)
        }
        let venues: [RouteStop] = list.venues.compactMap { v in
            guard let lat = v.latitude, let lng = v.longitude else { return nil }
            var stop = RouteStop(id: "v:\(v.venueId)", source: .venue, title: v.name, writeup: v.comment,
                                 imageURL: v.photoURL.flatMap(URL.init(string:)), latitude: lat, longitude: lng,
                                 bin: nil, bbl: nil, sourceURL: nil, primaryAesthetic: nil, address: nil, architect: nil)
            stop.venueCategory = v.category
            return stop
        }
        return buildings + lore + venues
    }
}

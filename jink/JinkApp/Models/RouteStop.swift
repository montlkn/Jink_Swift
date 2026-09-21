import Foundation
import CoreLocation
import MapKit

// MARK: - RouteStop

/// Where a discovery-route stop came from. Buildings keep the camera-verify
/// walk path; lore/wiki stops complete on proximity alone.
enum RouteStopSource: String, Codable, Sendable, CaseIterable {
    case building, lore, wiki
    /// An Apple POI — a bar, a restaurant — admitted only when it sits beside a
    /// building the canon already vouches for. Apple supplies existence, not
    /// quality; the building supplies the reason to go.
    case venue

    var badgeLabel: String {
        switch self {
        case .building: return "BUILDING"
        case .lore: return "LORE"
        case .wiki: return "WIKI"
        // Not "OPEN NOW". MKLocalSearch returns no opening hours and the app
        // never asked for any, so that badge was asserting something nobody
        // had checked. A venue overrides this with its real category anyway.
        case .venue: return "VENUE"
        }
    }
}

/// A single stop on a Kit discovery route — a unified wrapper over the three
/// recommendable content sources (Kit-canon buildings, lore events, Wikipedia
/// geo-items) so the preview card and walk flow can treat them uniformly.
struct RouteStop: Identifiable, Codable, Sendable {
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
    let address: String?           // building only — feeds BuildingImageProvider
    let architect: String?         // building only — feeds BuildingImageProvider
    /// Venue only: Apple's point-of-interest category ("Bar", "Bakery").
    /// Shown as the badge, because the badge used to read OPEN NOW and the app
    /// has never once looked at opening hours.
    var venueCategory: String? = nil
    /// Apple's opening-hours verdict, when the server had one. Three states on
    /// purpose: true (open), false (closed), nil (nobody knows). Only `true`
    /// may be shown as OPEN NOW, and only `false` may drop a stop.
    var openNow: Bool? = nil
    /// "closes 2am". Display only, never parsed.
    var hoursPhrase: String? = nil

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

extension RouteStop {
    init?(building: Building) {
        guard let lat = building.latitude, let lng = building.longitude else { return nil }
        // Canon rows arrive with `description: nil` (prose loads separately),
        // so fall back to a factual style · architect · year line — the card
        // should never be blank for a building.
        let year = building.yearBuilt?.replacingOccurrences(of: ".0", with: "")
        let detailBits = [building.style, building.architect, year.map { "built \($0)" }]
            .compactMap { $0 }
            .filter { !$0.isEmpty && $0 != "0" }
        let fallbackWriteup = detailBits.isEmpty ? nil : detailBits.joined(separator: " · ")
        self.init(
            id: "b:\(building.bin)",
            source: .building,
            title: building.displayName,
            writeup: building.description ?? fallbackWriteup,
            // Building imagery resolves through BuildingImageProvider (via
            // LookAroundThumb) — the same chain as the rest of the app. This
            // URL is only the lore/wiki path's field.
            imageURL: building.heroImageUrl.flatMap { URL(string: $0) },
            latitude: lat,
            longitude: lng,
            bin: building.bin,
            bbl: building.bbl,
            sourceURL: nil,
            primaryAesthetic: building.primaryAesthetic,
            address: building.address,
            architect: building.architect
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
            primaryAesthetic: nil,
            address: nil,
            architect: nil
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
            primaryAesthetic: nil,
            address: nil,
            architect: nil
        )
    }
}

// MARK: - DiscoveryRoute

/// A ready-made mini-route Kit offers on a qualifying app-open: up to 10
/// nearby stops ordered into a short walkable chain. Built locally when the
/// immediate area is rich, or around the nearest dense cluster when sparse.
/// Codable so the pending route can be cached in UserDefaults and survive an
/// app kill — a quit or unconsumed offer comes back instead of vanishing.
struct DiscoveryRoute: Codable, Sendable, Identifiable {
    /// Derived from the stops rather than stored: a route IS its chain, and a
    /// synthetic id would let two presentations of the same walk disagree.
    var id: String { stops.map(\.id).joined(separator: "|") }

    let stops: [RouteStop]         // ordered; starts at the stop nearest the user
    let centerLatitude: Double
    let centerLongitude: Double
    let radiusMeters: Double       // bounding radius for the dotted preview circle
    let isLocal: Bool              // false → "not much here, but…" greeting
    let walkMinutesFromUser: Int   // user → first stop at walking pace
    let tourMinutes: Int           // chained stop-to-stop estimate at walking pace
    let tourMeters: Double         // chained stop-to-stop distance

    var center: CLLocationCoordinate2D {
        .init(latitude: centerLatitude, longitude: centerLongitude)
    }

    /// "650 M" / "1.2 KM" — for the preview card header.
    var tourDistanceLabel: String {
        tourMeters < 950
            ? "\(Int((tourMeters / 10).rounded() * 10)) M"
            : String(format: "%.1f KM", tourMeters / 1000)
    }

    /// Deterministic Kit greeting — templated on purpose, no LLM call.
    var greeting: String {
        if isLocal {
            return "Found \(stops.count) things worth a look within a short wander. Want the route?"
        }
        return "Not much right here. \(walkMinutesFromUser) min away I found \(stops.count) things. Want the route?"
    }
}

extension RouteStop {
    /// Open this exact point in Apple Maps.
    ///
    /// Built from the coordinate Apple itself returned rather than a
    /// `maps.apple.com/?q=<name>` link, which is a text SEARCH and resolves to
    /// whatever best matches that string nearby. That regularly landed on a
    /// different business on a different block.
    /// AppleSearchService is an actor, so the lookup has to be awaited.
    func openInAppleMaps() async {
        // Prefer the map item Apple actually returned. Rebuilding one from a
        // bare coordinate produces a generic dropped pin with no business
        // attached, which is why this opened "a different basic one".
        // Venue ids are "v:<hit id>", so strip the prefix to look it up.
        let hitId = id.hasPrefix("v:") ? String(id.dropFirst(2)) : id
        if let real = await AppleSearchService.shared.mapItem(for: hitId) {
            await MainActor.run { real.openInMaps() }
            return
        }
        // Not an Apple result: the route's venues come from our own Foursquare
        // corpus, so nothing Apple returned is cached under this id. Ask Apple
        // to resolve the name at this coordinate — it knows these places, it
        // just has to be asked.
        if source == .venue,
           let resolved = await AppleSearchService.shared.resolve(name: title, near: coordinate) {
            await MainActor.run { resolved.openInMaps() }
            return
        }

        // Nothing matched within tolerance. A named pin at the right coordinate
        // is the honest answer: it puts the user on the doorstep without
        // claiming to be a business Apple never confirmed.
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = title
        await MainActor.run {
            item.openInMaps(launchOptions: [
                MKLaunchOptionsMapCenterKey: NSValue(mkCoordinate: coordinate)
            ])
        }
    }
}

extension String {
    var capitalizedFirst: String {
        guard let f = first else { return self }
        return String(f).uppercased() + dropFirst()
    }
}

extension RouteStop {
    /// A venue from our own Foursquare corpus, named by the building it is in.
    ///
    /// Richer than the Apple path it supersedes: the host building arrives on
    /// the row itself rather than being guessed at by proximity, and it brings
    /// the building's YEAR, which is the detail that makes the line worth
    /// reading. "in the Longacre Theater, 1913" is the join doing its job.
    init(ownedVenue v: VenueNearbyService.Venue, anchoredTo anchor: RouteStop) {
        var bits: [String] = ["in \(anchor.title)"]
        if let y = v.buildingYear, y > 1500 { bits.append("\(y)") }
        else if let st = v.buildingStyle, !st.isEmpty { bits.append(st.capitalizedFirst) }
        self.init(
            id: "v:\(v.fsqId)",
            source: .venue,
            title: v.name,
            writeup: bits.joined(separator: ", ") + ".",
            imageURL: nil,
            latitude: v.lat ?? anchor.latitude,
            longitude: v.lng ?? anchor.longitude,
            bin: v.bin ?? anchor.bin,
            bbl: v.bbl ?? anchor.bbl,
            sourceURL: nil,
            primaryAesthetic: anchor.primaryAesthetic,
            address: anchor.address,
            architect: anchor.architect,
            venueCategory: v.category
        )
    }

    /// A venue, named by the building it is in.
    ///
    /// The writeup deliberately leads with the anchor rather than the venue:
    /// "in the 1908 banking hall" is the part no other app can say, and it is
    /// the only reason this stop earns a place over the thousand bars Apple
    /// also knows about.
    init(venue hit: UnifiedHit, anchoredTo anchor: RouteStop) {
        let anchorLine = anchor.writeup.map { w -> String in
            let first = w.split(separator: "\u{00B7}").first.map(String.init) ?? w
            return first.trimmingCharacters(in: .whitespaces)
        }
        // No em dash. Kit does not punctuate like a press release, and the
        // dash is the single loudest tell that a line was machine-written.
        let detail = anchorLine.map { "in \(anchor.title). \($0.capitalizedFirst)." } ?? "in \(anchor.title)."
        self.init(
            id: "v:\(hit.id)",
            source: .venue,
            title: hit.name,
            writeup: detail,
            imageURL: hit.photoUrl.flatMap { URL(string: $0) },
            latitude: hit.lat ?? anchor.latitude,
            longitude: hit.lng ?? anchor.longitude,
            bin: anchor.bin,
            bbl: anchor.bbl,
            // No URL. A maps.apple.com/?q=<name> link is a SEARCH, and Apple
            // resolves it to whatever best matches that string nearby, which
            // is regularly a different business on a different block. The stop
            // already knows the exact coordinate Apple returned, so the summary
            // opens that point directly as a map item instead of asking Apple
            // to find it again by name.
            sourceURL: nil,
            primaryAesthetic: anchor.primaryAesthetic,
            address: anchor.address,
            architect: anchor.architect,
            venueCategory: hit.category
        )
    }
}

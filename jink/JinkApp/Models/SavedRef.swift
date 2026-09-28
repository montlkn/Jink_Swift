import Foundation
import CoreLocation

// The one currency for "a saveable place" across the app. Buildings, lore
// events, plaques, and wiki/Atlas entries all reduce to this: an identity, a
// kind (for routing the tap), a title, and a coordinate. Wishlist + (later)
// lists + proximity all speak SavedRef instead of N parallel building/lore
// shapes.
struct SavedRef: Codable, Hashable, Identifiable {
    enum Kind: String, Codable, Sendable {
        case building, lore, plaque, wiki, venue, raEvent, place, culturalEvent
    }

    let kind: Kind
    /// Stable id within the kind: a clean bin, or the lore/plaque/wiki item id.
    let refId: String
    let title: String
    let address: String?
    let lat: Double?
    let lng: Double?
    let imageURL: String?

    init(kind: Kind, refId: String, title: String,
         address: String? = nil, lat: Double? = nil, lng: Double? = nil,
         imageURL: String? = nil) {
        self.kind = kind
        self.refId = refId
        self.title = title
        self.address = address
        self.lat = lat
        self.lng = lng
        self.imageURL = imageURL
    }

    /// Uniqueness key — `kind:refId`. Two kinds can legitimately share a raw id.
    var key: String { "\(kind.rawValue):\(refId)" }
    var id: String { key }

    /// Copy carrying a resolved image. `user_wishlist` stores no image column,
    /// so lore-family rows come back bare and get filled in after the fetch.
    func withImageURL(_ url: String?) -> SavedRef {
        SavedRef(kind: kind, refId: refId, title: title,
                 address: address, lat: lat, lng: lng, imageURL: url)
    }

    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }
}

/// Anything that can be saved / wanted / listed produces a SavedRef.
protocol Saveable {
    var savedRef: SavedRef { get }
}

// MARK: - Building conformance (others land as the unification reaches lists)

extension Building: Saveable {
    var savedRef: SavedRef {
        SavedRef(
            kind: .building,
            refId: bin.replacingOccurrences(of: ".0", with: ""),
            title: displayName,
            address: address,
            lat: latitude,
            lng: longitude,
            imageURL: heroImageUrl
        )
    }
}

extension Place: Saveable {
    var savedRef: SavedRef {
        SavedRef(
            kind: .place,
            refId: id,
            title: name,
            address: borough,
            lat: latitude,
            lng: longitude,
            imageURL: nil
        )
    }
}

extension VenueHit: Saveable {
    var savedRef: SavedRef {
        SavedRef(
            kind: .venue,
            refId: fsqId,
            title: name,
            address: category,
            lat: lat,
            lng: lng,
            imageURL: photoUrl
        )
    }
}

extension RAEvent: Saveable {
    var savedRef: SavedRef {
        SavedRef(
            kind: .raEvent,
            refId: id,
            title: title,
            address: venue.name,
            lat: coordinate?.latitude,
            lng: coordinate?.longitude,
            imageURL: imageUrl
        )
    }
}

extension CulturalEvent: Saveable {
    var savedRef: SavedRef {
        SavedRef(
            kind: .culturalEvent,
            refId: String(id),
            title: title,
            address: venueName,
            lat: lat,
            lng: lng,
            imageURL: imageUrl
        )
    }
}

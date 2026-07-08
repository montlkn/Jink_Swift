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
    let status: Status
    /// Set when this lore event was contributed by a user (not curated/Grok).
    /// Drives the "Contributed by a Jink explorer" attribution and the
    /// "From the community" separation in BuildingDetailSheet. nil for curated rows.
    let contributedBy: String?

    /// True when this event came from a user contribution rather than curation.
    var isCommunityContributed: Bool { !(contributedBy ?? "").isEmpty }

    enum Status: String, Decodable, Sendable {
        case extant, demolished, unbuilt, transformed

        var isGhost: Bool { self != .extant }

        var badge: String? {
            switch self {
            case .extant: return nil
            case .demolished: return "DEMOLISHED"
            case .unbuilt: return "UNBUILT"
            case .transformed: return "TRANSFORMED"
            }
        }
    }

    enum Category: String, Decodable, Sendable, CaseIterable {
        case crime, popcult, history, weird, disaster, supernatural, industrial, skybridge

        var label: String {
            switch self {
            case .crime: return "Crime"
            case .popcult: return "Pop Cult"
            case .history: return "History"
            case .weird: return "Weird"
            case .disaster: return "Disaster"
            case .supernatural: return "Supernatural"
            case .industrial: return "Industrial"
            case .skybridge: return "Skybridge"
            }
        }

        var icon: String {
            switch self {
            case .crime: return "🔪"
            case .popcult: return "🎬"
            case .history: return "📜"
            case .weird: return "👁"
            case .disaster: return "💥"
            case .supernatural: return "👻"
            case .industrial: return "⚙️"
            case .skybridge: return "🌉"
            }
        }
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    var pageURL: URL? {
        sourceUrl.flatMap { URL(string: $0) }
    }

    enum CodingKeys: String, CodingKey {
        case id, title, summary, category, lat, lng, address, year, status
        case sourceUrl = "source_url"
        case imageUrl = "image_url"
        case media
        case contributedBy = "contributed_by"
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
        // Tolerate older rows that predate the column; Postgres default is
        // 'extant' so we should never actually fall through, but be safe.
        status    = (try? c.decodeIfPresent(Status.self, forKey: .status)) ?? .extant
        contributedBy = try? c.decodeIfPresent(String.self, forKey: .contributedBy)
    }
}

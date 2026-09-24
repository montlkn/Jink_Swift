import Foundation
import CoreLocation

/// One listing from MAIN.cultural_events: a gig, a gallery opening, a museum
/// show, a screening. Written by the `jink-events-ingest` Worker; the app only
/// reads. Coordinates and BIN come from the venue, so every screening at one
/// cinema lands on exactly the same point.
struct CulturalEvent: Identifiable, Decodable, Hashable, Sendable {
    enum Kind: String, Decodable, CaseIterable, Hashable, Sendable {
        case music
        case artOpening = "art_opening"
        case exhibition
        case film

        /// Chip + badge label.
        var label: String {
            switch self {
            case .music:      return "music"
            case .artOpening: return "openings"
            case .exhibition: return "museums"
            case .film:       return "film"
            }
        }

        var badge: String {
            switch self {
            case .music:      return "LIVE MUSIC"
            case .artOpening: return "ART OPENING"
            case .exhibition: return "EXHIBITION"
            case .film:       return "SCREENING"
            }
        }

        var icon: String {
            switch self {
            case .music:      return "music.note"
            case .artOpening: return "paintpalette.fill"
            case .exhibition: return "building.columns.fill"
            case .film:       return "film"
            }
        }

        /// How far ahead the map looks. A screening next Thursday is noise
        /// tonight; a gig or an opening next week is worth knowing now.
        var lookahead: TimeInterval {
            switch self {
            case .film: return 2 * 86_400
            default:    return 7 * 86_400
            }
        }
    }

    let id: Int
    let kind: Kind
    let title: String
    let subtitle: String?
    let description: String?
    let venueSlug: String?
    let venueName: String?
    let startsAt: Date
    let startsAtHasTime: Bool
    let endsAt: Date
    let url: String?
    let imageUrl: String?
    let lat: Double
    let lng: Double
    let bin: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, title, subtitle, description, url, lat, lng, bin
        case venueSlug = "venue_slug"
        case venueName = "venue_name"
        case startsAt = "starts_at"
        case startsAtHasTime = "starts_at_has_time"
        case endsAt = "ends_at"
        case imageUrl = "image_url"
    }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lng) }
    var link: URL? { url.flatMap(URL.init(string:)) }

    /// Whether the map should show this now.
    ///
    /// An opening is an evening, not a season: it shows from a week before
    /// until the day after, even though the show itself runs for weeks.
    /// Everything else shows while it is on or about to be.
    func isRelevant(at now: Date = Date()) -> Bool {
        switch kind {
        case .artOpening:
            return startsAt >= now.addingTimeInterval(-86_400)
                && startsAt <= now.addingTimeInterval(kind.lookahead)
        default:
            return endsAt >= now && startsAt <= now.addingTimeInterval(kind.lookahead)
        }
    }

    /// "Tonight 7:30pm", "Sat 2pm", "Opens Thu", "Through Oct 24".
    func whenLabel(now: Date = Date()) -> String {
        let cal = Calendar.current
        if kind == .exhibition || (kind == .artOpening && startsAt < now) {
            return "Through \(Self.dayMonth.string(from: endsAt.addingTimeInterval(-1)))"
        }
        let day: String
        if cal.isDateInToday(startsAt) {
            day = startsAtHasTime && cal.component(.hour, from: startsAt) >= 17 ? "Tonight" : "Today"
        } else if cal.isDateInTomorrow(startsAt) {
            day = "Tomorrow"
        } else {
            day = Self.weekday.string(from: startsAt)
        }
        let prefix = kind == .artOpening ? "Opens " : ""
        guard startsAtHasTime else { return prefix + day }
        return "\(prefix)\(day) \(Self.time.string(from: startsAt).lowercased())"
    }

    private static let weekday: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE MMM d"; return f
    }()
    private static let dayMonth: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "MMM d"; return f
    }()
    private static let time: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "h:mma"; return f
    }()
}

/// Every relevant event at one place. A cinema has a dozen showtimes at one
/// coordinate; twelve stacked pins read as one smudge, so the map pins the
/// place and the sheet lists the program.
struct CulturalEventGroup: Identifiable, Hashable {
    let id: String
    let venueName: String
    let coordinate: CLLocationCoordinate2D
    /// Soonest first.
    let events: [CulturalEvent]

    var lead: CulturalEvent { events[0] }
    /// The kind most of this place's program is. Ties go to the soonest event.
    var dominantKind: CulturalEvent.Kind {
        let counts = Dictionary(grouping: events, by: \.kind).mapValues(\.count)
        let top = counts.values.max() ?? 0
        return counts[lead.kind] == top ? lead.kind : (CulturalEvent.Kind.allCases.first { counts[$0] == top } ?? lead.kind)
    }
    /// Changes whenever the program does, so the map re-hosts the pin instead
    /// of keeping a stale title under a stable id.
    var signature: String { "\(events.count)_\(lead.id)" }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.signature == b.signature }
    func hash(into h: inout Hasher) { h.combine(id); h.combine(signature) }

    /// Group by venue, or by exact coordinate when there is no venue (a park
    /// concert, a public sculpture).
    static func group(_ events: [CulturalEvent]) -> [CulturalEventGroup] {
        let buckets = Dictionary(grouping: events) { e in
            e.venueSlug ?? String(format: "%.5f,%.5f", e.lat, e.lng)
        }
        return buckets.map { key, evs in
            let sorted = evs.sorted { $0.startsAt < $1.startsAt }
            return CulturalEventGroup(
                id: key,
                venueName: sorted.first?.venueName ?? sorted[0].title,
                coordinate: sorted[0].coordinate,
                events: sorted
            )
        }
    }
}

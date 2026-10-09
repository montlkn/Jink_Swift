import Foundation
import CoreLocation

struct Walk: Identifiable, Decodable {
    let id: String
    let userId: String
    let routeType: String
    let startedAt: Date
    let completedAt: Date?
    let xpEarned: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case userId = "user_id"
        case routeType = "route_type"
        case startedAt = "started_at"
        case completedAt = "completed_at"
        case xpEarned = "xp_earned"
    }
}

enum WalkRouteType: String, CaseIterable {
    case aesthetic
    case behavioral
    case wildcard

    var displayName: String {
        switch self {
        case .aesthetic: return "Aesthetic"
        case .behavioral: return "Behavioral"
        case .wildcard: return "Wildcard"
        }
    }

    var description: String {
        switch self {
        case .aesthetic: return "Discover buildings by style"
        case .behavioral: return "Explore by how spaces are used"
        case .wildcard: return "Surprise me"
        }
    }
}

struct WalkSummary: Identifiable, Codable, Hashable {
    let id: String
    let startedAt: Date?
    let endedAt: Date?
    let distanceKm: Double?
    let borough: String?
    let originLat: Double?
    let originLng: Double?
    let durationSec: Int?    // from walks.duration_sec (set by complete_walk_session RPC)
    let scanCount: Int?      // nil until DB column added

    enum CodingKeys: String, CodingKey {
        case id
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case distanceKm = "distance_km"
        case borough
        case originLat = "origin_lat"
        case originLng = "origin_lng"
        case durationSec = "duration_sec"
        case scanCount = "scan_count"
    }

    var xpEarned: Int? { nil } // not stored in walks table yet

    var durationSeconds: Int? {
        if let d = durationSec { return d }
        guard let s = startedAt, let e = endedAt else { return nil }
        return Int(e.timeIntervalSince(s))
    }
}

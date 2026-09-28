import Foundation

/// One row of `public.follows` (MAIN). Mirrors the schema in
/// `supabase/migrations/20260928_social_graph_MAIN_DB.sql` -- design only,
/// not yet applied. See that file for the RLS shape this decodes under: a row
/// is only ever readable by its own follower or followee.
struct Follow: Codable, Identifiable {
    var id: String { "\(followerId)_\(followeeId)" }
    let followerId: String
    let followeeId: String
    let status: FollowStatus
    let createdAt: Date?
    let respondedAt: Date?

    enum CodingKeys: String, CodingKey {
        case followerId = "follower_id"
        case followeeId = "followee_id"
        case status
        case createdAt = "created_at"
        case respondedAt = "responded_at"
    }
}

enum FollowStatus: String, Codable {
    case pending
    case accepted
}

/// The viewer's relationship to a profile being looked at -- drives the
/// follow button's state on `UserProfileView`. Not decoded directly off a
/// table; derived client-side from `Follow` rows (see
/// `FollowService.followState(viewing:)`).
enum FollowRelationship {
    /// No row either direction.
    case notFollowing
    /// The viewer has an accepted follow of this profile.
    case following
    /// The viewer has a pending follow request awaiting this profile's approval.
    case requested
    /// This profile follows the viewer, whether or not the viewer follows back.
    /// Not mutually exclusive with the other cases in the UI copy (e.g.
    /// "Requested · Follows you"), so `FollowService` reports it alongside one
    /// of the three above rather than folding it in as a fourth case.
    case followsViewer
}

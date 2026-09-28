import Foundation
import Supabase

/// Follow/block graph on MAIN. Talks to the tables and RPCs designed in
/// `supabase/migrations/20260928_social_graph_MAIN_DB.sql` -- design only,
/// not yet applied to the live project.
///
/// @Observable so `UserProfileView` can bind directly to `relationship` /
/// `isBusy` without threading callbacks back up, matching `LocationService`.
/// Every write goes through a SECURITY DEFINER RPC, never a direct table
/// insert/update/delete -- RLS on `follows`/`blocks` denies those anyway (see
/// the migration), same shape as `community_posts`' server-owned `submit_post`.
@Observable
final class FollowService {
    static let shared = FollowService()
    private init() {}

    /// True while a follow/unfollow/accept/reject/block call is in flight for
    /// the profile currently open, so `UserProfileView` can disable the button
    /// rather than let a double-tap fire two RPCs.
    var isBusy = false

    // MARK: - Reads

    /// The viewer's relationship to `profileId`, plus whether that profile
    /// follows the viewer back. Two small selects rather than one RPC: both
    /// directions are covered by the same `follows_read_own` RLS policy
    /// (`auth.uid() = follower_id or auth.uid() = followee_id`), so no
    /// SECURITY DEFINER function is needed just to read them.
    func followState(viewerId: String, profileId: String) async throws -> (FollowRelationship, followsViewer: Bool) {
        struct Row: Decodable { let followerId: String; let followeeId: String; let status: FollowStatus
            enum CodingKeys: String, CodingKey { case followerId = "follower_id"; case followeeId = "followee_id"; case status }
        }

        async let outgoing: [Row] = SupabaseService.shared.client
            .from("follows")
            .select("follower_id, followee_id, status")
            .eq("follower_id", value: viewerId)
            .eq("followee_id", value: profileId)
            .execute()
            .value

        async let incoming: [Row] = SupabaseService.shared.client
            .from("follows")
            .select("follower_id, followee_id, status")
            .eq("follower_id", value: profileId)
            .eq("followee_id", value: viewerId)
            .eq("status", value: FollowStatus.accepted.rawValue)
            .execute()
            .value

        let (out, inc) = try await (outgoing, incoming)
        let relationship: FollowRelationship
        switch out.first?.status {
        case .accepted: relationship = .following
        case .pending: relationship = .requested
        case .none: relationship = .notFollowing
        }
        return (relationship, followsViewer: !inc.isEmpty)
    }

    /// Follower/following counts for a profile header. Visible even on a
    /// private profile the viewer hasn't been accepted by yet (see
    /// `profile_follow_counts` in the migration).
    func followCounts(profileId: String) async throws -> (followers: Int, following: Int) {
        struct Row: Decodable { let followerCount: Int; let followingCount: Int
            enum CodingKeys: String, CodingKey { case followerCount = "follower_count"; case followingCount = "following_count" }
        }
        let row: Row = try await SupabaseService.shared.client
            .rpc("profile_follow_counts", params: ["p_user_id": AnyJSON.string(profileId)])
            .single()
            .execute()
            .value
        return (row.followerCount, row.followingCount)
    }

    /// Pending follow requests awaiting the current user's approval, for a
    /// "requests" inbox. TODO: page this once it's wired into a real screen.
    func pendingRequests(forFolloweeId userId: String) async throws -> [Follow] {
        try await SupabaseService.shared.client
            .from("follows")
            .select("follower_id, followee_id, status, created_at, responded_at")
            .eq("followee_id", value: userId)
            .eq("status", value: FollowStatus.pending.rawValue)
            .order("created_at", ascending: false)
            .execute()
            .value
    }

    // MARK: - Writes (all via RPC -- see file header)

    /// Returns the resulting status: `.accepted` immediately for a public
    /// profile, `.pending` for a private one.
    @discardableResult
    func follow(followerId: String, followeeId: String) async throws -> FollowStatus {
        let params: [String: AnyJSON] = [
            "p_follower_id": .string(followerId),
            "p_followee_id": .string(followeeId)
        ]
        let raw: String = try await SupabaseService.shared.client
            .rpc("follow_user", params: params)
            .execute()
            .value
        return FollowStatus(rawValue: raw) ?? .accepted
    }

    func unfollow(followerId: String, followeeId: String) async throws {
        try await SupabaseService.shared.client
            .rpc("unfollow_user", params: [
                "p_follower_id": AnyJSON.string(followerId),
                "p_followee_id": AnyJSON.string(followeeId)
            ])
            .execute()
    }

    /// Cancel a follow request the viewer sent that's still pending. Same RPC
    /// as `unfollow` -- deleting a 'pending' row is exactly cancelling a
    /// request -- kept as a separate method name so call sites read intent.
    func cancelRequest(followerId: String, followeeId: String) async throws {
        try await unfollow(followerId: followerId, followeeId: followeeId)
    }

    func acceptRequest(followeeId: String, followerId: String) async throws {
        try await SupabaseService.shared.client
            .rpc("accept_follow_request", params: [
                "p_followee_id": AnyJSON.string(followeeId),
                "p_follower_id": AnyJSON.string(followerId)
            ])
            .execute()
    }

    func rejectRequest(followeeId: String, followerId: String) async throws {
        try await SupabaseService.shared.client
            .rpc("reject_follow_request", params: [
                "p_followee_id": AnyJSON.string(followeeId),
                "p_follower_id": AnyJSON.string(followerId)
            ])
            .execute()
    }

    func removeFollower(followeeId: String, followerId: String) async throws {
        try await SupabaseService.shared.client
            .rpc("remove_follower", params: [
                "p_followee_id": AnyJSON.string(followeeId),
                "p_follower_id": AnyJSON.string(followerId)
            ])
            .execute()
    }

    func block(blockerId: String, blockedId: String) async throws {
        try await SupabaseService.shared.client
            .rpc("block_user", params: [
                "p_blocker_id": AnyJSON.string(blockerId),
                "p_blocked_id": AnyJSON.string(blockedId)
            ])
            .execute()
    }

    func unblock(blockerId: String, blockedId: String) async throws {
        try await SupabaseService.shared.client
            .rpc("unblock_user", params: [
                "p_blocker_id": AnyJSON.string(blockerId),
                "p_blocked_id": AnyJSON.string(blockedId)
            ])
            .execute()
    }
}

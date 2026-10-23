import Foundation
import Supabase

/// Following, blocking, reporting, privacy, and reads of other people's
/// profiles. Every call is a MAIN RPC from
/// supabase/migrations/20260928_social_graph_APPLIED_MAIN_DB.sql. Reads check
/// visibility server-side; writes take the caller from the session, so no
/// method here sends "who I am".
@MainActor
final class SocialService {
    static let shared = SocialService()
    private init() {}

    private var client: SupabaseClient { SupabaseService.shared.client }
    private func owner(_ id: String) -> [String: AnyJSON] { ["p_owner": .string(id)] }
    private func target(_ id: String) -> [String: AnyJSON] { ["p_target": .string(id)] }

    // MARK: - Profile reads

    /// Nil when the profile doesn't exist or its owner blocked the caller.
    func summary(of userId: String) async throws -> ProfileSummary? {
        let rows: [ProfileSummary] = try await client
            .rpc("profile_summary", params: owner(userId))
            .execute()
            .value
        return rows.first
    }

    /// The profile's orb. Shown even on a private account, like a profile photo.
    func orb(of userId: String) async -> AestheticProfile? {
        guard let response = try? await client.rpc("profile_orb", params: owner(userId)).execute()
        else { return nil }
        return try? JSONDecoder().decode(AestheticProfile.self, from: response.data)
    }

    /// Unlocked stamps only. Locked-stamp progress is personal and not shown.
    func stamps(of userId: String) async -> [StampWithDefinition] {
        struct Row: Decodable {
            let id: FlexId
            let stamp_id: FlexId
            let issued_at: String?
            let source_type: String?
            let metadata: [String: AnyJSON]?
        }
        do {
            let response = try await client.rpc("profile_stamps", params: owner(userId)).execute()
            let rows = try JSONDecoder().decode([Row].self, from: response.data)
            guard !rows.isEmpty else { return [] }
            let defs = try await StampsViewModel.fetchDefinitions()
            let defById = Dictionary(defs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return rows.compactMap { row in
                guard let def = defById[row.stamp_id.stringValue] else { return nil }
                var bin: String? = nil
                if case .string(let value)? = row.metadata?["bin"] { bin = value }
                let userStamp = UserStamp(
                    id: row.id.stringValue,
                    stampId: row.stamp_id.stringValue,
                    issuedAt: row.issued_at.flatMap { iso.date(from: $0) },
                    sourceType: row.source_type,
                    bin: bin
                )
                return StampWithDefinition(id: def.id, userStamp: userStamp, definition: def)
            }
        } catch {
            print("[SocialService] stamps failed: \(error)")
            return []
        }
    }

    /// Everything they liked (thumbs up), newest first: buildings plus lore,
    /// plaques, wiki entries and places. Empty when private and you don't
    /// follow them, or when blocked (the RPC returns nothing).
    func liked(of userId: String) async -> [SavedRef] {
        struct Row: Decodable {
            let kind: String
            let ref_id: String
            let title: String?
            let address: String?
            let lat: Double?
            let lng: Double?
            let building_bbl: String?
            let building_bin: String?
        }
        let rows: [Row] = (try? await client.rpc("profile_liked", params: owner(userId)).execute().value) ?? []

        // Buildings resolve in one batch; order is the RPC's (newest first).
        let buildingKeys: [LikesService.Key] = rows.compactMap { row in
            guard row.kind == "building", let bbl = row.building_bbl else { return nil }
            return LikesService.Key(bin: row.building_bin, bbl: bbl)
        }
        let resolved = await LikesService.resolve(buildingKeys)
        var buildingByBbl: [String: SavedRef] = [:]
        for r in resolved where buildingByBbl[r.bbl] == nil { buildingByBbl[r.bbl] = r.ref }

        var refs: [SavedRef] = rows.compactMap { row in
            if row.kind == "building" {
                return row.building_bbl.flatMap { buildingByBbl[$0] }
            }
            guard let kind = SavedRef.Kind(rawValue: row.kind) else { return nil }
            return SavedRef(kind: kind, refId: row.ref_id, title: row.title ?? "",
                            address: row.address, lat: row.lat, lng: row.lng)
        }
        await WishlistService.shared.resolveImages(&refs)
        return refs
    }

    /// Public lists only. Private lists never leave their owner.
    func lists(of userId: String) async -> [ProfileListSummary] {
        (try? await client.rpc("profile_lists", params: owner(userId)).execute().value) ?? []
    }

    // MARK: Saved lists (someone else's public list, kept in yours)

    /// Lists you saved, newest first, with their owners.
    func savedLists() async -> [ProfileListSummary] {
        (try? await client.rpc("my_saved_lists").execute().value) ?? []
    }

    /// True once saved. Fails on your own, private or hidden lists.
    func saveList(_ listId: String) async -> Bool {
        do {
            try await client.rpc("save_list", params: ["p_list_id": AnyJSON.string(listId)]).execute()
            return true
        } catch {
            print("[SocialService] save list failed: \(error)")
            return false
        }
    }

    func unsaveList(_ listId: String, userId: String) async -> Bool {
        do {
            try await client.from("list_saves").delete()
                .eq("user_id", value: userId).eq("list_id", value: listId).execute()
            return true
        } catch {
            return false
        }
    }

    func isListSaved(_ listId: String, userId: String) async -> Bool {
        struct Row: Decodable { let list_id: String }
        let rows: [Row] = (try? await client.from("list_saves").select("list_id")
            .eq("user_id", value: userId).eq("list_id", value: listId).limit(1)
            .execute().value) ?? []
        return !rows.isEmpty
    }

    /// How many people saved your list. Nil for anyone but the owner.
    func listSaveCount(_ listId: String) async -> Int? {
        try? await client.rpc("list_save_count", params: ["p_list_id": AnyJSON.string(listId)]).execute().value
    }

    func listItems(listId: String) async -> [ProfileListItem] {
        (try? await client
            .rpc("profile_list_items", params: ["p_list_id": AnyJSON.string(listId)])
            .execute()
            .value) ?? []
    }

    func followers(of userId: String) async -> [PersonRow] {
        (try? await client.rpc("profile_followers", params: owner(userId)).execute().value) ?? []
    }

    func following(of userId: String) async -> [PersonRow] {
        (try? await client.rpc("profile_following", params: owner(userId)).execute().value) ?? []
    }

    /// Needs at least two characters; shorter queries return nothing.
    func search(_ query: String) async -> [PersonRow] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        return (try? await client
            .rpc("search_profiles", params: ["p_query": AnyJSON.string(trimmed)])
            .execute()
            .value) ?? []
    }

    /// People to offer after "@": any length from 0 (people you follow
    /// first, then everyone). Nil when the call failed (mention_candidates
    /// not on MAIN yet), so the caller can fall back to `search`.
    func mentionCandidates(_ query: String) async -> [PersonRow]? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return try? await client
            .rpc("mention_candidates", params: ["p_query": AnyJSON.string(trimmed)])
            .execute()
            .value
    }

    /// Who liked a post, if you can see the post. Blocked people are left out.
    func likers(of postId: String) async -> [PersonRow] {
        (try? await client
            .rpc("post_likers", params: ["p_post_id": AnyJSON.string(postId)])
            .execute()
            .value) ?? []
    }

    // MARK: - Your own graph

    func followRequests() async -> [PersonRow] {
        (try? await client.rpc("my_follow_requests").execute().value) ?? []
    }

    func blockedUsers() async -> [PersonRow] {
        (try? await client.rpc("my_blocked_users").execute().value) ?? []
    }

    // MARK: - Writes

    /// Returns the new relationship: `.following` for a public account,
    /// `.requested` for a private one.
    func follow(_ userId: String) async throws -> FollowRelationship {
        do {
            let status: String = try await client
                .rpc("follow_user", params: target(userId))
                .execute()
                .value
            PostHogService.shared.capture("user_followed", properties: ["status": status])
            return status == "pending" ? .requested : .following
        } catch {
            throw SocialError(error)
        }
    }

    /// Also cancels a pending request.
    func unfollow(_ userId: String) async throws {
        do {
            try await client.rpc("unfollow_user", params: target(userId)).execute()
        } catch {
            throw SocialError(error)
        }
    }

    func respond(to followerId: String, accept: Bool) async throws {
        do {
            try await client.rpc("respond_follow_request", params: [
                "p_follower": AnyJSON.string(followerId),
                "p_accept": AnyJSON.bool(accept)
            ]).execute()
        } catch {
            throw SocialError(error)
        }
    }

    func removeFollower(_ followerId: String) async throws {
        do {
            try await client.rpc("remove_follower", params: ["p_follower": AnyJSON.string(followerId)]).execute()
        } catch {
            throw SocialError(error)
        }
    }

    func block(_ userId: String) async throws {
        do {
            try await client.rpc("block_user", params: target(userId)).execute()
        } catch {
            throw SocialError(error)
        }
    }

    func unblock(_ userId: String) async throws {
        do {
            try await client.rpc("unblock_user", params: target(userId)).execute()
        } catch {
            throw SocialError(error)
        }
    }

    func report(_ userId: String, reason: String) async throws {
        do {
            try await client.rpc("report_user", params: [
                "p_target": AnyJSON.string(userId),
                "p_reason": AnyJSON.string(reason)
            ]).execute()
        } catch {
            throw SocialError(error)
        }
    }

    func setPrivate(_ isPrivate: Bool) async throws {
        do {
            try await client.rpc("set_profile_private", params: ["p_private": AnyJSON.bool(isPrivate)]).execute()
        } catch {
            throw SocialError(error)
        }
    }
}

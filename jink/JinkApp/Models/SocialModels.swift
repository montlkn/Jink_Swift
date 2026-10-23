import Foundation

/// The viewer's side of a follow, as `profile_summary` reports it.
enum FollowRelationship: String, Decodable {
    case isSelf = "self"
    case none
    case requested
    case following
}

/// One row of `profile_summary`: header, relationship and stat counts for a
/// profile in a single round trip. Content counts are nil when the viewer may
/// not see the content (a private account they don't follow). Scans are not
/// here; they live on the BUILDINGS project.
struct ProfileSummary: Decodable, Identifiable {
    let id: String
    let username: String?
    let totalXp: Int
    let level: Int
    let levelTitle: String?
    let levelTier: String?
    let streak: Int
    let isPrivate: Bool
    let followerCount: Int
    let followingCount: Int
    let relationship: FollowRelationship
    let followsYou: Bool
    let youBlocked: Bool
    let canView: Bool
    let postCount: Int?
    let stampCount: Int?
    let likedCount: Int?
    let listCount: Int?
    let contributionCount: Int?

    enum CodingKeys: String, CodingKey {
        case id = "user_id"
        case username
        case totalXp = "total_xp"
        case level
        case levelTitle = "level_title"
        case levelTier = "level_tier"
        case streak
        case isPrivate = "is_private"
        case followerCount = "follower_count"
        case followingCount = "following_count"
        case relationship
        case followsYou = "follows_you"
        case youBlocked = "you_blocked"
        case canView = "can_view"
        case postCount = "post_count"
        case stampCount = "stamp_count"
        case likedCount = "liked_count"
        case listCount = "list_count"
        case contributionCount = "contribution_count"
    }

    /// Same copy for every unnamed account, matching the feed.
    var displayName: String { username ?? "Explorer" }

    func with(relationship: FollowRelationship, followerDelta: Int = 0) -> ProfileSummary {
        ProfileSummary(
            id: id, username: username, totalXp: totalXp, level: level,
            levelTitle: levelTitle, levelTier: levelTier, streak: streak,
            isPrivate: isPrivate, followerCount: max(0, followerCount + followerDelta),
            followingCount: followingCount, relationship: relationship,
            followsYou: followsYou, youBlocked: youBlocked, canView: canView,
            postCount: postCount, stampCount: stampCount, likedCount: likedCount,
            listCount: listCount, contributionCount: contributionCount
        )
    }

    init(id: String, username: String?, totalXp: Int, level: Int, levelTitle: String?,
         levelTier: String?, streak: Int, isPrivate: Bool, followerCount: Int,
         followingCount: Int, relationship: FollowRelationship, followsYou: Bool,
         youBlocked: Bool, canView: Bool, postCount: Int?, stampCount: Int?,
         likedCount: Int?, listCount: Int?, contributionCount: Int?) {
        self.id = id; self.username = username; self.totalXp = totalXp; self.level = level
        self.levelTitle = levelTitle; self.levelTier = levelTier; self.streak = streak
        self.isPrivate = isPrivate; self.followerCount = followerCount
        self.followingCount = followingCount; self.relationship = relationship
        self.followsYou = followsYou; self.youBlocked = youBlocked; self.canView = canView
        self.postCount = postCount; self.stampCount = stampCount; self.likedCount = likedCount
        self.listCount = listCount; self.contributionCount = contributionCount
    }
}

/// A person in a list: followers, following, search results, requests,
/// blocked users. Every source returns `user_id` and `username`; the rest are
/// optional because not every source carries them.
struct PersonRow: Decodable, Identifiable, Hashable {
    let id: String
    let username: String?
    let primaryArchetype: String?
    let isPrivate: Bool

    enum CodingKeys: String, CodingKey {
        case id = "user_id"
        case username
        case primaryArchetype = "primary_archetype"
        case isPrivate = "is_private"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        username = try c.decodeIfPresent(String.self, forKey: .username)
        primaryArchetype = try c.decodeIfPresent(String.self, forKey: .primaryArchetype)
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
    }

    var displayName: String { username ?? "Explorer" }
}

/// A public list on someone's profile.
struct ProfileListSummary: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let tagline: String?
    let mood: String?
    let buildingCount: Int
    let loreCount: Int
    let venueCount: Int
    /// Set only on lists you saved from someone else (`my_saved_lists`).
    var ownerId: String? = nil
    var ownerUsername: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, tagline, mood
        case buildingCount = "building_count"
        case loreCount = "lore_count"
        case venueCount = "venue_count"
        case ownerId = "owner_id"
        case ownerUsername = "owner_username"
    }

    var itemCount: Int { buildingCount + loreCount + venueCount }
}

/// One item on a public list: a building, a piece of lore, or a venue.
struct ProfileListItem: Decodable, Identifiable, Hashable {
    let itemType: String
    let refId: String
    let title: String?
    let subtitle: String?
    let summary: String?
    let lat: Double?
    let lng: Double?
    let imageUrl: String?
    let descriptors: [String]?
    let comment: String?

    enum CodingKeys: String, CodingKey {
        case itemType = "item_type"
        case refId = "ref_id"
        case title, subtitle, summary, lat, lng
        case imageUrl = "image_url"
        case descriptors, comment
    }

    var id: String { "\(itemType):\(refId)" }

    /// Rendered with the Liked card, which already knows every kind.
    var savedRef: SavedRef {
        let kind: SavedRef.Kind
        switch itemType {
        case "building": kind = .building
        case "venue", "spot": kind = .venue
        default:         kind = .lore
        }
        return SavedRef(kind: kind, refId: refId, title: title ?? "",
                        address: subtitle, lat: lat, lng: lng, imageURL: imageUrl)
    }
}

/// User-facing failures from the follow/block RPCs.
enum SocialError: LocalizedError {
    case usernameRequired
    case unavailable
    case rateLimited
    case failed

    var errorDescription: String? {
        switch self {
        case .usernameRequired: return "Pick a username first."
        case .unavailable:      return "This profile isn't available."
        case .rateLimited:      return "You're following a lot right now. Try again later."
        case .failed:           return "Couldn't do that. Check your connection and try again."
        }
    }

    init(_ error: Error) {
        let message = "\(error)"
        if message.contains("username_required") { self = .usernameRequired }
        else if message.contains("not_found") { self = .unavailable }
        else if message.contains("rate_limited") { self = .rateLimited }
        else { self = .failed }
    }
}

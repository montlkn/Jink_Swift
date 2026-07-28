import Foundation
import Supabase


/// A community post — user-pinned observation, memory, or find shown on the explore map for all users
struct CommunityPost: Identifiable, Decodable {
    let id: String
    let userId: String
    let imageUrl: String
    let caption: String
    let latitude: Double?
    let longitude: Double?
    let buildingBbl: String?
    let createdAt: Date?
    let isFlagged: Bool
    let placeName: String?
    let likeCount: Int
    let linkUrl: String?

    enum CodingKeys: String, CodingKey {
        case id
        case userId = "user_id"
        case imageUrl = "image_url"
        case caption
        case latitude, longitude
        case buildingBbl = "building_bbl"
        case createdAt = "created_at"
        case isFlagged = "is_flagged"
        case placeName = "place_name"
        case likeCount = "like_count"
        case linkUrl = "link_url"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        userId = try c.decode(String.self, forKey: .userId)
        imageUrl = try c.decode(String.self, forKey: .imageUrl)
        caption = (try? c.decode(String.self, forKey: .caption)) ?? ""
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
        buildingBbl = try c.decodeIfPresent(String.self, forKey: .buildingBbl)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        isFlagged = try c.decodeIfPresent(Bool.self, forKey: .isFlagged) ?? false
        placeName = try c.decodeIfPresent(String.self, forKey: .placeName)
        likeCount = (try? c.decode(Int.self, forKey: .likeCount)) ?? 0
        linkUrl = try c.decodeIfPresent(String.self, forKey: .linkUrl)
    }
}

/// Service for community post CRUD
@MainActor
class CommunityPostService {
    static let shared = CommunityPostService()

    func fetchPosts(minLat: Double, maxLat: Double, minLng: Double, maxLng: Double) async throws -> [CommunityPost] {
        let posts: [CommunityPost] = try await SupabaseService.shared.client
            .from("community_posts")
            .select("id, user_id, image_url, caption, latitude, longitude, building_bbl, created_at, is_flagged, place_name, like_count, link_url")
            .gte("latitude", value: minLat)
            .lte("latitude", value: maxLat)
            .gte("longitude", value: minLng)
            .lte("longitude", value: maxLng)
            .order("created_at", ascending: false)
            .limit(50)
            .execute()
            .value
        return posts
    }

    func fetchUserPosts(userId: String) async throws -> [CommunityPost] {
        let posts: [CommunityPost] = try await SupabaseService.shared.client
            .from("community_posts")
            .select("id, user_id, image_url, caption, latitude, longitude, building_bbl, created_at, is_flagged, place_name, like_count, link_url")
            .eq("user_id", value: userId)
            .order("created_at", ascending: false)
            .limit(20)
            .execute()
            .value
        return posts
    }

    func deletePost(id: String) async throws {
        try await SupabaseService.shared.client
            .from("community_posts")
            .delete()
            .eq("id", value: id)
            .execute()
    }

    /// Edit an existing post's caption / place name. Only the owner's rows are
    /// writable (enforced by RLS). Returns nothing — caller updates local state.
    func updatePost(id: String, caption: String, placeName: String?, linkUrl: String? = nil) async throws {
        var payload: [String: AnyJSON] = ["caption": .string(caption)]
        payload["place_name"] = (placeName?.isEmpty == false) ? .string(placeName!) : .null
        payload["link_url"] = (linkUrl?.isEmpty == false) ? .string(linkUrl!) : .null
        try await SupabaseService.shared.client
            .from("community_posts")
            .update(payload)
            .eq("id", value: id)
            .execute()
    }

    func flagPost(id: String) async throws {
        try await SupabaseService.shared.client
            .from("community_posts")
            .update(["is_flagged": AnyJSON.bool(true)])
            .eq("id", value: id)
            .execute()
    }

    func submitPost(
        userId: String? = nil,
        imageData: Data,
        caption: String,
        latitude: Double,
        longitude: Double,
        placeName: String? = nil,
        linkUrl: String? = nil
    ) async throws {
        let fileName = "\(UUID().uuidString).jpg"
        let storagePath = "community-posts/\(fileName)"

        try await SupabaseService.shared.client.storage
            .from("community-posts")
            .upload(storagePath, data: imageData, options: .init(contentType: "image/jpeg"))

        let publicUrl = try SupabaseService.shared.client.storage
            .from("community-posts")
            .getPublicURL(path: storagePath)
            .absoluteString

        var payload: [String: AnyJSON] = [
            "image_url": .string(publicUrl),
            "caption": .string(caption),
            "latitude": .double(latitude),
            "longitude": .double(longitude)
        ]
        if let name = placeName, !name.isEmpty {
            payload["place_name"] = .string(name)
        }
        if let link = linkUrl, !link.isEmpty {
            payload["link_url"] = .string(link)
        }

        try await SupabaseService.shared.client
            .from("community_posts")
            .insert(payload)
            .execute()
    }

    func toggleLike(postId: String, userId: String) async throws -> Bool {
        let params: [String: AnyJSON] = [
            "p_post_id": .string(postId),
            "p_user_id": .string(userId)
        ]
        let response = try await SupabaseService.shared.client
            .rpc("toggle_post_like", params: params)
            .execute()
        let result: Bool = try JSONDecoder().decode(Bool.self, from: response.data)
        return result
    }

    func fetchLikeCount(postId: String) async throws -> Int {
        struct Row: Decodable { let like_count: Int }
        let row: Row = try await SupabaseService.shared.client
            .from("community_posts")
            .select("like_count")
            .eq("id", value: postId)
            .single()
            .execute()
            .value
        return row.like_count
    }

    func hasUserLiked(postId: String, userId: String) async throws -> Bool {
        struct LikeRow: Decodable { let id: String }
        let rows: [LikeRow] = try await SupabaseService.shared.client
            .from("community_post_likes")
            .select("id")
            .eq("post_id", value: postId)
            .eq("user_id", value: userId)
            .limit(1)
            .execute()
            .value
        return !rows.isEmpty
    }
}

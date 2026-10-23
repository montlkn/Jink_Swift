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
    let buildingBin: String?
    let createdAt: Date?
    let isFlagged: Bool
    let placeName: String?
    let likeCount: Int
    let linkUrl: String?
    /// Set only on posts that describe an event. Its presence IS what makes a
    /// post an event — there is no separate kind column to disagree with it.
    let startsAt: Date?
    /// True when `startsAt` carries a real clock time rather than just a day,
    /// so the UI can say "Sat 27" instead of claiming a party starts at 00:00.
    let startsAtHasTime: Bool
    /// Optional event end. May land on the day AFTER `startsAt` — a party that
    /// starts on the 10th at 9pm and ends at 4am ends on the 11th — so it is a
    /// full timestamp, not a time-of-day laid over the start's date.
    let endsAt: Date?
    /// One artist per entry. Stored as a Postgres text[] so it can be linked,
    /// searched and filtered later — a comma-joined string could not be.
    let lineup: [String]?
    /// Spots v1.1: a fixed tag (see `SpotTag`) and who can see the post.
    /// Both nil on rows written before the migration, which read as public.
    let tag: String?
    let visibility: String?

    var isEvent: Bool { startsAt != nil }

    /// When this post stops being shown on the map. Nil for ordinary posts —
    /// they never expire.
    ///
    /// An event with an end expires at that end. Without one it needs a guess,
    /// and the guess is made from the event's own start rather than when it was
    /// posted, so a flyer photographed a week early doesn't vanish before the
    /// party. A start with a clock time gets 24 hours, which carries a 9pm show
    /// through to the following evening. A date-only event is stored at
    /// midnight, so 24h would kill it at the stroke of its own night — it gets
    /// until 6am the next morning instead.
    var expiresAt: Date? {
        guard let startsAt else { return nil }
        if let endsAt { return endsAt }
        let hours = startsAtHasTime ? 24 : Self.dateOnlyGraceHours
        return startsAt.addingTimeInterval(hours * 3600)
    }

    /// 6am the morning after a date-only event's midnight.
    private static let dateOnlyGraceHours: TimeInterval = 30

    /// An event is over once its end (real or inferred) has passed. Used to
    /// drop expired events off the map without deleting anything.
    var isPastEvent: Bool {
        guard let expiresAt else { return false }
        return expiresAt < Date()
    }

    /// An event someone posted that is on tonight: not over, and starting
    /// before 6am tomorrow (a party at 1am is still tonight's). These show
    /// under the map's Tonight chip as well as under Spots.
    var isTonight: Bool {
        guard let startsAt, !isPastEvent else { return false }
        let cal = Calendar.current
        guard let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) else { return false }
        return startsAt < tomorrow.addingTimeInterval(6 * 3600)
    }

    /// Feed ranking for the Posts sheet: brand-new posts always lead (nothing
    /// beats "just posted" for a live map to feel alive), then posts older
    /// than the recency window resurface by likes rather than staying buried
    /// at their post time.
    private static let recencyWindow: TimeInterval = 3 * 3600

    /// Sorts a page for the Posts feed. `[recency window, newest first] +
    /// [everything older, most-liked first, ties broken by newest]`.
    static func feedSorted(_ posts: [CommunityPost]) -> [CommunityPost] {
        let now = Date()
        let (fresh, older) = posts.reduce(into: ([CommunityPost](), [CommunityPost]())) { acc, post in
            let age = now.timeIntervalSince(post.createdAt ?? now)
            if age <= recencyWindow { acc.0.append(post) } else { acc.1.append(post) }
        }
        let freshSorted = fresh.sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
        let olderSorted = older.sorted {
            if $0.likeCount != $1.likeCount { return $0.likeCount > $1.likeCount }
            return ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast)
        }
        return freshSorted + olderSorted
    }

    enum CodingKeys: String, CodingKey {
        case id
        case userId = "user_id"
        case imageUrl = "image_url"
        case caption
        case latitude, longitude
        case buildingBbl = "building_bbl"
        case buildingBin = "building_bin"
        case createdAt = "created_at"
        case isFlagged = "is_flagged"
        case placeName = "place_name"
        case likeCount = "like_count"
        case linkUrl = "link_url"
        case startsAt = "starts_at"
        case startsAtHasTime = "starts_at_has_time"
        case endsAt = "ends_at"
        case lineup
        case tag, visibility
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
        buildingBin = try c.decodeIfPresent(String.self, forKey: .buildingBin)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        isFlagged = try c.decodeIfPresent(Bool.self, forKey: .isFlagged) ?? false
        placeName = try c.decodeIfPresent(String.self, forKey: .placeName)
        likeCount = (try? c.decode(Int.self, forKey: .likeCount)) ?? 0
        linkUrl = try c.decodeIfPresent(String.self, forKey: .linkUrl)
        startsAt = try c.decodeIfPresent(Date.self, forKey: .startsAt)
        startsAtHasTime = try c.decodeIfPresent(Bool.self, forKey: .startsAtHasTime) ?? false
        endsAt = try c.decodeIfPresent(Date.self, forKey: .endsAt)
        lineup = try c.decodeIfPresent([String].self, forKey: .lineup)
        tag = try c.decodeIfPresent(String.self, forKey: .tag)
        visibility = try c.decodeIfPresent(String.self, forKey: .visibility)
    }
}

/// Spots v1.1 tags. Raw values match the `community_posts_tag_check`
/// constraint in supabase/migrations/20261006_spots_v11.sql.
enum SpotTag: String, CaseIterable, Identifiable {
    case smokeSpot = "smoke_spot", rooftop, view, quiet, sunset, date, haunted, event
    var id: String { rawValue }
    var label: String {
        switch self {
        case .smokeSpot: return "Smoke spot"
        case .rooftop: return "Rooftop"
        case .view: return "View"
        case .quiet: return "Quiet"
        case .sunset: return "Sunset"
        case .date: return "Date"
        case .haunted: return "Haunted"
        case .event: return "Event"
        }
    }

    /// Display label for any stored tag: a fixed tag's label, or a custom
    /// one as typed ("late night bodega").
    static func label(for raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if let tag = SpotTag(rawValue: raw) { return tag.label }
        return raw.prefix(1).uppercased() + raw.dropFirst()
    }

    /// A typed category, cleaned for storage: lowercase, single spaces,
    /// 2 to 24 characters. Nil if nothing usable is left.
    static func custom(_ text: String) -> String? {
        let cleaned = text.lowercased()
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            .joined(separator: " ")
        let cut = String(cleaned.prefix(24))
        return cut.count >= 2 ? cut : nil
    }
}

/// Who sees a spot. Enforced by the `community_posts_read` RLS policy, not
/// by the client.
enum SpotVisibility: String, CaseIterable, Identifiable {
    case onlyMe = "private", friends, everyone = "public"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .onlyMe: return "Only me"
        case .friends: return "Friends"
        case .everyone: return "Everyone"
        }
    }
}

/// Service for community post CRUD
@MainActor
class CommunityPostService {
    static let shared = CommunityPostService()

    /// One column list, used by every read. Kept in a single place because it
    /// had already drifted between the two fetches once.
    private static let baseColumns = """
    id, user_id, image_url, caption, latitude, longitude, building_bbl, building_bin, \
    created_at, is_flagged, place_name, like_count, link_url, starts_at, \
    starts_at_has_time, ends_at, lineup
    """

    /// Spots v1.1 columns are read only for testers, so builds stay working on
    /// a server where supabase/migrations/20261006_spots_v11.sql hasn't run.
    static var postColumns: String {
        FeatureFlags.shared.spotsV11 ? baseColumns + ", tag, visibility" : baseColumns
    }

    func fetchPosts(minLat: Double, maxLat: Double, minLng: Double, maxLng: Double) async throws -> [CommunityPost] {
        let posts: [CommunityPost] = try await SupabaseService.shared.client
            .from("community_posts")
            .select(Self.postColumns)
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

    /// Spots for a search: caption or place name contains the query, or (for
    /// testers, once tags exist) the query names a tag. Newest first.
    func searchSpots(query: String, limit: Int = 8) async throws -> [CommunityPost] {
        // PostgREST filter syntax treats , ( ) as structure; keep words only.
        let q = query.lowercased()
            .filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "'" }
            .trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        var clauses = ["caption.ilike.%\(q)%", "place_name.ilike.%\(q)%"]
        if FeatureFlags.shared.spotsV11,
           let tag = SpotTag.allCases.first(where: {
               $0.label.lowercased() == q || $0.rawValue.replacingOccurrences(of: "_", with: " ") == q
                   || q.contains($0.label.lowercased())
           }) {
            clauses.append("tag.eq.\(tag.rawValue)")
        } else if FeatureFlags.shared.spotsV11 {
            // Custom categories are stored as typed.
            clauses.append("tag.ilike.%\(q)%")
        }
        let posts: [CommunityPost] = try await SupabaseService.shared.client
            .from("community_posts")
            .select(Self.postColumns)
            .or(clauses.joined(separator: ","))
            .order("created_at", ascending: false)
            .limit(limit)
            .execute()
            .value
        return posts.filter { !$0.isPastEvent && !$0.isFlagged }
    }

    func fetchPost(id: String) async throws -> CommunityPost {
        try await SupabaseService.shared.client
            .from("community_posts")
            .select(Self.postColumns)
            .eq("id", value: id)
            .single()
            .execute()
            .value
    }

    /// Global, non-bbox feed for the Posts sheet. Chronological with upvote
    /// resurfacing: new posts always lead, then within a trailing window
    /// engagement re-sorts. Done client-side over a single ranked page rather
    /// than a DB view — the row count here (community feed, not the buildings
    /// table) is small enough that a `hot_score` column would be premature.
    /// One page of a feed. `hasMore` and `cursor` come from the rows the
    /// database returned, BEFORE ended events are dropped: deciding from the
    /// filtered list hid "Load more" whenever an ended event was on the page
    /// (30 fetched, 26 shown, and "26 < 30" read as "that's all").
    struct FeedPage {
        let posts: [CommunityPost]
        let hasMore: Bool
        /// The oldest created_at fetched: where the next page starts.
        let cursor: Date?
    }

    private static func page(_ raw: [CommunityPost], limit: Int) -> FeedPage {
        FeedPage(posts: raw.filter { !$0.isPastEvent },
                 hasMore: raw.count >= limit,
                 cursor: raw.compactMap(\.createdAt).min())
    }

    func fetchGlobalFeed(before: Date? = nil, limit: Int = 30) async throws -> FeedPage {
        var query = SupabaseService.shared.client
            .from("community_posts")
            .select(Self.postColumns)
        if let before {
            query = query.lt("created_at", value: Self.timestampFormatter.string(from: before))
        }
        let posts: [CommunityPost] = try await query
            .order("created_at", ascending: false)
            .limit(limit)
            .execute()
            .value
        return Self.page(posts, limit: limit)
    }

    /// 200, not 20: the Passport's "YOUR SPOTS · 20" was the cap, not the count.
    func fetchUserPosts(userId: String, limit: Int = 200) async throws -> [CommunityPost] {
        let posts: [CommunityPost] = try await SupabaseService.shared.client
            .from("community_posts")
            .select(Self.postColumns)
            .eq("user_id", value: userId)
            .order("created_at", ascending: false)
            .limit(limit)
            .execute()
            .value
        return posts
    }

    /// Posts from the caller and everyone they follow (accepted only), newest
    /// first. `following_feed` is SECURITY INVOKER, so community_posts RLS still
    /// filters every row: private, blocked and flagged posts never come back.
    func fetchFollowingFeed(before: Date? = nil, limit: Int = 30) async throws -> FeedPage {
        let params: [String: AnyJSON] = [
            "p_before": before.map { .string(Self.timestampFormatter.string(from: $0)) } ?? .null,
            "p_limit": .integer(limit)
        ]
        let posts: [CommunityPost] = try await SupabaseService.shared.client
            .rpc("following_feed", params: params)
            .execute()
            .value
        return Self.page(posts, limit: limit)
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

    /// Relink your own spot to another building, or to none (`bin` nil).
    /// Needs `building_bin`/`building_bbl` in the column grant on MAIN
    /// (20261023_spot_building_fix_MAIN.sql).
    func setPostBuilding(id: String, bin: String?, bbl: String?) async -> Bool {
        let payload: [String: AnyJSON] = [
            "building_bin": bin.map { .string($0) } ?? .null,
            "building_bbl": bbl.map { .string($0) } ?? .null,
        ]
        do {
            try await SupabaseService.shared.client
                .from("community_posts").update(payload).eq("id", value: id).execute()
            return true
        } catch {
            print("[CommunityPostService] relink failed: \(error)")
            return false
        }
    }

    /// Someone else's spot is linked to the wrong building: tell us, with the
    /// one they think it is (nil = no building at all).
    func reportPostBuilding(id: String, suggestedBin: String?) async -> Bool {
        do {
            try await SupabaseService.shared.client
                .rpc("report_spot_building", params: [
                    "p_post_id": AnyJSON.string(id),
                    "p_suggested_bin": suggestedBin.map { .string($0) } ?? .null,
                ])
                .execute()
            return true
        } catch {
            print("[CommunityPostService] building report failed: \(error)")
            return false
        }
    }

    /// Via a definer RPC: the own-row update policy blocks flagging anyone
    /// else's post, and owners can't write is_flagged directly.
    func flagPost(id: String) async throws {
        try await SupabaseService.shared.client
            .rpc("flag_community_post", params: ["p_post_id": AnyJSON.string(id)])
            .execute()
    }

    /// Post an observation, or — when `startsAt` is non-nil — an event.
    /// Returns the new row's id so the caller can key XP off it.
    @discardableResult
    func submitPost(
        userId: String? = nil,
        imageData: Data,
        caption: String,
        latitude: Double,
        longitude: Double,
        buildingBin: String? = nil,
        placeName: String? = nil,
        linkUrl: String? = nil,
        startsAt: Date? = nil,
        startsAtHasTime: Bool = false,
        endsAt: Date? = nil,
        lineup: [String]? = nil,
        tag: String? = nil,
        visibility: String? = nil
    ) async throws -> String {
        let fileName = "\(UUID().uuidString).jpg"
        let storagePath = "community-posts/\(fileName)"

        try await SupabaseService.shared.client.storage
            .from("community-posts")
            .upload(storagePath, data: imageData, options: .init(contentType: "image/jpeg"))

        let publicUrl = try SupabaseService.shared.client.storage
            .from("community-posts")
            .getPublicURL(path: storagePath)
            .absoluteString

        // The server owns tiers, rate limits, the 10-minute same-building
        // dedupe, and XP — the client can no longer insert this table directly.
        let params: [String: AnyJSON] = [
            "p_image_url": .string(publicUrl),
            "p_caption": .string(caption),
            "p_lat": .double(latitude),
            "p_lng": .double(longitude),
            "p_building_bin": (buildingBin?.isEmpty == false) ? .string(buildingBin!) : .null,
            "p_place_name": (placeName?.isEmpty == false) ? .string(placeName!) : .null,
            "p_link_url": (linkUrl?.isEmpty == false) ? .string(linkUrl!) : .null,
            "p_starts_at": startsAt.map { .string(Self.timestampFormatter.string(from: $0)) } ?? .null,
            "p_starts_at_has_time": .bool(startsAtHasTime),
            // Only meaningful alongside a start, and the DB CHECK agrees.
            "p_ends_at": (endsAt != nil && startsAt != nil) ? .string(Self.timestampFormatter.string(from: endsAt!)) : .null,
            "p_lineup": (lineup?.isEmpty == false) ? .array(lineup!.map { .string($0) }) : .null
        ]
        // Sent only when set (testers on v1.1), so a server without the
        // spots_v11 migration still accepts every other build's posts.
        var allParams = params
        if let tag { allParams["p_tag"] = .string(tag) }
        if let visibility { allParams["p_visibility"] = .string(visibility) }

        do {
            let id: String = try await SupabaseService.shared.client
                .rpc("submit_post", params: allParams)
                .execute()
                .value
            return id
        } catch {
            if "\(error)".contains("rate_limited") {
                throw NSError(
                    domain: "CommunityPostService", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "You're posting a lot right now. Give it a moment."]
                )
            }
            throw error
        }
    }

    /// Postgres wants an ISO-8601 timestamp; the Supabase encoder would
    /// otherwise hand it a bare number.
    private static let timestampFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    func toggleLike(postId: String, userId: String) async throws -> Bool {
        let params: [String: AnyJSON] = [
            "p_post_id": .string(postId),
            "p_user_id": .string(userId)
        ]
        let response = try await SupabaseService.shared.client
            .rpc("toggle_post_like", params: params)
            .execute()
        let result: Bool = try JSONDecoder().decode(Bool.self, from: response.data)
        if result {
            PostHogService.shared.capture("post_liked", properties: ["post_id": postId])
        }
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

    // MARK: - Comments

    func fetchComments(postId: String) async throws -> [CommunityPostComment] {
        let rows: [CommunityPostComment] = try await SupabaseService.shared.client
            .from("community_post_comments")
            .select("*")
            .eq("post_id", value: postId)
            .order("created_at", ascending: true)
            .execute()
            .value
        return rows
    }

    /// Batch-fetch usernames for a set of comment authors. Follows the same
    /// separate-query pattern other services use — no embedded FK joins.
    func fetchCommenterProfiles(userIds: [String]) async throws -> [String: String] {
        guard !userIds.isEmpty else { return [:] }
        struct Row: Decodable { let id: String; let username: String? }
        let rows: [Row] = try await SupabaseService.shared.client
            .from("profiles")
            .select("id, username")
            .in("id", values: Array(Set(userIds)))
            .execute()
            .value
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.username ?? "Explorer") })
    }

    @discardableResult
    func addComment(postId: String, userId: String, body: String) async throws -> CommunityPostComment {
        let payload: [String: AnyJSON] = [
            "post_id": .string(postId),
            "user_id": .string(userId),
            "body": .string(body)
        ]
        let rows: [CommunityPostComment] = try await SupabaseService.shared.client
            .from("community_post_comments")
            .insert(payload)
            .select("*")
            .execute()
            .value
        guard let comment = rows.first else {
            throw NSError(domain: "CommunityPostService", code: 1, userInfo: [NSLocalizedDescriptionKey: "No comment returned"])
        }
        return comment
    }

    /// Change your own comment's text. Nil when nothing was updated (not
    /// yours, the edit SQL not applied, a failed call, or over 500 characters).
    /// Only `body` is sent: the edit grant covers that column alone.
    func updateComment(id: String, body: String) async -> CommunityPostComment? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...500).contains(trimmed.count) else { return nil }
        let rows: [CommunityPostComment]? = try? await SupabaseService.shared.client
            .from("community_post_comments")
            .update(["body": AnyJSON.string(trimmed)])
            .eq("id", value: id)
            .select("*")
            .execute()
            .value
        return rows?.first
    }

    /// True only when a row was actually deleted. RLS lets you delete only
    /// your own comment, and a blocked delete is not an error, just zero rows,
    /// so the deleted row is asked back to tell the two apart.
    func deleteComment(id: String) async -> Bool {
        struct Row: Decodable { let id: String }
        let rows: [Row]? = try? await SupabaseService.shared.client
            .from("community_post_comments")
            .delete()
            .eq("id", value: id)
            .select("id")
            .execute()
            .value
        return !(rows ?? []).isEmpty
    }
}

/// A comment left on a community post.
struct CommunityPostComment: Identifiable, Decodable {
    let id: String
    let postId: String
    let userId: String
    var body: String
    let createdAt: Date?
    /// Set by MAIN when the author changes the text (mark_comment_edited).
    /// Optional, and comments are fetched with "*", so they still load before
    /// 20261017d_comment_edit_MAIN.sql adds the column.
    var editedAt: Date? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case postId = "post_id"
        case userId = "user_id"
        case body
        case createdAt = "created_at"
        case editedAt = "edited_at"
    }
}

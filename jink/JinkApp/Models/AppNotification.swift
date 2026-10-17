import Foundation
import Supabase

/// A row of MAIN's `notifications` table. Written server-side only (the
/// `notify_engagement` and `notify_follow` triggers); the client can select
/// and mark its own rows read, nothing else.
struct AppNotification: Identifiable, Decodable {
    let id: String
    let actorId: String?
    /// "like" | "comment" | "follow" | "follow_request" | "follow_accepted"
    /// | "mention" (an @name in a spot's caption; notify_mention on MAIN)
    /// | "comment_thread" (a comment on a spot you commented on too).
    /// Var so an accepted request can become "follow" locally, as it does
    /// on the server.
    var type: String
    let postId: String?
    var readAt: Date?
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case actorId = "actor_id"
        case type
        case postId = "post_id"
        case readAt = "read_at"
        case createdAt = "created_at"
    }
}

@MainActor
final class NotificationsService {
    static let shared = NotificationsService()
    private init() {}

    func fetchRecent(limit: Int = 50) async throws -> [AppNotification] {
        try await SupabaseService.shared.client
            .from("notifications")
            .select("id, actor_id, type, post_id, read_at, created_at")
            .order("created_at", ascending: false)
            .limit(limit)
            .execute()
            .value
    }

    func unreadCount() async throws -> Int {
        let response = try await SupabaseService.shared.client
            .from("notifications")
            .select("id", head: true, count: .exact)
            .is("read_at", value: nil)
            .execute()
        return response.count ?? 0
    }

    /// Returns false (and logs) on failure instead of swallowing it — an RLS
    /// grant that no-ops the UPDATE (0 rows affected, still 200/204) looks
    /// identical to success unless something checks. See
    /// supabase/migrations/20260926c_notifications_read_policy_MAIN_DB.sql.
    @discardableResult
    func markRead(ids: [String]) async -> Bool {
        guard !ids.isEmpty else { return true }
        do {
            try await SupabaseService.shared.client
                .from("notifications")
                .update(["read_at": AnyJSON.string(ISO8601DateFormatter().string(from: Date()))])
                .in("id", values: ids)
                .execute()
            return true
        } catch {
            print("[Notifications] markRead failed: \(error)")
            return false
        }
    }

    @discardableResult
    func markAllRead() async -> Bool {
        do {
            try await SupabaseService.shared.client
                .from("notifications")
                .update(["read_at": AnyJSON.string(ISO8601DateFormatter().string(from: Date()))])
                .is("read_at", value: nil)
                .execute()
            return true
        } catch {
            print("[Notifications] markAllRead failed: \(error)")
            return false
        }
    }
}

import Foundation
import Supabase

// Cross-app community contributions store. A single generic overlay on MAIN
// (`community_contributions`) that any surface speaking SavedRef.Kind can read
// and write. Canonical DB records are never touched — contributions are shown
// ALONGSIDE and clearly marked. No verification gate (per product decision);
// guardrails are signed-in-to-write, owner-edits-own, and flag-to-hide.
//
// @Observable singleton mirroring WishlistService / ListStorageService: an
// in-memory per-entity cache the sheets observe, mutated in place on write.
@Observable
final class CommunityContributionService {
    static let shared = CommunityContributionService()
    private init() {}

    /// Distinct flags that hide a contribution. Matches the lore-event flow.
    static let flagThreshold = 3

    /// Cache keyed by "entityType:entityId" → contributions, freshest first.
    private var cache: [String: [CommunityContribution]] = [:]
    /// Cache keyed by "entityType:entityId" → photos, upload order.
    private var photoCache: [String: [CommunityContributionPhoto]] = [:]
    /// userId → username, resolved once for write-time attribution.
    private var usernameCache: [String: String] = [:]

    private func key(_ entityType: String, _ entityId: String) -> String {
        "\(entityType):\(entityId)"
    }

    /// Synchronous read of whatever is cached for an entity (may be empty until
    /// `load` completes). Reading this from a view body makes it observe changes.
    func contributions(entityType: String, entityId: String) -> [CommunityContribution] {
        cache[key(entityType, entityId)] ?? []
    }

    /// Group an entity's contributions by field_key, each list freshest-first.
    /// The freshest is the display primary; the rest are the expandable alternates.
    func grouped(entityType: String, entityId: String) -> [String: [CommunityContribution]] {
        Dictionary(grouping: contributions(entityType: entityType, entityId: entityId),
                   by: { $0.fieldKey })
    }

    // MARK: - Load

    /// Fetch all live contributions for an entity into the cache, freshest first.
    @MainActor
    func load(entityType: String, entityId: String) async {
        guard !entityId.isEmpty else { return }
        do {
            let rows: [CommunityContribution] = try await SupabaseService.shared.client
                .from("community_contributions")
                .select("id,entity_type,entity_id,field_key,value,user_id,author_name,created_at")
                .eq("entity_type", value: entityType)
                .eq("entity_id", value: entityId)
                .is("hidden_at", value: nil)
                .order("created_at", ascending: false)
                .execute()
                .value
            cache[key(entityType, entityId)] = rows
        } catch {
            print("[CommunityContributionService] load failed for \(entityType):\(entityId) — \(error)")
        }
    }

    /// Synchronous read of whatever photos are cached for an entity.
    func photos(entityType: String, entityId: String) -> [CommunityContributionPhoto] {
        photoCache[key(entityType, entityId)] ?? []
    }

    /// Fetch all photos attached to this entity's "photo" contributions. Call
    /// after `load` so the photo-typed contribution ids are already cached.
    @MainActor
    func loadPhotos(entityType: String, entityId: String) async {
        let contribIds = contributions(entityType: entityType, entityId: entityId)
            .filter { $0.fieldKey == ContributableFields.photo.key }
            .map(\.id)
        let k = key(entityType, entityId)
        guard !contribIds.isEmpty else { photoCache[k] = []; return }
        do {
            let rows: [CommunityContributionPhoto] = try await SupabaseService.shared.client
                .from("community_contribution_photos")
                .select("id,contribution_id,image_url,position,user_id,created_at")
                .in("contribution_id", values: contribIds)
                .order("position", ascending: true)
                .execute()
                .value
            photoCache[k] = rows
        } catch {
            print("[CommunityContributionService] loadPhotos failed for \(entityType):\(entityId) — \(error)")
        }
    }

    /// Resolve (and cache) the caller's username for write-time attribution.
    /// Returns nil when they have none — submit then stores the "explorer" label.
    @MainActor
    func authorName(for userId: String) async -> String? {
        if let cached = usernameCache[userId] { return cached }
        struct Row: Decodable { let username: String? }
        do {
            let rows: [Row] = try await SupabaseService.shared.client
                .from("profiles")
                .select("username")
                .eq("id", value: userId)
                .limit(1)
                .execute()
                .value
            if let n = rows.first?.username, !n.isEmpty { usernameCache[userId] = n; return n }
            return nil
        } catch {
            return nil
        }
    }

    // MARK: - Submit

    /// Insert a new contribution and refresh the entity's cache. `authorName` is
    /// the contributor's username (denormalised for attribution); pass nil to
    /// store the "explorer" fallback. Returns success.
    @MainActor
    @discardableResult
    func submit(
        entityType: String,
        entityId: String,
        fieldKey: String,
        value: String,
        userId: String,
        authorName: String?
    ) async -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !entityId.isEmpty else { return false }

        struct Insert: Encodable {
            let entity_type: String
            let entity_id: String
            let field_key: String
            let value: String
            let user_id: String
            let author_name: String
        }
        let handle = (authorName?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? "explorer"
        do {
            // Select back so an RLS-blocked insert (0 rows) reports failure
            // rather than looking like success.
            let inserted: [CommunityContribution] = try await SupabaseService.shared.client
                .from("community_contributions")
                .insert(Insert(
                    entity_type: entityType, entity_id: entityId,
                    field_key: fieldKey, value: trimmed,
                    user_id: userId, author_name: handle
                ), returning: .representation)
                .select("id,entity_type,entity_id,field_key,value,user_id,author_name,created_at")
                .execute()
                .value
            guard let row = inserted.first else {
                print("[CommunityContributionService] submit matched 0 rows — write blocked")
                return false
            }
            // Prepend to cache (freshest first) so the UI reflects it instantly.
            let k = key(entityType, entityId)
            cache[k] = [row] + (cache[k] ?? [])
            return true
        } catch {
            print("[CommunityContributionService] submit failed — \(error)")
            return false
        }
    }

    /// Create a "photo" contribution row, then upload each image and attach it.
    /// `caption`, if given, is stored as the contribution's value; otherwise a
    /// placeholder is used since `value` is non-null on the parent row.
    @MainActor
    @discardableResult
    func submitPhotos(
        entityType: String,
        entityId: String,
        images: [Data],
        caption: String?,
        userId: String,
        authorName: String?
    ) async -> Bool {
        guard !images.isEmpty, !entityId.isEmpty else { return false }
        let handle = (authorName?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? "explorer"
        let trimmedCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmedCaption?.isEmpty == false) ? trimmedCaption! : "Photo"

        struct Insert: Encodable {
            let entity_type: String
            let entity_id: String
            let field_key: String
            let value: String
            let user_id: String
            let author_name: String
        }
        do {
            let inserted: [CommunityContribution] = try await SupabaseService.shared.client
                .from("community_contributions")
                .insert(Insert(
                    entity_type: entityType, entity_id: entityId,
                    field_key: ContributableFields.photo.key, value: value,
                    user_id: userId, author_name: handle
                ), returning: .representation)
                .select("id,entity_type,entity_id,field_key,value,user_id,author_name,created_at")
                .execute()
                .value
            guard let row = inserted.first else {
                print("[CommunityContributionService] submitPhotos contribution insert matched 0 rows")
                return false
            }

            var photoRows: [CommunityContributionPhoto] = []
            for (i, data) in images.enumerated() {
                let fileName = "\(UUID().uuidString).jpg"
                let storagePath = "\(row.id)/\(fileName)"
                try await SupabaseService.shared.client.storage
                    .from("community-contribution-photos")
                    .upload(storagePath, data: data, options: .init(contentType: "image/jpeg"))
                let publicUrl = try SupabaseService.shared.client.storage
                    .from("community-contribution-photos")
                    .getPublicURL(path: storagePath).absoluteString

                struct PhotoInsert: Encodable {
                    let contribution_id: String
                    let image_url: String
                    let position: Int
                    let user_id: String
                }
                let inserted: [CommunityContributionPhoto] = try await SupabaseService.shared.client
                    .from("community_contribution_photos")
                    .insert(PhotoInsert(
                        contribution_id: row.id, image_url: publicUrl, position: i, user_id: userId
                    ), returning: .representation)
                    .select("id,contribution_id,image_url,position,user_id,created_at")
                    .execute()
                    .value
                if let p = inserted.first { photoRows.append(p) }
            }
            guard !photoRows.isEmpty else {
                print("[CommunityContributionService] submitPhotos — all photo inserts failed")
                return false
            }

            let k = key(entityType, entityId)
            cache[k] = [row] + (cache[k] ?? [])
            photoCache[k] = (photoCache[k] ?? []) + photoRows
            return true
        } catch {
            print("[CommunityContributionService] submitPhotos failed — \(error)")
            return false
        }
    }

    // MARK: - Edit / delete own

    /// Edit the value of the caller's own contribution. RLS gates to the owner.
    @MainActor
    @discardableResult
    func updateMine(_ contribution: CommunityContribution, newValue: String) async -> Bool {
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            struct Row: Decodable { let id: String }
            let updated: [Row] = try await SupabaseService.shared.client
                .from("community_contributions")
                .update(["value": trimmed, "updated_at": ISO8601DateFormatter().string(from: Date())])
                .eq("id", value: contribution.id)
                .select("id")
                .execute()
                .value
            guard !updated.isEmpty else { return false }
            mutateCache(for: contribution) { list in
                if let i = list.firstIndex(where: { $0.id == contribution.id }) {
                    list[i] = contribution.withValue(trimmed)
                }
            }
            return true
        } catch {
            print("[CommunityContributionService] updateMine failed — \(error)")
            return false
        }
    }

    /// Delete the caller's own contribution. RLS gates to the owner.
    @MainActor
    @discardableResult
    func deleteMine(_ contribution: CommunityContribution) async -> Bool {
        do {
            try await SupabaseService.shared.client
                .from("community_contributions")
                .delete()
                .eq("id", value: contribution.id)
                .execute()
            mutateCache(for: contribution) { list in
                list.removeAll { $0.id == contribution.id }
            }
            return true
        } catch {
            print("[CommunityContributionService] deleteMine failed — \(error)")
            return false
        }
    }

    // MARK: - Flag

    enum FlagResult { case recorded, unpublished, alreadyFlagged }

    /// Flag someone else's contribution. At `flagThreshold` distinct flags the
    /// row is hidden server-side; we drop it from the local cache on that verdict.
    @MainActor
    func flag(_ contribution: CommunityContribution, userId: String, reason: String?) async -> FlagResult {
        let params: [String: AnyJSON] = [
            "p_contribution_id": .string(contribution.id),
            "p_user_id": .string(userId),
            "p_reason": reason.map { .string($0) } ?? .null,
            "p_threshold": .integer(Self.flagThreshold)
        ]
        struct RPCResult: Decodable { let status: String }
        do {
            let rows: [RPCResult] = try await SupabaseService.shared.client
                .rpc("flag_community_contribution", params: params)
                .execute()
                .value
            switch rows.first?.status {
            case "unpublished":
                mutateCache(for: contribution) { $0.removeAll { $0.id == contribution.id } }
                return .unpublished
            case "already_flagged":
                return .alreadyFlagged
            default:
                return .recorded
            }
        } catch {
            print("[CommunityContributionService] flag failed — \(error)")
            // Treat transport failure as recorded so the UI still thanks the user.
            return .recorded
        }
    }

    // MARK: - Helpers

    private func mutateCache(for c: CommunityContribution, _ transform: (inout [CommunityContribution]) -> Void) {
        let k = key(c.entityType, c.entityId)
        var list = cache[k] ?? []
        transform(&list)
        cache[k] = list
    }
}

private extension CommunityContribution {
    /// Copy with a new value (cache-local echo of an edit).
    func withValue(_ v: String) -> CommunityContribution {
        CommunityContribution(
            id: id, entityType: entityType, entityId: entityId, fieldKey: fieldKey,
            value: v, userId: userId, authorName: authorName, createdAt: createdAt
        )
    }
}

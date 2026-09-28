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

    /// Write result carrying the real failure text. A bare Bool hid the cause
    /// (missing storage bucket, RLS block, absent table) behind one generic
    /// string, which is why photo submits were undiagnosable.
    enum SubmitOutcome: Equatable {
        /// Carries the XP this contribution actually earned — 0 when the user
        /// had already been paid for this (entity, field) pair.
        case success(xp: Int)
        case failure(String)

        var ok: Bool { if case .success = self { return true }; return false }
        var xpAwarded: Int {
            if case .success(let xp) = self { return xp }
            return 0
        }
        var message: String? {
            if case .failure(let m) = self { return m }
            return nil
        }
    }

    /// Turn a thrown Supabase error into something a human can act on, keeping
    /// the raw text so the console line and the inline error agree.
    static func describe(_ error: Error, context: String) -> String {
        let raw = String(describing: error)
        let lower = raw.lowercased()
        if lower.contains("bucket not found") || lower.contains("bucket_not_found") {
            return "Photo storage bucket 'community-contribution-photos' is missing. (\(context))"
        }
        if lower.contains("row-level security") || lower.contains("violates row-level") || lower.contains("unauthorized") || lower.contains("42501") {
            return "Upload was rejected by storage/table permissions. (\(context))"
        }
        if lower.contains("does not exist") || lower.contains("pgrst205") || lower.contains("42p01") {
            return "A contributions table is missing on the database. (\(context))"
        }
        if let e = error as? LocalizedError, let d = e.errorDescription, !d.isEmpty {
            return "\(context): \(d)"
        }
        return "\(context): \(raw)"
    }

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
    ) async -> SubmitOutcome {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure("Nothing to submit — the value is empty.") }
        guard !entityId.isEmpty else { return .failure("No subject picked for this contribution.") }

        struct Insert: Encodable {
            let entity_type: String
            let entity_id: String
            let field_key: String
            let value: String
            let user_id: String
            let author_name: String
        }
        let handle = (authorName?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? "explorer"
        // A field someone had already filled makes this a correction, which is
        // worth more than filling a blank. Read it BEFORE the insert.
        let hadPrior = contributions(entityType: entityType, entityId: entityId)
            .contains { $0.fieldKey == fieldKey }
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
                print("[CommunityContributionService] submit matched 0 rows — write blocked by RLS")
                return .failure("The write was blocked (0 rows returned) — check community_contributions RLS.")
            }
            // Prepend to cache (freshest first) so the UI reflects it instantly.
            let k = key(entityType, entityId)
            cache[k] = [row] + (cache[k] ?? [])
            let xp = await ProgressService.shared.awardCommunityContributionXP(
                userId: userId, entityType: entityType, entityId: entityId,
                fieldKey: fieldKey, hadPriorValue: hadPrior
            )
            return .success(xp: xp)
        } catch {
            print("[CommunityContributionService] submit failed — \(error)")
            return .failure(Self.describe(error, context: "contribution insert"))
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
    ) async -> SubmitOutcome {
        guard !images.isEmpty else { return .failure("No photo data to upload (the image couldn't be encoded).") }
        guard !entityId.isEmpty else { return .failure("No subject picked for this contribution.") }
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
        // Step 1: the parent contribution row.
        let row: CommunityContribution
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
            guard let first = inserted.first else {
                print("[CommunityContributionService] submitPhotos parent insert matched 0 rows — RLS block")
                return .failure("The photo entry was blocked (0 rows) — check community_contributions RLS.")
            }
            row = first
        } catch {
            print("[CommunityContributionService] submitPhotos parent insert failed — \(error)")
            return .failure(Self.describe(error, context: "photo contribution insert"))
        }

        // Step 2: upload each image, then attach it. Failures are captured per
        // image with their real text instead of collapsing into a bool.
        var photoRows: [CommunityContributionPhoto] = []
        var firstFailure: String? = nil
        for (i, data) in images.enumerated() {
            let fileName = "\(UUID().uuidString).jpg"
            let storagePath = "\(row.id)/\(fileName)"
            do {
                try await SupabaseService.shared.client.storage
                    .from(Self.photoBucket)
                    .upload(storagePath, data: data, options: .init(contentType: "image/jpeg"))
            } catch {
                print("[CommunityContributionService] photo upload failed (bucket \(Self.photoBucket), path \(storagePath)) — \(error)")
                if firstFailure == nil { firstFailure = Self.describe(error, context: "storage upload") }
                continue
            }
            do {
                let publicUrl = try SupabaseService.shared.client.storage
                    .from(Self.photoBucket)
                    .getPublicURL(path: storagePath).absoluteString

                struct PhotoInsert: Encodable {
                    let contribution_id: String
                    let image_url: String
                    let position: Int
                    let user_id: String
                }
                let insertedPhotos: [CommunityContributionPhoto] = try await SupabaseService.shared.client
                    .from("community_contribution_photos")
                    .insert(PhotoInsert(
                        contribution_id: row.id, image_url: publicUrl, position: i, user_id: userId
                    ), returning: .representation)
                    .select("id,contribution_id,image_url,position,user_id,created_at")
                    .execute()
                    .value
                if let p = insertedPhotos.first {
                    photoRows.append(p)
                } else if firstFailure == nil {
                    print("[CommunityContributionService] photo row insert matched 0 rows — RLS block")
                    firstFailure = "The photo row was blocked (0 rows) — check community_contribution_photos RLS."
                }
            } catch {
                print("[CommunityContributionService] photo row insert failed — \(error)")
                if firstFailure == nil { firstFailure = Self.describe(error, context: "photo row insert") }
            }
        }

        guard !photoRows.isEmpty else {
            // Nothing landed: drop the orphan parent row so the ledger doesn't
            // fill with empty "Photo" entries every time an upload fails.
            _ = try? await SupabaseService.shared.client
                .from("community_contributions")
                .delete()
                .eq("id", value: row.id)
                .execute()
            return .failure(firstFailure ?? "The photo upload didn't complete.")
        }

        let k = key(entityType, entityId)
        cache[k] = [row] + (cache[k] ?? [])
        photoCache[k] = (photoCache[k] ?? []) + photoRows
        let xp = await ProgressService.shared.awardCommunityContributionXP(
            userId: userId, entityType: entityType, entityId: entityId,
            fieldKey: ContributableFields.photo.key, hadPriorValue: false
        )
        return .success(xp: xp)
    }

    /// Storage bucket holding contribution photos (public read).
    static let photoBucket = "community-contribution-photos"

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

    /// Delete the caller's own contribution. RLS gates to the owner. Any photos
    /// hanging off it go too, and the XP it earned is clawed back so
    /// delete-and-resubmit can't launder around the one-award-per-field rule.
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
            let k = key(contribution.entityType, contribution.entityId)
            photoCache[k]?.removeAll { $0.contributionId == contribution.id }
            mine.removeAll { $0.contribution.id == contribution.id }
            await ProgressService.shared.revokeCommunityContributionXP(
                userId: contribution.userId,
                entityType: contribution.entityType,
                entityId: contribution.entityId,
                fieldKey: contribution.fieldKey
            )
            return true
        } catch {
            print("[CommunityContributionService] deleteMine failed — \(error)")
            return false
        }
    }

    /// Delete a single photo off a photo contribution, leaving the rest intact.
    /// The parent row is only removed when its last image goes — an empty
    /// "Photo" entry is noise on both the building sheet and the ledger.
    @MainActor
    @discardableResult
    func deleteMyPhoto(_ photo: CommunityContributionPhoto, parent: CommunityContribution) async -> Bool {
        do {
            try await SupabaseService.shared.client
                .from("community_contribution_photos")
                .delete()
                .eq("id", value: photo.id)
                .execute()
        } catch {
            print("[CommunityContributionService] deleteMyPhoto failed — \(error)")
            return false
        }

        // Best-effort storage cleanup — the row is already gone either way.
        if let path = Self.storagePath(from: photo.imageUrl) {
            _ = try? await SupabaseService.shared.client.storage
                .from(Self.photoBucket)
                .remove(paths: [path])
        }

        let k = key(parent.entityType, parent.entityId)
        photoCache[k]?.removeAll { $0.id == photo.id }

        // How many images the parent still has, according to whichever local
        // inventory we actually have. `mine` (the ledger) is authoritative when
        // present; photoCache only when it was loaded for this entity.
        var remaining: Int? = nil
        if let i = mine.firstIndex(where: { $0.contribution.id == parent.id }) {
            mine[i].photos.removeAll { $0.id == photo.id }
            remaining = mine[i].photos.count
        } else if let cached = photoCache[k] {
            remaining = cached.filter { $0.contributionId == parent.id }.count
        }

        // Only drop the parent when its LAST image is confirmed gone. Treating
        // an absent inventory as "empty" is what made deleting one photo take
        // the whole set with it — the ledger loads `mine`, never photoCache.
        if remaining == 0 {
            await deleteMine(parent)
        }
        return true
    }

    /// Recover the object path inside the bucket from a public URL.
    private static func storagePath(from urlString: String) -> String? {
        guard let range = urlString.range(of: "/\(photoBucket)/") else { return nil }
        let path = String(urlString[range.upperBound...])
        return path.isEmpty ? nil : path.removingPercentEncoding ?? path
    }

    // MARK: - The user's own ledger

    /// One row of the contributions page: what was contributed, to what, plus
    /// any images. `subjectTitle` is resolved lazily — the DB row only stores
    /// the entity id, so names are looked up per kind after the fetch.
    struct MyContribution: Identifiable, Equatable {
        var contribution: CommunityContribution
        var photos: [CommunityContributionPhoto] = []
        var subjectTitle: String? = nil
        var subjectAddress: String? = nil
        var subjectLat: Double? = nil
        var subjectLng: Double? = nil
        var id: String { contribution.id }

        var kind: SavedRef.Kind? { SavedRef.Kind(rawValue: contribution.entityType) }
        var fieldLabel: String { ContributableFields.label(forKey: contribution.fieldKey) }
        var isPhoto: Bool { contribution.fieldKey == ContributableFields.photo.key }
        /// What to show as the subject line — a resolved name, else the raw id.
        var subjectDisplay: String {
            if let t = subjectTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !t.isEmpty, t != "0" { return t }
            if let a = subjectAddress, !a.isEmpty { return a }
            return contribution.entityId
        }
    }

    /// The signed-in user's contributions, freshest first. Observed by the page.
    private(set) var mine: [MyContribution] = []
    private(set) var mineLoaded = false

    /// Load every contribution this user has made, with photos and resolved
    /// subject names. Buildings resolve off the BUILDINGS project; lore/plaque/
    /// wiki and places resolve off their own tables on MAIN.
    @MainActor
    func loadMine(userId: String) async {
        do {
            mine = try await fetchContributions(userId: userId)
            mineLoaded = true
        } catch {
            print("[CommunityContributionService] loadMine failed — \(error)")
            mineLoaded = true
        }
    }

    /// Any user's visible contributions with photos and subject names, without
    /// touching `mine`. RLS returns only non-hidden rows for someone else.
    func fetchContributions(userId: String) async throws -> [MyContribution] {
        let rows: [CommunityContribution] = try await SupabaseService.shared.client
            .from("community_contributions")
            .select("id,entity_type,entity_id,field_key,value,user_id,author_name,created_at")
            .eq("user_id", value: userId)
            .is("hidden_at", value: nil)
            .order("created_at", ascending: false)
            .execute()
            .value

        var items = rows.map { MyContribution(contribution: $0) }

        // Photos, one round-trip for every photo-typed contribution.
        let photoIds = rows
            .filter { $0.fieldKey == ContributableFields.photo.key }
            .map(\.id)
        if !photoIds.isEmpty {
            // Not `try?` — swallowing this is why photo cards rendered empty
            // with no way to tell an RLS block from a genuinely orphan row.
            var photos: [CommunityContributionPhoto] = []
            do {
                photos = try await SupabaseService.shared.client
                    .from("community_contribution_photos")
                    .select("id,contribution_id,image_url,position,user_id,created_at")
                    .in("contribution_id", values: photoIds)
                    .order("position", ascending: true)
                    .execute()
                    .value
            } catch {
                print("[CommunityContributionService] loadMine photos failed for \(photoIds.count) contributions — \(error)")
            }
            if photos.isEmpty {
                print("[CommunityContributionService] loadMine: \(photoIds.count) photo contributions have 0 attached images")
            }
            let byParent = Dictionary(grouping: photos, by: { $0.contributionId })
            for i in items.indices {
                items[i].photos = byParent[items[i].contribution.id] ?? []
            }
        }

        await resolveSubjects(&items)
        return items
    }

    /// Fill in subject names/coords per entity kind, batched by kind.
    private func resolveSubjects(_ items: inout [MyContribution]) async {
        func ids(_ kind: SavedRef.Kind) -> [String] {
            Array(Set(items.filter { $0.contribution.entityType == kind.rawValue }
                           .map { $0.contribution.entityId }))
                .filter { !$0.isEmpty }
        }

        // Buildings — BUILDINGS project, both raw and .0-suffixed bins.
        let bins = ids(.building)
        var buildingByBin: [String: Building] = [:]
        if !bins.isEmpty {
            let allBins = bins + bins.map { "\($0).0" }
            let rows: [Building] = (try? await SupabaseService.shared.buildingsClient
                .rpc("buildings_by_bins", params: ["p_bins": AnyJSON.array(allBins.map { .string($0.replacingOccurrences(of: ".0", with: "")) })])
                .execute()
                .value) ?? []
            for b in rows {
                buildingByBin[b.bin.replacingOccurrences(of: ".0", with: "")] = b
            }
        }

        // Lore / plaque / wiki all resolve out of `lore_events` on MAIN. Only
        // UUIDs can live there: wiki items from the lore backend carry ids like
        // "wikipedia-97137", and one such value makes Postgres reject the whole
        // `id=in.(…)` with a 400, blanking every lore title alongside it.
        let loreIds = (ids(.lore) + ids(.plaque) + ids(.wiki)).filter { UUID(uuidString: $0) != nil }
        struct LoreRow: Decodable { let id: String; let title: String?; let address: String?; let lat: Double?; let lng: Double? }
        var loreById: [String: LoreRow] = [:]
        if !loreIds.isEmpty {
            let rows: [LoreRow] = (try? await SupabaseService.shared.client
                .from("lore_events")
                .select("id,title,address,lat,lng")
                .in("id", values: loreIds)
                .execute()
                .value) ?? []
            for r in rows { loreById[r.id] = r }
        }

        // Places.
        let placeIds = ids(.place)
        struct PlaceRow: Decodable { let id: String; let name: String?; let borough: String?; let latitude: Double?; let longitude: Double? }
        var placeById: [String: PlaceRow] = [:]
        if !placeIds.isEmpty {
            let rows: [PlaceRow] = (try? await SupabaseService.shared.client
                .from("places")
                .select("id,name,borough,latitude,longitude")
                .in("id", values: placeIds)
                .execute()
                .value) ?? []
            for r in rows { placeById[r.id] = r }
        }

        for i in items.indices {
            let c = items[i].contribution
            switch SavedRef.Kind(rawValue: c.entityType) {
            case .building:
                if let b = buildingByBin[c.entityId.replacingOccurrences(of: ".0", with: "")] {
                    items[i].subjectTitle = b.name
                    items[i].subjectAddress = b.address
                    items[i].subjectLat = b.latitude
                    items[i].subjectLng = b.longitude
                }
            case .lore, .plaque, .wiki:
                if let r = loreById[c.entityId] {
                    items[i].subjectTitle = r.title
                    items[i].subjectAddress = r.address
                    items[i].subjectLat = r.lat
                    items[i].subjectLng = r.lng
                }
            case .place:
                if let r = placeById[c.entityId] {
                    items[i].subjectTitle = r.name
                    items[i].subjectAddress = r.borough
                    items[i].subjectLat = r.latitude
                    items[i].subjectLng = r.longitude
                }
            default:
                break
            }
        }
    }

    /// Local echo of an edit into the `mine` ledger, so the page updates without
    /// a refetch after `updateMine`.
    @MainActor
    func applyEditToMine(id: String, newValue: String) {
        guard let i = mine.firstIndex(where: { $0.contribution.id == id }) else { return }
        mine[i].contribution = mine[i].contribution.withValue(newValue)
    }

    func clearMine() {
        mine = []
        mineLoaded = false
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

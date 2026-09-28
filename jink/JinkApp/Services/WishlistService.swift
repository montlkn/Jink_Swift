import Foundation
import Supabase
import PostgREST

// Unified "WANT" list for every kind of saveable place (buildings, lore,
// plaques, wiki). One @Observable store, one MAIN table `user_wishlist`,
// keyed on (kind, ref_id). The building-facing API (`wishlistedBins`,
// `toggle(building:)`) is kept as thin wrappers so existing callers are
// untouched; new callers use the SavedRef API directly.
@Observable
final class WishlistService {
    static let shared = WishlistService()

    /// Every wanted place, all kinds, newest first.
    private(set) var wishlisted: [SavedRef] = []
    /// `kind:refId` keys for O(1) membership.
    private(set) var keys: Set<String> = []

    private init() {}

    /// Clean bins of the building-kind entries — the map + BuildingInfoView
    /// read this exactly as before.
    var wishlistedBins: Set<String> {
        Set(wishlisted.filter { $0.kind == .building }.map { $0.refId })
    }

    // MARK: - Wire types

    private struct Row: Decodable {
        let kind: String
        let ref_id: String
        let title: String?
        let address: String?
        let lat: Double?
        let lng: Double?
    }

    private struct InsertPayload: Encodable {
        let user_id: String
        let kind: String
        let ref_id: String
        let title: String?
        let address: String?
        let lat: Double?
        let lng: Double?
    }

    // MARK: - Membership

    func contains(_ ref: SavedRef) -> Bool { keys.contains(ref.key) }
    func contains(bin: String) -> Bool {
        keys.contains(SavedRef.Kind.building.rawValue + ":" + bin.replacingOccurrences(of: ".0", with: ""))
    }

    // MARK: - Load / clear

    @discardableResult
    func loadAll(userId: String) async -> [SavedRef] {
        do {
            let rows: [Row] = try await SupabaseService.shared.client
                .from("user_wishlist")
                .select("kind,ref_id,title,address,lat,lng,created_at")
                .eq("user_id", value: userId)
                .order("created_at", ascending: false)
                .execute()
                .value
            var refs: [SavedRef] = rows.compactMap { r in
                guard let kind = SavedRef.Kind(rawValue: r.kind) else { return nil }
                return SavedRef(kind: kind, refId: r.ref_id, title: r.title ?? "",
                                address: r.address, lat: r.lat, lng: r.lng)
            }
            await resolveImages(&refs)
            wishlisted = refs
            keys = Set(refs.map { $0.key })
            return refs
        } catch {
            print("[WishlistService] load failed: \(error)")
            return wishlisted
        }
    }

    /// Fill in thumbnails the wishlist row can't carry. `user_wishlist` stores
    /// no image column, so a saved story came back with imageURL nil and fell
    /// to the kind glyph — a book icon where the building rows show a photo.
    /// Lore, plaques and wiki entries all live in `lore_events`, which does
    /// hold `image_url`, so one batched read repairs every one of them.
    func resolveImages(_ refs: inout [SavedRef]) async {
        await resolveEventImages(&refs)
        let loreKinds: Set<SavedRef.Kind> = [.lore, .plaque, .wiki]
        let ids = Array(Set(refs
            .filter { loreKinds.contains($0.kind) && $0.imageURL == nil }
            .map(\.refId)
            .filter { !$0.isEmpty }))
        guard !ids.isEmpty else { return }

        struct ImageRow: Decodable { let id: String; let image_url: String? }
        let rows: [ImageRow] = (try? await SupabaseService.shared.client
            .from("lore_events")
            .select("id,image_url")
            .in("id", values: ids)
            .execute()
            .value) ?? []

        var urlById: [String: String] = [:]
        for r in rows {
            if let u = r.image_url, !u.isEmpty { urlById[r.id] = u }
        }
        guard !urlById.isEmpty else { return }

        for i in refs.indices where refs[i].imageURL == nil && loreKinds.contains(refs[i].kind) {
            if let u = urlById[refs[i].refId] { refs[i] = refs[i].withImageURL(u) }
        }
    }

    /// Saved events (galleries, film, music, museums) take their image from
    /// `cultural_events`, while the listing still exists.
    private func resolveEventImages(_ refs: inout [SavedRef]) async {
        let ids = Array(Set(refs
            .filter { $0.kind == .culturalEvent && $0.imageURL == nil }
            .map(\.refId)
            .filter { !$0.isEmpty && $0.allSatisfy(\.isNumber) }))
        guard !ids.isEmpty else { return }

        struct ImageRow: Decodable { let id: Int; let image_url: String? }
        let rows: [ImageRow] = (try? await SupabaseService.shared.client
            .from("cultural_events")
            .select("id,image_url")
            .in("id", values: ids)
            .execute()
            .value) ?? []

        var urlById: [String: String] = [:]
        for r in rows {
            if let u = r.image_url, !u.isEmpty { urlById[String(r.id)] = u }
        }
        for i in refs.indices where refs[i].imageURL == nil && refs[i].kind == .culturalEvent {
            if let u = urlById[refs[i].refId] { refs[i] = refs[i].withImageURL(u) }
        }
    }

    func clear() {
        wishlisted = []
        keys = []
    }

    // MARK: - Generic mutation (the real path)

    func add(_ ref: SavedRef, userId: String) async {
        guard !ref.refId.isEmpty, !keys.contains(ref.key) else { return }
        keys.insert(ref.key)
        wishlisted.insert(ref, at: 0)

        let payload = InsertPayload(
            user_id: userId, kind: ref.kind.rawValue, ref_id: ref.refId,
            title: ref.title, address: ref.address, lat: ref.lat, lng: ref.lng
        )
        do {
            try await SupabaseService.shared.client
                .from("user_wishlist")
                .upsert(payload, onConflict: "user_id,kind,ref_id")
                .execute()
            // After the write, not before: the optimistic insert above is rolled
            // back on failure, and an event for a save that did not persist
            // would inflate the save rate.
            PostHogService.shared.wishlistAdded(kind: ref.kind.rawValue, id: ref.refId)
        } catch {
            keys.remove(ref.key)
            wishlisted.removeAll { $0.key == ref.key }
            print("[WishlistService] add failed: \(error)")
        }
    }

    func remove(_ ref: SavedRef, userId: String) async {
        guard keys.contains(ref.key) else { return }
        keys.remove(ref.key)
        wishlisted.removeAll { $0.key == ref.key }
        do {
            try await SupabaseService.shared.client
                .from("user_wishlist")
                .delete()
                .eq("user_id", value: userId)
                .eq("kind", value: ref.kind.rawValue)
                .eq("ref_id", value: ref.refId)
                .execute()
        } catch {
            print("[WishlistService] remove failed: \(error)")
        }
    }

    func toggle(_ ref: SavedRef, userId: String) async {
        if keys.contains(ref.key) {
            await remove(ref, userId: userId)
        } else {
            await add(ref, userId: userId)
        }
    }

    // MARK: - Building convenience (kept for existing callers)

    func toggle(building: Building, userId: String) async {
        await toggle(building.savedRef, userId: userId)
    }
}

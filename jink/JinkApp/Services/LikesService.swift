import Foundation
import Observation
import Supabase
import PostgREST

// Liked = things you gave a thumbs up (LIKE). Separate from the Wishlist
// (WANT), which is WishlistService / `user_wishlist`.
//
// Two tables on MAIN:
// - `user_building_likes`: buildings. The taste engine reads it. Rows are
//   keyed by BBL (or by BIN when the building has none); newer rows also
//   carry `building_bin`. Buildings are looked up by BIN, so a BBL-only row
//   resolves through `buildings_by_bbls` on BUILDINGS.
// - `user_likes`: lore, plaques, wiki entries and places (parks,
//   cemeteries, landmarks). Stores the SavedRef fields, like the wishlist
//   does. Sends NO taste event, so these never move the aesthetic
//   algorithm: only building likes do, where they score as a vector.
//   (Also holds a few rows copied from the old Liked page, e.g. one venue.)
@MainActor
@Observable
final class LikesService {
    static let shared = LikesService()
    private init() {}

    /// Kinds with a LIKE button. Buildings use their own table (and feed
    /// the algorithm); the rest are profile-only likes with no taste event.
    /// Events and venues have no LIKE.
    static let likeableKinds: Set<SavedRef.Kind> = [.building, .lore, .plaque, .wiki, .place]

    /// Everything you liked, newest first.
    private(set) var liked: [SavedRef] = []
    /// SavedRef.key -> the row's building_bbl, the building table's key.
    private var bblByKey: [String: String] = [:]
    private var keys: Set<String> = []

    struct Key: Sendable {
        let bin: String?
        let bbl: String
    }

    func contains(_ ref: SavedRef) -> Bool { keys.contains(ref.key) }

    private struct BuildingRow: Decodable {
        let building_bbl: String
        let building_bin: String?
        let liked_at: String?
    }

    private struct LikeRow: Decodable {
        let kind: String
        let ref_id: String
        let title: String?
        let address: String?
        let lat: Double?
        let lng: Double?
        let created_at: String?
    }

    private struct InsertRow: Encodable {
        let user_id: String
        let kind: String
        let ref_id: String
        let title: String
        let address: String?
        let lat: Double?
        let lng: Double?
    }

    @discardableResult
    func loadAll(userId: String) async -> [SavedRef] {
        let client: SupabaseClient = SupabaseService.shared.client
        do {
            async let buildingRows: [BuildingRow] = client
                .from("user_building_likes")
                .select("building_bbl,building_bin,liked_at")
                .eq("user_id", value: userId)
                .order("liked_at", ascending: false)
                .limit(500)
                .execute()
                .value
            async let otherRows: [LikeRow] = client
                .from("user_likes")
                .select("kind,ref_id,title,address,lat,lng,created_at")
                .eq("user_id", value: userId)
                .order("created_at", ascending: false)
                .limit(500)
                .execute()
                .value
            let (bRows, oRows) = try await (buildingRows, otherRows)

            let resolved = await Self.resolve(bRows.map { Key(bin: $0.building_bin, bbl: $0.building_bbl) })
            // Timestamps as ISO strings sort correctly as text (both UTC).
            let stampByBbl = Dictionary(bRows.map { ($0.building_bbl, $0.liked_at ?? "") },
                                        uniquingKeysWith: { a, _ in a })
            var dated: [(ref: SavedRef, at: String)] = resolved.map { ($0.ref, stampByBbl[$0.bbl] ?? "") }
            var others: [SavedRef] = oRows.compactMap { row in
                guard let kind = SavedRef.Kind(rawValue: row.kind) else { return nil }
                return SavedRef(kind: kind, refId: row.ref_id, title: row.title ?? "",
                                address: row.address, lat: row.lat, lng: row.lng)
            }
            await WishlistService.shared.resolveImages(&others)
            let otherStamps = Dictionary(oRows.map { ("\($0.kind):\($0.ref_id)", $0.created_at ?? "") },
                                         uniquingKeysWith: { a, _ in a })
            dated += others.map { ($0, otherStamps[$0.key] ?? "") }
            dated.sort { $0.at > $1.at }

            liked = dated.map(\.ref)
            keys = Set(liked.map(\.key))
            bblByKey = Dictionary(resolved.map { ($0.ref.key, $0.bbl) }, uniquingKeysWith: { a, _ in a })
        } catch {
            print("[LikesService] load failed: \(error)")
        }
        return liked
    }

    func clear() {
        liked = []
        keys = []
        bblByKey = [:]
    }

    // MARK: - Lore, plaques, wiki, places

    /// LIKE on a lore-family or place sheet. Never sends a taste event. Buildings go through
    /// BuildingInfoViewModel.toggleLike, which also sends the taste event.
    func toggle(_ ref: SavedRef, userId: String) async {
        guard ref.kind != .building, Self.likeableKinds.contains(ref.kind), !ref.refId.isEmpty else { return }
        if keys.contains(ref.key) {
            await remove(ref, userId: userId)
            return
        }
        keys.insert(ref.key)
        liked.insert(ref, at: 0)
        do {
            try await SupabaseService.shared.client
                .from("user_likes")
                .upsert(InsertRow(user_id: userId, kind: ref.kind.rawValue, ref_id: ref.refId,
                                  title: String(ref.title.prefix(300)),
                                  address: ref.address.map { String($0.prefix(300)) },
                                  lat: ref.lat, lng: ref.lng),
                        onConflict: "user_id,kind,ref_id", ignoreDuplicates: true)
                .execute()
        } catch {
            keys.remove(ref.key)
            liked.removeAll { $0.key == ref.key }
            print("[LikesService] like failed: \(error)")
        }
    }

    /// Unlike from the Liked page or a sheet. No taste event, same as
    /// tapping LIKE off on a building.
    func remove(_ ref: SavedRef, userId: String) async {
        guard keys.contains(ref.key) else { return }
        keys.remove(ref.key)
        liked.removeAll { $0.key == ref.key }
        let client: SupabaseClient = SupabaseService.shared.client
        do {
            if ref.kind == .building {
                guard let bbl = bblByKey.removeValue(forKey: ref.key) else { return }
                try await client
                    .from("user_building_likes")
                    .delete()
                    .eq("user_id", value: userId)
                    .eq("building_bbl", value: bbl)
                    .execute()
            } else {
                try await client
                    .from("user_likes")
                    .delete()
                    .eq("user_id", value: userId)
                    .eq("kind", value: ref.kind.rawValue)
                    .eq("ref_id", value: ref.refId)
                    .execute()
            }
        } catch {
            print("[LikesService] remove failed: \(error)")
        }
    }

    // MARK: - Buildings (kept in step with the building sheet's LIKE)

    func noteLiked(_ building: Building, bbl: String) {
        let ref = building.savedRef
        guard !keys.contains(ref.key) else { return }
        liked.insert(ref, at: 0)
        keys.insert(ref.key)
        bblByKey[ref.key] = bbl
    }

    func noteUnliked(bbl: String) {
        let gone = bblByKey.filter { $0.value == bbl }.map(\.key)
        liked.removeAll { gone.contains($0.key) }
        gone.forEach { keys.remove($0); bblByKey[$0] = nil }
    }

    // MARK: - Resolve building rows

    /// Order-preserving. Rows whose building can't be found are dropped.
    static func resolve(_ keys: [Key]) async -> [(ref: SavedRef, bbl: String)] {
        func clean(_ s: String) -> String { s.replacingOccurrences(of: ".0", with: "") }
        // A 7-digit key is a BIN (the like was stored for a building with no BBL).
        func bin(of key: Key) -> String? {
            if let b = key.bin, !b.isEmpty { return clean(b) }
            let k = clean(key.bbl)
            return k.count == 7 ? k : nil
        }
        let bins = keys.compactMap(bin(of:))
        let bbls = keys.filter { bin(of: $0) == nil }.map { clean($0.bbl) }

        async let byBin = BuildingQueryService.shared.buildings(bins: bins)
        async let byBbl = BuildingQueryService.shared.buildings(bbls: bbls)
        let (binRows, bblRows) = await (byBin, byBbl)

        var binMap: [String: Building] = [:]
        for b in binRows { binMap[clean(b.bin)] = b }
        var bblMap: [String: Building] = [:]
        for b in bblRows {
            guard let k = b.bbl.map(clean), bblMap[k] == nil else { continue }
            bblMap[k] = b
        }

        var seen = Set<String>()
        var out: [(ref: SavedRef, bbl: String)] = []
        for key in keys {
            let building = bin(of: key).flatMap { binMap[$0] } ?? bblMap[clean(key.bbl)]
            guard let building else { continue }
            let ref = building.savedRef
            guard seen.insert(ref.key).inserted else { continue }
            out.append((ref, key.bbl))
        }
        return out
    }
}

import Foundation
import Observation
import Supabase
import PostgREST

// Liked = buildings you gave a thumbs up (LIKE on the building sheet), stored
// in MAIN `user_building_likes`. Separate from the Wishlist (WANT), which is
// WishlistService / `user_wishlist`.
//
// A like row is keyed by BBL (or by BIN when the building has none). Newer
// rows also carry `building_bin`. Buildings are looked up by BIN, so a
// BBL-only row is resolved through `buildings_by_bbls` on BUILDINGS.
@MainActor
@Observable
final class LikesService {
    static let shared = LikesService()
    private init() {}

    /// Your liked buildings, newest first.
    private(set) var liked: [SavedRef] = []
    /// SavedRef.key -> the row's building_bbl, the table's key for deletes.
    private var bblByKey: [String: String] = [:]

    struct Key: Sendable {
        let bin: String?
        let bbl: String
    }

    private struct Row: Decodable {
        let building_bbl: String
        let building_bin: String?
    }

    @discardableResult
    func loadAll(userId: String) async -> [SavedRef] {
        do {
            let rows: [Row] = try await SupabaseService.shared.client
                .from("user_building_likes")
                .select("building_bbl,building_bin")
                .eq("user_id", value: userId)
                .order("liked_at", ascending: false)
                .limit(500)
                .execute()
                .value
            let keys = rows.map { Key(bin: $0.building_bin, bbl: $0.building_bbl) }
            let resolved = await Self.resolve(keys)
            liked = resolved.map(\.ref)
            bblByKey = Dictionary(resolved.map { ($0.ref.key, $0.bbl) }, uniquingKeysWith: { a, _ in a })
        } catch {
            print("[LikesService] load failed: \(error)")
        }
        return liked
    }

    func clear() {
        liked = []
        bblByKey = [:]
    }

    /// Unlike from the Liked page. Same effect as tapping LIKE off on the
    /// building sheet: the row goes, no taste event.
    func remove(_ ref: SavedRef, userId: String) async {
        guard let bbl = bblByKey[ref.key] else { return }
        liked.removeAll { $0.key == ref.key }
        bblByKey[ref.key] = nil
        do {
            try await SupabaseService.shared.client
                .from("user_building_likes")
                .delete()
                .eq("user_id", value: userId)
                .eq("building_bbl", value: bbl)
                .execute()
        } catch {
            print("[LikesService] remove failed: \(error)")
        }
    }

    /// Keep the list current when LIKE is tapped on a building sheet.
    func noteLiked(_ building: Building, bbl: String) {
        let ref = building.savedRef
        guard !liked.contains(where: { $0.key == ref.key }) else { return }
        liked.insert(ref, at: 0)
        bblByKey[ref.key] = bbl
    }

    func noteUnliked(bbl: String) {
        let keys = bblByKey.filter { $0.value == bbl }.map(\.key)
        liked.removeAll { keys.contains($0.key) }
        keys.forEach { bblByKey[$0] = nil }
    }

    // MARK: - Resolve rows to buildings

    /// Order-preserving. Rows whose building can't be found are dropped.
    static func resolve(_ keys: [Key]) async -> [(ref: SavedRef, bbl: String)] {
        func clean(_ s: String) -> String { s.replacingOccurrences(of: ".0", with: "") }
        // A 7-digit key is a BIN (the like was stored before the building had a BBL).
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

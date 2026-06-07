import Foundation
import Supabase
import PostgREST

@Observable
final class WishlistService {
    static let shared = WishlistService()

    private(set) var wishlistedBins: Set<String> = []
    private(set) var wishlistedBuildings: [WishlistRow] = []

    private init() {}

    struct WishlistRow: Identifiable, Decodable, Hashable {
        let bin: String
        let building_name: String?
        let address: String?
        let lat: Double?
        let lng: Double?
        let created_at: String?

        var id: String { bin }
    }

    private struct InsertPayload: Encodable {
        let user_id: String
        let bin: String
        let building_name: String?
        let address: String?
        let lat: Double?
        let lng: Double?
    }

    func contains(bin: String) -> Bool {
        wishlistedBins.contains(bin)
    }

    @discardableResult
    func loadAll(userId: String) async -> [WishlistRow] {
        do {
            let rows: [WishlistRow] = try await SupabaseService.shared.client
                .from("user_wishlist_buildings")
                .select("bin,building_name,address,lat,lng,created_at")
                .eq("user_id", value: userId)
                .order("created_at", ascending: false)
                .execute()
                .value
            wishlistedBuildings = rows
            wishlistedBins = Set(rows.map { $0.bin })
            return rows
        } catch {
            print("[WishlistService] load failed: \(error)")
            return wishlistedBuildings
        }
    }

    func clear() {
        wishlistedBins = []
        wishlistedBuildings = []
    }

    func add(building: Building, userId: String) async {
        let cleanBin = building.bin.replacingOccurrences(of: ".0", with: "")
        guard !cleanBin.isEmpty else { return }
        wishlistedBins.insert(cleanBin)

        let payload = InsertPayload(
            user_id: userId,
            bin: cleanBin,
            building_name: building.name,
            address: building.address,
            lat: building.latitude,
            lng: building.longitude
        )
        do {
            try await SupabaseService.shared.client
                .from("user_wishlist_buildings")
                .upsert(payload, onConflict: "user_id,bin")
                .execute()
            let row = WishlistRow(
                bin: cleanBin,
                building_name: building.name,
                address: building.address,
                lat: building.latitude,
                lng: building.longitude,
                created_at: ISO8601DateFormatter().string(from: Date())
            )
            if !wishlistedBuildings.contains(where: { $0.bin == cleanBin }) {
                wishlistedBuildings.insert(row, at: 0)
            }
        } catch {
            wishlistedBins.remove(cleanBin)
            print("[WishlistService] add failed: \(error)")
        }
    }

    func remove(bin: String, userId: String) async {
        let cleanBin = bin.replacingOccurrences(of: ".0", with: "")
        guard !cleanBin.isEmpty else { return }
        wishlistedBins.remove(cleanBin)
        wishlistedBuildings.removeAll { $0.bin == cleanBin }
        do {
            try await SupabaseService.shared.client
                .from("user_wishlist_buildings")
                .delete()
                .eq("user_id", value: userId)
                .eq("bin", value: cleanBin)
                .execute()
        } catch {
            print("[WishlistService] remove failed: \(error)")
        }
    }

    func toggle(building: Building, userId: String) async {
        let cleanBin = building.bin.replacingOccurrences(of: ".0", with: "")
        if wishlistedBins.contains(cleanBin) {
            await remove(bin: cleanBin, userId: userId)
        } else {
            await add(building: building, userId: userId)
        }
    }
}

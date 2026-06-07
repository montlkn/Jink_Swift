import Foundation
import Supabase

/// Reads and writes the `lore_taste` jsonb column on `profiles`.
/// Mirrors the AestheticService.fetchProfile pattern.
final class LoreTasteService {
    static let shared = LoreTasteService()
    private init() {}

    func fetch(userId: String) async -> LoreTaste? {
        struct Row: Decodable {
            let loreTaste: LoreTaste?
            enum CodingKeys: String, CodingKey { case loreTaste = "lore_taste" }
        }
        let rows: [Row]? = try? await SupabaseService.shared.client
            .from("profiles")
            .select("lore_taste")
            .eq("id", value: userId)
            .limit(1)
            .execute()
            .value
        return rows?.first?.loreTaste
    }

    func save(userId: String, taste: LoreTaste) async throws {
        struct Update: Encodable {
            let loreTaste: LoreTaste
            enum CodingKeys: String, CodingKey { case loreTaste = "lore_taste" }
        }
        try await SupabaseService.shared.client
            .from("profiles")
            .update(Update(loreTaste: taste))
            .eq("id", value: userId)
            .execute()
        print("[LoreTasteService] ✓ Saved picks=\(taste.picks.map { $0.rawValue }.joined(separator: ","))")
    }
}

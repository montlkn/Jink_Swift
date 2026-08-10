import Foundation
import Supabase

/// Reads and writes the `lore_taste` jsonb column on `profiles`.
///
/// **`lore_taste` is UI state, not a model input.** It exists so TuneKitSheet
/// can render what the user actually checked — a checkbox should show what you
/// checked. The signal itself goes into `user_aesthetic_events` as
/// `lore_theme_pick` / `lore_theme_drop`, on the same timeline as every other
/// taste event, and is scored into `user_lore_category_affinity`.
///
/// Before item 6b this column *was* the model: a disjoint jsonb blob that never
/// talked to the aesthetic profile. Two taste systems, no shared history, no
/// decay, and no way for behaviour to ever contradict a stated preference —
/// someone could pick "crime", never open a crime story again, and stay a crime
/// reader forever.
///
/// Lore taste is kept in its **own subspace** rather than folded into the 9-dim
/// archetype vector. Whether architectural taste and lore taste are even the
/// same axes is an open empirical question — someone can love brutalism and
/// hate crime lore — and keeping them apart is what makes it answerable once
/// enough multi-entity events have flowed.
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
        // Diff against what is stored so the events describe the *change*, not
        // the resulting state. Re-emitting every pick on every save would let a
        // user pile up mass just by opening the sheet and hitting done.
        let previous = Set(await fetch(userId: userId)?.picks ?? [])
        let next = Set(taste.picks)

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

        // Best-effort: the stated preference is saved above whether or not the
        // event lands. A failed event costs a little signal; a thrown error
        // here would cost the user their selection.
        await emit(userId: userId, categories: next.subtracting(previous), eventType: "lore_theme_pick")
        await emit(userId: userId, categories: previous.subtracting(next), eventType: "lore_theme_drop")
    }

    private func emit(userId: String, categories: Set<LoreEvent.Category>, eventType: String) async {
        for category in categories {
            try? await AestheticService.shared.record(
                userId: userId,
                entity: .loreTheme,
                entityId: category.rawValue,
                eventType: eventType,
                payload: ["category": category.rawValue, "source": "tune_kit"]
            )
        }
    }
}

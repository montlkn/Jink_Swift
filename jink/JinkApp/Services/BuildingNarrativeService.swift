import Foundation
import Supabase

/// Single source of truth for the building lore narrative shown in every
/// surface (Scan / BuildingInfoView, Explore / BuildingDetailSheet, etc.).
///
/// Reads from the `grok_narratives` cache in the main Supabase project, falls
/// back to a fresh Grok generation, validates the output, and writes it back.
enum BuildingNarrativeService {

    /// Returns a Grok narrative for `building` — cached if available, otherwise
    /// generated fresh and cached. Returns nil only if generation fails AND no
    /// cache row exists. Callers must NOT fall back to `building.description` —
    /// the stale `storytelling` column is no longer ground truth.
    static func fetch(
        for building: Building,
        perception: GrokContext.PerceptionAttributes? = nil
    ) async -> String? {
        let bin = building.bin

        struct NarrativeRow: Decodable { let narrative: String }
        if let rows: [NarrativeRow] = try? await SupabaseService.shared.client
            .from("grok_narratives")
            .select("narrative")
            .eq("bin", value: bin)
            .limit(1)
            .execute()
            .value,
           let cached = rows.first {
            return cached.narrative
        }

        guard let raw = await GrokService.generateBuildingNarrative(
            for: building, perception: perception
        ) else { return nil }

        let cleaned = raw
            .replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard isUsable(cleaned) else { return nil }

        struct NarrativeInsert: Encodable {
            let bin: String
            let narrative: String
        }
        _ = try? await SupabaseService.shared.client
            .from("grok_narratives")
            .upsert(NarrativeInsert(bin: bin, narrative: cleaned))
            .execute()

        return cleaned
    }

    private static func isUsable(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 150 { return false }
        let lower = trimmed.lowercased()
        let normalised = lower.replacingOccurrences(
            of: #"[[:punct:]]"#, with: "", options: .regularExpression
        )
        if normalised.contains("i can only speak to new york") { return false }
        if normalised.contains("thats outside what i can help with") { return false }
        if lower.hasPrefix("i cannot") || lower.hasPrefix("i can't")
            || lower.hasPrefix("i can only") || lower.hasPrefix("i'm sorry")
            || lower.hasPrefix("sorry,") || lower.hasPrefix("that's outside") {
            return false
        }
        return true
    }
}

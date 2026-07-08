import Foundation
import Supabase

/// Single source of truth for the building lore narrative shown in every
/// surface (Scan / BuildingInfoView, Explore / BuildingDetailSheet, etc.).
///
/// Reads from the `grok_narratives` cache in the main Supabase project, falls
/// back to a fresh Grok generation, validates the output, and writes it back.
enum BuildingNarrativeService {

    /// Outcome of a narrative fetch. Distinguishes a real network/API failure
    /// (`.failed` → the UI can offer a RETRY) from a building Grok genuinely
    /// has nothing usable to say about (`.empty` → the quiet "nothing yet"
    /// copy). Before this split every nil collapsed into the same dead-end
    /// string, which hid a whole-app lore outage (a deprecated model 404'ing)
    /// behind "Kit doesn't have anything."
    enum Outcome: Equatable {
        case narrative(String)
        case empty
        case failed
    }

    // In-memory baseline cache — keyed by BIN. Survives the session so
    // re-tapping any building is instant with zero network round-trip.
    private static var memoryCache: [String: String] = [:]

    /// Returns a Grok narrative for `building` — cached if available, otherwise
    /// generated fresh and cached. Returns nil only if generation fails AND no
    /// cache row exists. Callers must NOT fall back to `building.description` —
    /// the stale `storytelling` column is no longer ground truth.
    ///
    /// The narrative is a STABLE, cacheable function of the building plus the
    /// user's durable aesthetic profile. It deliberately does NOT take the
    /// transient `activeMood` or live conversation memory: those skip the cache
    /// and re-generate non-deterministically on every open, which made the same
    /// building read differently across surfaces (scan vs map popup) and on
    /// re-open. Mood remains a map-ranking signal only; conversation memory
    /// lives on the Kit chat surface (`AskMoreSheet`), not the static lore.
    static func fetch(
        for building: Building,
        perception: GrokContext.PerceptionAttributes? = nil,
        aesthetic: AestheticProfile? = nil
    ) async -> String? {
        if case .narrative(let s) = await fetchOutcome(
            for: building, perception: perception, aesthetic: aesthetic
        ) {
            return s
        }
        return nil
    }

    /// Richer variant that reports WHY there's no narrative. Callers that want
    /// a retry affordance (the building detail view) use this; legacy callers
    /// keep the `String?` `fetch` wrapper above.
    static func fetchOutcome(
        for building: Building,
        perception: GrokContext.PerceptionAttributes? = nil,
        aesthetic: AestheticProfile? = nil
    ) async -> Outcome {
        let bin = building.bin

        // In-memory hit — instant, no network.
        if let inMem = memoryCache[bin] {
            return .narrative(inMem)
        }

        struct NarrativeRow: Decodable { let narrative: String }
        let cachedBaselineRows: [NarrativeRow]? = try? await SupabaseService.shared.client
            .from("grok_narratives")
            .select("narrative")
            .eq("bin", value: bin)
            .limit(1)
            .execute()
            .value
        let cachedBaseline: String? = cachedBaselineRows?.first?.narrative

        // Serve the DB cache only when it passes the same usability gate applied
        // at write time. Empty strings, refusal stubs, or truncated rows that
        // pre-date the isUsable check are treated as cache misses so generation
        // is retried rather than served forever.
        if let cached = cachedBaseline, isUsable(cached) {
            memoryCache[bin] = cached
            print("[JINKDIAG] narrative bin=\(bin) SOURCE=db-cache hasSOURCES=\(cached.range(of: "SOURCES:", options: .caseInsensitive) != nil) preview=\(cached.prefix(160))")
            return .narrative(cached)
        } else if cachedBaseline != nil {
            print("[JINKDIAG] narrative bin=\(bin) SOURCE=db-cache REJECTED (failed isUsable) — will regenerate")
        }

        guard let raw = await GrokService.generateBuildingNarrative(
            for: building, perception: perception, aesthetic: aesthetic
        ) else {
            // No usable cache and the Grok call came back nil. For a real NYC
            // building that's overwhelmingly an API/network failure (timeout,
            // non-200 — e.g. a deprecated model 404, out-of-credits 403) rather
            // than genuine emptiness — surface it as `.failed` so the UI can
            // offer RETRY instead of the permanent "nothing yet" dead-end.
            return .failed
        }

        // Keep markdown intact — `narrativeAttributed` parses inline **bold** /
        // _italic_ at render time. (Previously this stripped all * markers,
        // which is why lore rendered as a flat text dump.)
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        print("[JINKDIAG] narrative bin=\(bin) SOURCE=fresh-grok hasSOURCES=\(cleaned.range(of: "SOURCES:", options: .caseInsensitive) != nil) preview=\(cleaned.prefix(220))")
        // Grok answered but the text is a refusal/too-short stub — that IS a
        // genuine "nothing usable to say" case, distinct from a failed call.
        guard isUsable(cleaned) else { return .empty }

        // Persist as the canonical narrative — there was no cached baseline, so
        // this becomes the single source of truth served to every surface.
        struct NarrativeInsert: Encodable {
            let bin: String
            let narrative: String
        }
        do {
            _ = try await SupabaseService.shared.client
                .from("grok_narratives")
                .upsert(NarrativeInsert(bin: bin, narrative: cleaned))
                .execute()
            memoryCache[bin] = cleaned
        } catch {
            print("[BuildingNarrativeService] upsert failed bin=\(bin): \(error)")
        }

        // Phase 3.3.y — DB fact enrichment. Parse the FACTS: tail and backfill
        // nulls on the buildings row. Fire-and-forget; the RPC is idempotent
        // and COALESCE-protected.
        let parts = NarrativeParser.split(cleaned)
        await enrichBuildingFactsIfNeeded(building: building, facts: parts.facts)

        return .narrative(cleaned)
    }

    /// Fire the buildings-DB `enrich_building_facts` RPC for any field where
    /// Grok provided a value AND the local Building shows it missing. Skipped
    /// entirely when Grok emitted nothing useful — most cached buildings will
    /// short-circuit on the first early return.
    private static func enrichBuildingFactsIfNeeded(
        building: Building,
        facts: [String: String]
    ) async {
        // Skip if Grok had nothing to contribute.
        guard !facts.isEmpty else { return }

        // For each field, only forward Grok's value when the local column is
        // currently empty — the SQL function is COALESCE-protected too, but
        // skipping the trip when the row already has the column saves an RPC.
        let architectGap = (building.architect ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        let yearGap = (building.yearBuilt ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        // Building uses `materials` in Swift, `mat_prim` in DB.
        let matGap = (building.materials ?? "").trimmingCharacters(in: .whitespaces).isEmpty

        let architectFromGrok = architectGap ? (facts["architect"] ?? "") : ""
        let yearFromGrok = yearGap ? (facts["year_built"] ?? "") : ""
        let matFromGrok = matGap ? (facts["mat_prim"] ?? "") : ""

        // Nothing to forward — every gap is already covered locally or Grok
        // didn't have it.
        if architectFromGrok.isEmpty && yearFromGrok.isEmpty && matFromGrok.isEmpty {
            return
        }

        var params: [String: AnyJSON] = [
            "in_bin": .string(building.bin)
        ]
        if !architectFromGrok.isEmpty { params["in_architect"] = .string(architectFromGrok) }
        if !yearFromGrok.isEmpty { params["in_year_built"] = .string(yearFromGrok) }
        if !matFromGrok.isEmpty { params["in_mat_prim"] = .string(matFromGrok) }
        do {
            _ = try await SupabaseService.shared.buildingsClient
                .rpc("enrich_building_facts", params: params)
                .execute()
            print("[BuildingNarrativeService] enriched bin=\(building.bin) architect=\(architectFromGrok.isEmpty ? "-" : "y") year=\(yearFromGrok.isEmpty ? "-" : "y") mat=\(matFromGrok.isEmpty ? "-" : "y")")
        } catch {
            print("[BuildingNarrativeService] enrich_building_facts failed: \(error). Run supabase/buildings_enrich_facts.sql.")
        }
    }

    private static func isUsable(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // 150 chars was too aggressive — a genuine but terse 2–3 sentence
        // narrative for a sparsely-documented building (e.g. Rouss) could dip
        // under it and get discarded as `.empty` ("Kit doesn't have anything
        // yet"), even though it's real. Refusal/apology stubs are caught by the
        // prefix checks below, not by length, so 90 is a safe floor.
        if trimmed.count < 90 { return false }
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

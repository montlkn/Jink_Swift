import Foundation
import CoreLocation
import Supabase

// MARK: - Lore contribution service
//
// Turns a user's AI-ask conversation (their question + Kit's answer) into a
// researched, corroborated, house-voice lore entry ready to stage into the DB.
// The user supplies the SIGNAL; this service does the heavy lifting — research,
// corroborate, format, quality-gate — mirroring the offline `lore_insert.py`
// pipeline but inline on-device for the v1 contribution flow.
//
// Pipeline: KitAIService.generateLoreContribution (web-search + format) →
// NarrativeParser.split (prose + SOURCES + QUALITY trailers) → eligibility gate
// (≥1 LIVE source, quality.score ≥ MIN, non-refusal prose). A draft that fails
// the gate is rejected here and never reaches `lore_submissions`.

struct LoreDraft {
    /// House-voice prose, trailers stripped.
    let narrative: String
    /// Verified-live citation URLs (dead/hallucinated links already culled).
    let sources: [(label: String, url: URL)]
    let qualityScore: Int
    let qualityReason: String
    /// One of the lore_events categories, when the model classified it.
    let category: String?
    /// The original user lead, retained as the provenance anchor even after the
    /// model rewrites it (stored as `raw_lead` on the submission).
    let rawLead: String
}

/// Independent source-grounded fact-check verdict (a SECOND model reads the
/// cited sources and decides whether the prose's claims are supported). Drives
/// the publish gate: only a `supported` verdict lets a trusted user auto-publish.
struct VerifierVerdict {
    let supported: Bool
    let confidence: Int
    let unsupportedClaims: [String]
    let note: String
    /// nil verdict (verifier unreachable) is recorded distinctly so a transport
    /// outage reads as "unverified", never as "supported".
    let reachable: Bool

    static let unreachable = VerifierVerdict(
        supported: false, confidence: 0, unsupportedClaims: [],
        note: "Verifier unreachable", reachable: false
    )
}

enum LoreContributionService {
    /// MVP kill-switch for the "Add to the map" contribution flow. OFF for now:
    /// the flow is seeded by the AskMore *analysis* chat (opinions like "how does
    /// this handle proportion?"), which can never pass the fact-corroboration gate,
    /// so every submission dead-ends at "Kit couldn't corroborate this". Re-enable
    /// only alongside a dedicated "tell us a documented fact" seed input. All the
    /// service/UI machinery stays intact behind this flag.
    static let contributeEnabled = false

    /// Minimum self-assessed corroboration score to be eligible to stage.
    /// Mirrors `lore_insert.py`'s QUALITY_MIN = 6.
    static let minQualityScore = 6

    enum DraftFailure: Error {
        case generationFailed          // transport/model failure
        case unusableProse             // refusal stub or too short
        case noLiveSources             // could not corroborate with a live link
        case lowQuality(score: Int)    // model itself scored it below the bar
    }

    /// Research + format a lead into a stageable draft, or throw a DraftFailure
    /// describing why it isn't publishable.
    static func draft(
        seedQuestion: String,
        seedAnswer: String,
        anchor: Building?,
        coordinate: CLLocationCoordinate2D
    ) async throws -> LoreDraft {
        let lead = buildLead(question: seedQuestion, answer: seedAnswer)

        guard let raw = await KitAIService.generateLoreContribution(
            lead: lead, anchor: anchor, coordinate: coordinate
        ) else {
            throw DraftFailure.generationFailed
        }

        let parts = NarrativeParser.split(raw)

        // 1. Prose must be substantive, not a refusal/short stub. Mirrors
        //    BuildingNarrativeService.isUsable (private there, inlined here).
        guard isUsable(parts.prose) else { throw DraftFailure.unusableProse }

        // 2. Model's own corroboration score must clear the bar. A missing
        //    QUALITY trailer is treated as a hard fail (score 0).
        let score = parts.quality?.score ?? 0
        guard score >= minQualityScore else { throw DraftFailure.lowQuality(score: score) }

        // 3. Require at least one LIVE source. Reuse the session liveness cache
        //    so hallucinated/dead citations can't pass the corroboration gate.
        let live = await liveSources(parts.sources)
        guard !live.isEmpty else { throw DraftFailure.noLiveSources }

        return LoreDraft(
            narrative: parts.prose,
            sources: live,
            qualityScore: score,
            qualityReason: parts.quality?.reason ?? "",
            category: parts.quality?.category,
            rawLead: lead
        )
    }

    // MARK: - Verify

    /// Run the independent source-grounded fact-check on a draft. A separate
    /// model reads the cited sources and judges whether the prose is supported.
    /// Returns `.unreachable` (≠ supported) if the verifier can't be reached, so
    /// an outage degrades safely to "stage as pending", never to auto-publish.
    static func verify(draft: LoreDraft) async -> VerifierVerdict {
        let urls = draft.sources.map { $0.url }
        guard let raw = await KitAIService.verifyLoreContribution(prose: draft.narrative, sources: urls) else {
            return .unreachable
        }
        guard let range = raw.range(of: "VERDICT:", options: [.caseInsensitive]) else {
            return .unreachable
        }
        let after = raw[range.upperBound...]
        guard let jsonLine = after.split(separator: "\n").first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              let data = jsonLine.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return .unreachable
        }
        let supported = (obj["supported"] as? Bool) ?? false
        let confidence = (obj["confidence"] as? Int) ?? (obj["confidence"] as? Double).map { Int($0) } ?? 0
        let claims = (obj["unsupported_claims"] as? [String]) ?? []
        let note = (obj["note"] as? String) ?? ""
        return VerifierVerdict(
            supported: supported, confidence: confidence,
            unsupportedClaims: claims, note: note, reachable: true
        )
    }

    // MARK: - Submit

    /// Outcome of staging a contribution. The publish decision is now made
    /// entirely server-side by `submit_lore` (contributor tier + the
    /// verifier verdict it's handed) — the client can propose but never
    /// declare its own trust or moderation status.
    enum SubmitResult: Equatable {
        case published        // tier-2 author + supported verdict → live now
        case pending          // staged for review
        case duplicate(matchId: String)   // an existing lore_event already covers this
    }

    /// Fact-check, then hand the draft to the server. `submit_lore` runs the
    /// dedupe check, the rate limit, the contributor-tier lookup, and the
    /// publish decision — this function no longer decides any of that itself.
    ///
    /// `title`/`address` come from the resolved building so a published lore
    /// event has a human label; coordinate is always the raw pin truth.
    static func submit(
        draft: LoreDraft,
        verdict: VerifierVerdict,
        userId: String,
        profile: Profile?,
        anchor: Building?,
        coordinate: CLLocationCoordinate2D
    ) async throws -> SubmitResult {
        let title = contributionTitle(anchor: anchor, prose: draft.narrative)
        let sourcesJSON: [[String: String]] = draft.sources.map {
            ["label": $0.label, "url": $0.url.absoluteString]
        }
        let verifierJSON: [String: AnyJSON] = [
            "supported": .bool(verdict.supported),
            "confidence": .integer(verdict.confidence),
            "note": .string(verdict.note),
            "unsupported": .array(verdict.unsupportedClaims.map { .string($0) })
        ]

        struct SubmitLoreResult: Decodable {
            let status: String
            let submission_id: String?
            let event_id: String?
            let match_id: String?
        }

        let binJSON: AnyJSON = anchor.map { AnyJSON.string($0.bin) } ?? .null
        let params: [String: AnyJSON] = [
            "p_bin": binJSON,
            "p_lat": .double(coordinate.latitude),
            "p_lng": .double(coordinate.longitude),
            "p_raw_lead": .string(draft.rawLead),
            "p_formatted": .string(draft.narrative),
            "p_sources": .array(sourcesJSON.map { row in
                .object(row.mapValues { AnyJSON.string($0) })
            }),
            "p_category": draft.category.map { .string($0) } ?? .null,
            "p_quality_score": .integer(draft.qualityScore),
            "p_verifier": .object(verifierJSON),
            "p_title": .string(title),
            "p_year": .null
        ]

        let result: SubmitLoreResult = try await SupabaseService.shared.client
            .rpc("submit_lore", params: params)
            .execute()
            .value

        switch result.status {
        case "published": return .published
        case "duplicate": return .duplicate(matchId: result.match_id ?? "")
        default: return .pending
        }
    }

    /// A short human title for the published lore event: the building name when
    /// we have one, else its address, else the lead-in clause of the prose.
    private static func contributionTitle(anchor: Building?, prose: String) -> String {
        if let b = anchor {
            let name = b.displayName.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, name != "0" { return name }
        }
        if let addr = anchor?.address, !addr.isEmpty { return addr }
        // Fall back to the first sentence of the prose, stripped of markdown.
        let plain = prose.replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "_", with: "")
        let firstSentence = plain.split(whereSeparator: { ".!?".contains($0) }).first.map(String.init) ?? plain
        return String(firstSentence.prefix(60)).trimmingCharacters(in: .whitespaces)
    }

    // MARK: - My contributions (fetch / edit / delete)

    /// A user's own staged lore contribution, as stored on `lore_submissions`.
    /// `publishedEventId` is non-nil once it went live on the map.
    struct MyContribution: Identifiable, Decodable {
        let id: String
        let rawLead: String
        let formattedNarrative: String
        let category: String?
        let moderationStatus: String       // pending | published
        let publishedEventId: String?
        let createdAt: Date?

        var isPublished: Bool { publishedEventId != nil && moderationStatus == "published" }

        enum CodingKeys: String, CodingKey {
            case id
            case rawLead = "raw_lead"
            case formattedNarrative = "formatted_narrative"
            case category
            case moderationStatus = "moderation_status"
            case publishedEventId = "published_event_id"
            case createdAt = "created_at"
        }
    }

    /// Fetch the signed-in user's own lore submissions, newest first.
    static func fetchMine(userId: String) async -> [MyContribution] {
        do {
            let rows: [MyContribution] = try await SupabaseService.shared.client
                .from("lore_submissions")
                .select("id,raw_lead,formatted_narrative,category,moderation_status,published_event_id,created_at")
                .eq("user_id", value: userId)
                .order("created_at", ascending: false)
                .execute()
                .value
            return rows
        } catch {
            print("[LoreContributionService] fetchMine failed: \(error)")
            return []
        }
    }

    /// Edit the narrative of an own submission. If it's already live on the map,
    /// the linked `lore_events` summary is updated in lockstep so the public map
    /// reflects the edit. RLS restricts writes to the owner. Returns success.
    @discardableResult
    static func updateMine(
        submissionId: String,
        publishedEventId: String?,
        narrative: String
    ) async -> Bool {
        do {
            // Select the rows back: an RLS-blocked update returns 204 with zero
            // rows, which is indistinguishable from success unless we count them.
            let updated: [MyContribution] = try await SupabaseService.shared.client
                .from("lore_submissions")
                .update(["formatted_narrative": narrative])
                .eq("id", value: submissionId)
                .select("id,raw_lead,formatted_narrative,category,moderation_status,published_event_id,created_at")
                .execute()
                .value
            guard !updated.isEmpty else {
                print("[LoreContributionService] updateMine matched 0 rows for \(submissionId) — write was blocked")
                return false
            }
            if let eventId = publishedEventId {
                try await SupabaseService.shared.client
                    .from("lore_events")
                    .update(["summary": narrative])
                    .eq("id", value: eventId)
                    .execute()
            }
            return true
        } catch {
            print("[LoreContributionService] updateMine failed: \(error)")
            return false
        }
    }

    /// Delete an own submission. If it was published, the live `lore_events` row
    /// is removed first so it disappears from the map. RLS restricts deletes to
    /// the owner. Returns success.
    @discardableResult
    static func deleteMine(submissionId: String, publishedEventId: String?) async -> Bool {
        do {
            if let eventId = publishedEventId {
                try await SupabaseService.shared.client
                    .from("lore_events")
                    .delete()
                    .eq("id", value: eventId)
                    .execute()
            }
            try await SupabaseService.shared.client
                .from("lore_submissions")
                .delete()
                .eq("id", value: submissionId)
                .execute()
            return true
        } catch {
            print("[LoreContributionService] deleteMine failed: \(error)")
            return false
        }
    }

    // MARK: - Owning a live event (edit / delete from the map sheet)
    //
    // The map's LoreEventSheet only has the `lore_events` id (not the
    // `lore_submissions` id fetchMine returns). These two helpers let the
    // author edit or remove their own live pin in place. RLS gates both to
    // `contributed_by = auth.uid()`, so a non-owner call matches zero rows.

    /// Edit the summary of a live event the caller contributed. Updates the
    /// public `lore_events` row (what the map renders) and keeps the linked
    /// `lore_submissions` narrative in sync so the Passport view agrees.
    /// Returns success — an RLS-blocked update matches zero rows and reports false.
    @discardableResult
    static func updateOwnedEvent(eventId: String, narrative: String) async -> Bool {
        do {
            // Select back: an RLS-blocked update returns 204 / zero rows, which
            // is otherwise indistinguishable from a real edit.
            struct Row: Decodable { let id: String }
            let updated: [Row] = try await SupabaseService.shared.client
                .from("lore_events")
                .update(["summary": narrative])
                .eq("id", value: eventId)
                .select("id")
                .execute()
                .value
            guard !updated.isEmpty else {
                print("[LoreContributionService] updateOwnedEvent matched 0 rows for \(eventId) — write was blocked")
                return false
            }
            // Best-effort mirror onto the submission row (no-op if none links).
            try? await SupabaseService.shared.client
                .from("lore_submissions")
                .update(["formatted_narrative": narrative])
                .eq("published_event_id", value: eventId)
                .execute()
            return true
        } catch {
            print("[LoreContributionService] updateOwnedEvent failed: \(error)")
            return false
        }
    }

    /// Delete a live event the caller contributed. Removes the public
    /// `lore_events` row (pulls the pin) and the linked `lore_submissions` row.
    @discardableResult
    static func deleteOwnedEvent(eventId: String) async -> Bool {
        do {
            struct Row: Decodable { let id: String }
            let deleted: [Row] = try await SupabaseService.shared.client
                .from("lore_events")
                .delete()
                .eq("id", value: eventId)
                .select("id")
                .execute()
                .value
            guard !deleted.isEmpty else {
                print("[LoreContributionService] deleteOwnedEvent matched 0 rows for \(eventId) — delete was blocked")
                return false
            }
            try? await SupabaseService.shared.client
                .from("lore_submissions")
                .delete()
                .eq("published_event_id", value: eventId)
                .execute()
            return true
        } catch {
            print("[LoreContributionService] deleteOwnedEvent failed: \(error)")
            return false
        }
    }

    // MARK: - Flagging

    /// Number of distinct user flags that auto-unpublishes a contributed event.
    static let flagThreshold = 3

    enum FlagResult {
        case recorded            // flag stored, still live
        case unpublished         // threshold reached, event pulled from the map
        case alreadyFlagged      // this user already flagged it
    }

    /// Flag a contributed lore event as wrong. The server-side RPC records one
    /// flag per user (idempotent) and, once `flagThreshold` distinct users have
    /// flagged it, unpublishes the event (hides it from the map) and bounces the
    /// originating submission back to 'pending' for review. Reversible by design:
    /// nothing is deleted, so a wrongly-flagged entry can be restored.
    static func flag(eventId: String, userId: String, reason: String?) async -> FlagResult {
        let params: [String: AnyJSON] = [
            "p_event_id": .string(eventId),
            "p_user_id": .string(userId),
            "p_reason": reason.map { .string($0) } ?? .null,
            "p_threshold": .integer(flagThreshold)
        ]
        struct FlagRPCResult: Decodable {
            let status: String   // "recorded" | "unpublished" | "already_flagged"
        }
        do {
            let rows: [FlagRPCResult] = try await SupabaseService.shared.client
                .rpc("flag_lore_event", params: params)
                .execute()
                .value
            switch rows.first?.status {
            case "unpublished":     return .unpublished
            case "already_flagged": return .alreadyFlagged
            default:                return .recorded
            }
        } catch {
            print("[LoreContributionService] flag_lore_event failed: \(error)")
            // Treat a transport failure as "recorded" so the UI still thanks the
            // user; the flag simply didn't persist. Better than implying error.
            return .recorded
        }
    }

    // MARK: - Helpers

    /// Compose the human lead from the chat turn that prompted the contribution.
    private static func buildLead(question: String, answer: String) -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (q.isEmpty, a.isEmpty) {
        case (false, false): return "User asked: \(q)\n\nKit answered: \(a)"
        case (true, false):  return a
        case (false, true):  return q
        case (true, true):   return ""
        }
    }

    /// Filter to citations that pass the session liveness probe, preserving order.
    private static func liveSources(_ sources: [(label: String, url: URL)]) async -> [(label: String, url: URL)] {
        guard !sources.isEmpty else { return [] }
        var liveURLs = Set<URL>()
        await withTaskGroup(of: (URL, Bool).self) { group in
            for src in sources {
                group.addTask { (src.url, await SourceLivenessCache.shared.isLive(src.url)) }
            }
            for await (url, ok) in group where ok { liveURLs.insert(url) }
        }
        return sources.filter { liveURLs.contains($0.url) }
    }

    /// Substantive-prose check — same shape as BuildingNarrativeService.isUsable:
    /// long enough, and not an AI refusal/apology stub.
    private static func isUsable(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 120 { return false }
        let lower = trimmed.lowercased()
        let refusalMarkers = [
            "i'm sorry", "i am sorry", "i cannot", "i can't", "as an ai",
            "i don't have", "i do not have", "couldn't find", "could not find",
            "no information", "unable to"
        ]
        return !refusalMarkers.contains { lower.hasPrefix($0) }
    }
}

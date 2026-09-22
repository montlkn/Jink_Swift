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

    /// Serializes access to the in-memory cache and de-dupes concurrent
    /// fetches for the same BIN. Both matter now that prefetch (map picks +
    /// featured building) can race an interactive tap: without the actor,
    /// concurrent `Task.detached` callers mutated a plain `static var
    /// [String: String]` from multiple threads at once (a data race); without
    /// the in-flight map, a prefetch and a tap landing at the same moment
    /// would both miss the cache and pay for two separate Grok calls.
    private actor Cache {
        var values: [String: String] = [:]
        var inFlight: [String: Task<Outcome, Never>] = [:]

        func get(_ bin: String) -> String? { values[bin] }
        func set(_ bin: String, _ value: String) { values[bin] = value }
        func hasInFlight(_ bin: String) -> Bool { inFlight[bin] != nil }

        func existingOrStart(
            _ bin: String,
            _ makeTask: () -> Task<Outcome, Never>
        ) -> Task<Outcome, Never> {
            if let running = inFlight[bin] { return running }
            let task = makeTask()
            inFlight[bin] = task
            return task
        }

        func finish(_ bin: String) { inFlight[bin] = nil }
    }

    private static let cache = Cache()

    /// Returns a Kit narrative for `building` — cached if available, otherwise
    /// generated fresh and cached. Returns nil only if generation fails AND no
    /// cache row exists. Callers must NOT fall back to `building.description` —
    /// the stale `storytelling` column is no longer ground truth.
    ///
    /// The narrative is a STABLE, cacheable function of the building plus the
    /// user's durable aesthetic profile. It deliberately does NOT take the
    /// transient `activeIntent` or live conversation memory: those skip the cache
    /// and re-generate non-deterministically on every open, which made the same
    /// building read differently across surfaces (scan vs map popup) and on
    /// re-open. Mood remains a map-ranking signal only; conversation memory
    /// lives on the Kit chat surface (`AskMoreSheet`), not the static lore.
    static func fetch(
        for building: Building,
        perception: KitAIContext.PerceptionAttributes? = nil,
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
        perception: KitAIContext.PerceptionAttributes? = nil,
        aesthetic: AestheticProfile? = nil
    ) async -> Outcome {
        let bin = building.bin

        // A BIN is the ONLY key the cache uses. When it's degenerate (empty from
        // a bin-less DB row, or the "0" junk sentinel) EVERY such building shares
        // one key — the in-memory map, the in-flight dedup, and the grok_narratives
        // row all collapse together and serve one building's writeup (and its
        // SOURCES) for another. So bin-less buildings bypass caching entirely and
        // always generate fresh & uncached. See Building.isValidBin.
        let cacheable = Building.isValidBin(bin)

        if cacheable {
            // In-memory hit — instant, no network.
            if let inMem = await cache.get(bin) {
                return .narrative(inMem)
            }
        } else {
            // No safe shared key: skip the in-flight dedup too (it would join two
            // different bin-less buildings onto one task) and generate directly.
            return await Self.generate(
                for: building, perception: perception, aesthetic: aesthetic,
                bin: bin, cacheable: false
            )
        }

        // Join an already-running fetch for this BIN instead of starting a
        // second one — the common case a prefetch and an interactive tap
        // land on the same building at nearly the same time.
        let task = await cache.existingOrStart(bin) {
            Task {
                let outcome = await Self.generate(
                    for: building, perception: perception, aesthetic: aesthetic,
                    bin: bin, cacheable: true
                )
                await cache.finish(bin)
                return outcome
            }
        }
        return await task.value
    }

    private static func generate(
        for building: Building,
        perception: KitAIContext.PerceptionAttributes?,
        aesthetic: AestheticProfile?,
        bin: String,
        cacheable: Bool
    ) async -> Outcome {
        struct NarrativeRow: Decodable { let narrative: String }
        // Only consult the shared DB cache for a real BIN. A bin-less lookup
        // (`.eq("bin", "")`/`"0"`) matches an arbitrary contaminated row.
        let cachedBaselineRows: [NarrativeRow]? = cacheable ? (try? await SupabaseService.shared.client
            .from("grok_narratives")
            .select("narrative")
            .eq("bin", value: bin)
            .limit(1)
            .execute()
            .value) : nil
        let cachedBaseline: String? = cachedBaselineRows?.first?.narrative

        // Serve the DB cache only when it passes the same usability gate applied
        // at write time. Empty strings, refusal stubs, or truncated rows that
        // pre-date the isUsable check are treated as cache misses so generation
        // is retried rather than served forever.
        if let cached = cachedBaseline, isUsable(cached) {
            if cacheable { await cache.set(bin, cached) }
            print("[JINKDIAG] narrative bin=\(bin) SOURCE=db-cache hasSOURCES=\(!NarrativeParser.split(cached).sources.isEmpty) preview=\(cached.prefix(160))")
            return .narrative(cached)
        } else if cachedBaseline != nil {
            print("[JINKDIAG] narrative bin=\(bin) SOURCE=db-cache REJECTED (failed isUsable) — will regenerate")
            // Tracks how often a cache "hit" is actually unusable and forces a
            // full re-run of the expensive Grok pipeline (search + reasoning +
            // completion) — otherwise invisible in the xAI cost dashboard.
            PostHogService.shared.capture("narrative_rejected", properties: ["bin": bin, "source": "db-cache"])
        }

        // Tiered backend chain BEFORE paying for agentic web search. For the
        // ~13k buildings whose LPC designation report we hold, the facts are
        // already on hand and better sourced than an open-web search, and the
        // answer costs one cheap synthesis call instead of 13–24 searches.
        //
        // Only building-SPECIFIC answers are accepted (enforced in
        // LoreAPIService): district-level text is shared across a whole historic
        // district, so taking it would give every building on the block the same
        // lore. When the chain has nothing specific, we fall through to Grok
        // exactly as before, so no building loses its narrative.
        // The backend chain is fetched as SOURCE MATERIAL and handed to Kit,
        // not served as prose. It used to short-circuit and return its own
        // text, which is why a landmarked building — the best-documented kind
        // we have — got a flat designation-report summary while an ordinary one
        // got a real writeup. The tiering still pays off: those searches are
        // already done, so Kit writes from better material, not more of it.
        let loreContext: LoreAPIService.Result? = cacheable
            ? await LoreAPIService.fetch(bin: bin)
            : nil
        if let loreContext {
            print("[JINKDIAG] narrative bin=\(bin) lore-api tier=\(loreContext.tier) len=\(loreContext.lore.count) comparative=\(loreContext.comparative != nil) — feeding Kit")
            PostHogService.shared.capture("narrative_tier", properties: [
                "bin": bin, "tier": loreContext.tier
            ])
        }

        guard let raw = await KitAIService.generateBuildingNarrative(
            for: building, perception: perception, aesthetic: aesthetic,
            loreContext: loreContext
        ) else {
            // Kit is unreachable (no session, or the proxy failed). If the
            // backend chain gave us real designation-report text, serving it
            // plainly beats serving nothing — it is dry, but it is true and
            // cited. Better a plain answer than an empty dossier.
            // `synthesized` is the gate. In material mode this text is OCR'd
            // designation typescript and raw fetched page text — serving it
            // would put hearing boilerplate on screen AS the building's story,
            // and `cache_grok_narrative` is first-write-wins, so it would stay
            // there. Only finished backend prose is ever servable here.
            if let loreContext, loreContext.synthesized {
                let fallback = LoreAPIService.withSourcesBlock(loreContext)
                if isUsable(fallback) {
                    print("[JINKDIAG] narrative bin=\(bin) SOURCE=lore-api-fallback tier=\(loreContext.tier) — Kit unavailable")
                    // In-memory only, never persisted. `cache_grok_narrative`
                    // is first-write-wins, so writing designation prose here
                    // would lock this building out of a real narrative for good.
                    if cacheable { await cache.set(bin, fallback) }
                    return .narrative(fallback)
                }
            }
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

        print("[JINKDIAG] narrative bin=\(bin) SOURCE=fresh-grok hasSOURCES=\(!NarrativeParser.split(cleaned).sources.isEmpty) preview=\(cleaned.prefix(220))")
        // Grok answered but the text is a refusal/too-short stub — that IS a
        // genuine "nothing usable to say" case, distinct from a failed call.
        guard isUsable(cleaned) else {
            // A fresh Grok call (already paid for: search + reasoning + completion)
            // that still comes back unusable. If the user retries, that's a second
            // full pipeline cost for one narrative — worth knowing the rate of.
            PostHogService.shared.capture("narrative_rejected", properties: ["bin": bin, "source": "fresh-grok"])
            return .empty
        }

        // Serve the caller immediately — the DB upsert and fact-enrichment RPC
        // are pure side effects the caller doesn't wait on. Detaching them
        // saves two sequential network round-trips off the user-visible
        // latency of every cold-cache narrative fetch.
        if cacheable {
            await cache.set(bin, cleaned)
            persistInBackground(bin: bin, narrative: cleaned, building: building)
        }

        return .narrative(cleaned)
    }

    /// Streaming variant of `fetchOutcome`, for surfaces (scan) where a fresh
    /// Grok generation is the common case rather than the exception, so
    /// showing prose fill in progressively is worth the extra plumbing.
    ///
    /// Cache hits are served EXACTLY like `fetchOutcome` — instantly, whole,
    /// via `onComplete` alone, never chunked — a cache hit "typing out" text
    /// that's already fully available would be fake streaming, strictly worse
    /// than the instant pop-in it would replace. Only a genuine cold Grok
    /// call streams `onChunk`.
    static func fetchOutcomeStreaming(
        for building: Building,
        perception: KitAIContext.PerceptionAttributes? = nil,
        aesthetic: AestheticProfile? = nil,
        onStatus: (@Sendable (String) -> Void)? = nil,
        onChunk: @escaping @Sendable (String) -> Void,
        onComplete: @escaping @Sendable (Outcome) -> Void
    ) async {
        let bin = building.bin
        // See fetchOutcome: bin-less buildings can't share a cache key without
        // cross-contaminating each other's narrative, so they never touch the
        // in-memory map, the in-flight dedup, or the grok_narratives row.
        let cacheable = Building.isValidBin(bin)
        // Backend designation-report material, when this building has any.
        // Declared out here so the stream below can hand it to Kit.
        var loreContext: LoreAPIService.Result?

        if cacheable {
            if let inMem = await cache.get(bin) {
                onComplete(.narrative(inMem))
                return
            }

            // If a fetch (prefetch or a prior tap) is already in flight for this
            // bin, join it non-streaming — it'll resolve to the same whole-string
            // outcome either way, just without the progressive fill-in.
            let alreadyRunning = await cache.hasInFlight(bin)
            if alreadyRunning {
                onComplete(await fetchOutcome(for: building, perception: perception, aesthetic: aesthetic))
                return
            }

            struct NarrativeRow: Decodable { let narrative: String }
            let cachedBaselineRows: [NarrativeRow]? = try? await SupabaseService.shared.client
                .from("grok_narratives")
                .select("narrative")
                .eq("bin", value: bin)
                .limit(1)
                .execute()
                .value
            if let cached = cachedBaselineRows?.first?.narrative, isUsable(cached) {
                await cache.set(bin, cached)
                onComplete(.narrative(cached))
                return
            }

            // Tiered backend chain, BEFORE generating anything here.
            //
            // This path used to go straight from the cache miss to the model,
            // so tapping a building never consulted the backend at all — while
            // the non-streaming `fetch(for:)` did. The LPC designation reports
            // we hold for ~13k buildings, the whole reason that chain exists,
            // were reachable from Passport and prefetch but NOT from the one
            // surface a user actually taps.
            //
            // The difference is not subtle. For 10 Clifford Place the backend
            // returns the original owner, the build years and the façade
            // detail, straight out of the designation report; this path,
            // finding no web sources, wrote three paragraphs of atmosphere
            // instead ("its romantic force lies in the way the narrow
            // residence preserves the scale of an earlier Brooklyn"). Same
            // building, same model — one had the report and one had nothing.
            //
            // Fetched as SOURCE MATERIAL and handed to Kit below — NOT served
            // as prose, and never persisted on its own.
            //
            // This path used to return the backend's text directly and cache it.
            // `cache_grok_narrative` is first-write-wins, so that permanently
            // locked the building out of a real narrative — the exact outcome
            // the non-streaming path's comment warns about, committed here by
            // the one path a tap actually takes. Washington Arch is the proof:
            // three sentences restating architect, style and year, plus the
            // comparative line, cached forever, on the most recognisable
            // structure in the dataset. A designation report is the best raw
            // material we have and the worst finished prose.
            loreContext = await LoreAPIService.fetch(bin: bin)
            if let loreContext {
                print("[JINKDIAG] narrative-stream bin=\(bin) lore-api tier=\(loreContext.tier) len=\(loreContext.lore.count) sources=\(loreContext.sources.count) — feeding Kit")
                PostHogService.shared.capture("narrative_tier", properties: [
                    "bin": bin, "tier": loreContext.tier
                ])
            }
        }

        // Genuine cold path. Run the stream; only a real BIN caches/persists.
        // Bound to a `let` before capture: the closure is `@Sendable`, so it
        // cannot close over the mutable `loreContext` directly.
        let loreMaterial = loreContext
        let runStream: @Sendable () async -> Outcome = {
            var streamedAny = false
            var result: Outcome = .failed
            await KitAIService.streamBuildingNarrative(
                for: building, perception: perception, aesthetic: aesthetic,
                loreContext: loreMaterial,
                onStatus: onStatus,
                onChunk: { chunk in
                    streamedAny = true
                    onChunk(chunk)
                },
                onComplete: { finalText in
                    let cleaned = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard isUsable(cleaned) else {
                        result = streamedAny ? .failed : .empty
                        return
                    }
                    result = .narrative(cleaned)
                },
                onError: {
                    result = .failed
                }
            )
            if cacheable, case .narrative(let cleaned) = result {
                await cache.set(bin, cleaned)
                persistInBackground(bin: bin, narrative: cleaned, building: building)
            }
            return result
        }

        // Bin-less: stream directly, no in-flight dedup (would join unrelated
        // bin-less buildings), no cache/persist.
        if !cacheable {
            onComplete(await runStream())
            return
        }

        // Register as in-flight so a racing prefetch/tap joins this same call
        // instead of firing a second Grok request.
        let task: Task<Outcome, Never> = await cache.existingOrStart(bin) {
            Task {
                let result = await runStream()
                await cache.finish(bin)
                return result
            }
        }
        onComplete(await task.value)
    }

    /// Fire the DB upsert + fact-enrichment RPC as pure background side
    /// effects — shared by both the non-streaming and streaming fetch paths
    /// so the write pipeline can't drift between them.
    private static func persistInBackground(bin: String, narrative: String, building: Building) {
        Task.detached {
            // A definer RPC rather than a table upsert. Guests now hold a real
            // `authenticated` session (see `SupabaseService.proxyAccessToken`),
            // and the old blanket write policy would have let anyone holding the
            // publishable key overwrite or delete the lore of any building. The
            // RPC can only fill a missing row; replacing one stays an admin act.
            struct NarrativeArgs: Encodable {
                let p_bin: String
                let p_narrative: String
            }
            do {
                _ = try await SupabaseService.shared.client
                    .rpc("cache_grok_narrative",
                         params: NarrativeArgs(p_bin: bin, p_narrative: narrative))
                    .execute()
            } catch {
                print("[BuildingNarrativeService] cache write failed bin=\(bin): \(error)")
            }

            // Phase 3.3.y — DB fact enrichment. Parse the FACTS: tail and
            // backfill nulls on the buildings row. The RPC is idempotent and
            // COALESCE-protected. Facts are written to the CANONICAL buildings
            // DB, so a wrong-building latch (Grok grabbing a famous building
            // elsewhere) would permanently poison the record. Gate the write on
            // grounding: the building must have a real address AND the narrative
            // must carry at least one citation corroborating it. The sparse rows
            // most prone to the wrong-building latch (no address, no sources) are
            // exactly the ones this skips.
            let parts = NarrativeParser.split(narrative)
            let hasAddress = !(building.address ?? "").trimmingCharacters(in: .whitespaces).isEmpty
            let hasCitation = !parts.sources.isEmpty
            guard hasAddress, hasCitation else {
                if !parts.facts.isEmpty {
                    print("[BuildingNarrativeService] FACTS write-back SKIPPED bin=\(bin) hasAddress=\(hasAddress) hasCitation=\(hasCitation) — ungrounded, not persisting to canonical DB")
                }
                return
            }
            await enrichBuildingFactsIfNeeded(building: building, facts: parts.facts)
        }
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

        let architectFromAI = architectGap ? (facts["architect"] ?? "") : ""
        let yearFromAI = yearGap ? (facts["year_built"] ?? "") : ""
        let matFromGrok = matGap ? (facts["mat_prim"] ?? "") : ""

        // Nothing to forward — every gap is already covered locally or Kit
        // didn't have it.
        if architectFromAI.isEmpty && yearFromAI.isEmpty && matFromGrok.isEmpty {
            return
        }

        var params: [String: AnyJSON] = [
            "in_bin": .string(building.bin)
        ]
        if !architectFromAI.isEmpty { params["in_architect"] = .string(architectFromAI) }
        if !yearFromAI.isEmpty { params["in_year_built"] = .string(yearFromAI) }
        if !matFromGrok.isEmpty { params["in_mat_prim"] = .string(matFromGrok) }
        do {
            _ = try await SupabaseService.shared.buildingsClient
                .rpc("enrich_building_facts", params: params)
                .execute()
            print("[BuildingNarrativeService] enriched bin=\(building.bin) architect=\(architectFromAI.isEmpty ? "-" : "y") year=\(yearFromAI.isEmpty ? "-" : "y") mat=\(matFromGrok.isEmpty ? "-" : "y")")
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

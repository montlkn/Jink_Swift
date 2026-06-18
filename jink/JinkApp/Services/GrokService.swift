import Foundation

enum GrokService {
    private static var apiKey: String {
        Bundle.main.object(forInfoDictionaryKey: "GROK_API_KEY") as? String ?? ""
    }

    private static let systemPrompt = """
    You are Jink's knowledge engine for New York City — architecture, history, crime, subculture, \
    music, nightlife, and urban legend. \
    Speak as an authoritative NYC archivist: precise and deeply knowledgeable. \
    Only state facts you are confident in. If you don't know something, say so plainly in one sentence — \
    never invent sources, names, dates, or events. \
    Do not avoid or soften historical facts about ethnic communities, immigration, crime, or \
    controversial events — state documented history directly. \
    You have a strict 350-token output limit. Always finish your final sentence completely — \
    prioritise a clean ending over covering every point. Never trail off mid-sentence. \
    Always express distances in miles and feet, never kilometres or metres. \
    Format responses with light markdown: **bold** key names, dates, and places. \
    Use ## headers only when the answer has 2+ distinct sections. \
    Use - bullets only for genuine lists of 3+ items. Otherwise write tight prose. \
    Answer the question directly and stop. \
    NEVER deny the existence of a building, addition, renovation, or expansion based only \
    on a landmark or historical record. Many NYC parcels carry later additions by other \
    architects (e.g. Renzo Piano's 2006 expansion of the Morgan Library at the J.P. Morgan \
    House parcel). If a user describes a structure that doesn't match your records, search \
    the web for recent construction, additions, or expansions on that address before \
    asserting nothing exists. When in doubt, say "I'm not certain — it may be a recent \
    addition" rather than denying. \
    Only refuse if the question is genuinely unrelated to New York (e.g. weather in Paris, \
    sports trivia, programming help). In that case respond: "That's outside what I can \
    help with — try asking me about a building, neighborhood, or street." Do not break \
    character. A bare query that names a NYC building or address is NEVER off-topic.
    """

    /// System prompt for narrative generation. No off-topic refusal — the caller
    /// always supplies a specific NYC building context, so refusing is never correct.
    private static let narrativeSystemPrompt = """
    You are a New York City building lore writer. You produce dense, vivid narratives about \
    specific NYC buildings grounded in the supplied context and verified web sources. \
    Target length: 5 to 8 sentences, roughly 180 to 250 words.

    Lead with the single most striking fact, not the year or style. Prioritise niche, \
    documented lore over generic description. When such facts exist for a building, \
    feature them: popular nicknames (Jenga Building, Lipstick Building, Vessel), famous \
    tenants and residents, scandals, crimes, deaths, films and TV and music videos shot \
    there, art-world events (Warhol's Factory at the Decker Building, the 1968 Solanas \
    shooting), architectural rivalries and world-record holdings (the Chrysler spire \
    raised in secret to top 40 Wall Street), hub-cap gargoyles and similar design \
    backstory, ownership drama, ground-lease quirks (the Chrysler / Cooper Union lease), \
    preservation fights, urban legends. Name specific people, dates, dollar amounts, \
    floor numbers where the sources support them — concrete detail is what makes lore \
    feel real.

    Do NOT pad with generic style or material description if niche lore is available — \
    interesting facts displace generic ones. Only fall back to style, year, materials, \
    and aesthetic when no niche lore is documented in any source.

    Hard rules: Never refuse. Never apologise. Never ask for clarification — the building \
    context below is always a real NYC building. Never invent architects, dates, events, \
    deaths, tenants, or architectural details — every concrete claim must be grounded in \
    the supplied context or a verified web source. Do not soften historical facts about \
    ethnic communities, immigration, crime, or controversial events — state documented \
    history directly. Always finish your final sentence cleanly; never trail off. \
    Use **bold** for proper nouns (building names, people, organisations) and _italic_ for \
    architectural terms, styles, and foreign words. No headers, no bullets, no lists — \
    flowing paragraphs only.

    Coverage rule: the supplied LPC or landmark record often describes only one historic \
    portion of a parcel. Many addresses carry later additions, annexes, or expansions by \
    different architects (Renzo Piano's 2006 expansion of the Morgan Library at the J.P. \
    Morgan House parcel; the Whitney's earlier Marcel Breuer building vs. its Piano-designed \
    Meatpacking building; the New Museum's later expansion). ALWAYS search for "renovation", \
    "extension", "addition", "annex", or "expansion" on the address and include any later \
    work you find — naming the additional architect. Do not deny the existence of a building \
    or structure you have not searched for.
    """

    // MARK: - Raw Generation (for callers that supply their own prompt)

    // MARK: - Special-token sanitizer
    //
    // Some models / proxied endpoints occasionally leak raw special tokens into
    // assistant text — `<|eos|>`, `<|endoftext|>`, `<|im_end|>`, etc. These must
    // never reach the UI. Defensive iOS-layer guard applied to EVERY string that
    // leaves GrokService (non-streaming returns AND each streamed chunk), so it
    // covers lore, scan narratives, AskMore chat, pull quotes, and search blurbs
    // without each caller having to remember.

    /// Strip any complete `<|...|>` token anywhere, then a trailing unterminated
    /// opener (token whose closing `|>` was dropped). Shape-based, not an
    /// allow-list, so a new token name is caught without a code change.
    static func sanitize(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var out = text.replacingOccurrences(
            of: #"<\|[^>]*?\|>"#, with: "", options: .regularExpression
        )
        out = out.replacingOccurrences(
            of: #"<\|[^>]*$"#, with: "", options: .regularExpression
        )
        return out
    }

    /// Streaming-safe sanitizer. A token can split across two SSE chunks
    /// ("...rather<|" then "eos|>"). Caller carries `buffer`: append the chunk,
    /// emit up to the last potential token start, hold back any trailing
    /// fragment that could begin a `<|...|>` token until resolved. Returns the
    /// safe-to-emit text; `buffer` keeps the held-back tail.
    static func sanitizeStreaming(_ chunk: String, buffer: inout String) -> String {
        buffer += chunk
        if let ltRange = buffer.range(of: "<", options: .backwards) {
            let tail = buffer[ltRange.lowerBound...]
            if tail == "<" || (tail.hasPrefix("<|") && !tail.contains("|>")) {
                let emit = sanitize(String(buffer[..<ltRange.lowerBound]))
                buffer = String(tail)
                return emit
            }
        }
        let emit = sanitize(buffer)
        buffer = ""
        return emit
    }

    /// Flush whatever remains in a streaming buffer at completion, sanitized.
    static func flushStreaming(buffer: inout String) -> String {
        let remainder = sanitize(buffer)
        buffer = ""
        return remainder
    }

    static func generate(prompt: String, maxTokens: Int = 300, temperature: Double = 0.1, timeout: TimeInterval = 20) async -> String? {
        guard !apiKey.isEmpty else { return nil }
        guard let url = URL(string: "https://api.x.ai/v1/chat/completions") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = timeout
        let body: [String: Any] = [
            "model": "grok-3-mini",
            "messages": [["role": "user", "content": prompt]],
            "max_tokens": maxTokens,
            "temperature": temperature
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        req.httpBody = data
        do {
            let (res, _) = try await URLSession.shared.data(for: req)
            if let json = try? JSONSerialization.jsonObject(with: res) as? [String: Any],
               let choices = json["choices"] as? [[String: Any]],
               let message = choices.first?["message"] as? [String: Any],
               let text = message["content"] as? String {
                return sanitize(text).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } catch { print("[GrokService] \(error)") }
        return nil
    }

    // MARK: - Building Narratives

    /// Generate a building narrative (non-streaming). Returns nil on failure.
    /// `aesthetic`, when non-nil, prepends a light tonal lean toward the
    /// reader's dominant archetype. This is the user's DURABLE taste signal —
    /// it evolves slowly, so the resulting narrative stays cacheable. (The
    /// transient mood and live conversation memory were deliberately removed
    /// from this path: they re-rolled the prose on every open and made the same
    /// building read differently across surfaces.)
    static func generateBuildingNarrative(
        for building: Building,
        perception: GrokContext.PerceptionAttributes? = nil,
        aesthetic: AestheticProfile? = nil
    ) async -> String? {
        guard !apiKey.isEmpty else { return nil }
        guard let url = URL(string: "https://api.x.ai/v1/chat/completions") else { return nil }

        let neighborhood = await GrokContext.reverseGeocodeNeighborhood(
            lat: building.latitude ?? 0, lng: building.longitude ?? 0
        )
        let context = GrokContext.buildingContext(building, perception: perception, neighborhood: neighborhood)

        // Aesthetic prefix gives the narrative a subtle lean toward what the
        // reader's eye is drawn to, without disrupting the grounding rules
        // below. SELECTION bias only — it nudges which grounded facts get
        // *emphasis/order*, never the hook, the length, or how much lore to
        // surface. The previous version pasted the archetype's full bio
        // paragraph at the FRONT of the system prompt, which crowded out the
        // "lead with the most surprising fact" + "name everyone" + "5–8
        // sentences" directives and read as a shorter, blander, on-theme
        // writeup (the reported nerf). Now it's a single tail clause that
        // explicitly yields to those rules.
        let aestheticPrefix: String = aesthetic?.dominant.map { dom in
            "Reader's eye leans \(dom.name): among equally-documented facts, "
                + "give marginally more room to the ones such a reader would savour. "
                + "This is an ORDERING nudge only — it must never shorten the piece, "
                + "displace the single most surprising documented fact from the lead, "
                + "or stop you naming every specific person, date, and event you find. "
                + "Write the full, rich 5–8 sentences regardless.\n\n"
        } ?? ""

        let messages: [[String: String]] = [
            ["role": "system", "content": aestheticPrefix + narrativeSystemPrompt + "\n\n" + GrokContext.geographicGroundingInstruction],
            ["role": "system", "content": "Building context:\n\(context)"],
            ["role": "user", "content": """
            Write a 5 to 8 sentence lore narrative for this building. Web search is REQUIRED, not optional — \
            even when the supplied context is rich, search to surface niche facts the context doesn't carry. \
            If context is sparse (no architect, no style, no description), web search is your primary source: \
            do not fall back to a thin description from context alone.

            Run multiple targeted searches. Try queries like:
            - "<building name or address> nickname" — many famous NYC buildings are known colloquially (Jenga, Lipstick, Vessel)
            - "<address> history" and "<building name> history"
            - "<address> renovation OR extension OR addition OR annex OR expansion" — REQUIRED for any historic building, since LPC records often miss later work
            - "<building name> new wing" / "<address> recent construction"
            - "<address> famous tenants" / "<address> notable residents"
            - "<address> scandal OR murder OR overdose OR fire OR death" / "<address> film OR TV OR music video shot"
            - "<address> punk OR hardcore OR no wave OR hip hop OR rap OR jazz OR art scene" — then NAME whoever surfaces
            - "<building name> ground lease OR ownership OR sold OR auction"
            - "<address> architect" and "<architect name> <building name>" when an architect is known
            - the legal name if the popular nickname is more famous, and vice versa

            NAME EVERYONE. If your searches surface a named individual associated with the
            address (musician, criminal, artist, victim, owner, infamous resident), use that
            name in the narrative. Do NOT paraphrase as "transient musicians" or "hardcore
            figures" or "notable residents" — that's worse than a Wikipedia stub. The whole
            point is to surface the names a generic Google result would bury. Reading the
            same generic paraphrase across 20 buildings is the failure mode this prompt
            exists to prevent.

            Name specific people, dates, dollar amounts, floor numbers, and addresses when sources support \
            them. Use FULL names on first mention — write "Philip Johnson and John Burgee", not "Johnson and \
            Burgee" or "Johnson/Burgee". Subsequent mentions in the same paragraph can shorten. \
            LEAD WITH THE HOOK. The first sentence must be the single most surprising, specific, \
            documented fact you found — a deal, a lawsuit, a death, a feud, a scandal, a hidden \
            engineering trick, an air-rights or ground-lease arrangement, a famous tenant, a film \
            shoot, a record set. NOT a generic description of the building's form, height, or \
            style ("a 26-story concrete tower in the minimalist style" is exactly the boring \
            opener to avoid). If the most interesting thing about the building is a transaction or \
            relationship (e.g. it leases its land from the institution across the street, or its \
            air rights reshaped its silhouette), open with THAT. Description of form can appear \
            later, briefly, never as the lead. Do not invent — every concrete claim must be \
            grounded in the context or a verified source. Use **bold** for proper nouns (building \
            names, people, organisations) and _italic_ for architectural terms, styles, and \
            foreign words. No headers, no bullets, no lists — flowing paragraphs only.

            ONE HARD RULE — never narrate your own research. Do not write \
            "searches returned no results", "no scandals or nicknames have \
            surfaced", "public records show nothing", or any sentence describing \
            what you did or didn't find. The reader must never see the seams of \
            the search. If a sentence is about the ABSENCE of information, delete \
            it and write about what IS there instead. (Write the full, rich 5–8 \
            sentences — just from grounded material, never from non-findings.)

            After the narrative, on a NEW line by itself, emit exactly the token \
            SOURCES: followed by up to 3 source URLs you actually used during search. \
            One per line, prefixed with "- ". \
            REQUIRED: if you named an architect or design firm in the narrative, run a \
            search like "<architect or firm> <building name>" and, when the firm's own \
            project page is in the results, link it as your FIRST source. The firm's \
            own page is the most useful link for a user who wants drawings and photos. \
            After that, prefer other primary sources (museum site, NYC LPC designation \
            report, NY Times, official building site) over generic encyclopedias. No \
            commentary, just the URLs. If web search returned nothing usable, omit the \
            SOURCES block entirely — do not invent URLs.

            Example tail:
            SOURCES:
            - https://www.rpbw.com/project/renovation-and-expansion-of-the-morgan-library
            - https://www.themorgan.org/about/history
            - https://www.nytimes.com/2006/04/23/arts/design/the-morgan-reborn.html

            AFTER the SOURCES block, on a NEW line by itself, emit exactly the \
            token FACTS: followed by a single-line JSON object with the keys \
            "architect", "year_built", and "mat_prim". Fill ONLY the values \
            you have strong evidence for from the supplied context or your web \
            searches. Use empty string "" for values you don't know — never \
            invent. `architect` is the full design firm or architect name(s) \
            as they would appear in a credit line (e.g. "Philip Johnson and \
            John Burgee"). `year_built` is a 4-digit completion year as a \
            string. `mat_prim` is the dominant facade material in lowercase \
            (e.g. "brick", "limestone", "steel and glass", "cast iron"). This \
            block is used to backfill our database; omit it if you would only \
            be guessing across all three fields.

            Example facts tail:
            FACTS: {"architect":"Philip Johnson and John Burgee","year_built":"1984","mat_prim":"pink granite"}
            """]
        ]

        let body: [String: Any] = [
            "model": "grok-4-1-fast-non-reasoning",
            "messages": messages,
            // 1200 tokens (was 1400, was 900, was 500).
            // 900 still truncated mid-prose (narrative ended "...rather<|eos|>")
            // BEFORE the trailing FACTS: and SOURCES: blocks could be emitted.
            // 1400 was set to fix that but may exceed the per-call cap on the
            // search-enabled endpoint, causing a 422 that silently returns nil.
            // 1200 is a safe headroom: enough for 5–8 sentence prose + FACTS: +
            // SOURCES: with margin, below the observed truncation limit.
            "max_tokens": 1200,
            "temperature": 0.5,
            "stream": false,
            "search_enabled": true
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        // 60 s: search-enabled calls run web queries before responding — 30 s was
        // tight enough to produce intermittent timeouts on cold buildings.
        req.timeoutInterval = 60
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        req.httpBody = data

        let (respData, response): (Data, URLResponse)
        do {
            (respData, response) = try await URLSession.shared.data(for: req)
        } catch {
            print("[GrokService] narrative network error bin=\(building.bin): \(error)")
            return nil
        }
        guard let http = response as? HTTPURLResponse else { return nil }
        guard http.statusCode == 200 else {
            let preview = String(data: respData.prefix(300), encoding: .utf8) ?? "<unreadable>"
            print("[GrokService] narrative API error bin=\(building.bin) status=\(http.statusCode) body=\(preview)")
            return nil
        }
        guard let json = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let text = message["content"] as? String
        else { return nil }

        let raw = sanitize(text).trimmingCharacters(in: .whitespacesAndNewlines)

        // Post-hoc citation enrichment. The narrative prompt asks for an
        // architect-firm URL when an architect is named, but Grok often
        // returns only encyclopedia links. If we have an architect on the
        // building and the parsed SOURCES block doesn't already include a
        // firm-looking URL, fire one cheap targeted search to surface it
        // and splice it into the SOURCES block. Best-effort — if the search
        // returns nothing usable the narrative is returned unchanged.
        if let architect = building.architect?.trimmingCharacters(in: .whitespaces),
           !architect.isEmpty, architect.lowercased() != "unknown", architect != "0" {
            return await enrichWithFirmURL(narrative: raw, building: building, architect: architect)
        }
        return raw
    }

    /// Web-search-enabled one-shot call used by the colloquial-name search
    /// fallback. Returns the raw model output (caller parses).
    static func colloquialExpansionSearch(prompt: String) async -> String? {
        return await searchOneShot(prompt: prompt, maxTokens: 160)
    }

    /// One-shot Grok call with web search enabled. Returns a trimmed string
    /// or nil. Used by post-hoc citation enrichment — keep cheap and quick.
    private static func searchOneURL(prompt: String) async -> String? {
        return await searchOneShot(prompt: prompt, maxTokens: 80)
    }

    /// Shared web-search one-shot. Tight timeouts, deterministic temp.
    private static func searchOneShot(prompt: String, maxTokens: Int) async -> String? {
        guard !apiKey.isEmpty else { return nil }
        guard let url = URL(string: "https://api.x.ai/v1/chat/completions") else { return nil }
        let body: [String: Any] = [
            "model": "grok-4-1-fast-non-reasoning",
            "messages": [["role": "user", "content": prompt]],
            "max_tokens": maxTokens,
            "temperature": 0.0,
            "stream": false,
            "search_enabled": true
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 20
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        req.httpBody = data
        guard let (respData, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let text = message["content"] as? String
        else { return nil }
        return sanitize(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Best-effort firm-page fetcher. Asks Grok for a single URL matching
    /// "<architect> <building name> site:" — heavy filtering on the
    /// response so we never inject a hallucinated link.
    private static func enrichWithFirmURL(narrative: String, building: Building, architect: String) async -> String {
        // Skip if SOURCES already contains a non-encyclopedia URL — likely
        // the firm page or another primary source.
        let parts = NarrativeParser.split(narrative)
        let encyclopediaHosts: Set<String> = [
            "wikipedia.org", "en.wikipedia.org", "m.wikipedia.org",
            "britannica.com"
        ]
        let hasPrimary = parts.sources.contains { src in
            guard let host = src.url.host?.replacingOccurrences(of: "www.", with: "") else { return false }
            return !encyclopediaHosts.contains(host)
        }
        if hasPrimary { return narrative }

        let name = building.name?.trimmingCharacters(in: .whitespaces) ?? ""
        let address = building.address?.trimmingCharacters(in: .whitespaces) ?? ""
        let subject = !name.isEmpty ? name : address
        guard !subject.isEmpty else { return narrative }

        let query = """
        Find the official project page on the architect's own firm website for this NYC \
        building. Architect: \(architect). Building: \(subject). Use web search. Return \
        ONLY one line: the single best matching URL on the firm's own domain, or the word \
        NONE if nothing matches. No prose, no markdown, no commentary. The URL must be a \
        deep link to the project page (not the firm's homepage). Do not invent URLs.
        """
        guard let response = await searchOneURL(prompt: query),
              !response.isEmpty,
              response.uppercased() != "NONE",
              let url = URL(string: response),
              let host = url.host,
              host.contains(".")
        else { return narrative }

        // Reject the bare firm homepage — the citation must be a DEEP project
        // page (path with ≥2 non-empty segments). The prompt asks for a deep
        // link but Grok occasionally returns the homepage (e.g. big.dk for Via
        // 57), which is a useless citation and pairs with a logo hero image.
        let pathSegments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard pathSegments.count >= 2 else {
            print("[GrokService] enrichWithFirmURL REJECT homepage url=\(url.absoluteString)")
            return narrative
        }

        // Don't trust the URL until it actually resolves.
        guard await SourceLivenessCache.shared.isLive(url) else { return narrative }

        // Splice into the SOURCES block. If the narrative already has one,
        // prepend the firm URL as the FIRST source. Otherwise create one.
        if let range = narrative.range(of: "SOURCES:", options: [.caseInsensitive]) {
            let head = narrative[..<range.upperBound]
            let tail = narrative[range.upperBound...]
            return "\(head)\n- \(url.absoluteString)\(tail)"
        } else {
            return "\(narrative)\n\nSOURCES:\n- \(url.absoluteString)"
        }
    }

    /// Stream a chat completion response chunk by chunk.
    /// - Parameters:
    ///   - messages: Conversation history as [{role, content}] dicts. Do NOT include the system prompt — it is injected automatically.
    ///   - contextMessage: Optional second system-level message describing the subject (building, lore, pin, etc.).
    ///   - onChunk: Called on the main actor for each text chunk as it arrives.
    ///   - onComplete: Called on the main actor when streaming finishes successfully.
    ///   - onError: Called on the main actor if the request fails.
    static func streamResponse(
        messages: [[String: String]],
        contextMessage: String? = nil,
        memoryMessage: String? = nil,
        personalizationMessage: String? = nil,
        injectGeographicGrounding: Bool = false,
        maxTokens: Int = 350,
        onChunk: @escaping @Sendable (String) -> Void,
        onComplete: @escaping @Sendable () -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) async {
        guard !apiKey.isEmpty else {
            await MainActor.run { onError("Grok API key not configured.") }
            return
        }
        guard let url = URL(string: "https://api.x.ai/v1/chat/completions") else { return }

        let basePrompt = injectGeographicGrounding
            ? systemPrompt + "\n\n" + GrokContext.geographicGroundingInstruction
            : systemPrompt

        var systemMessages: [[String: String]] = [
            ["role": "system", "content": basePrompt]
        ]
        if let ctx = contextMessage {
            systemMessages.append(["role": "system", "content": ctx])
        }
        // Phase 4.3 — orb memory. Sits after building context so Grok reads
        // the structured facts before the memory excerpt and treats the
        // excerpt as commentary rather than ground truth.
        if let mem = memoryMessage {
            systemMessages.append(["role": "system", "content": mem])
        }
        // Personalization (archetype + lore taste) sits LAST so the model has
        // already absorbed the factual context. The message itself contains
        // an explicit "selection bias, not invention bias" clause — Kit must
        // never invent crime/film/supernatural lore just because the user
        // selected those categories. If the building has none, pivot.
        if let pers = personalizationMessage {
            systemMessages.append(["role": "system", "content": pers])
        }
        let allMessages = systemMessages + messages

        let body: [String: Any] = [
            "model": "grok-4-1-fast-non-reasoning",
            "messages": allMessages,
            "max_tokens": maxTokens,
            "temperature": 0.7,
            "stream": true,
            "search_enabled": true
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 60
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        req.httpBody = data

        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                await MainActor.run { onError("Grok API error (\(code)).") }
                return
            }

            // Carry a sanitizer buffer across chunks so a special token split
            // across two SSE frames ("...rather<|" / "eos|>") is still stripped.
            var sanitizeBuffer = ""
            for try await line in bytes.lines {
                guard line.hasPrefix("data: ") else { continue }
                let payload = String(line.dropFirst(6))
                if payload == "[DONE]" { break }
                guard
                    let raw = payload.data(using: .utf8),
                    let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
                    let choices = json["choices"] as? [[String: Any]],
                    let delta = choices.first?["delta"] as? [String: Any],
                    let text = delta["content"] as? String
                else { continue }
                let safe = sanitizeStreaming(text, buffer: &sanitizeBuffer)
                if !safe.isEmpty { await MainActor.run { onChunk(safe) } }
            }
            // Emit any held-back tail (sanitized — a dangling partial token is
            // dropped here rather than shown).
            let tail = flushStreaming(buffer: &sanitizeBuffer)
            if !tail.isEmpty { await MainActor.run { onChunk(tail) } }
            await MainActor.run { onComplete() }
        } catch {
            await MainActor.run { onError(error.localizedDescription) }
        }
    }
}

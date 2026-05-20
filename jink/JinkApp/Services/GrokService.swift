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
    If asked something completely unrelated to NYC, respond: \
    "I can only speak to New York." Do not break character.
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
    Plain prose only — no markdown, no bold, no asterisks, no headers, no bullets, no lists.
    """

    // MARK: - Raw Generation (for callers that supply their own prompt)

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
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } catch { print("[GrokService] \(error)") }
        return nil
    }

    // MARK: - Building Narratives

    /// Generate a building narrative (non-streaming). Returns nil on failure.
    static func generateBuildingNarrative(
        for building: Building,
        perception: GrokContext.PerceptionAttributes? = nil
    ) async -> String? {
        guard !apiKey.isEmpty else { return nil }
        guard let url = URL(string: "https://api.x.ai/v1/chat/completions") else { return nil }

        let neighborhood = await GrokContext.reverseGeocodeNeighborhood(
            lat: building.latitude ?? 0, lng: building.longitude ?? 0
        )
        let context = GrokContext.buildingContext(building, perception: perception, neighborhood: neighborhood)

        let messages: [[String: String]] = [
            ["role": "system", "content": narrativeSystemPrompt + "\n\n" + GrokContext.geographicGroundingInstruction],
            ["role": "system", "content": "Building context:\n\(context)"],
            ["role": "user", "content": """
            Write a 5 to 8 sentence lore narrative for this building. Web search is REQUIRED, not optional — \
            even when the supplied context is rich, search to surface niche facts the context doesn't carry. \
            If context is sparse (no architect, no style, no description), web search is your primary source: \
            do not fall back to a thin description from context alone.

            Run multiple targeted searches. Try queries like:
            - "<building name or address> nickname" — many famous NYC buildings are known colloquially (Jenga, Lipstick, Vessel)
            - "<address> history" and "<building name> history"
            - "<address> famous tenants" / "<address> notable residents"
            - "<address> Warhol OR scandal OR murder OR film OR record OR fire"
            - "<building name> ground lease OR ownership OR sold OR auction"
            - "<address> architect" and "<architect name> <building name>" when an architect is known
            - the legal name if the popular nickname is more famous, and vice versa

            Name specific people, dates, dollar amounts, floor numbers, and addresses when sources support \
            them. Lead with the most striking documented fact. Do not invent — every concrete claim must be \
            grounded in the context or a verified source. Plain prose only — no markdown, no bold, no asterisks, \
            no headers, no bullets, no lists.
            """]
        ]

        let body: [String: Any] = [
            "model": "grok-4-1-fast-non-reasoning",
            "messages": messages,
            "max_tokens": 500,
            "temperature": 0.5,
            "stream": false,
            "search_enabled": true
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 30
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        req.httpBody = data

        guard let (respData, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let text = message["content"] as? String
        else { return nil }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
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
                await MainActor.run { onChunk(text) }
            }
            await MainActor.run { onComplete() }
        } catch {
            await MainActor.run { onError(error.localizedDescription) }
        }
    }
}

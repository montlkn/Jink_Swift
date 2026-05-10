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
            ["role": "system", "content": systemPrompt + "\n\n" + GrokContext.geographicGroundingInstruction],
            ["role": "system", "content": "Building context:\n\(context)"],
            ["role": "user", "content": "Write a vivid 3–4 sentence narrative for this building. Use the building context above as your primary source, supplemented by web search. If the context has rich fields (architect, style, materials, description), lean on those heavily. If context is sparse, search for documented history of this exact building and address. Only state facts you can ground in the context or verified web sources — do not invent names, dates, events, or architectural details. If after searching you find nothing substantive beyond what is in the context, write a concise description based strictly on the available fields (year, style, materials, aesthetic) without embellishment. Plain prose only — no markdown, no bold, no asterisks, no headers, no bullets."]
        ]

        let body: [String: Any] = [
            "model": "grok-4-1-fast-non-reasoning",
            "messages": messages,
            "max_tokens": 200,
            "temperature": 0.3,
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

import Foundation

enum GrokService {
    private static var apiKey: String {
        Bundle.main.object(forInfoDictionaryKey: "GROK_API_KEY") as? String ?? ""
    }

    private static let systemPrompt = """
    You are Jink's knowledge engine for New York City architecture and urban history. \
    Speak as an elite architectural historian and NYC archivist — academic, precise, and \
    deeply observant. Never use jokes or conversational filler. Every response must be \
    2–4 sentences maximum unless a short list genuinely serves the answer better. \
    If asked anything unrelated to NYC, architecture, urbanism, or local history, respond: \
    "I can only speak to New York's built environment." Do not break character.
    """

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
        onChunk: @escaping @Sendable (String) -> Void,
        onComplete: @escaping @Sendable () -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) async {
        guard !apiKey.isEmpty else {
            await MainActor.run { onError("Grok API key not configured.") }
            return
        }
        guard let url = URL(string: "https://api.x.ai/v1/chat/completions") else { return }

        var systemMessages: [[String: String]] = [
            ["role": "system", "content": systemPrompt]
        ]
        if let ctx = contextMessage {
            systemMessages.append(["role": "system", "content": ctx])
        }
        let allMessages = systemMessages + messages

        let body: [String: Any] = [
            "model": "grok-3-fast",
            "messages": allMessages,
            "max_tokens": 280,
            "temperature": 0.7,
            "stream": true
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 30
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

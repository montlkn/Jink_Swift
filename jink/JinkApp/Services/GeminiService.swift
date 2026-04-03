import Foundation

enum GeminiService {
    private static var apiKey: String {
        Bundle.main.object(forInfoDictionaryKey: "GEMINI_API_KEY") as? String ?? ""
    }

    // Session-scoped cache for aesthetic query interpretations
    private static var aestheticCache: [String: [String: Double]] = [:]

    /// Interprets a natural-language building search query into an aesthetic vector.
    /// Returns a dict of aesthetic keys → 0.0-1.0 scores, or empty dict on failure.
    static func interpretQuery(_ query: String) async -> [String: Double] {
        let cacheKey = query.lowercased().trimmingCharacters(in: .whitespaces)
        if let cached = aestheticCache[cacheKey] { return cached }

        // Fast synchronous fallback for obvious keywords — no network cost
        let fallback = keywordFallback(cacheKey)
        if !fallback.isEmpty {
            aestheticCache[cacheKey] = fallback
            return fallback
        }

        let prompt = """
        You are an architectural aesthetics classifier for a building discovery app.
        The user typed this search query: "\(query)"

        Return a JSON object mapping these 9 aesthetic categories to scores (0.0–1.0).
        Only assign non-zero scores to clearly relevant aesthetics. Sum should not exceed 2.0.
        Categories: classicist, romantic, stylist, modernist, industrialist, visionary, popCulturalist, vernacularist, austerist

        Examples:
        "art deco 1920s" → {"stylist": 0.9, "classicist": 0.2}
        "gothic gargoyles" → {"romantic": 1.0}
        "glass tower" → {"modernist": 0.9}
        "luxurious grand lobby" → {"classicist": 0.8, "stylist": 0.3}
        "retro diner" → {"popCulturalist": 0.8, "stylist": 0.3}
        "cozy neighborhood brick" → {"vernacularist": 0.8}

        Respond with ONLY the JSON object, no explanation.
        """

        guard let text = await generate(prompt: prompt, maxTokens: 80, temperature: 0.1) else {
            return [:]
        }

        let result = parseAestheticJSON(text)
        if !result.isEmpty {
            aestheticCache[cacheKey] = result
        }
        return result
    }

    private static func parseAestheticJSON(_ text: String) -> [String: Double] {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let jsonString: String
        if clean.hasPrefix("{") {
            jsonString = clean
        } else if let start = clean.firstIndex(of: "{"), let end = clean.lastIndex(of: "}") {
            jsonString = String(clean[start...end])
        } else {
            return [:]
        }

        guard let data = jsonString.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }

        let validKeys = Set(["classicist", "romantic", "stylist", "modernist", "industrialist",
                              "visionary", "popCulturalist", "vernacularist", "austerist"])
        var vector: [String: Double] = [:]
        for (k, v) in parsed {
            guard validKeys.contains(k) else { continue }
            if let d = v as? Double { vector[k] = max(0, min(1, d)) }
            else if let i = v as? Int { vector[k] = max(0, min(1, Double(i))) }
        }
        return vector
    }

    private static func keywordFallback(_ q: String) -> [String: Double] {
        if q.contains("gothic") || q.contains("gargoyle") || q.contains("tudor") { return ["romantic": 1.0] }
        if q.contains("deco") || q.contains("nouveau") || q.contains("1920") || q.contains("1930") || q.contains("retro") || q.contains("gilded") { return ["stylist": 0.9] }
        if q.contains("glass tower") || q.contains("international style") { return ["modernist": 1.0] }
        if q.contains("warehouse") || q.contains("factory") || q.contains("exposed brick") { return ["industrialist": 1.0] }
        if q.contains("beaux arts") || q.contains("greek revival") || q.contains("roman") { return ["classicist": 1.0] }
        if q.contains("brutal") || q.contains("austere") { return ["austerist": 1.0] }
        if q.contains("experimental") || q.contains("futurist") { return ["visionary": 1.0] }
        if q.contains("neon") || q.contains("pop art") || q.contains("diner") { return ["popCulturalist": 1.0] }
        return [:]
    }

    /// Calls Gemini 2.0 Flash Lite and returns the first text response, or nil on failure.
    static func generate(prompt: String, maxTokens: Int = 200, temperature: Double = 0.8) async -> String? {
        guard !apiKey.isEmpty, apiKey != "REPLACE_WITH_YOUR_KEY" else {
            print("[GeminiService]  No API key configured")
            return nil
        }
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash-lite:generateContent?key=\(apiKey)") else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10

        let body: [String: Any] = [
            "contents": [["parts": [["text": prompt]]]],
            "generationConfig": ["maxOutputTokens": maxTokens, "temperature": temperature]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        req.httpBody = data

        do {
            let (res, _) = try await URLSession.shared.data(for: req)
            if let json = try? JSONSerialization.jsonObject(with: res) as? [String: Any],
               let candidates = json["candidates"] as? [[String: Any]],
               let content = candidates.first?["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]],
               let text = parts.first?["text"] as? String {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } catch {
            print("[GeminiService]  \(error)")
        }
        return nil
    }
}

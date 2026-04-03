import Foundation

enum GeminiService {
    private static var apiKey: String {
        Bundle.main.object(forInfoDictionaryKey: "GEMINI_API_KEY") as? String ?? ""
    }

    // Session-scoped caches
    private static var aestheticCache: [String: [String: Double]] = [:]
    private static var fullInterpretCache: [String: QueryInterpretation] = [:]

    struct QueryInterpretation {
        let aestheticVector: [String: Double]  // aesthetic scores 0–1
        let styleFamily: String?               // one of: victorian, beaux_arts, deco_modern, early, postmodern, other
        let buildingTypeKeywords: [String]     // partial matches for building_type column
        let primaryAesthetic: String?          // DB primary_aesthetic value e.g. "Vernacularist"
        let poiQuery: String?                  // e.g. "bar", "cafe", "restaurant", "museum", "gallery"
    }

    /// Full interpretation — aesthetic vector + type/style filters for DB queries.
    static func interpretQueryFull(_ query: String) async -> QueryInterpretation {
        let cacheKey = query.lowercased().trimmingCharacters(in: .whitespaces)
        if let cached = fullInterpretCache[cacheKey] { return cached }

        let prompt = """
        You are an architectural and POI classifier for a NYC building discovery app.
        The user typed: "\(query)"

        Return a single JSON object with these fields:
        - "aesthetics": object mapping aesthetic categories to scores 0.0–1.0 (sum ≤ 2.0)
          Categories: classicist, romantic, stylist, modernist, industrialist, visionary, popCulturalist, vernacularist, austerist
        - "style_family": one of [victorian, beaux_arts, deco_modern, early, postmodern, other] or null if not style-specific
        - "building_types": array of partial strings matching NYC building types like "row house", "apartment", "tenement", "town house", "church", "office", "warehouse", "factory", "school", "hotel" — empty array if not type-specific
        - "primary_aesthetic": one of [Classicist, Romantic, Stylist, Modernist, Industrialist, Visionary, Pop Culturalist, Vernacularist, Austerist] or null
        - "poi_query": a string representing a point-of-interest category (e.g. "bar", "cafe", "restaurant", "museum", "gallery", "library", "park") or null if not a business/POI search.

        Examples:
        "art deco bar" → {"aesthetics":{"stylist":0.9},"style_family":"deco_modern","building_types":[],"primary_aesthetic":"Stylist","poi_query":"bar"}
        "tudor style houses" → {"aesthetics":{"romantic":0.9},"style_family":"victorian","building_types":["row house","town house","house"],"primary_aesthetic":"Romantic","poi_query":null}
        "art deco skyscrapers" → {"aesthetics":{"stylist":0.9},"style_family":"deco_modern","building_types":[],"primary_aesthetic":"Stylist","poi_query":null}
        "vernacular brick apartments" → {"aesthetics":{"vernacularist":0.9},"style_family":null,"building_types":["apartment","tenement","flats"],"primary_aesthetic":"Vernacularist","poi_query":null}
        "SOM glass towers" → {"aesthetics":{"modernist":1.0},"style_family":null,"building_types":[],"primary_aesthetic":"Modernist","poi_query":null}
        "beaux arts banks" → {"aesthetics":{"classicist":1.0},"style_family":"beaux_arts","building_types":["bank","commercial"],"primary_aesthetic":"Classicist","poi_query":null}
        "modernist cafe" → {"aesthetics":{"modernist":0.9},"style_family":null,"building_types":[],"primary_aesthetic":"Modernist","poi_query":"cafe"}

        Respond with ONLY the JSON object.
        """

        let fallbackVector = keywordFallback(cacheKey)
        let fallback = QueryInterpretation(aestheticVector: fallbackVector, styleFamily: keywordStyleFamily(cacheKey), buildingTypeKeywords: keywordBuildingTypes(cacheKey), primaryAesthetic: nil, poiQuery: keywordPOI(cacheKey))

        guard let text = await generate(prompt: prompt, maxTokens: 150, temperature: 0.1) else {
            fullInterpretCache[cacheKey] = fallback
            return fallback
        }

        let result = parseFullInterpretation(text, fallback: fallback)
        fullInterpretCache[cacheKey] = result
        return result
    }

    /// Legacy — aesthetic vector only. Used by ExploreViewModel re-ranking.
    static func interpretQuery(_ query: String) async -> [String: Double] {
        let cacheKey = query.lowercased().trimmingCharacters(in: .whitespaces)
        if let cached = aestheticCache[cacheKey] { return cached }
        let fallback = keywordFallback(cacheKey)
        if !fallback.isEmpty { aestheticCache[cacheKey] = fallback; return fallback }
        let full = await interpretQueryFull(query)
        aestheticCache[cacheKey] = full.aestheticVector
        return full.aestheticVector
    }

    private static func parseFullInterpretation(_ text: String, fallback: QueryInterpretation) -> QueryInterpretation {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = clean.firstIndex(of: "{"), let end = clean.lastIndex(of: "}"),
              let data = String(clean[start...end]).data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return fallback
        }
        let aestheticsDict = parsed["aesthetics"] as? [String: Any] ?? [:]
        let validKeys = Set(["classicist","romantic","stylist","modernist","industrialist","visionary","popCulturalist","vernacularist","austerist"])
        var vector: [String: Double] = [:]
        for (k, v) in aestheticsDict {
            guard validKeys.contains(k) else { continue }
            if let d = v as? Double { vector[k] = max(0, min(1, d)) }
            else if let i = v as? Int { vector[k] = max(0, min(1, Double(i))) }
        }
        let styleFamily = parsed["style_family"] as? String
        let buildingTypes = parsed["building_types"] as? [String] ?? []
        let primaryAesthetic = parsed["primary_aesthetic"] as? String
        let poiQuery = parsed["poi_query"] as? String
        return QueryInterpretation(aestheticVector: vector, styleFamily: styleFamily, buildingTypeKeywords: buildingTypes, primaryAesthetic: primaryAesthetic, poiQuery: poiQuery)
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
        if q.contains("gothic") || q.contains("gargoyle") || q.contains("tudor") || q.contains("victorian") { return ["romantic": 1.0] }
        if q.contains("deco") || q.contains("nouveau") || q.contains("1920") || q.contains("1930") || q.contains("retro") || q.contains("gilded") { return ["stylist": 0.9] }
        if q.contains("glass tower") || q.contains("international style") || q.contains("modernist") { return ["modernist": 1.0] }
        if q.contains("warehouse") || q.contains("factory") || q.contains("exposed brick") || q.contains("industrial") { return ["industrialist": 1.0] }
        if q.contains("beaux arts") || q.contains("greek revival") || q.contains("roman") || q.contains("classical") { return ["classicist": 1.0] }
        if q.contains("brutal") || q.contains("austere") || q.contains("concrete") { return ["austerist": 1.0] }
        if q.contains("experimental") || q.contains("futurist") { return ["visionary": 1.0] }
        if q.contains("neon") || q.contains("pop art") || q.contains("diner") { return ["popCulturalist": 1.0] }
        if q.contains("vernacular") || q.contains("rowhouse") || q.contains("row house") || q.contains("brownstone") || q.contains("tenement") { return ["vernacularist": 1.0] }
        return [:]
    }

    private static func keywordStyleFamily(_ q: String) -> String? {
        if q.contains("tudor") || q.contains("gothic") || q.contains("victorian") || q.contains("romanesque") { return "victorian" }
        if q.contains("deco") || q.contains("moderne") || q.contains("streamline") { return "deco_modern" }
        if q.contains("beaux arts") || q.contains("classical") || q.contains("greek revival") { return "beaux_arts" }
        if q.contains("colonial") || q.contains("federal") || q.contains("georgian") { return "early" }
        if q.contains("postmodern") || q.contains("post-modern") { return "postmodern" }
        return nil
    }

    private static func keywordBuildingTypes(_ q: String) -> [String] {
        var types: [String] = []
        if q.contains("house") || q.contains("home") || q.contains("residential") || q.contains("rowhouse") || q.contains("row house") { types += ["row house", "town house", "house"] }
        if q.contains("apartment") || q.contains("tenement") || q.contains("flats") { types += ["apartment", "tenement", "flats"] }
        if q.contains("warehouse") || q.contains("factory") || q.contains("industrial") { types += ["warehouse", "factory", "industrial"] }
        if q.contains("church") || q.contains("cathedral") || q.contains("synagogue") { types += ["church", "synagogue", "cathedral"] }
        if q.contains("office") || q.contains("skyscraper") || q.contains("tower") { types += ["office", "loft"] }
        if q.contains("hotel") { types += ["hotel"] }
        if q.contains("school") { types += ["school"] }
        return types
    }

    private static func keywordPOI(_ q: String) -> String? {
        if q.contains("bar") || q.contains("pub") || q.contains("speakeasy") { return "bar" }
        if q.contains("cafe") || q.contains("coffee") { return "cafe" }
        if q.contains("restaurant") || q.contains("diner") || q.contains("bistro") { return "restaurant" }
        if q.contains("museum") || q.contains("gallery") { return "museum" }
        if q.contains("park") || q.contains("garden") { return "park" }
        if q.contains("library") { return "library" }
        return nil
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

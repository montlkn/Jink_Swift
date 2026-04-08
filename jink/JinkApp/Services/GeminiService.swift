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
        let architecturalQuery: String?        // building style/name/architect for ilike search
        let materialKeywords: [String]         // partial matches for mat_prim column e.g. ["limestone", "terracotta"]
        let yearFrom: Int?                     // earliest year built filter
        let yearTo: Int?                       // latest year built filter
    }

    /// Full interpretation — aesthetic vector + type/style filters for DB queries.
    static func interpretQueryFull(_ query: String) async -> QueryInterpretation {
        let cacheKey = query.lowercased().trimmingCharacters(in: .whitespaces)
        if let cached = fullInterpretCache[cacheKey] { return cached }

        let prompt = """
        You are an architectural classifier for a NYC building discovery app.
        The user typed: "\(query)"

        ## DB Taxonomy Reference (use these EXACT values for fuzzy matching)

        style_family values: early, victorian, beaux_arts, deco_modern, postmodern, other

        Key style values (use closest match for architectural_query ilike search):
        renaissance revival, neo-grec, italianate, romanesque revival, greek revival, queen anne, colonial revival, beaux-arts, tudor revival, art deco, gothic revival, medieval revival, neo-tudor, collegiate gothic, federal, georgian, second empire, french renaissance, jacobean revival, dutch colonial, spanish colonial revival, moderne, streamline moderne, international style, brutalism, postmodern, deconstructivist, prairie style

        building_type values (partial match ok):
        row house, free-standing house, apartment building, two-family house, warehouse, office building, church, school, factory, hotel, mansion, bank, theater, museum, library, garage, synagogue, loft building, town house, commercial building

        mat_prim values (use exact casing for materials array):
        Brick, Brownstone, Limestone, Brick and Terra Cotta, Limestone and Terra Cotta, Concrete, Wood Frame, Cast Iron, Glass and Steel, Marble, Granite, Stucco, Terra Cotta, Stone

        era values: pre-1850, 1850-1900, 1900-1930, 1930-1950, 1950-1980, post-1980

        ## Fields to return (JSON object):
        - "aesthetics": scores 0.0–1.0 (sum ≤ 2.0). Keys: classicist, romantic, stylist, modernist, industrialist, visionary, popCulturalist, vernacularist, austerist
        - "style_family": one of the style_family values above or null
        - "building_types": array of building_type partial strings — empty if not type-specific
        - "primary_aesthetic": one of [Classicist, Romantic, Stylist, Modernist, Industrialist, Visionary, Pop Culturalist, Vernacularist, Austerist] or null
        - "poi_query": POI category (e.g. "bar", "cafe", "restaurant", "museum") or null
        - "architectural_query": ALWAYS expand firm acronyms (OMA→"Office for Metropolitan Architecture Rem Koolhaas", SOM→"Skidmore Owings Merrill", KPF→"Kohn Pedersen Fox", BIG→"Bjarke Ingels Group", SANAA→"Sejima Nishizawa", SHoP→"SHoP Architects", RCR→"RCR Arquitectes", MVRDV→"MVRDV"). For fuzzy style queries use the closest style value from the taxonomy above (e.g. "tudor" → "tudor revival", "medieval revival", "neo-tudor"). null if purely material/date/type.
        - "materials": array matching mat_prim values above — empty if no material mentioned
        - "year_from": integer or null. Map eras: "gilded age"→1880, "pre-war"→null, "post-war"→1945, "victorian era"→1837, decade "1920s"→1920
        - "year_to": integer or null. Map eras: "pre-war"→1940, "gilded age"→1910, decade "1920s"→1929

        ## Examples:
        "art deco bar" → {"aesthetics":{"stylist":0.9},"style_family":"deco_modern","building_types":[],"primary_aesthetic":"Stylist","poi_query":"bar","architectural_query":"art deco","materials":[],"year_from":null,"year_to":null}
        "tudor houses" → {"aesthetics":{"romantic":0.9},"style_family":"victorian","building_types":["row house","town house"],"primary_aesthetic":"Romantic","poi_query":null,"architectural_query":"tudor revival, medieval revival, neo-tudor, collegiate gothic","materials":[],"year_from":null,"year_to":null}
        "OMA" → {"aesthetics":{"visionary":1.0},"style_family":null,"building_types":[],"primary_aesthetic":"Visionary","poi_query":null,"architectural_query":"Office for Metropolitan Architecture Rem Koolhaas","materials":[],"year_from":null,"year_to":null}
        "limestone beaux arts" → {"aesthetics":{"classicist":1.0},"style_family":"beaux_arts","building_types":[],"primary_aesthetic":"Classicist","poi_query":null,"architectural_query":"beaux-arts, renaissance revival, french renaissance","materials":["Limestone"],"year_from":null,"year_to":null}
        "1920s warehouses" → {"aesthetics":{"industrialist":0.7},"style_family":null,"building_types":["warehouse","factory"],"primary_aesthetic":"Industrialist","poi_query":null,"architectural_query":null,"materials":[],"year_from":1920,"year_to":1929}
        "pre-war brick apartments" → {"aesthetics":{"vernacularist":0.8},"style_family":null,"building_types":["apartment building"],"primary_aesthetic":"Vernacularist","poi_query":null,"architectural_query":null,"materials":["Brick"],"year_from":null,"year_to":1940}
        "SOM glass towers" → {"aesthetics":{"modernist":1.0},"style_family":null,"building_types":["office building"],"primary_aesthetic":"Modernist","poi_query":null,"architectural_query":"Skidmore Owings Merrill","materials":["Glass and Steel"],"year_from":null,"year_to":null}
        "cast iron buildings 1880s" → {"aesthetics":{"industrialist":0.8},"style_family":null,"building_types":[],"primary_aesthetic":"Industrialist","poi_query":null,"architectural_query":null,"materials":["Cast Iron"],"year_from":1880,"year_to":1889}
        "brutalist concrete" → {"aesthetics":{"austerist":1.0},"style_family":"postmodern","building_types":[],"primary_aesthetic":"Austerist","poi_query":null,"architectural_query":"brutalism","materials":["Concrete"],"year_from":null,"year_to":null}
        "mckim mead white" → {"aesthetics":{"classicist":1.0},"style_family":"beaux_arts","building_types":[],"primary_aesthetic":"Classicist","poi_query":null,"architectural_query":"McKim Mead White","materials":[],"year_from":null,"year_to":null}

        Respond with ONLY the JSON object.
        """

        let fallbackVector = keywordFallback(cacheKey)
        let fallback = QueryInterpretation(aestheticVector: fallbackVector, styleFamily: keywordStyleFamily(cacheKey), buildingTypeKeywords: keywordBuildingTypes(cacheKey), primaryAesthetic: nil, poiQuery: keywordPOI(cacheKey), architecturalQuery: query, materialKeywords: [], yearFrom: nil, yearTo: nil)

        guard let text = await generate(prompt: prompt, maxTokens: 300, temperature: 0.1) else {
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
        let archQuery = parsed["architectural_query"] as? String
        let materials = parsed["materials"] as? [String] ?? []
        let yearFrom = (parsed["year_from"] as? Int) ?? (parsed["year_from"] as? Double).map { Int($0) }
        let yearTo = (parsed["year_to"] as? Int) ?? (parsed["year_to"] as? Double).map { Int($0) }
        return QueryInterpretation(aestheticVector: vector, styleFamily: styleFamily, buildingTypeKeywords: buildingTypes, primaryAesthetic: primaryAesthetic, poiQuery: poiQuery, architecturalQuery: archQuery, materialKeywords: materials, yearFrom: yearFrom, yearTo: yearTo)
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

    /// Establishes the HTTP connection to Gemini so the first real query is fast.
    /// Fires the smallest valid request and discards the result — does NOT populate any cache.
    static func warmUp() async {
        _ = await generate(prompt: "hi", maxTokens: 1, temperature: 0.0)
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

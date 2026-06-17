import Foundation
import MapKit

// SearchQueryInterpreter is an `actor`, not an `enum` of static funcs.
//
// WHY (search "no results until restart" root cause):
// The cache (`cache` / `cacheOrder`) and the `warmedUp` flag are mutable state
// that used to be `static var` read+written from arbitrary async executors.
// Two searches typed in quick succession (or a quickSearch racing a full
// search) could mutate the dictionary concurrently. A Swift dictionary is NOT
// thread-safe; a torn read/write either traps or, worse, leaves the cache
// holding a corrupted Interpretation for that key. Because the result is
// cached, that corruption then persisted for the ENTIRE app session — every
// later search for that key returned the broken value. Restarting cleared the
// in-memory cache, which is exactly why a relaunch "fixed" it.
//
// Actor isolation serializes every cache access, removing the race at the
// language level. Pure stateless helpers stay `nonisolated static` so callers
// (and the actor itself) can use them without hopping onto the actor.
actor SearchQueryInterpreter {
    static let shared = SearchQueryInterpreter()

    struct Interpretation: Sendable {
        let aestheticVector: [String: Double]
        let styleFamily: String?
        let buildingTypeKeywords: [String]
        let primaryAesthetic: String?
        let poiQuery: String?
        let poiCategory: MKPointOfInterestCategory?
        let architecturalQuery: String?
        let materialKeywords: [String]
        let yearFrom: Int?
        let yearTo: Int?
    }

    private var cache: [String: Interpretation] = [:]
    private var cacheOrder: [String] = []
    private let cacheLimit = 100
    private var warmedUp = false

    // MARK: - Static entry points (preserve existing call sites)

    static func warmUp() async { await shared._warmUp() }
    static func interpret(_ query: String) async -> Interpretation { await shared._interpret(query) }

    // MARK: - Actor-isolated implementation

    private func _warmUp() async {
        guard !warmedUp else { return }
        warmedUp = true
        _ = await GrokService.generate(prompt: "hi", maxTokens: 1, temperature: 0.0)
    }

    private func _interpret(_ query: String) async -> Interpretation {
        let key = query.lowercased().trimmingCharacters(in: .whitespaces)
        if let cached = cache[key] { return cached }

        let kPOI = Self.keywordPOI(key)
        let fallback = Interpretation(
            aestheticVector: Self.keywordVector(key),
            styleFamily: Self.keywordStyleFamily(key),
            buildingTypeKeywords: Self.keywordTypes(key),
            primaryAesthetic: nil,
            poiQuery: kPOI,
            poiCategory: kPOI.flatMap { Self.keywordPOICategory($0) },
            architecturalQuery: query,
            materialKeywords: [],
            yearFrom: nil,
            yearTo: nil
        )

        let prompt = Self.buildPrompt(query)
        guard let text = await GrokService.generate(prompt: prompt, maxTokens: 300, temperature: 0.1, timeout: 8) else {
            // Do NOT cache the fallback. A failed Grok call (cold backend,
            // timeout) yields a thin keyword-only Interpretation; caching it
            // pinned that weak answer for the session, so a later retry of the
            // SAME query never got the real classification. Fallbacks are cheap
            // to recompute — let the next attempt recover.
            return fallback
        }

        let result = Self.parse(text, fallback: fallback)
        cacheInsert(key: key, value: result)
        return result
    }

    private func cacheInsert(key: String, value: Interpretation) {
        if cache[key] == nil {
            cacheOrder.append(key)
            if cacheOrder.count > cacheLimit {
                let evicted = cacheOrder.removeFirst()
                cache.removeValue(forKey: evicted)
            }
        }
        cache[key] = value
    }

    // MARK: - Pure helpers (stateless — safe off the actor)

    nonisolated private static func buildPrompt(_ query: String) -> String {
        """
        NYC building search classifier. Query: "\(query)"

        Return JSON only:
        {
          "aesthetics": {<key>: 0-1},  // keys: classicist romantic stylist modernist industrialist visionary popCulturalist vernacularist austerist
          "style_family": <early|victorian|beaux_arts|deco_modern|postmodern|other|null>,
          "building_types": [<row house|apartment building|warehouse|office building|church|school|factory|hotel|mansion|theater|museum|library|synagogue|loft building|town house|...>],
          "primary_aesthetic": <Classicist|Romantic|Stylist|Modernist|Industrialist|Visionary|Pop Culturalist|Vernacularist|Austerist|null>,
          "poi_query": <bar|cafe|restaurant|museum|park|library|null>,
          "architectural_query": <use your knowledge: expand architect firm acronyms to full name, expand style terms to all known synonyms/variants comma-separated, null if only material/date/type>,
          "materials": [<Brick|Brownstone|Limestone|Concrete|Wood Frame|Cast Iron|Glass and Steel|Marble|Granite|Stucco|Terra Cotta|Stone|...>],
          "year_from": <int|null>,
          "year_to": <int|null>
        }

        Examples:
        "art deco bar" → {"aesthetics":{"stylist":0.9},"style_family":"deco_modern","building_types":[],"primary_aesthetic":"Stylist","poi_query":"bar","architectural_query":"art deco","materials":[],"year_from":null,"year_to":null}
        "OMA" → {"aesthetics":{"visionary":1.0},"style_family":null,"building_types":[],"primary_aesthetic":"Visionary","poi_query":null,"architectural_query":"Office for Metropolitan Architecture Rem Koolhaas","materials":[],"year_from":null,"year_to":null}
        "1920s warehouses" → {"aesthetics":{"industrialist":0.7},"style_family":null,"building_types":["warehouse","factory"],"primary_aesthetic":"Industrialist","poi_query":null,"architectural_query":null,"materials":[],"year_from":1920,"year_to":1929}

        Respond with ONLY the JSON object.
        """
    }

    nonisolated private static func parse(_ text: String, fallback: Interpretation) -> Interpretation {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = clean.firstIndex(of: "{"), let end = clean.lastIndex(of: "}"),
              let data = String(clean[start...end]).data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return fallback }
        let validKeys = Set(["classicist","romantic","stylist","modernist","industrialist","visionary","popCulturalist","vernacularist","austerist"])
        var vector: [String: Double] = [:]
        for (k, v) in (parsed["aesthetics"] as? [String: Any] ?? [:]) {
            guard validKeys.contains(k) else { continue }
            if let d = v as? Double { vector[k] = max(0, min(1, d)) }
            else if let i = v as? Int { vector[k] = max(0, min(1, Double(i))) }
        }
        let yearFrom = (parsed["year_from"] as? Int) ?? (parsed["year_from"] as? Double).map { Int($0) }
        let yearTo   = (parsed["year_to"]   as? Int) ?? (parsed["year_to"]   as? Double).map { Int($0) }
        let parsedPOIQuery = parsed["poi_query"] as? String
        return Interpretation(
            aestheticVector: vector,
            styleFamily: parsed["style_family"] as? String,
            buildingTypeKeywords: parsed["building_types"] as? [String] ?? [],
            primaryAesthetic: parsed["primary_aesthetic"] as? String,
            poiQuery: parsedPOIQuery,
            poiCategory: parsedPOIQuery.flatMap { keywordPOICategory($0.lowercased()) },
            architecturalQuery: parsed["architectural_query"] as? String,
            materialKeywords: parsed["materials"] as? [String] ?? [],
            yearFrom: yearFrom,
            yearTo: yearTo
        )
    }

    nonisolated private static func keywordVector(_ q: String) -> [String: Double] {
        if q.contains("gothic") || q.contains("tudor") || q.contains("victorian") { return ["romantic": 1.0] }
        if q.contains("deco") || q.contains("nouveau") || q.contains("gilded") { return ["stylist": 0.9] }
        if q.contains("glass tower") || q.contains("international style") || q.contains("modernist") { return ["modernist": 1.0] }
        if q.contains("warehouse") || q.contains("factory") || q.contains("industrial") { return ["industrialist": 1.0] }
        if q.contains("beaux arts") || q.contains("greek revival") || q.contains("classical") { return ["classicist": 1.0] }
        if q.contains("brutal") || q.contains("concrete") { return ["austerist": 1.0] }
        if q.contains("experimental") || q.contains("futurist") { return ["visionary": 1.0] }
        if q.contains("neon") || q.contains("diner") { return ["popCulturalist": 1.0] }
        if q.contains("brownstone") || q.contains("row house") || q.contains("tenement") { return ["vernacularist": 1.0] }
        return [:]
    }

    nonisolated private static func keywordStyleFamily(_ q: String) -> String? {
        if q.contains("tudor") || q.contains("gothic") || q.contains("victorian") || q.contains("romanesque") { return "victorian" }
        if q.contains("deco") || q.contains("moderne") { return "deco_modern" }
        if q.contains("beaux arts") || q.contains("classical") || q.contains("greek revival") { return "beaux_arts" }
        if q.contains("colonial") || q.contains("federal") || q.contains("georgian") { return "early" }
        if q.contains("postmodern") { return "postmodern" }
        return nil
    }

    nonisolated private static func keywordTypes(_ q: String) -> [String] {
        var t: [String] = []
        if q.contains("house") || q.contains("rowhouse") || q.contains("row house") { t += ["row house", "town house"] }
        if q.contains("apartment") || q.contains("tenement") { t += ["apartment building"] }
        if q.contains("warehouse") || q.contains("factory") { t += ["warehouse", "factory"] }
        if q.contains("church") || q.contains("cathedral") { t += ["church"] }
        if q.contains("office") || q.contains("skyscraper") || q.contains("tower") { t += ["office building"] }
        if q.contains("hotel") { t += ["hotel"] }
        if q.contains("school") { t += ["school"] }
        return t
    }

    nonisolated private static func keywordPOI(_ q: String) -> String? {
        if q.contains("bar") || q.contains("pub") || q.contains("speakeasy") || q.contains("tavern") || q.contains("saloon") { return "bar" }
        if q.contains("cafe") || q.contains("coffee") || q.contains("espresso") { return "cafe" }
        if q.contains("restaurant") || q.contains("diner") || q.contains("bistro") || q.contains("eatery") { return "restaurant" }
        if q.contains("museum") || q.contains("gallery") { return "museum" }
        if q.contains("park") || q.contains("garden") { return "park" }
        if q.contains("library") { return "library" }
        if q.contains("hotel") { return "hotel" }
        if q.contains("theater") || q.contains("theatre") || q.contains("cinema") { return "theater" }
        return nil
    }

    nonisolated static func keywordPOICategory(_ q: String) -> MKPointOfInterestCategory? {
        let lower = q.lowercased()
        if lower.contains("bar") || lower.contains("pub") || lower.contains("speakeasy") || lower.contains("tavern") || lower.contains("saloon") || lower.contains("nightlife") { return .nightlife }
        if lower.contains("cafe") || lower.contains("coffee") || lower.contains("espresso") { return .cafe }
        if lower.contains("restaurant") || lower.contains("diner") || lower.contains("bistro") || lower.contains("eatery") { return .restaurant }
        if lower.contains("museum") || lower.contains("gallery") { return .museum }
        if lower.contains("library") { return .library }
        if lower.contains("hotel") { return .hotel }
        if lower.contains("theater") || lower.contains("theatre") || lower.contains("cinema") { return .movieTheater }
        return nil
    }

    nonisolated static func needsGrokLiveCard(_ q: String) -> Bool {
        keywordPOI(q.lowercased()) != nil
    }
}

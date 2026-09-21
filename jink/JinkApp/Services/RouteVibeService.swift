import Foundation

/// Kit's one line on why each stop fits what you asked for.
///
/// The summary already has a factual line per stop, assembled from fields:
/// "in Longacre Theater. French neoclassical." True, and useless for deciding
/// whether to walk there. This adds the part that sells it: what the room
/// actually feels like, and why it belongs on a route you asked for by saying
/// "a drink".
///
/// One batched call for the whole route, never one per stop. Five calls would
/// be five times the cost and five times the failure surface for a screen the
/// user is already looking at.
///
/// Fail-silent by design. The summary renders complete without this and the
/// lines fade in when they land, so a slow or dead model costs the user
/// nothing but a line they never knew was coming.
enum RouteVibeService {

    /// Lines already paid for, keyed by the route's chain plus the intent that
    /// asked for it.
    ///
    /// Without this, backing out of a summary and reopening it bought the same
    /// five sentences again. The route id is derived from its stops, so the key
    /// is exact: the same walk asked for the same way is the same answer, and a
    /// genuinely different route misses the cache by construction.
    private static var cache: [String: [String: String]] = [:]
    private static let cacheLimit = 24

    /// Keep this brutally plain. The whole legibility pass exists because the
    /// app talked like a seminar, and a model asked to describe architecture
    /// will reach for the style term every time unless told not to.
    private static let rules = """
    You are Kit, writing one line per stop for a walking route in New York.

    Voice:
    - Name what someone would SEE or FEEL standing there. Never lead with a \
    style term. "Old bank lobby, ceilings too high for a bar" beats \
    "Beaux-Arts banking hall". Use the term only if it is the joke.
    - Talk like a person who knows the block, not a guidebook or a listing.
    - NEVER use an em dash. Use a full stop. This is the loudest tell that a \
    line was machine-written and it is banned.
    - No exclamation marks, no "nestled", no "hidden gem", no "vibes".
    - One sentence. Under 110 characters. Lowercase start is fine.

    Truth:
    - Use ONLY what the given detail says. Invent nothing: no dates, no names, \
    no claims about drinks, food, prices or hours.
    - If the detail is thin, say something honest about the walk or the block \
    instead of inflating it.
    """

    /// Returns lines keyed by stop id. Missing keys mean "no line", never an
    /// error the caller has to handle.
    static func lines(for stops: [RouteStop], intent: JinkIntent) async -> [String: String] {
        guard !stops.isEmpty else { return [:] }

        let key = intent.rawValue + "|" + stops.map(\.id).joined(separator: ",")
        if let hit = cache[key] { return hit }

        let inventory = stops.enumerated().map { i, s in
            let detail = (s.writeup ?? "").prefix(240)
            return "\(i + 1). [\(s.source.rawValue)] \(s.title)\ndetail: \(detail.isEmpty ? "none" : String(detail))"
        }.joined(separator: "\n\n")

        let prompt = """
        \(rules)

        The user asked for: \(intent.label) (\(intent.hint)).
        Tie each line to that where it honestly fits. Do not force it on stops \
        that are clearly not that; for those, say why they are worth the two \
        minutes anyway.

        Stops:
        \(inventory)

        Return ONLY a JSON array of \(stops.count) strings, in the same order, \
        no keys, no markdown fences.
        """

        guard let raw = await KitAIService.generate(
            prompt: prompt,
            maxTokens: 60 * stops.count + 120,
            temperature: 0.7,          // this is the one call in the app that wants some personality
            timeout: 18
        ) else { return [:] }

        let cleaned = raw
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let data = cleaned.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data)
        else {
            print("[RouteVibe] unparseable: \(cleaned.prefix(160))")
            return [:]
        }

        var out: [String: String] = [:]
        for (i, stop) in stops.enumerated() where i < arr.count {
            // Belt and braces on the dash: the instruction is in the prompt,
            // but a banned character is cheaper to strip than to re-ask for.
            let line = arr[i]
                .replacingOccurrences(of: " — ", with: ". ")
                .replacingOccurrences(of: "—", with: ",")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { out[stop.id] = line }
        }
        // Only a real answer is worth keeping. Caching an empty result would
        // make one bad response permanent for that route.
        if !out.isEmpty {
            if cache.count >= cacheLimit { cache.removeAll() }
            cache[key] = out
        }
        return out
    }
}

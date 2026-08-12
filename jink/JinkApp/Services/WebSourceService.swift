import Foundation

/// Fetches web sources from the backend's capped Brave fan-out instead of
/// letting the model run its own searches.
///
/// Why this exists
/// ---------------
/// The narrative paths attached a `web_search` tool to the model and let it
/// decide how many queries to run. That is agentic search: the count is the
/// model's choice, invisible to us and uncappable from here. In the backend's
/// lore pipeline the same pattern was measured at 13–24 searches for one
/// building, with a tail near $0.55 — which is why that pipeline replaced it
/// with a fixed fan-out. This is the client half of the same move.
///
/// Two things change beyond cost:
///
/// * **The cap is server-side.** `MAX_QUERIES` lives in the backend, where a
///   modified or decompiled client cannot raise it. A cap enforced here would
///   be a suggestion.
/// * **Citations become deterministic.** The prose is synthesized from exactly
///   the snippets returned here, so a cited URL is the page the text was
///   written from — not a link the model chose to attach afterwards. Dead,
///   wrong-building, and landing-page citations cannot occur by construction.
///
/// The Brave key stays on the server. Shipping it would recreate the problem
/// the LLM proxy exists to solve.
enum WebSourceService {
    /// Same `SCAN_API_URL` the rest of the app uses, so the host stays config.
    private static var baseURLString: String {
        (Bundle.main.object(forInfoDictionaryKey: "SCAN_API_URL") as? String)
            .flatMap { $0.hasPrefix("$(") || $0.isEmpty ? nil : $0 }
            ?? "https://nycscanning-production.up.railway.app"
    }

    struct Result {
        /// Titles and snippets, formatted as source material for synthesis.
        let sourceText: String
        /// The URLs those snippets came from, for the SOURCES: block.
        let sources: [String]
    }

    private struct Response: Decodable {
        let source_text: String?
        let sources: [String]?
        let queries_run: Int?
        let configured: Bool?
    }

    /// Fetch sources for a building or place. Returns nil when there is nothing
    /// usable — no key, no results, or a subject too thin to query.
    ///
    /// Callers must treat nil as "write from what you already hold" rather than
    /// as an error. A narrative without web grounding is worse than one with it,
    /// but it is far better than no narrative, and the user cannot act on a
    /// search miss.
    static func fetch(
        buildingName: String? = nil,
        address: String? = nil,
        architect: String? = nil,
        yearBuilt: String? = nil,
        categories: [String]? = nil,
        claim: String? = nil,
        timeout: TimeInterval = 20
    ) async -> Result? {
        guard let url = URL(string: "\(baseURLString)/api/search/sources") else { return nil }

        // The endpoint takes structured fields, not a free-text query — that is
        // what keeps it from being an open search proxy billing our Brave
        // subscription for anything a token holder cares to ask.
        var payload: [String: Any] = [:]
        if let v = buildingName?.trimmingCharacters(in: .whitespaces), !v.isEmpty, v != "0" {
            payload["building_name"] = v
        }
        if let v = address?.trimmingCharacters(in: .whitespaces), !v.isEmpty {
            payload["address"] = v
        }
        if let v = architect?.trimmingCharacters(in: .whitespaces),
           !v.isEmpty, !["unknown", "not determined"].contains(v.lowercased()) {
            payload["architect"] = v
        }
        if let v = yearBuilt?.trimmingCharacters(in: .whitespaces), !v.isEmpty {
            payload["year_built"] = v
        }
        if let c = categories, !c.isEmpty { payload["categories"] = c }
        // A specific assertion to corroborate. The server reduces it to terms
        // and combines it with the subject, so it narrows the search rather
        // than replacing it — passing a claim never turns this into an
        // unanchored query. Truncated to the server's own cap so an
        // over-long lead is rejected here rather than 422-ing the request.
        if let cl = claim?.trimmingCharacters(in: .whitespacesAndNewlines), !cl.isEmpty {
            payload["claim"] = String(cl.prefix(2000))
        }

        // The server refuses a subject with neither name nor address; skip the
        // round trip rather than spend it learning that.
        guard payload["building_name"] != nil || payload["address"] != nil else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = timeout
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        req.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            print("[WebSource] network error: \(error)")
            return nil
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(Response.self, from: data)
        else { return nil }

        // `configured: false` means the server has no Brave key — a different
        // thing from "the web had nothing", and the distinction is worth a log
        // line because it is otherwise invisible from out here.
        if decoded.configured == false {
            print("[WebSource] backend has no BRAVE_API_KEY — no web grounding")
            return nil
        }

        guard let text = decoded.source_text,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }

        let urls = decoded.sources ?? []
        print("[WebSource] queries=\(decoded.queries_run ?? 0) sources=\(urls.count) chars=\(text.count)")
        return Result(sourceText: text, sources: urls)
    }

    /// Wrap fetched snippets as a user-turn message for `/v1/responses`.
    ///
    /// The instruction is strict for a reason: handed loose snippets, a model
    /// will cheerfully blend them with what it already believes about a famous
    /// building nearby. Grounding is the entire point of paying for the search.
    static func groundingMessage(_ result: Result) -> [String: Any] {
        [
            "role": "user",
            "content": """
            Web search results for this subject. Use these snippets as your \
            outside material, and do not invent facts to fill gaps. If a \
            snippet is about a different building or place, ignore it entirely \
            rather than adapting it.

            Write the piece as usual — same voice, same markdown, same length \
            rules. NEVER mention these sources, their limits, or what they do \
            not say. Lines like "the provided source does not document…" are \
            forbidden: the reader wants the building, not a report on our \
            research. If there is little to say, say less, well.

            \(result.sourceText)
            """
        ]
    }
}

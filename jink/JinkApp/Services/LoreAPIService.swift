import Foundation

/// Fetches building lore from the backend's tiered chain instead of paying for
/// an agentic web search on every building.
///
/// Why this exists
/// ---------------
/// `BuildingNarrativeService` generated every narrative by calling Grok with
/// the web-search tool attached — the most expensive path available, run
/// unconditionally. Measured at 13–24 internal searches per building, with a
/// tail reaching ~$0.55 for one building.
///
/// The backend already holds NYC Landmarks Preservation Commission designation
/// report text for ~13,000 buildings, keyed by BIN. For those, the facts are on
/// hand and better sourced than anything an open-web search returns, and
/// answering from them costs a single cheap synthesis call.
///
/// This service tries that first. Grok remains the fallback for every building
/// the chain can't answer, so nothing loses lore — it only stops paying for
/// search when a primary source is already available.
enum LoreAPIService {
    /// Backend base URL. Same `SCAN_API_URL` the rest of the app uses, so the
    /// host stays a config change rather than a hardcoded string.
    private static var baseURLString: String {
        (Bundle.main.object(forInfoDictionaryKey: "SCAN_API_URL") as? String)
            .flatMap { $0.hasPrefix("$(") || $0.isEmpty ? nil : $0 }
            ?? "https://nycscanning-production.up.railway.app"
    }

    /// What the tiered chain returned, plus how specific it is.
    struct Result {
        let lore: String
        /// `landmark_chunks` | `wikipedia` | `web_search` | `cache`
        let tier: String
        /// `"building"` when the text is about THIS building; nil when it is
        /// the district-level blurb shared across a whole historic district.
        let specificity: String?
        /// The designation report URL, when the answer came from one.
        let source: String?
        /// Opening context: this building read against its block, written
        /// from neighbouring buildings' own cached narratives. Nil until a
        /// block has enough documented neighbours to say anything true.
        let comparative: String?
        /// False when the backend returned assembled SOURCE MATERIAL rather
        /// than finished prose. Material must never be shown to a user: it is
        /// OCR'd designation-report typescript and fetched page text, and it
        /// carries hearing boilerplate ("Six witnesses spoke in favor of
        /// designation"). It exists to be written FROM.
        let synthesized: Bool
        /// Every citation the chain produced, primary first. Carries the
        /// architect's own project page, which the tier that answered cannot
        /// supply on its own — the chain short-circuits before the search tier,
        /// so the backend fetches it separately.
        let sources: [String]
    }

    private struct Response: Decodable {
        let lore: String?
        let tier: String?
        let specificity: String?
        let source: String?
        /// Absent on older backends, hence optional — decoding must not fail
        /// against a deploy that predates it.
        let sources: [String]?
        let comparative: String?
        let synthesized: Bool?
    }

    /// Fetch lore for a BIN. Returns nil on any failure, on an empty answer, or
    /// when the only text available is district-level.
    ///
    /// Rejecting district-level text is the important part. Most buildings in a
    /// historic district share ONE generic paragraph about the district, so
    /// accepting it would hand every building on a block identical lore — worse
    /// than the Grok narrative it would be replacing, and the exact failure the
    /// backend's specificity flag exists to expose. When that's all there is, we
    /// return nil and let the caller fall through to Grok.
    /// `timeout` is 30, not 12. A CACHED answer returns in ~0.1-0.4s, so this
    /// budget is only ever spent on a building nobody has generated yet — where
    /// the chain takes 10-20s (Wikipedia/LPC fetch, then synthesis).
    ///
    /// At 12 the client gave up on essentially every cold building, logged a
    /// timeout, and regenerated the whole narrative itself — paying twice and
    /// discarding an answer the server had already produced and cached. The
    /// field-test log is full of exactly that. Waiting is strictly cheaper than
    /// duplicating the work, and the caller is asynchronous.
    ///
    /// `generate: false` makes this cache-only: the backend answers from its
    /// `storytelling` column or returns nothing, and never runs the billed
    /// chain. That is the contract prefetching needs — warming a tap is worth a
    /// cache read, never worth paying to generate a building nobody opened.
    /// `material: true` asks the backend for assembled SOURCE MATERIAL instead
    /// of finished prose.
    ///
    /// This is what stops the app paying for the same web search twice. The
    /// backend's landmark and Wikipedia tiers each ran a Brave fan-out, and
    /// `KitAIService` then ran its OWN fan-out over the same building — two
    /// billed searches for one writeup. In material mode the backend does the
    /// retrieval once and hands over what it found; the client skips its own
    /// fan-out and spends its single LLM call writing from that.
    static func fetch(bin: String,
                      generate: Bool = true,
                      material: Bool = true,
                      timeout: TimeInterval = 30) async -> Result? {
        let clean = bin.replacingOccurrences(of: ".0", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, clean.allSatisfy(\.isNumber) else { return nil }
        // Only send parameters that change behaviour, so the common URL stays
        // byte-identical to what any HTTP cache already holds.
        var params: [String] = []
        if !generate { params.append("generate=false") }
        if material { params.append("material=true") }
        let suffix = params.isEmpty ? "" : "?" + params.joined(separator: "&")
        guard let url = URL(string: "\(baseURLString)/api/lore/\(clean)\(suffix)")
        else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = timeout

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            print("[LoreAPI] bin=\(clean) network error: \(error)")
            return nil
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let lore = decoded.lore,
              !lore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }

        // District-level text is real grounding but is NOT about this building.
        // `cache` carries no specificity of its own — it is whatever tier wrote
        // it — so it is allowed through; it was gated when first generated.
        let tier = decoded.tier ?? "unknown"
        let synthesized = decoded.synthesized ?? true
        // The district rejection applies to PROSE, not to material.
        //
        // Serving district text as a building's story hands every building on
        // the block the same paragraph — that is what this gate exists to stop.
        // Material is the opposite case: it is never shown, it is written FROM,
        // and a designation report's district section is legitimate context for
        // a building inside that district. Rejecting it here cost Washington
        // Arch 7,615 characters of material — including its own full Wikipedia
        // article, which the backend's fan-out had already fetched and paid for
        // — and sent the writer to a cold ungrounded call instead.
        //
        // The flag still travels with it, so the prompt can mark which part is
        // about the district rather than the building.
        if tier != "cache", synthesized, decoded.specificity != "building" {
            print("[LoreAPI] bin=\(clean) tier=\(tier) REJECTED district-level prose — falling back")
            return nil
        }

        print("[LoreAPI] bin=\(clean) tier=\(tier) specificity=\(decoded.specificity ?? "-") len=\(lore.count)")
        // Fall back to the single `source` so a backend without the field still
        // yields a citation rather than none.
        let all = decoded.sources ?? [decoded.source].compactMap { $0 }
        return Result(lore: lore, tier: tier,
                      specificity: decoded.specificity, source: decoded.source,
                      comparative: decoded.comparative,
                      synthesized: decoded.synthesized ?? true,
                      sources: all)
    }

    /// Append a `SOURCES:` block, in the format `NarrativeParser.split` expects.
    ///
    /// These citations are deterministic in a way the model-chosen ones never
    /// were: each URL is a document the prose was actually synthesized from, or
    /// the architect's own page for this building, held by us rather than
    /// attached by a model. The whole class of missing, dead, and wrong-building
    /// citations cannot occur here.
    ///
    /// Renders ALL sources, not just the primary. The Wikipedia tier answers a
    /// large share of well-known buildings, and until the backend started
    /// returning its article URL those shipped with no citation at all —
    /// rendering only `source` would have kept most of that gap open even after
    /// the fix, since the architect page arrives in the list rather than as the
    /// primary.
    /// Prepend the block context, so the piece reads context → detail.
    ///
    /// Deliberately ONE body of text rather than a second UI section. A
    /// building's story wants a wide shot before a close-up — what this street
    /// was arguing about, then why this building exists — and splitting that
    /// into two labelled panels turns a narrative into a form. The backend
    /// writes it as an establishing paragraph for exactly this reason.
    private static func withOpeningContext(_ result: Result) -> String {
        guard let c = result.comparative?.trimmingCharacters(in: .whitespacesAndNewlines),
              !c.isEmpty else { return result.lore }
        return c + "\n\n" + result.lore
    }

    static func withSourcesBlock(_ result: Result) -> String {
        let body = withOpeningContext(result)
        let valid = result.sources.filter {
            guard let url = URL(string: $0) else { return false }
            return url.host != nil
        }
        guard !valid.isEmpty else { return body }
        let lines = valid.map { "- \($0)" }.joined(separator: "\n")
        return body + "\n\nSOURCES:\n" + lines
    }
}

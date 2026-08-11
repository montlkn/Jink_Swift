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
    }

    private struct Response: Decodable {
        let lore: String?
        let tier: String?
        let specificity: String?
        let source: String?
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
    static func fetch(bin: String, timeout: TimeInterval = 12) async -> Result? {
        let clean = bin.replacingOccurrences(of: ".0", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, clean.allSatisfy(\.isNumber) else { return nil }
        guard let url = URL(string: "\(baseURLString)/api/lore/\(clean)") else { return nil }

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
        if tier != "cache" && decoded.specificity != "building" {
            print("[LoreAPI] bin=\(clean) tier=\(tier) REJECTED district-level — falling back")
            return nil
        }

        print("[LoreAPI] bin=\(clean) tier=\(tier) specificity=\(decoded.specificity ?? "-") len=\(lore.count)")
        return Result(lore: lore, tier: tier,
                      specificity: decoded.specificity, source: decoded.source)
    }

    /// Append a `SOURCES:` block naming the designation report the text came
    /// from, in the format `NarrativeParser.split` already expects.
    ///
    /// These citations are deterministic in a way the Grok ones never were:
    /// the URL is the document the prose was actually synthesized from, held by
    /// us, rather than a link the model chose to attach. The whole class of
    /// missing, dead, and wrong-building citations cannot occur here.
    static func withSourcesBlock(_ result: Result) -> String {
        guard let source = result.source,
              let url = URL(string: source), url.host != nil else {
            return result.lore
        }
        return result.lore + "\n\nSOURCES:\n- \(source)"
    }
}

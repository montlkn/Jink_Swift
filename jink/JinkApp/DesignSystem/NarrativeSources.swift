import SwiftUI

// MARK: - Narrative parser + sources disclosure
//
// Kit narratives end with a trailing `SOURCES:` block (see the narrative
// prompt in KitAIService). We split it off so the prose renders clean and
// the URLs surface as a small disclosure. Reused across every surface that
// renders a Kit narrative: BuildingDetailSheet (map flow), BuildingInfoView
// (post-scan flow), FeaturedLandmarkView (Passport "Today" card). Narratives
// cached before the SOURCES envelope existed simply produce an empty
// `sources` array and the disclosure stays hidden.

/// Parse a prose string as inline markdown, falling back to plain text.
///
/// Every Kit-authored string in the app renders through here (or through a
/// caller that pre-cleans with `InlineCitations`), so this is where the two
/// classes of raw-markup leakage are killed globally:
/// - xAI's web_search tool injects inline `[[n]](url)` citation tokens into
///   the prose itself — stripped (the URLs surface via SourcesDisclosure).
/// - Unpaired or cross-line `**`/`*` markers that the markdown parser leaves
///   as literal text — scrubbed so an asterisk can never reach the screen.
func narrativeAttributed(_ string: String) -> AttributedString {
    let clean = scrubEmDashes(InlineCitations.extract(from: string).clean)
    var attr = (try? AttributedString(markdown: clean, options: .init(interpretedSyntax: .inlineOnly)))
        ?? AttributedString(clean)
    while let r = attr.range(of: "*") { attr.removeSubrange(r) }
    return attr
}

/// Replace em-dashes (U+2014) with commas, product decision, an em-dash is
/// a strong "AI-generated" tell and the app must read as human-authored
/// prose. Handles the common spaced form (" — ") as well as bare/adjacent
/// dashes, then cleans up any doubled punctuation or spacing left behind
/// by the substitution (e.g. a dash sitting right next to an existing
/// comma or period). Runs on every narrative rendered through
/// `narrativeAttributed` — building prose, place prose, and all Kit
/// output — so this single scrub covers every surface at once.
func scrubEmDashes(_ text: String) -> String {
    guard text.contains("\u{2014}") else { return text }
    var result = text
    // Spaced form first: " — " -> ", " (the common case, reads cleanest).
    result = result.replacingOccurrences(of: " \u{2014} ", with: ", ")
    // Any remaining em-dashes (unspaced, or only spaced on one side) -> ",".
    result = result.replacingOccurrences(of: "\u{2014}", with: ",")
    // Collapse doubled punctuation left behind when the dash sat directly
    // next to an existing comma or period.
    result = result.replacingOccurrences(of: ", ,", with: ",")
    result = result.replacingOccurrences(of: ",,", with: ",")
    result = result.replacingOccurrences(of: ".,", with: ".")
    result = result.replacingOccurrences(of: ",.", with: ".")
    // A bare em-dash becomes a comma with nothing after it: "the 1970s\u{2014}and
    // it still stands" scrubbed to "the 1970s,and it still stands", which shipped
    // to the screen looking like the prose itself was broken. The substitution
    // above only spaces the " \u{2014} " form correctly, so re-space the rest here:
    // a comma or period immediately followed by a letter or digit gets one.
    // Deliberately narrow. A comma is re-spaced only before a LETTER, so
    // "1,250 feet" is untouched; a period only between a lowercase letter and a
    // capital, so "U.S.A" and "1.5" are untouched and "stands.The" is fixed.
    result = result.replacingOccurrences(
        of: "(,)([A-Za-z])", with: "$1 $2", options: .regularExpression
    )
    result = result.replacingOccurrences(
        of: "([a-z])(\\.)([A-Z])", with: "$1$2 $3", options: .regularExpression
    )
    // And drop any space left sitting BEFORE the punctuation ("1970s ,and").
    result = result.replacingOccurrences(
        of: "\\s+([,.])", with: "$1", options: .regularExpression
    )
    // Collapse any doubled spaces introduced by the substitutions.
    while result.contains("  ") {
        result = result.replacingOccurrences(of: "  ", with: " ")
    }
    return result
}

// MARK: - Inline citations
//
// The Agent Tools web_search flow writes citation tokens directly into the
// assistant prose — `creek.[[1]](https://…)` — in addition to the structured
// annotations. The narrative path already rebuilds a SOURCES: block from the
// real annotation URLs; the chat path streams raw prose, so the tokens must be
// stripped at parse time and the URLs harvested for the same SourcesDisclosure
// treatment the building sheets use.
enum InlineCitations {
    /// Matches a complete citation token: `[[3]]` with an optional `(url)`.
    private static let token = try! NSRegularExpression(
        pattern: #"\[\[\d+\]\](\((https?://[^)\s]+)\))?"#
    )

    /// Strip every complete citation token and return the cleaned prose plus
    /// the cited URLs in first-seen order, de-duplicated.
    static func extract(from text: String) -> (clean: String, urls: [URL]) {
        guard text.contains("[[") else { return (text, []) }
        let ns = text as NSString
        var clean = ""
        var urls: [URL] = []
        var cursor = 0
        for m in token.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            clean += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            if m.range(at: 2).location != NSNotFound,
               let u = URL(string: ns.substring(with: m.range(at: 2))) {
                urls.append(u)
            }
            cursor = m.range.location + m.range.length
        }
        clean += ns.substring(from: cursor)
        var seen = Set<String>()
        return (clean, urls.filter { seen.insert($0.absoluteString).inserted })
    }

    /// Streaming-safe variant: additionally withholds a trailing PARTIAL
    /// citation (`[[`, `[[1]](https://ny…`) that hasn't finished arriving, so
    /// half a token never flashes on screen mid-stream. Withhold runs before
    /// extract — otherwise a bare `[[1]]` prefix of a still-arriving link
    /// would be stripped and its dangling `(https://…` leak through.
    static func stripStreaming(_ text: String) -> String {
        var working = text
        if let r = working.range(
            of: #"\[\[?\d*(\]\]?(\([^)]*)?)?$"#, options: .regularExpression
        ) {
            working = String(working[..<r.lowerBound])
        }
        return extract(from: working).clean
    }
}

/// Split prose into non-empty paragraph strings.
///
/// Kit is told to write "flowing paragraphs only" but frequently returns the
/// whole narrative as one unbroken block (no blank lines), which renders as a
/// wall of text. Many rows were also cached before any formatting existed. So
/// we can't rely on author-supplied breaks: when the prose has no paragraph
/// breaks of its own, we group its sentences into ~2-sentence paragraphs at
/// render time so old and new narratives both read editorially.
func narrativeParagraphs(_ prose: String) -> [String] {
    // Honour explicit author breaks first (single OR double newline).
    let explicit = prose
        .components(separatedBy: "\n")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    if explicit.count > 1 { return explicit }

    // No author breaks — reflow by grouping sentences.
    let single = explicit.first ?? prose.trimmingCharacters(in: .whitespaces)
    return groupSentences(single, perParagraph: 2)
}

/// True when a tokenizer-produced "sentence" clearly runs on into the next —
/// it ends on a personal initial, or leaves a markdown emphasis span open.
private func endsMidSentence(_ s: String) -> Bool {
    if s.range(of: #"(^|[\s(\*_"“])[A-Z]\.[\*_]*$"#, options: .regularExpression) != nil {
        return true
    }
    if s.components(separatedBy: "**").count % 2 == 0 { return true }
    return false
}

/// Break a single block of prose into sentences and regroup them into
/// paragraphs of `perParagraph` sentences. Uses the platform sentence
/// tokenizer so abbreviations ("St.", "Mr.", "1984.") don't mis-split.
private func groupSentences(_ text: String, perParagraph: Int) -> [String] {
    guard !text.isEmpty else { return [] }
    var sentences: [String] = []
    text.enumerateSubstrings(in: text.startIndex..<text.endIndex,
                             options: [.bySentences, .localized]) { sub, _, _, _ in
        if let s = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            sentences.append(s)
        }
    }
    // Fallback if the tokenizer yielded nothing usable.
    if sentences.count <= 1 { return [text] }

    // Repair boundaries the tokenizer got wrong. It handles "St."/"Mr." on its
    // own, but an initial wrapped in markdown ("the **J. Ottman Lithographic
    // Company**") hides the abbreviation from it: it sees "**J." , calls that a
    // sentence end, and the Puck Building's writeup rendered as "...also housed
    // the J." followed by a paragraph starting "Ottman Lithographic Company".
    // Mid-name breaks like that read as truncated content, so the narrative
    // looks half-missing when the stored text is whole.
    //
    // Two tells that a break is spurious, both cheap: the fragment ends on a
    // lone capital initial, or it carries an odd number of `**` markers and so
    // has an emphasis span still open. Either way, glue it to the next.
    var merged: [String] = []
    for sentence in sentences {
        if let previous = merged.last, endsMidSentence(previous) {
            merged[merged.count - 1] = previous + " " + sentence
        } else {
            merged.append(sentence)
        }
    }
    sentences = merged
    if sentences.count <= 1 { return [text] }

    var paragraphs: [String] = []
    var i = 0
    while i < sentences.count {
        let chunk = sentences[i..<min(i + perParagraph, sentences.count)]
        paragraphs.append(chunk.joined(separator: " "))
        i += perParagraph
    }
    // Avoid a lonely one-sentence final paragraph — fold it into the previous.
    if paragraphs.count >= 2,
       let last = paragraphs.last,
       last.range(of: #"[.!?]"#, options: .regularExpression) != nil,
       countSentences(last) == 1 {
        let tail = paragraphs.removeLast()
        paragraphs[paragraphs.count - 1] += " " + tail
    }
    return paragraphs
}

private func countSentences(_ text: String) -> Int {
    var n = 0
    text.enumerateSubstrings(in: text.startIndex..<text.endIndex,
                             options: [.bySentences, .localized]) { sub, _, _, _ in
        if let s = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { n += 1 }
    }
    return n
}

enum NarrativeParser {
    /// Self-reported quality assessment emitted in a lore-contribution's
    /// QUALITY: trailer (see KitAIService.generateLoreContribution). Drives the
    /// client-side eligibility gate before a contribution may be staged.
    struct Quality {
        let score: Int
        let reason: String
        let category: String?
    }

    struct Parts {
        let prose: String
        let sources: [(label: String, url: URL)]
        /// Optional structured backfill facts emitted in the narrative's
        /// FACTS: trailer. Used by BuildingNarrativeService to write nulls-
        /// only enrichment back to the DB. Keys: "architect", "year_built",
        /// "mat_prim". Empty-string values are dropped.
        let facts: [String: String]
        /// Optional quality assessment from a lore-contribution's QUALITY:
        /// trailer. nil for ordinary building narratives (no such trailer).
        let quality: Quality?
    }

    /// Finds `marker` only when it starts a line (immediately after "\n", or
    /// at the very start of `text`) — never mid-sentence. A bare
    /// `range(of:)` false-positives whenever the model's own prose contains
    /// the word naturally (e.g. "...corroborated by primary sources: the..."),
    /// which truncates the displayed prose there and feeds the real,
    /// later-appearing SOURCES: block's URLs to a scan that finds nothing
    /// before it, so the citations silently vanish. Skips false matches and
    /// keeps scanning forward for a genuinely anchored one.
    private static func lineAnchoredRange(of marker: String, in text: String) -> Range<String.Index>? {
        var searchStart = text.startIndex
        while let found = text.range(of: marker, options: [.caseInsensitive], range: searchStart..<text.endIndex) {
            let atStart = found.lowerBound == text.startIndex
            let afterNewline = !atStart && text[text.index(before: found.lowerBound)] == "\n"
            if atStart || afterNewline { return found }
            searchStart = found.upperBound
        }
        return nil
    }

    static func split(_ raw: String) -> Parts {
        // QUALITY: and FACTS: must both be parsed before SOURCES is stripped,
        // since they live after the SOURCES block. Pull them first so the
        // remaining tail feeds the source URL extractor unchanged.
        var working = raw

        var quality: Quality? = nil
        if let qRange = lineAnchoredRange(of: "QUALITY:", in: working) {
            let after = working[qRange.upperBound...]
            if let jsonLine = after.split(separator: "\n").first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                let line = jsonLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if let data = line.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    // score may decode as Int or Double depending on the model.
                    let score = (obj["score"] as? Int) ?? (obj["score"] as? Double).map { Int($0) } ?? 0
                    let reason = (obj["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let category = (obj["category"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    quality = Quality(score: score, reason: reason,
                                      category: (category?.isEmpty == false) ? category : nil)
                }
            }
            working = String(working[..<qRange.lowerBound])
        }

        var facts: [String: String] = [:]
        if let factsRange = lineAnchoredRange(of: "FACTS:", in: working) {
            let after = working[factsRange.upperBound...]
            // First non-empty line after FACTS: should be the JSON object.
            if let jsonLine = after.split(separator: "\n").first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                let line = jsonLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if let data = line.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    for (k, v) in obj {
                        if let s = v as? String {
                            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty { facts[k.lowercased()] = trimmed }
                        }
                    }
                }
            }
            working = String(working[..<factsRange.lowerBound])
        }

        guard let range = lineAnchoredRange(of: "SOURCES:", in: working) else {
            return Parts(
                prose: working.trimmingCharacters(in: .whitespacesAndNewlines),
                sources: [],
                facts: facts,
                quality: quality
            )
        }
        let prose = String(working[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(working[range.upperBound...])
        let lines = tail.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [(String, URL)] = []
        for line in lines {
            let stripped = line.drop(while: { $0 == "-" || $0 == "*" || $0 == "•" || $0.isWhitespace })
            guard let url = URL(string: String(stripped)), url.host != nil else { continue }
            let host = url.host?.replacingOccurrences(of: "www.", with: "") ?? String(stripped)
            out.append((host, url))
            if out.count >= 3 { break }
        }
        return Parts(prose: prose, sources: out, facts: facts, quality: quality)
    }
}

// MARK: - Liveness cache
//
// Kit occasionally hallucinates citation URLs despite the prompt's
// "do not invent URLs" instruction. We HEAD-probe each URL once and cache
// the result so dead links never render. Live URLs render normally;
// unverified URLs stay hidden until the probe finishes. Cache is in-memory.
//
// A "dead" verdict expires after `deadTTL`, and a probe that could not reach
// the host at all (offline, DNS blip, timeout) is not cached, so the next open
// probes again. Before 2026-09-24 both were kept for the whole session, so one
// flaky moment hid a link until the app was killed.
actor SourceLivenessCache {
    static let shared = SourceLivenessCache()
    private var status: [URL: (live: Bool, at: Date)] = [:]
    private var inflight: [URL: Task<Bool?, Never>] = [:]
    private let deadTTL: TimeInterval = 10 * 60

    func isLive(_ url: URL) async -> Bool {
        if let cached = status[url] {
            if cached.live || Date().timeIntervalSince(cached.at) < deadTTL { return cached.live }
            status[url] = nil
        }
        if let task = inflight[url] { return await task.value ?? false }
        let task = Task<Bool?, Never> { await probe(url) }
        inflight[url] = task
        let result = await task.value
        inflight[url] = nil
        // nil = unreachable. Report not-live for now but remember nothing.
        guard let result else { return false }
        status[url] = (result, Date())
        return result
    }

    /// true = live, false = definitively dead (404/410/soft-404/redirect to
    /// root), nil = could not reach the host.
    private func probe(_ url: URL) async -> Bool? {
        // The probe exists to cull URLs Kit *hallucinated* — links to pages
        // that don't exist. It must NOT cull links that are real but simply
        // hostile to bots: major publishers (NYTimes, WSJ) and many firm sites
        // reliably answer 403/405/429 to an automated HEAD even though the page
        // is perfectly valid in a browser. Treating those as "dead" was the bug
        // that hid every SOURCES block. So: only a definitive "not found"
        // (404/410) or a total connection failure counts as dead. Bot-blocks
        // and other non-404 statuses are treated as live.
        //
        // Soft-404 detection: some hosts (notably NYTimes) return HTTP 200 for
        // "Page Not Found" error pages. For 2xx responses we fetch the first
        // ~8KB of the body and scan for tell-tale markers. 403/405/429 bot-
        // blocks are intentionally NOT body-scanned — a live page hiding behind
        // bot protection would be incorrectly killed.
        let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"

        // Did the citation point at a specific article (a real path), as opposed
        // to already being a bare homepage? Only deep links can "collapse to root".
        let requestedDeepPath = !url.path.isEmpty && url.path != "/"

        func httpStatus(method: String) async -> Int? {
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = 6
            req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
            if method == "GET" { req.setValue("bytes=0-0", forHTTPHeaderField: "Range") }
            guard let (_, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse else { return nil }
            // Redirect-to-landing-page detection. URLSession follows redirects, so
            // `http.url` is the FINAL destination. A citation that pointed at a
            // real article path but resolved to the site root (path "/" or empty)
            // is a removed/moved page that now dumps the user on the homepage —
            // treat it as dead so the resolver re-searches for the real article.
            if (200..<400).contains(http.statusCode),
               requestedDeepPath,
               let finalPath = http.url?.path,
               (finalPath.isEmpty || finalPath == "/") {
                print("[SourceLiveness] redirect-to-root url=\(url.absoluteString) final=\(http.url?.absoluteString ?? "?")")
                return 404 // treat as dead
            }
            return http.statusCode
        }

        /// Fetch up to 8KB of the response body and scan for soft-404 markers.
        /// Only called after a confirmed 2xx — NOT for bot-block codes.
        func bodyScanLive() async -> Bool {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 8
            req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
            req.setValue("bytes=0-8191", forHTTPHeaderField: "Range")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200..<400).contains(http.statusCode)
            else { return true } // can't read body — assume live
            let snippet = (String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) ?? "").lowercased()
            // Markers that indicate a soft-404 error page.
            let soft404Markers = [
                "page not found",
                "<title>not found",
                "<title>page not found",
                "404 not found",
                "error 404",
                "this page doesn't exist",
                "this page does not exist",
                "the page you requested was not found",
                "we couldn't find that page",
                "sorry, the page you were looking for"
            ]
            let isSoft404 = soft404Markers.contains { snippet.contains($0) }
            if isSoft404 {
                print("[SourceLiveness] soft-404 url=\(url.absoluteString)")
            }
            return !isSoft404
        }

        // Definitive-dead status codes — the page genuinely isn't there.
        let deadCodes: Set<Int> = [404, 410]
        // Bot-block codes: server is alive but hostile to automation.
        let botBlockCodes: Set<Int> = [403, 405, 429]

        let headCode = await httpStatus(method: "HEAD")
        if let code = headCode {
            if deadCodes.contains(code) { return false }
            if (200..<300).contains(code) {
                // 2xx — body-scan to catch soft-404s (e.g. NYTimes returning 200
                // for "Page Not Found"). Bot-blocks are deliberately skipped here.
                return await bodyScanLive()
            }
            if (300..<400).contains(code) { return true } // redirect — live
            if botBlockCodes.contains(code) {
                // Server is hostile to bots but the page is real. Do NOT body-scan.
                return true
            }
            // Other non-2xx/3xx: confirm with a ranged GET.
            if let getCode = await httpStatus(method: "GET") {
                return !deadCodes.contains(getCode)
            }
            return true
        }

        // HEAD didn't even connect. Try GET once before giving up.
        if let getCode = await httpStatus(method: "GET") {
            if deadCodes.contains(getCode) { return false }
            if (200..<300).contains(getCode) { return await bodyScanLive() }
            return true // bot-block or redirect = live
        }
        return nil // unreachable: not a verdict, so not cached
    }
}

struct SourcesDisclosure: View {
    let sources: [(label: String, url: URL)]
    /// When the narrative carried no usable sources (legacy rows, or Kit
    /// emitted only dead URLs that the liveness probe culled), fall back to the
    /// architect's own verified project page discovered by the `/facade` Worker.
    /// The Worker only returns a `page_url` it successfully fetched, so it's
    /// guaranteed live — no probe needed. nil disables the fallback.
    var facadeHint: (architect: String, subject: String)? = nil
    /// Building subject (name or address) used to *repair* dead Kit citation
    /// slugs via the `/resolve-source` Worker. Kit reliably knows which outlet
    /// carries a source (LPC report, NYTimes, Forgotten-NY) but often guesses
    /// the wrong path; the Worker re-searches that same host for this subject
    /// and substitutes the real live URL. Empty disables repair (verify only).
    var subject: String = ""
    var accent: Color = .secondary
    /// Verified/repaired Grok sources from the Worker, in original order.
    @State private var resolvedSources: [(label: String, url: URL)] = []
    @State private var probed = false
    @State private var facadeSource: (label: String, url: URL)? = nil

    private var liveSources: [(label: String, url: URL)] {
        var out = resolvedSources
        // Append the Worker-discovered firm page when it's not already present.
        if let f = facadeSource, !out.contains(where: { $0.url == f.url }) {
            out.append(f)
        }
        // Final guard: never render a bare homepage / section landing page as a
        // citation, even if it passed liveness (a live homepage is still a
        // dead-end link). Wikipedia articles (one /wiki/<X> segment) are exempt.
        return out.filter { Self.isRenderableCitation($0.url) }
    }

    /// A citation is renderable only if it points at real content, not a site
    /// front page. Mirrors KitAIService.sourcesBlock's homepage rejection so both
    /// ends agree.
    static func isRenderableCitation(_ url: URL) -> Bool {
        let host = (url.host ?? "").replacingOccurrences(of: "www.", with: "").lowercased()
        if host.contains("wikipedia.org") { return url.path.count > "/wiki/".count }
        return FacadeSourceService.isDeepProjectPage(url)
    }

    /// Readable label from the URL: de-slugged last path segment, host as a
    /// suffix badge — so a deep article and a bare domain don't both read as
    /// "nytimes.com". Falls back to the host when the path yields nothing.
    static func displayLabel(for url: URL) -> String {
        let host = (url.host ?? "").replacingOccurrences(of: "www.", with: "")
        let segs = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard let last = segs.last else { return host }
        var slug = String(last)
        // Drop a file extension (.pdf/.html) and de-slug.
        if let dot = slug.lastIndex(of: "."), slug.distance(from: dot, to: slug.endIndex) <= 6 {
            slug = String(slug[..<dot])
        }
        slug = slug
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "%20", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !slug.isEmpty, slug.count > 1 else { return host }
        // Wikipedia: the /wiki/<Title> segment IS the title.
        let title = slug.count > 48 ? String(slug.prefix(48)) + "…" : slug
        return "\(title) — \(host)"
    }

    var body: some View {
        Group {
            if !probed {
                // Never present an unverified link as confirmed. Until the
                // resolve/liveness pass finishes, show a quiet placeholder rather
                // than the raw Grok URLs (which may be dead/wrong/homepage).
                if !sources.isEmpty || facadeHint != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Rectangle().fill(Color.primary.opacity(0.85)).frame(height: 1)
                        Text("VERIFYING SOURCES…")
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .tracking(2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
            } else if !liveSources.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Rectangle().fill(Color.primary.opacity(0.85)).frame(height: 1)
                    Text("SOURCES")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(2)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(liveSources, id: \.url) { src in
                            Link(destination: src.url) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("↗")
                                        .font(.appMonospacedCaption(size: 10, weight: .semibold))
                                        .foregroundStyle(accent)
                                    Text(Self.displayLabel(for: src.url))
                                        .font(.appCaption)
                                        .foregroundStyle(accent)
                                        .underline()
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        // Re-run when the sources change OR the architect hint arrives (hydration
        // may land after first render), so the firm-page citation isn't missed.
        .task(id: "\(sources.map(\.url.absoluteString).joined())|\(facadeHint?.architect ?? "")|\(subject)") {
            print("[JINKDIAG] sources PARSED count=\(sources.count) urls=\(sources.map { $0.url.absoluteString })")

            // Resolve the Grok-supplied URLs AND fetch the architect's own verified
            // project page CONCURRENTLY. The facade page must not be gated behind
            // the resolve: when Grok invented dead citation slugs (common — it
            // routinely guesses /projects/bryant-tower when the real path is
            // /projects/the-bryant), every URL may be culled and the firm page is
            // the only thing left to render. Running them in parallel means a slow
            // resolve can never starve the firm citation.
            //
            // The `/resolve-source` Worker both *verifies* live URLs and *repairs*
            // dead ones (re-searching the same host for `subject`), returning only
            // known-good links. If the Worker is unreachable it returns nil and we
            // fall back to the in-app liveness probe (verify-only, no repair).
            async let resolved: [(label: String, url: URL)] = {
                if let workerResolved = await SourceResolverService.resolve(sources: sources, subject: subject) {
                    return workerResolved
                }
                // Fallback: in-app HEAD/GET probe, no repair.
                var live = Set<URL>()
                await withTaskGroup(of: (URL, Bool).self) { group in
                    for src in sources {
                        group.addTask { (src.url, await SourceLivenessCache.shared.isLive(src.url)) }
                    }
                    for await (url, ok) in group where ok { live.insert(url) }
                }
                return sources.filter { live.contains($0.url) }
            }()

            async let firmPage: (label: String, url: URL)? = {
                guard let hint = facadeHint,
                      let page = await FacadeSourceService.firmPageURL(architect: hint.architect, subject: hint.subject)
                else { return nil }
                let host = page.host?.replacingOccurrences(of: "www.", with: "") ?? page.absoluteString
                return (host, page)
            }()

            let live = await resolved
            let firm = await firmPage
            resolvedSources = live
            // Drop the Worker firm page only if a live Grok URL already points at
            // the same firm domain (avoid double-listing). Otherwise surface it.
            if let firm, let hint = facadeHint {
                let alreadyHasFirm = live.contains { FacadeSourceService.hostMatchesArchitect($0.url.host ?? "", architect: hint.architect) }
                facadeSource = alreadyHasFirm ? nil : firm
            } else {
                facadeSource = nil
            }
            print("[JINKDIAG] sources LIVE count=\(live.count) firmPage=\(facadeSource?.url.absoluteString ?? "none") facadeHint=\(facadeHint?.architect ?? "nil")")
            probed = true
        }
    }
}

// MARK: - Facade source service
//
// Thin client for the nyc-archive-proxy `/facade` Worker route. Returns the
// architect's own verified project-page URL (the Worker only returns a page it
// successfully scraped an og:image from, so the link is known-good). Used as a
// citation fallback when a narrative carried no live sources.
enum FacadeSourceService {
    /// Does `host` look like it belongs to `architect`'s own firm? Mirrors the
    /// Worker's token match so we don't double-list the firm page when the
    /// narrative already cited it. e.g. "davidchipperfield.com" ~ "David Chipperfield".
    static func hostMatchesArchitect(_ host: String, architect: String) -> Bool {
        let stop: Set<String> = ["and", "the", "architects", "architecture", "studio", "associates", "partners", "design", "group"]
        let tokens = architect.lowercased()
            .replacingOccurrences(of: "&", with: " ")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 4 && !stop.contains($0) }
        guard !tokens.isEmpty else { return false }
        let bare = host.replacingOccurrences(of: "www.", with: "")
            .components(separatedBy: ".").first ?? host
        return tokens.contains { bare.contains($0) }
    }

    /// True when the URL points to a deep project page (path has ≥2 non-empty
    /// segments), not a bare homepage. e.g. "/projects/via57" passes;
    /// "/" or a single-segment path does not.
    /// True unless `url` is a bare homepage (empty or "/" path). Used to be
    /// ≥2 path segments, which rejected legitimate single-segment article
    /// URLs — common on flat-structured blogs (Forgotten New York, Daytonian
    /// in Manhattan, and similar sites this app's own prompts point Grok at)
    /// that publish at "site.com/article-slug" with no date folder. That was
    /// silently discarding real citations as if they were homepages.
    static func isDeepProjectPage(_ url: URL) -> Bool {
        let path = url.path
        if path.isEmpty || path == "/" { return false }
        let segments = path.split(separator: "/", omittingEmptySubsequences: true)
        return segments.count >= 1
    }

    static func firmPageURL(architect: String, subject: String) async -> URL? {
        // Always production — /facade is a public read-only route; no need for a
        // local Worker just to surface a citation in the simulator.
        let base = "https://nyc-archive-proxy.archivalimages.workers.dev"
        guard !architect.isEmpty, !subject.isEmpty,
              let a = architect.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let s = subject.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "\(base)/facade?architect=\(a)&name=\(s)")
        else { return nil }
        struct FacadeResponse: Decodable { let page_url: String? }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let parsed = try? JSONDecoder().decode(FacadeResponse.self, from: data),
              let str = parsed.page_url, let pageURL = URL(string: str)
        else { return nil }
        // Task 4: reject bare firm homepage — a homepage is useless as a citation
        // and means the Worker found the domain but not a specific project page.
        guard isDeepProjectPage(pageURL) else {
            print("[FacadeSource] REJECT homepage page_url=\(str)")
            return nil
        }
        return pageURL
    }
}

// MARK: - Source resolver service
//
// Thin client for the nyc-archive-proxy `/resolve-source` Worker route. Grok
// reliably names the right *outlet* for a citation (the LPC designation report,
// the NYTimes article, Forgotten-NY) but routinely guesses the wrong slug, so
// the in-app liveness probe culls the dead link and the user sees no sources.
// The Worker HEAD/GET-verifies each claimed URL and, for dead ones, re-searches
// that same host for the building subject and substitutes the real live URL.
// Returns only known-good citations, in the original order, de-duped by host.
enum SourceResolverService {
    /// Resolve Grok's claimed citations to verified/repaired live URLs.
    /// Returns nil when the Worker is unreachable so the caller can fall back to
    /// the in-app verify-only probe. Returns [] when the Worker ran but nothing
    /// survived (every link dead and unrepairable).
    static func resolve(sources: [(label: String, url: URL)], subject: String) async -> [(label: String, url: URL)]? {
        guard !sources.isEmpty else { return [] }
        // Always production — /resolve-source is a public read-only route; no
        // need for a local Worker just to surface citations in the simulator.
        let base = "https://nyc-archive-proxy.archivalimages.workers.dev"
        var comps = URLComponents(string: "\(base)/resolve-source")
        var items = [URLQueryItem(name: "subject", value: subject)]
        items += sources.map { URLQueryItem(name: "u", value: $0.url.absoluteString) }
        comps?.queryItems = items
        guard let url = comps?.url else { return nil }

        struct ResolveResponse: Decodable {
            struct Source: Decodable { let url: String; let host: String?; let repaired: Bool? }
            let sources: [Source]
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let parsed = try? JSONDecoder().decode(ResolveResponse.self, from: data)
        else { return nil }

        return parsed.sources.compactMap { src -> (label: String, url: URL)? in
            guard let u = URL(string: src.url) else { return nil }
            let label = src.host?.replacingOccurrences(of: "www.", with: "")
                ?? u.host?.replacingOccurrences(of: "www.", with: "")
                ?? src.url
            return (label, u)
        }
    }
}

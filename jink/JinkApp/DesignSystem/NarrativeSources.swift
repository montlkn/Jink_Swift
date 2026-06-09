import SwiftUI

// MARK: - Narrative parser + sources disclosure
//
// Grok narratives end with a trailing `SOURCES:` block (see the narrative
// prompt in GrokService). We split it off so the prose renders clean and
// the URLs surface as a small disclosure. Reused across every surface that
// renders a Grok narrative: BuildingDetailSheet (map flow), BuildingInfoView
// (post-scan flow), FeaturedLandmarkView (Passport "Today" card). Narratives
// cached before the SOURCES envelope existed simply produce an empty
// `sources` array and the disclosure stays hidden.

/// Parse a prose string as inline markdown, falling back to plain text.
func narrativeAttributed(_ string: String) -> AttributedString {
    (try? AttributedString(markdown: string, options: .init(interpretedSyntax: .inlineOnly))) ?? AttributedString(string)
}

/// Split prose into non-empty paragraph strings.
func narrativeParagraphs(_ prose: String) -> [String] {
    prose.components(separatedBy: "\n")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
}

enum NarrativeParser {
    struct Parts {
        let prose: String
        let sources: [(label: String, url: URL)]
        /// Optional structured backfill facts emitted in the narrative's
        /// FACTS: trailer. Used by BuildingNarrativeService to write nulls-
        /// only enrichment back to the DB. Keys: "architect", "year_built",
        /// "mat_prim". Empty-string values are dropped.
        let facts: [String: String]
    }

    static func split(_ raw: String) -> Parts {
        // FACTS: must be parsed before SOURCES is stripped, since it lives
        // after the SOURCES block. Pull FACTS first so the remaining tail
        // can be fed through the source URL extractor unchanged.
        var working = raw
        var facts: [String: String] = [:]
        if let factsRange = working.range(of: "FACTS:", options: [.caseInsensitive]) {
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

        guard let range = working.range(of: "SOURCES:", options: [.caseInsensitive]) else {
            return Parts(
                prose: working.trimmingCharacters(in: .whitespacesAndNewlines),
                sources: [],
                facts: facts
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
        return Parts(prose: prose, sources: out, facts: facts)
    }
}

// MARK: - Liveness cache
//
// Grok occasionally hallucinates citation URLs despite the prompt's
// "do not invent URLs" instruction. We HEAD-probe each URL once and cache
// the result for the session so dead links never render. Live URLs render
// normally; unverified URLs stay hidden until the probe finishes, dead URLs
// stay hidden permanently. Cache is in-memory only — no need to persist.
actor SourceLivenessCache {
    static let shared = SourceLivenessCache()
    private var status: [URL: Bool] = [:]
    private var inflight: [URL: Task<Bool, Never>] = [:]

    func isLive(_ url: URL) async -> Bool {
        if let cached = status[url] { return cached }
        if let task = inflight[url] { return await task.value }
        let task = Task<Bool, Never> { await probe(url) }
        inflight[url] = task
        let result = await task.value
        inflight[url] = nil
        status[url] = result
        return result
    }

    private func probe(_ url: URL) async -> Bool {
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 6
        // Many sites (Wikipedia, NYTimes, archdaily) 405 on HEAD or block
        // default agents. Use a browser-like UA and accept any 2xx/3xx.
        req.setValue("Mozilla/5.0 (compatible; JinkBot/1.0)", forHTTPHeaderField: "User-Agent")
        if let (_, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse {
            if (200..<400).contains(http.statusCode) { return true }
            // Some servers reject HEAD outright (405/403). Retry once with GET
            // and a tiny range so we don't pull the whole document.
            if http.statusCode == 405 || http.statusCode == 403 {
                var get = URLRequest(url: url)
                get.httpMethod = "GET"
                get.timeoutInterval = 6
                get.setValue("bytes=0-0", forHTTPHeaderField: "Range")
                get.setValue("Mozilla/5.0 (compatible; JinkBot/1.0)", forHTTPHeaderField: "User-Agent")
                if let (_, r2) = try? await URLSession.shared.data(for: get),
                   let h2 = r2 as? HTTPURLResponse {
                    return (200..<400).contains(h2.statusCode)
                }
            }
            return false
        }
        return false
    }
}

struct SourcesDisclosure: View {
    let sources: [(label: String, url: URL)]
    @State private var expanded = false
    @State private var liveURLs: Set<URL> = []
    @State private var probed = false

    private var liveSources: [(label: String, url: URL)] {
        sources.filter { liveURLs.contains($0.url) }
    }

    var body: some View {
        Group {
            if !probed {
                // Hidden during probe so dead links never flash in.
                EmptyView()
            } else if !liveSources.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                            Text("SOURCES (\(liveSources.count))")
                                .font(.appMonospacedCaption(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    if expanded {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(liveSources, id: \.url) { src in
                                Link(destination: src.url) {
                                    Text(src.label)
                                        .font(.appCaption)
                                        .foregroundStyle(.blue)
                                        .underline()
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                        }
                        .padding(.leading, 14)
                    }
                }
                .padding(.top, 4)
            }
        }
        .task(id: sources.map(\.url)) {
            var live = Set<URL>()
            await withTaskGroup(of: (URL, Bool).self) { group in
                for src in sources {
                    group.addTask { (src.url, await SourceLivenessCache.shared.isLive(src.url)) }
                }
                for await (url, ok) in group where ok { live.insert(url) }
            }
            liveURLs = live
            probed = true
        }
    }
}

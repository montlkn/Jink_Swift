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

enum NarrativeParser {
    struct Parts {
        let prose: String
        let sources: [(label: String, url: URL)]
    }

    static func split(_ raw: String) -> Parts {
        guard let range = raw.range(of: "SOURCES:", options: [.caseInsensitive]) else {
            return Parts(prose: raw.trimmingCharacters(in: .whitespacesAndNewlines), sources: [])
        }
        let prose = String(raw[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(raw[range.upperBound...])
        let lines = tail.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [(String, URL)] = []
        for line in lines {
            let stripped = line.drop(while: { $0 == "-" || $0 == "*" || $0 == "•" || $0.isWhitespace })
            guard let url = URL(string: String(stripped)), url.host != nil else { continue }
            let host = url.host?.replacingOccurrences(of: "www.", with: "") ?? String(stripped)
            out.append((host, url))
            if out.count >= 3 { break }
        }
        return Parts(prose: prose, sources: out)
    }
}

struct SourcesDisclosure: View {
    let sources: [(label: String, url: URL)]
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                    Text("SOURCES (\(sources.count))")
                        .font(.appMonospacedCaption(size: 10, weight: .semibold))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(sources, id: \.url) { src in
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

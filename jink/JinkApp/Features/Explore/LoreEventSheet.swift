import SwiftUI

// MARK: - LoreEventSheet

struct LoreEventSheet: View {
    let event: LoreEvent

    private var categoryLabel: String {
        switch event.category {
        case .crime:        return "DARK HISTORY"
        case .popcult:      return "POP CULTURE"
        case .history:      return "HISTORY"
        case .weird:        return "WEIRD NYC"
        case .disaster:     return "DISASTER"
        case .supernatural: return "SUPERNATURAL"
        case .industrial:   return "INDUSTRIAL"
        case .skybridge:    return "SKYBRIDGE"
        }
    }

    private var categoryIcon: String {
        switch event.category {
        case .crime:        return "🔪"
        case .popcult:      return "🎬"
        case .history:      return "📜"
        case .weird:        return "👁"
        case .disaster:     return "🔥"
        case .supernatural: return "👻"
        case .industrial:   return "⚙️"
        case .skybridge:    return "🌉"
        }
    }

    private var accentColor: Color {
        switch event.category {
        case .crime:        return Color(hex: "#8B0000")
        case .popcult:      return Color(hex: "#6B21A8")
        case .history:      return Color(hex: "#1E3A5F")
        case .weird:        return Color(hex: "#065F46")
        case .disaster:     return Color(hex: "#7C2D12")
        case .supernatural: return Color(hex: "#3B0764")
        case .industrial:   return Color(hex: "#7F1D1D")
        case .skybridge:    return Color(hex: "#0E7490")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {

                // ── Hero image (if available) ────────────────────────
                if let imgURL = event.imageUrl.flatMap({ URL(string: $0) }) {
                    CachedAsyncImage(url: imgURL, contentMode: .fill)
                        .frame(height: 200)
                        .containerRelativeFrame(.horizontal) { w, _ in w - 40 }
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .padding(.top, 20)
                        .padding(.horizontal, 20)
                }

                VStack(alignment: .leading, spacing: 14) {

                    // ── Category + status badges ─────────────────────
                    HStack(spacing: 6) {
                        Text(categoryIcon)
                            .font(.appFootnote)
                        Text(categoryLabel)
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .foregroundStyle(accentColor)
                        if let year = event.year {
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(String(year))
                                .font(.appMonospacedCaption(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        if let badge = event.status.badge {
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(badge)
                                .font(.appMonospacedCaption(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule().fill(Color.primary.opacity(0.75))
                                )
                        }
                    }

                    // ── Title ────────────────────────────────────────
                    Text(event.title)
                        .font(.appTitle2)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    // ── Address ──────────────────────────────────────
                    if let address = event.address {
                        HStack(spacing: 5) {
                            Image(systemName: "mappin")
                                .font(.appCaption2)
                                .foregroundStyle(.secondary)
                            Text(address)
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // ── Divider ──────────────────────────────────────
                    Rectangle()
                        .fill(accentColor.opacity(0.3))
                        .frame(height: 1)

                    // ── Summary ──────────────────────────────────────
                    Text(event.summary)
                        .font(.appBody)
                        .foregroundStyle(.primary.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)

                    // ── Media strip ─────────────────────────────────
                    if !event.media.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(event.media, id: \.url) { item in
                                    MediaItemView(item: item, accentColor: accentColor)
                                }
                            }
                            .padding(.horizontal, 2)
                        }
                    }

                    // ── Sources list ────────────────────────────────
                    SourcesSection(event: event, accentColor: accentColor)

                    // ── Ask More ─────────────────────────────────────
                    AskMoreButton(context: .loreEvent(
                        title: event.title,
                        summary: event.summary,
                        year: event.year.map { String($0) },
                        address: event.address
                    ))

                    // ── Directions + Source buttons ──────────────────
                    HStack(spacing: 10) {
                        Button {
                            let coords = "\(event.lat),\(event.lng)"
                            if let url = URL(string: "maps://?daddr=\(coords)&dirflg=w") {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.triangle.turn.up.right.circle")
                                    .font(.appFootnote)
                                Text("Directions")
                                    .font(.appSubheadlineSemi)
                            }
                            .foregroundStyle(accentColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                        }

                        if let pageURL = event.pageURL {
                            Link(destination: pageURL) {
                                HStack(spacing: 6) {
                                    Text("Read more")
                                        .font(.appSubheadlineSemi)
                                    Image(systemName: "arrow.up.right.square")
                                        .font(.appFootnote)
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(accentColor, in: RoundedRectangle(cornerRadius: 13))
                            }
                        }
                    }

                    Spacer(minLength: 32)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
    }
}

// MARK: - MediaItemView

private struct MediaItemView: View {
    let item: LoreMedia
    let accentColor: Color

    var body: some View {
        switch item.type {
        case "image":
            if let url = URL(string: item.url) {
                CachedAsyncImage(url: url, contentMode: .fill)
                .frame(width: 160, height: 110)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .bottomLeading) {
                    if !item.caption.isEmpty {
                        Text(item.caption)
                            .font(.appCaption2)
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.55))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .padding(6)
                    }
                }
            }
        case "quote":
            // Trusted-domain extras (NYT, Atlas Obscura, Brownstoner, etc.)
            // are stored as type="quote" by enrich_curated.py. They MUST be
            // tappable — that's the whole point of the extras pass.
            if let url = URL(string: item.url) {
                Link(destination: url) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "\u{201C}")
                            .font(.system(size: 28, weight: .black))
                            .foregroundStyle(accentColor.opacity(0.5))
                            .offset(y: 4)
                        Text(item.caption)
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                    }
                    .frame(width: 160, height: 110)
                    .padding(10)
                    .background(accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        case "pdf":
            if let url = URL(string: item.url) {
                Link(destination: url) {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(accentColor)
                        Text(item.caption)
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                    }
                    .frame(width: 160, height: 110)
                    .padding(10)
                    .background(accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        default:
            EmptyView()
        }
    }
}

// MARK: - SourcesSection
//
// Lists every external link attached to a LoreEvent: the primary `source_url`,
// the `image_url` if present and distinct, and every `media[]` item. Rendered
// as compact tappable rows so a single tap takes the user to the original
// article / archive / news story.
//
// Skipped entirely when the only source is the primary `source_url` AND the
// "Read more" button below covers that case — no point showing the link twice.

private struct SourcesSection: View {
    let event: LoreEvent
    let accentColor: Color

    private struct Source: Identifiable {
        let id = UUID()
        let url: URL
        let caption: String
    }

    /// Collect, dedupe, and prefer the most descriptive caption per URL.
    private var sources: [Source] {
        var seen: Set<String> = []
        var out: [Source] = []

        func add(_ rawURL: String?, caption: String) {
            guard let raw = rawURL, !raw.isEmpty,
                  let u = URL(string: raw) else { return }
            // Normalize on the absolute URL string — captions can differ but
            // the link is what matters for dedup.
            let key = u.absoluteString
            if seen.contains(key) { return }
            seen.insert(key)
            out.append(Source(url: u, caption: caption))
        }

        // image_url first so its host shows up as a Wikipedia / R2 / etc. tag
        add(event.imageUrl, caption: "Image")

        for item in event.media {
            add(item.url, caption: item.caption.isEmpty ? hostLabel(item.url) : item.caption)
        }

        // Skip the primary source_url here — it's already rendered as the
        // "Read more" button at the bottom of the sheet.
        return out
    }

    private func hostLabel(_ rawURL: String) -> String {
        guard let host = URL(string: rawURL)?.host else { return "Source" }
        return host.replacingOccurrences(of: "www.", with: "")
    }

    var body: some View {
        if sources.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("SOURCES")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)

                ForEach(sources) { src in
                    Link(destination: src.url) {
                        HStack(spacing: 10) {
                            Image(systemName: "link")
                                .font(.appCaption.weight(.semibold))
                                .foregroundStyle(accentColor)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(src.caption)
                                    .font(.appSubheadlineSemi)
                                    .foregroundStyle(.primary)
                                Text(hostLabel(src.url.absoluteString))
                                    .font(.appCaption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right.square")
                                .font(.appCaption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 12)
                        .background(
                            accentColor.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

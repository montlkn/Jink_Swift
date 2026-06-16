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

import SwiftUI

// MARK: - LoreEventSheet

struct LoreEventSheet: View {
    let event: LoreEvent

    private var categoryLabel: String {
        switch event.category {
        case .crime:    return "DARK HISTORY"
        case .popcult:  return "POP CULTURE"
        case .history:  return "HISTORY"
        case .weird:    return "WEIRD NYC"
        case .disaster: return "DISASTER"
        }
    }

    private var categoryIcon: String {
        switch event.category {
        case .crime:    return "🔪"
        case .popcult:  return "🎬"
        case .history:  return "📜"
        case .weird:    return "👁"
        case .disaster: return "🔥"
        }
    }

    private var accentColor: Color {
        switch event.category {
        case .crime:    return Color(hex: "#8B0000")
        case .popcult:  return Color(hex: "#6B21A8")
        case .history:  return Color(hex: "#1E3A5F")
        case .weird:    return Color(hex: "#065F46")
        case .disaster: return Color(hex: "#7C2D12")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {

                // ── Hero image (if available) ────────────────────────
                if let imgURL = event.imageUrl.flatMap({ URL(string: $0) }) {
                    AsyncImage(url: imgURL) { phase in
                        if let img = phase.image {
                            img.resizable().scaledToFill()
                        } else if phase.error != nil {
                            Color(.systemGray5)
                        } else {
                            Color(.systemGray6).overlay(ProgressView())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
                }

                VStack(alignment: .leading, spacing: 14) {

                    // ── Category badge ───────────────────────────────
                    HStack(spacing: 6) {
                        Text(categoryIcon)
                            .font(.system(size: 13))
                        Text(categoryLabel)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(accentColor)
                        if let year = event.year {
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(String(year))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }

                    // ── Title ────────────────────────────────────────
                    Text(event.title)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    // ── Address ──────────────────────────────────────
                    if let address = event.address {
                        HStack(spacing: 5) {
                            Image(systemName: "mappin")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text(address)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }

                    // ── Divider ──────────────────────────────────────
                    Rectangle()
                        .fill(accentColor.opacity(0.3))
                        .frame(height: 1)

                    // ── Summary ──────────────────────────────────────
                    Text(event.summary)
                        .font(.body)
                        .foregroundStyle(.primary.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)

                    // ── Source button ────────────────────────────────
                    if let pageURL = event.pageURL {
                        Link(destination: pageURL) {
                            HStack(spacing: 8) {
                                Text("Read more")
                                    .font(.system(size: 15, weight: .semibold))
                                Image(systemName: "arrow.up.right.square")
                                    .font(.system(size: 14))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(accentColor, in: RoundedRectangle(cornerRadius: 13))
                        }
                    }

                    Spacer(minLength: 32)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

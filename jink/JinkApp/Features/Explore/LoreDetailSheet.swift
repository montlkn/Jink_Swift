import SwiftUI

// MARK: - LoreDetailSheet

struct LoreDetailSheet: View {
    let item: LoreItem

    private var sourceLabel: String {
        switch item.source {
        case .wikipedia:    return "WIKIPEDIA"
        case .atlasobscura: return "ATLAS OBSCURA"
        }
    }

    private var sourceBadgeColor: Color {
        switch item.source {
        case .wikipedia:    return Color(hex: "#C00000")
        case .atlasobscura: return Color(hex: "#C49A3C")
        }
    }

    private var sourceIcon: String {
        switch item.source {
        case .wikipedia:    return "W"
        case .atlasobscura: return "◈"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // ── Hero image ───────────────────────────────────────
                if let thumbURL = item.thumbnailURL {
                    AsyncImage(url: thumbURL) { phase in
                        if let img = phase.image {
                            img.resizable().scaledToFill()
                        } else if phase.error != nil {
                            Color(.systemGray5)
                        } else {
                            Color(.systemGray6)
                                .overlay(ProgressView())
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

                    // ── Source badge ─────────────────────────────────
                    HStack(spacing: 6) {
                        Text(sourceIcon)
                            .font(.system(size: 13, weight: .black,
                                          design: item.source == .wikipedia ? .serif : .monospaced))
                            .foregroundStyle(sourceBadgeColor)
                        Text(sourceLabel)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    // ── Title ────────────────────────────────────────
                    Text(item.title)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    // ── Additional images ────────────────────────────
                    if !item.imageURLs.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(Array(item.imageURLs.prefix(3).enumerated()), id: \.offset) { _, imgURL in
                                    AsyncImage(url: imgURL) { phase in
                                        if let img = phase.image {
                                            img.resizable().scaledToFill()
                                        } else {
                                            Color(.systemGray5)
                                        }
                                    }
                                    .frame(width: 130, height: 100)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                            }
                        }
                    }

                    // ── Summary ──────────────────────────────────────
                    if !item.summary.isEmpty {
                        Text(item.summary)
                            .font(.body)
                            .foregroundStyle(.primary.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // ── Read more button ─────────────────────────────
                    Link(destination: item.pageURL) {
                        HStack(spacing: 8) {
                            Text("Read more")
                                .font(.system(size: 15, weight: .semibold))
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 14))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(sourceBadgeColor, in: RoundedRectangle(cornerRadius: 13))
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

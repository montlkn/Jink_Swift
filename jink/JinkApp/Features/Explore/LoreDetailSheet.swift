import SwiftUI
import CoreLocation

// MARK: - LoreDetailSheet

struct LoreDetailSheet: View {
    let item: LoreItem
    @Environment(AppState.self) private var appState

    private var storedLore: StoredLore {
        StoredLore(loreEventId: item.id, title: item.title, summary: item.summary,
                   category: item.source.rawValue, address: nil,
                   latitude: item.coordinate.latitude, longitude: item.coordinate.longitude,
                   sourceURL: item.pageURL.absoluteString,
                   imageURL: item.thumbnailURL?.absoluteString)
    }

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
                    CachedAsyncImage(url: thumbURL, contentMode: .fill)
                        .frame(height: 200)
                        .containerRelativeFrame(.horizontal) { w, _ in w - 40 }
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .padding(.top, 20)
                        .padding(.horizontal, 20)
                }

                VStack(alignment: .leading, spacing: 14) {

                    // ── Source badge ─────────────────────────────────
                    HStack(spacing: 6) {
                        Text(sourceIcon)
                            .font(.appLabelSM)
                            .foregroundStyle(sourceBadgeColor)
                        Text(sourceLabel)
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .foregroundStyle(.secondary)
                    }

                    // ── Title ────────────────────────────────────────
                    Text(item.title)
                        .font(.appTitle2)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    // ── Additional images ────────────────────────────
                    if !item.imageURLs.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(Array(item.imageURLs.prefix(3).enumerated()), id: \.offset) { _, imgURL in
                                    CachedAsyncImage(url: imgURL, contentMode: .fill)
                                        .frame(width: 130, height: 100)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                            }
                        }
                    }

                    // ── Summary ──────────────────────────────────────
                    if !item.summary.isEmpty {
                        Text(item.summary)
                            .font(.appBody)
                            .foregroundStyle(.primary.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // ── Ask More ─────────────────────────────────────
                    AskMoreButton(context: .lore(
                        title: item.title,
                        summary: item.summary,
                        source: sourceLabel,
                        coordinate: item.coordinate
                    ))

                    // ── Action strip ─────────────────────────────────
                    DossierActionStrip(
                        lore: storedLore,
                        kind: .wiki,
                        accent: sourceBadgeColor,
                        sourceURL: item.pageURL,
                        shareSubtitle: sourceLabel,
                        shareImageURL: item.thumbnailURL
                    )
                    .environment(appState)

                    Spacer(minLength: 32)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        // Feeds the entity-generalized taste profile: lore is an entity type
        // alongside buildings, and a view is the denominator its save rate is
        // measured against.
        .task(id: item.id) {
            PostHogService.shared.loreViewed(id: item.id, category: item.source.rawValue)
        }
    }
}

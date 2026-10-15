import SwiftUI
import CoreLocation

// MARK: - LoreDetailSheet

struct LoreDetailSheet: View {
    let item: LoreItem
    @Environment(AppState.self) private var appState
    @State private var imageGallery: ViewerGallery? = nil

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
                // Same plate as the building sheet: full-bleed photo, hairline.
                if let thumbURL = item.thumbnailURL {
                    DossierHero(url: thumbURL)
                }

                VStack(alignment: .leading, spacing: DossierSheet.spacing) {
                    DossierKindRow(label: sourceLabel, color: sourceBadgeColor)
                    DossierTitleBlock(title: item.title)

                    // ── Additional images ────────────────────────────
                    if !item.imageURLs.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(Array(item.imageURLs.prefix(3).enumerated()), id: \.offset) { i, imgURL in
                                    CachedAsyncImage(url: imgURL, contentMode: .fill)
                                        .frame(width: 130, height: 100)
                                        .clipShape(Rectangle())
                                        .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            imageGallery = ViewerGallery(
                                                images: item.imageURLs.prefix(3).map { .url($0) }, start: i)
                                        }
                                }
                            }
                        }
                    }

                    // ── Summary ──────────────────────────────────────
                    if !item.summary.isEmpty {
                        Text(item.summary)
                            .font(.appBody)
                            .foregroundStyle(AppColors.ink.primary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .dossierPlate()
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

                }
                .dossierSheetBody(hasHero: item.thumbnailURL != nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .ignoresSafeArea(edges: .top)
        .scrollContentBackground(.hidden)
        .dossierSheetBackground()
        .imageViewer($imageGallery)
        // Feeds the entity-generalized taste profile: lore is an entity type
        // alongside buildings, and a view is the denominator its save rate is
        // measured against.
        .task(id: item.id) {
            PostHogService.shared.loreViewed(id: item.id, category: item.source.rawValue)
        }
    }
}

import SwiftUI

struct PlaqueSheet: View {
    let plaque: PlaqueMark
    @Environment(AppState.self) private var appState

    private let bronzeAccent = Color(hex: "#7B5C2E")

    private var storedLore: StoredLore {
        StoredLore(loreEventId: plaque.id, title: plaque.title,
                   summary: plaque.inscription ?? "", category: "plaque",
                   address: plaque.address, latitude: plaque.lat, longitude: plaque.lng,
                   sourceURL: plaque.sourceUrl, imageURL: plaque.imageUrl)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {

                if let imgURL = plaque.imageUrl.flatMap({ URL(string: $0) }) {
                    DossierHero(url: imgURL)
                }

                VStack(alignment: .leading, spacing: DossierSheet.spacing) {
                    DossierKindRow(label: "Historic plaque", color: bronzeAccent,
                                   trailing: plaque.year.map { String($0) })

                    DossierTitleBlock(
                        title: plaque.title,
                        subtitle: [plaque.subject, plaque.address]
                            .compactMap { $0 }.filter { !$0.isEmpty }
                            .joined(separator: " · ")
                    )

                    // The plaque's own words, on the story card.
                    if let inscription = plaque.inscription, !inscription.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            DossierEyebrow(text: "Inscription", color: bronzeAccent)
                            Text(inscription)
                                .font(.appBody)
                                .italic()
                                .foregroundStyle(AppColors.ink.primary)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .dossierPlate()
                    }

                    // ── Series label ───────────────────────────────────────
                    if let series = plaque.series, !series.isEmpty {
                        Text(series.uppercased())
                            .font(.appMonospacedCaption(size: 10, weight: .medium))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 4)
                    }

                    // ── Ask More ──────────────────────────────────────────
                    AskMoreButton(context: .plaque(
                        title: plaque.title,
                        inscription: plaque.inscription,
                        subject: plaque.subject,
                        year: plaque.year.map { String($0) }
                    ))

                    // ── Action strip ───────────────────────────────────────
                    DossierActionStrip(
                        lore: storedLore,
                        kind: .plaque,
                        accent: bronzeAccent,
                        sourceURL: plaque.pageURL,
                        shareSubtitle: "Historic Plaque",
                        shareImageURL: plaque.imageUrl.flatMap { URL(string: $0) }
                    )
                    .environment(appState)

                }
                .dossierSheetBody(hasHero: plaque.imageUrl.flatMap({ URL(string: $0) }) != nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .ignoresSafeArea(edges: .top)
        .scrollContentBackground(.hidden)
        .dossierSheetBackground()
    }
}

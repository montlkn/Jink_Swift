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

                // ── Hero image ───────────────────────────────────────────
                if let imgURL = plaque.imageUrl.flatMap({ URL(string: $0) }) {
                    CachedAsyncImage(url: imgURL, contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .frame(height: 180)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 20)
                        .padding(.top, 20)
                }

                VStack(alignment: .leading, spacing: 14) {

                    // ── Badge ─────────────────────────────────────────────
                    HStack(spacing: 6) {
                        Text("🪧")
                            .font(.appFootnote)
                        Text("HISTORIC PLAQUE")
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .foregroundStyle(bronzeAccent)
                        if let year = plaque.year {
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(String(year))
                                .font(.appMonospacedCaption(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }

                    // ── Title ──────────────────────────────────────────────
                    Text(plaque.title)
                        .font(.appTitle2)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    // ── Subject + series ───────────────────────────────────
                    if let subject = plaque.subject, !subject.isEmpty {
                        HStack(spacing: 5) {
                            Image(systemName: "person")
                                .font(.appCaption2)
                                .foregroundStyle(.secondary)
                            Text(subject)
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // ── Address ────────────────────────────────────────────
                    if let address = plaque.address, !address.isEmpty {
                        HStack(spacing: 5) {
                            Image(systemName: "mappin")
                                .font(.appCaption2)
                                .foregroundStyle(.secondary)
                            Text(address)
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // ── Divider ────────────────────────────────────────────
                    Rectangle()
                        .fill(bronzeAccent.opacity(0.3))
                        .frame(height: 1)

                    // ── Inscription ────────────────────────────────────────
                    if let inscription = plaque.inscription, !inscription.isEmpty {
                        Text(inscription)
                            .font(.appBody)
                            .foregroundStyle(.primary.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                            .italic()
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

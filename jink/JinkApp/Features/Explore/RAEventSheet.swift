import SwiftUI
import CoreLocation
import Auth

struct RAEventSheet: View {
    let event: RAEvent
    @Environment(AppState.self) private var appState

    private var isWanted: Bool { WishlistService.shared.contains(event.savedRef) }

    private func toggleWant() {
        guard appState.requireAccount(toDo: "save events"),
              let userId = appState.currentUser?.id.uuidString else { return }
        Task { await WishlistService.shared.toggle(event.savedRef, userId: userId) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Zero-height so the open is tracked without touching layout.
                Color.clear.frame(height: 0)
                    .onAppear { PostHogService.shared.eventOpened(id: event.id, source: "ra") }

                if let imgURL = event.imageUrl.flatMap({ URL(string: $0) }) {
                    DossierHero(url: imgURL)
                }

                VStack(alignment: .leading, spacing: DossierSheet.spacing) {
                    DossierKindRow(label: "Resident Advisor", color: AppColors.accent, trailing: event.date)
                    DossierTitleBlock(
                        title: event.title,
                        subtitle: [event.venue.name, event.venue.address].compactMap { $0 }.joined(separator: " · ")
                    )

                    if !event.artists.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            DossierEyebrow(text: "Lineup", color: AppColors.accent)
                            Text(event.lineupString)
                                .font(.appBody)
                                .foregroundStyle(AppColors.ink.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .dossierPlate()
                    }

                    // ── Ask More ─────────────────────────────────────
                    AskMoreButton(context: .raEvent(
                        title: event.title,
                        venue: event.venue.name,
                        date: event.date,
                        lineup: event.lineupString
                    ))

                    // ── Directions + Want + Ticket buttons ───────────
                    HStack(spacing: 10) {
                        Button {
                            if let coord = event.coordinate {
                                let url = URL(string: "maps://?daddr=\(coord.latitude),\(coord.longitude)&dirflg=w")!
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.triangle.turn.up.right.circle")
                                    .font(.appFootnote)
                                Text("Directions")
                                    .font(.appSubheadlineSemi)
                            }
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.primary.opacity(0.08), in: Rectangle())
                        }

                        Button(action: toggleWant) {
                            HStack(spacing: 6) {
                                DossierGlyphs.Diamond(filled: isWanted).frame(width: 14, height: 14)
                                Text(isWanted ? "Wanted" : "Want")
                                    .font(.appSubheadlineSemi)
                            }
                            .foregroundStyle(isWanted ? AppColors.archetypeColor(for: "Austerist") : .primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(
                                isWanted
                                    ? AppColors.archetypeColor(for: "Austerist").opacity(0.12)
                                    : Color.primary.opacity(0.08),
                                in: Rectangle()
                            )
                        }

                        if let url = event.fullUrl {
                            Link(destination: url) {
                                HStack(spacing: 6) {
                                    Text("Buy Tickets")
                                        .font(.appSubheadlineSemi)
                                    Image(systemName: "ticket")
                                        .font(.appFootnote)
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Color.black, in: Rectangle())
                            }
                        }
                    }

                }
                .dossierSheetBody(hasHero: event.imageUrl.flatMap({ URL(string: $0) }) != nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .ignoresSafeArea(edges: .top)
        .scrollContentBackground(.hidden)
        .dossierSheetBackground()
    }
}

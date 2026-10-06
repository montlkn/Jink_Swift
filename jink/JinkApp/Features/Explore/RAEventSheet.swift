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

                // ── Hero image ──────────────────────────────────────
                if let imgURL = event.imageUrl.flatMap({ URL(string: $0) }) {
                    CachedAsyncImage(url: imgURL, contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .frame(height: 200)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 20)
                        .padding(.top, 20)
                }

                VStack(alignment: .leading, spacing: 14) {

                    // ── RA badge ──────────────────────────────────────
                    HStack(spacing: 6) {
                        Image(systemName: "music.note")
                            .font(.appFootnote)
                            .foregroundStyle(.primary)
                        Text("RESIDENT ADVISOR")
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .foregroundStyle(.primary)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(event.date)
                            .font(.appMonospacedCaption(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }

                    // ── Title ────────────────────────────────────────
                    Text(event.title)
                        .font(.appTitle2)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    // ── Venue & Address ──────────────────────────────
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Image(systemName: "building.2")
                                .font(.appCaption2)
                                .foregroundStyle(.secondary)
                            Text(event.venue.name)
                                .font(.appCaptionBold)
                                .foregroundStyle(.primary)
                        }
                        
                        if let address = event.venue.address {
                            Text(address)
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 18)
                        }
                    }

                    // ── Divider ──────────────────────────────────────
                    Rectangle()
                        .fill(Color.primary.opacity(0.1))
                        .frame(height: 1)

                    // ── Lineup ──────────────────────────────────────
                    if !event.artists.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("LINEUP")
                                .font(.appMonospacedCaption(size: 10, weight: .black))
                                .foregroundStyle(.secondary)
                            
                            Text(event.lineupString)
                                .font(.appBody)
                                .foregroundStyle(.primary.opacity(0.88))
                                .fixedSize(horizontal: false, vertical: true)
                        }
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
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))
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
                                in: RoundedRectangle(cornerRadius: 13)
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
                                .background(Color.black, in: RoundedRectangle(cornerRadius: 13))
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

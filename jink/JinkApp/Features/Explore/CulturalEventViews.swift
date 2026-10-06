import SwiftUI
import CoreLocation
import Auth

// MARK: - Pin

/// One pin per place on the Events & Music layer. Same ink-on-paper tag as
/// RAEventPin so the layer reads as one thing whatever the source; the glyph
/// says which kind of night it is and the count says how much is on.
struct CulturalEventPin: View {
    let group: CulturalEventGroup

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: group.dominantKind.icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppColors.ink.primary)
                // Never dropped and never truncated: a long name wraps to a
                // second line (see RAEventPin.maxLabelWidth).
                MapPillLabel(
                    text: Self.label(for: group),
                    maxWidth: RAEventPin.maxLabelWidth,
                    font: .appMicroSemi,
                    measureFont: RAEventPin.titleFont,
                    wraps: true
                )
                if group.events.count > 1 {
                    Text("\(group.events.count)")
                        .font(.appMonoCaption)
                        .foregroundStyle(AppColors.ink.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(AppColors.paper.card, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppColors.ink.primary.opacity(0.85), lineWidth: 1.75))
            .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 1)

            Triangle()
                .fill(AppColors.paper.card)
                .frame(width: 7, height: 5)
        }
    }

    static func label(for group: CulturalEventGroup) -> String {
        shortMapLabel(group.events.count > 1 ? group.venueName : group.lead.title)
    }
}

// MARK: - Sheet

/// The program at one place: every relevant listing, soonest first.
struct CulturalEventSheet: View {
    let group: CulturalEventGroup

    var body: some View {
        VStack(spacing: 0) {
            // Zero-height so the open is tracked without touching layout.
            Color.clear.frame(height: 0)
                .onAppear { PostHogService.shared.eventOpened(id: group.id, source: "cultural") }
            TerminalHeader(
                title: group.venueName.uppercased(),
                count: group.events.count > 1 ? group.events.count : nil,
                status: kindsLine,
                context: .sheet
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let img = group.events.lazy.compactMap({ $0.imageUrl.flatMap(URL.init(string:)) }).first {
                        CachedAsyncImage(url: img, contentMode: .fill)
                            .frame(maxWidth: .infinity)
                            .frame(height: 180)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }

                    ForEach(group.events) { event in
                        CulturalEventRow(event: event)
                        if event.id != group.events.last?.id {
                            Rectangle()
                                .fill(Color.primary.opacity(0.1))
                                .frame(height: 1)
                        }
                    }

                    directionsButton
                        .padding(.top, 4)

                    Spacer(minLength: 24)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .scrollContentBackground(.hidden)
        }
        .background(AppColors.paper.background)
    }

    /// "FILM · MUSIC": the kinds on this place's program, in a fixed order.
    private var kindsLine: String {
        let present = Set(group.events.map(\.kind))
        return CulturalEvent.Kind.allCases
            .filter(present.contains)
            .map { $0.label.uppercased() }
            .joined(separator: " · ")
    }

    private var directionsButton: some View {
        Button {
            let c = group.coordinate
            if let url = URL(string: "maps://?daddr=\(c.latitude),\(c.longitude)&dirflg=w") {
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
        .buttonStyle(.plain)
    }
}

private struct CulturalEventRow: View {
    let event: CulturalEvent
    @Environment(AppState.self) private var appState

    private var isWanted: Bool { WishlistService.shared.contains(event.savedRef) }

    /// Same Want as RA events: saves into Liked (the wishlist).
    private func toggleWant() {
        guard appState.requireAccount(toDo: "save events"),
              let userId = appState.currentUser?.id.uuidString else { return }
        Task { await WishlistService.shared.toggle(event.savedRef, userId: userId) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: event.kind.icon)
                    .font(.appCaption2)
                Text(event.kind.badge)
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                Text("·").foregroundStyle(.tertiary)
                Text(event.whenLabel())
                    .font(.appMonospacedCaption(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)

            Text(event.title)
                .font(.appHeadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if let sub = event.subtitle, !sub.isEmpty {
                Text(sub)
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let desc = event.description, !desc.isEmpty {
                Text(desc)
                    .font(.appCaption)
                    .foregroundStyle(.primary.opacity(0.8))
                    .lineLimit(4)
            }

            HStack(spacing: 14) {
                Button(action: toggleWant) {
                    HStack(spacing: 5) {
                        DossierGlyphs.Diamond(filled: isWanted).frame(width: 11, height: 11)
                        Text(isWanted ? "Wanted" : "Want")
                            .font(.appCaptionBold)
                    }
                    .foregroundStyle(isWanted ? AppColors.archetypeColor(for: "Austerist") : .primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        isWanted
                            ? AppColors.archetypeColor(for: "Austerist").opacity(0.12)
                            : Color.primary.opacity(0.08),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)

                if let link = event.link {
                    Link(destination: link) {
                        HStack(spacing: 5) {
                            Text(event.kind == .music || event.kind == .film ? "Tickets & info" : "More info")
                                .font(.appCaptionBold)
                            Image(systemName: "arrow.up.right")
                                .font(.appCaption2)
                        }
                        .foregroundStyle(AppColors.accent)
                    }
                }
            }
            .padding(.top, 2)
        }
    }
}

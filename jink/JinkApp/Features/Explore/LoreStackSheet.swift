import SwiftUI

/// Identifiable wrapper so the stack sheet can be presented via `.sheet(item:)`.
/// The id is built from the contained events' IDs so re-tapping the same stack
/// re-presents the same sheet without ghosting state.
struct LoreStackPresentation: Identifiable {
    let id: String
    let events: [LoreEvent]
    init(events: [LoreEvent]) {
        self.events = events
        self.id = events.map(\.id).sorted().joined(separator: ",")
    }
}

// MARK: - LoreStackSheet
//
// Shown when the user taps a co-located lore stack (multiple events at one
// address — Hotel Chelsea, Stonewall corner, Ground Zero, etc.). Lists each
// entry as a tappable row; row tap opens the full LoreEventSheet.
//
// Why this exists: previously the seed pipeline `geo_dup`'d new entries that
// landed within 50m of existing ones, silently dropping rich Wikipedia entries
// in favor of older thin ones. We now surface duplicates here instead of
// hiding them — multiple lives at one place is the point.

struct LoreStackSheet: View {
    let events: [LoreEvent]
    let onSelect: (LoreEvent) -> Void

    private var address: String? {
        events.first { ($0.address?.isEmpty == false) }?.address
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Same header as every sheet: kind row, then the title.
                VStack(alignment: .leading, spacing: DossierSheet.spacing) {
                    DossierKindRow(label: "Stories here", color: AppColors.accent,
                                   trailing: "\(events.count) entries")
                    DossierTitleBlock(title: address ?? "This location")
                }
                .padding(.horizontal, DossierSheet.margin)
                .padding(.top, DossierSheet.noHeroTop)
                .padding(.bottom, DossierSheet.spacing)

                Rectangle().fill(AppColors.ink.hairline).frame(height: 1)

                LazyVStack(spacing: 0) {
                    ForEach(events) { event in
                        Button {
                            onSelect(event)
                        } label: {
                            LoreStackRow(event: event)
                        }
                        .buttonStyle(.plain)
                        Rectangle().fill(AppColors.ink.hairline.opacity(0.6)).frame(height: 1)
                            .padding(.leading, DossierSheet.margin)
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .dossierSheetBackground()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - LoreStackRow

private struct LoreStackRow: View {
    let event: LoreEvent

    private var categoryIcon: String {
        switch event.category {
        case .crime:        return "🔪"
        case .popcult:      return "🎬"
        case .history:      return "📜"
        case .weird:        return "👁"
        case .disaster:     return "🔥"
        case .supernatural: return "👻"
        case .industrial:   return "⚙️"
        case .skybridge:    return "🌉"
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
        case .skybridge:    return Color(hex: "#0E7490")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Rectangle().fill(accentColor).frame(width: 8, height: 8)
                    Text(([categoryLabel] + [event.year.map { String($0) }, event.status.badge].compactMap { $0 })
                            .joined(separator: " · "))
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(accentColor)
                }
                Text(event.title)
                    .font(.appHeadline)
                    .foregroundStyle(AppColors.ink.primary)
                    .multilineTextAlignment(.leading)
                Text(event.summary)
                    .font(.appFootnote)
                    .foregroundStyle(AppColors.ink.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppColors.ink.tertiary)
                .padding(.top, 2)
        }
        .padding(.horizontal, DossierSheet.margin)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }

    private var categoryLabel: String {
        switch event.category {
        case .crime:        return "DARK HISTORY"
        case .popcult:      return "POP CULTURE"
        case .history:      return "HISTORY"
        case .weird:        return "WEIRD NYC"
        case .disaster:     return "DISASTER"
        case .supernatural: return "SUPERNATURAL"
        case .industrial:   return "INDUSTRIAL"
        case .skybridge:    return "SKYBRIDGE"
        }
    }
}

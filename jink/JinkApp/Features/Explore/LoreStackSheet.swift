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
                // Terminal header
                VStack(alignment: .leading, spacing: 6) {
                    Text("THIS LOCATION")
                        .font(.appMonospacedCaption(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                    Text("\(events.count) ENTRIES")
                        .font(.appTitle3)
                        .foregroundStyle(.primary)
                    if let address {
                        Text(address)
                            .font(.appCallout)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 14)

                Divider()
                    .padding(.horizontal, 20)

                LazyVStack(spacing: 0) {
                    ForEach(events) { event in
                        Button {
                            onSelect(event)
                        } label: {
                            LoreStackRow(event: event)
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 20)
                    }
                }
                .padding(.bottom, 24)
            }
        }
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
            Text(categoryIcon)
                .font(.appBody)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let year = event.year {
                        Text(String(year))
                            .font(.appMonospacedCaption(size: 11, weight: .semibold))
                            .foregroundStyle(accentColor)
                    }
                    if let badge = event.status.badge {
                        Text(badge)
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.75)))
                    }
                }
                Text(event.title)
                    .font(.appBody.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Text(event.summary)
                    .font(.appFootnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.appCaption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }
}

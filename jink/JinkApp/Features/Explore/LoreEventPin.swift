import SwiftUI

// Category colours. Pins no longer use them (every story pin is ink on
// paper, see StoryMark); sheets and search still do.
extension LoreEvent.Category {
    var pinColor: Color {
        switch self {
        case .crime:        return Color(hex: "#8B0000")   // deep crimson
        case .popcult:      return Color(hex: "#6B21A8")   // purple
        case .history:      return Color(hex: "#1E3A5F")   // navy
        case .weird:        return Color(hex: "#065F46")   // dark teal
        case .disaster:     return Color(hex: "#7C2D12")   // burnt orange-brown
        case .supernatural: return Color(hex: "#3B0764")   // deep violet
        case .industrial:   return Color(hex: "#7F1D1D")   // rust
        case .skybridge:    return Color(hex: "#0E7490")   // teal-cyan (steel + sky)
        }
    }
}

// MARK: - LorePickPill
//
// Lens-mode cross-layer pick: a lore entry Kit promotes to pick status when
// the archive and lore layers are off. Pill geometry mirrors the building
// pick pill so it reads as "one of Kit's picks", with StoryMark's orange
// square leading, so it's visibly a story, not a building. Ghost-status entries carry the same
// dashed ring the lore layer uses for the forgotten city.

struct LorePickPill: View {
    let event: LoreEvent

    private var isGhost: Bool { event.status.isGhost }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                // Same orange square as StoryMark: this is a story.
                Rectangle()
                    .fill(AppColors.accent)
                    .frame(width: 7, height: 7)
                // Same treatment as the building pills, with a bit more room:
                // this pill also carries a category glyph, and a lore pick has
                // no dot form to fall back to, so the label has to fit here.
                // One material across every pin on the map: paper body, ink
                // text, category on the edge. White-on-colour needed a text
                // shadow to stay legible and made each layer shout its own
                // hue; the map now reads as one set of labels.
                MapPillLabel(text: shortMapLabel(event.title))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(AppColors.paper.card)
            .overlay(
                Rectangle()
                    .stroke(
                        AppColors.ink.primary,
                        style: StrokeStyle(lineWidth: 1.5, dash: isGhost ? [3, 2] : [])
                    )
            )
            Triangle().fill(AppColors.ink.primary).frame(width: 8, height: 6)
        }
        .shadow(color: .black.opacity(0.25), radius: 1.5, x: 0, y: 1)
    }
}

// MARK: - LoreEventPin

struct LoreEventPin: View {
    let event: LoreEvent

    var body: some View {
        StoryMark(size: 30, isGhost: event.status.isGhost)
    }
}

// MARK: - LoreStackPin
//
// Renders a single pin that represents N entries at the SAME address (within
// ~55m). Visually distinct from the map's cluster mark (MapClusterMark): the
// offset-stacked plates + count tell the user "tap here to see a list, not
// zoom further in."

struct LoreStackPin: View {
    let events: [LoreEvent]

    private var anyGhost: Bool {
        events.contains(where: { $0.status.isGhost })
    }

    private var color: Color { AppColors.ink.primary }

    var body: some View {
        ZStack {
            // Stacked plates: paper bodies with a coloured edge, so the depth
            // still reads as "several of these" without three saturated blocks.
            Rectangle()
                .fill(AppColors.paper.card)
                .frame(width: 40, height: 40)
                .overlay(Rectangle().stroke(color.opacity(0.45), lineWidth: 1.5))
                .offset(x: 4, y: 4)
            Rectangle()
                .fill(AppColors.paper.card)
                .frame(width: 40, height: 40)
                .overlay(Rectangle().stroke(color.opacity(0.7), lineWidth: 1.5))
                .offset(x: 2, y: 2)
            Rectangle()
                .fill(AppColors.paper.card)
                .frame(width: 40, height: 40)
                .overlay(
                    Rectangle()
                        .stroke(
                            color,
                            style: StrokeStyle(
                                lineWidth: 2,
                                dash: anyGhost ? [3, 2] : []
                            )
                        )
                )
                .shadow(color: .black.opacity(0.25), radius: 3, x: 0, y: 1)
            Text("\(events.count)")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .foregroundStyle(AppColors.ink.primary)
        }
    }
}

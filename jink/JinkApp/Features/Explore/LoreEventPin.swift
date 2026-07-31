import SwiftUI

// Category → pin color, shared by every lore pin family in this file and by
// the lens-mode LorePickPill.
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
// pick pill so it reads as "one of Kit's picks", but the fill is the lore
// category ink (not an archetype color) with the category glyph leading, so
// it's visibly a story, not a building. Ghost-status entries carry the same
// dashed ring the lore layer uses for the forgotten city.

struct LorePickPill: View {
    let event: LoreEvent

    private var color: Color { event.category.pinColor }
    private var isGhost: Bool { event.status.isGhost }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(event.category.icon)
                    .font(.system(size: 10))
                // Same treatment as the building pills, with a bit more room:
                // this pill also carries a category glyph, and a lore pick has
                // no dot form to fall back to, so the label has to fit here.
                Text(shortMapLabel(event.title))
                    .font(.appNanoBold)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 0.5, x: 0, y: 0.5)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: 150)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(
                        .white.opacity(isGhost ? 0.8 : 0.3),
                        style: StrokeStyle(lineWidth: 1, dash: isGhost ? [3, 2] : [])
                    )
            )
            Triangle().fill(color).frame(width: 8, height: 6)
        }
        .shadow(color: .black.opacity(0.25), radius: 1.5, x: 0, y: 1)
    }
}

// MARK: - LoreEventPin

struct LoreEventPin: View {
    let event: LoreEvent

    private var pinColor: Color { event.category.pinColor }

    private var icon: String {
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

    private var isGhost: Bool { event.status.isGhost }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(pinColor.opacity(isGhost ? 0.55 : 1.0))
                    .frame(width: 32, height: 32)
                    .overlay(
                        Circle().stroke(
                            isGhost ? .white.opacity(0.7) : .white.opacity(0.25),
                            style: StrokeStyle(
                                lineWidth: isGhost ? 1.5 : 1,
                                dash: isGhost ? [3, 2] : []
                            )
                        )
                    )
                    .shadow(color: .black.opacity(0.5), radius: 4, x: 0, y: 2)

                Text(icon)
                    .font(.appFootnote)
                    .opacity(isGhost ? 0.75 : 1.0)
            }
            Triangle()
                .fill(pinColor.opacity(isGhost ? 0.55 : 1.0))
                .frame(width: 8, height: 6)
        }
    }
}

// MARK: - LoreStackPin
//
// Renders a single pin that represents N entries at the SAME address (within
// ~55m). Visually distinct from LoreClusterPin: the offset-stacked plates +
// count badge tell the user "tap here to see a list, not zoom further in."

struct LoreStackPin: View {
    let events: [LoreEvent]

    private var dominantCategory: LoreEvent.Category? {
        events.map(\.category)
            .reduce(into: [LoreEvent.Category: Int]()) { $0[$1, default: 0] += 1 }
            .max(by: { $0.value < $1.value })?.key
    }

    private var anyGhost: Bool {
        events.contains(where: { $0.status.isGhost })
    }

    private var color: Color { dominantCategory?.pinColor ?? LoreEvent.Category.history.pinColor }

    var body: some View {
        ZStack {
            // back plate
            RoundedRectangle(cornerRadius: 10)
                .fill(color.opacity(0.55))
                .frame(width: 40, height: 40)
                .offset(x: 4, y: 4)
            // mid plate
            RoundedRectangle(cornerRadius: 10)
                .fill(color.opacity(0.75))
                .frame(width: 40, height: 40)
                .offset(x: 2, y: 2)
            // front plate
            RoundedRectangle(cornerRadius: 10)
                .fill(color)
                .frame(width: 40, height: 40)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(
                            anyGhost ? .white.opacity(0.7) : .white.opacity(0.3),
                            style: StrokeStyle(
                                lineWidth: 1.5,
                                dash: anyGhost ? [3, 2] : []
                            )
                        )
                )
                .shadow(color: .black.opacity(0.5), radius: 5, x: 0, y: 2)
            Text("\(events.count)")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .foregroundStyle(.white)
        }
    }
}

// MARK: - LoreClusterPin

struct LoreClusterPin: View {
    let count: Int
    let dominantCategory: LoreEvent.Category?

    private var clusterColor: Color { dominantCategory?.pinColor ?? LoreEvent.Category.history.pinColor }

    var body: some View {
        ZStack {
            Circle()
                .fill(clusterColor)
                .frame(width: 40, height: 40)
                .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.5), radius: 5, x: 0, y: 2)
            Text("\(count)")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .foregroundStyle(.white)
        }
    }
}

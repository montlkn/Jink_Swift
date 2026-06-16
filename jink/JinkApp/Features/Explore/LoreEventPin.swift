import SwiftUI

// MARK: - LoreEventPin

struct LoreEventPin: View {
    let event: LoreEvent

    private var pinColor: Color {
        switch event.category {
        case .crime:        return Color(hex: "#8B0000")   // deep crimson
        case .popcult:      return Color(hex: "#6B21A8")   // purple
        case .history:      return Color(hex: "#1E3A5F")   // navy
        case .weird:        return Color(hex: "#065F46")   // dark teal
        case .disaster:     return Color(hex: "#7C2D12")   // burnt orange-brown
        case .supernatural: return Color(hex: "#3B0764")   // deep violet
        case .industrial:   return Color(hex: "#7F1D1D")   // rust
        }
    }

    private var icon: String {
        switch event.category {
        case .crime:        return "🔪"
        case .popcult:      return "🎬"
        case .history:      return "📜"
        case .weird:        return "👁"
        case .disaster:     return "🔥"
        case .supernatural: return "👻"
        case .industrial:   return "⚙️"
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

// MARK: - LoreClusterPin

struct LoreClusterPin: View {
    let count: Int
    let dominantCategory: LoreEvent.Category?

    private var clusterColor: Color {
        switch dominantCategory {
        case .crime:        return Color(hex: "#8B0000")
        case .popcult:      return Color(hex: "#6B21A8")
        case .history:      return Color(hex: "#1E3A5F")
        case .weird:        return Color(hex: "#065F46")
        case .disaster:     return Color(hex: "#7C2D12")
        case .supernatural: return Color(hex: "#3B0764")
        case .industrial:   return Color(hex: "#7F1D1D")
        case nil:           return Color(hex: "#1E3A5F")
        }
    }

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

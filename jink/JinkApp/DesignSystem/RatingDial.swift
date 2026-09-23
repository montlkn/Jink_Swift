import SwiftUI
import UIKit

/// A custom-drawn 1-5 rating track. Five snapped detents, no in-between.
///
/// Starts empty (`value == nil`): an unrated stop must look unrated, not like
/// a default 3 the user never chose. Drag or tap anywhere on the track to set.
struct RatingDial: View {
    @Binding var value: Int?
    var compact: Bool = false

    private let steps = 5
    private var trackHeight: CGFloat { compact ? 6 : 8 }
    private var knobSize: CGFloat { compact ? 24 : 28 }

    /// What each detent means. Short enough to sit under the track.
    static func caption(for rating: Int) -> String {
        switch rating {
        case 1: return "way off"
        case 2: return "not really"
        case 3: return "sort of"
        case 4: return "close"
        default: return "spot on"
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let w = geo.size.width
                let inset = knobSize / 2
                let usable = max(1, w - knobSize)
                let x: (Int) -> CGFloat = { r in inset + usable * CGFloat(r - 1) / CGFloat(steps - 1) }
                let midY = geo.size.height / 2

                ZStack {
                    Canvas { ctx, _ in
                        let track = Path(roundedRect: CGRect(x: inset, y: midY - trackHeight / 2,
                                                             width: usable, height: trackHeight),
                                         cornerRadius: trackHeight / 2)
                        ctx.fill(track, with: .color(AppColors.ink.hairline.opacity(0.6)))

                        if let value {
                            let fill = Path(roundedRect: CGRect(x: inset, y: midY - trackHeight / 2,
                                                                width: x(value) - inset, height: trackHeight),
                                            cornerRadius: trackHeight / 2)
                            ctx.fill(fill, with: .color(AppColors.accent))
                        }

                        // Detent ticks.
                        for r in 1...steps {
                            let on = (value ?? 0) >= r
                            let d: CGFloat = compact ? 6 : 8
                            let dot = Path(ellipseIn: CGRect(x: x(r) - d / 2, y: midY - d / 2, width: d, height: d))
                            ctx.fill(dot, with: .color(on ? .white : AppColors.ink.hairline))
                        }
                    }

                    if let value {
                        Text("\(value)")
                            .font(.appMonospacedCaption(size: compact ? 11 : 12, weight: .black))
                            .foregroundStyle(.white)
                            .frame(width: knobSize, height: knobSize)
                            .background(AppColors.accent, in: Circle())
                            .shadow(color: AppColors.accent.opacity(0.35), radius: 6, y: 1)
                            .position(x: x(value), y: midY)
                            .animation(.spring(response: 0.25, dampingFraction: 0.75), value: value)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            let p = (g.location.x - inset) / usable
                            let r = min(steps, max(1, Int((p * CGFloat(steps - 1)).rounded()) + 1))
                            if r != value {
                                value = r
                                UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
                            }
                        }
                )
            }
            .frame(height: knobSize + 4)

            HStack {
                Text(value.map { Self.caption(for: $0).uppercased() } ?? "DRAG TO RATE")
                    .font(.appMonospacedCaption(size: 9, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(value == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(AppColors.accent))
                Spacer()
                Text("1 OFF · 5 SPOT ON")
                    .font(.appMonospacedCaption(size: 9, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Accuracy rating")
        .accessibilityValue(value.map { "\($0) of 5, \(Self.caption(for: $0))" } ?? "not rated")
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: value = min(steps, (value ?? 0) + 1)
            case .decrement: value = max(1, (value ?? 2) - 1)
            @unknown default: break
            }
        }
    }
}

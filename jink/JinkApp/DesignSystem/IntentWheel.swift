import SwiftUI

/// The dial that replaced the duration slider.
///
/// Same 300° arc the walk screen has always had, in the same place, wrapped
/// around the same orb — only the thing it selects changed. It used to ask how
/// many minutes you had, which is a commitment question asked before any
/// payoff: you had to price the walk before seeing a single thing in it.
/// It now asks what you're in the mood for, which is a question someone can
/// answer without having decided anything yet.
///
/// Four detents, snapped. There are four answers, not a continuum, and a dial
/// resting between two of them would be lying about what it does.
struct IntentWheel: View {
    @Binding var selection: JinkIntent

    private let size: CGFloat = 310
    private let strokeWidth: CGFloat = 20
    private var radius: CGFloat { size / 2 - strokeWidth / 2 - 16 }
    private var center: CGPoint { CGPoint(x: size / 2, y: size / 2) }

    // Matches ArcTimeSlider exactly: starts upper-right at 30°, sweeps 300°
    // clockwise, ends lower-right. Keeping the geometry means the screen reads
    // as the same instrument it always was.
    private let startAngleDeg: Double = 30
    private let arcSpanDeg: Double = 300

    private var intents: [JinkIntent] { JinkIntent.allCases }

    private func progress(of intent: JinkIntent) -> Double {
        guard let i = intents.firstIndex(of: intent), intents.count > 1 else { return 0 }
        return Double(i) / Double(intents.count - 1)
    }

    private func angle(_ p: Double) -> Double { startAngleDeg + p * arcSpanDeg }

    private func point(_ p: Double) -> CGPoint {
        let rad = (angle(p) - 90) * .pi / 180
        return CGPoint(x: center.x + radius * CGFloat(Foundation.cos(rad)),
                       y: center.y + radius * CGFloat(Foundation.sin(rad)))
    }

    private func arcPath(from p0: Double, to p1: Double) -> Path {
        Path { p in
            p.addArc(center: center, radius: radius,
                     startAngle: .degrees(angle(p0) - 90),
                     endAngle: .degrees(angle(p1) - 90),
                     clockwise: false)
        }
    }

    /// Snap a touch to a detent by ANGLE ALONG THE SWEEP, never by straight-line
    /// distance to the dots.
    ///
    /// A 300° arc leaves a 60° gap at the bottom, which puts the first detent
    /// (30°) and the last (330°) physically next to each other — a few dozen
    /// points apart on screen despite being opposite ends of the scale. Nearest-
    /// by-distance therefore flipped between "a drink" and "a story" on the
    /// smallest movement near the start. Walking the sweep instead makes the
    /// two ends as far apart as they actually are, and the dead zone below the
    /// arc resolves to whichever END is nearer rather than to a detent.
    private func nearest(to pt: CGPoint) -> JinkIntent {
        var deg = atan2(pt.y - center.y, pt.x - center.x) * 180 / .pi + 90
        if deg < 0 { deg += 360 }
        var fromStart = deg - startAngleDeg
        if fromStart < 0 { fromStart += 360 }
        if fromStart > arcSpanDeg {
            // In the gap: clamp to the closer end of the arc, not across it.
            fromStart = fromStart < (arcSpanDeg + (360 - arcSpanDeg) / 2) ? arcSpanDeg : 0
        }
        let p = fromStart / arcSpanDeg
        let idx = Int((p * Double(intents.count - 1)).rounded())
        return intents[min(max(idx, 0), intents.count - 1)]
    }

    var body: some View {
        ZStack {
            Canvas { ctx, _ in
                ctx.stroke(arcPath(from: 0, to: 1),
                           with: .color(AppColors.ink.hairline.opacity(0.55)),
                           style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round))
                ctx.stroke(arcPath(from: 0, to: progress(of: selection)),
                           with: .color(AppColors.accent),
                           style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round))
            }
            .frame(width: size, height: size)

            ForEach(intents) { intent in
                detent(intent).position(point(progress(of: intent)))
            }
            .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    // The orb sits in the middle and is the start button — a
                    // touch there must never be read as turning the dial.
                    guard hypot(g.location.x - center.x, g.location.y - center.y) > 88 else { return }
                    let next = nearest(to: g.location)
                    if next != selection {
                        selection = next
                        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
                    }
                }
        )
    }

    private func detent(_ intent: JinkIntent) -> some View {
        let on = intent == selection
        return Image(systemName: intent.symbol)
            .font(.system(size: on ? 18 : 14, weight: .semibold))
            .foregroundStyle(on ? .white : .secondary)
            .frame(width: on ? 44 : 36, height: on ? 44 : 36)
            .background(Circle().fill(on ? AppColors.accent : Color(.secondarySystemGroupedBackground)))
            .overlay(Circle().stroke(on ? .clear : AppColors.ink.hairline, lineWidth: 1))
            .shadow(color: on ? AppColors.accent.opacity(0.35) : .clear, radius: 8)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: selection)
    }
}

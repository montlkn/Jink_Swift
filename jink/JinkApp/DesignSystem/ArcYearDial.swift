import SwiftUI

/// Half-arc year dial — a semicircle you sweep, with the year read out in the
/// bowl of it.
///
/// A linear `Slider` was wrong here twice over: it is a stock iOS control on a
/// screen that uses none, and a straight track says nothing about the shape of
/// the thing being guessed. The arc echoes the orb, which is the app's one
/// recurring form, and a dial reads as an instrument rather than a setting.
///
/// Distinct from `ArcTimeSlider` (300°, walk duration) on purpose: this is a
/// 180° sweep so the whole span is legible without the thumb ever travelling
/// behind the readout.
///
/// Everything is drawn in a `Canvas` rather than composed from `Path` views.
/// A `Path` used as a view lays out at the size of its own bounding box and is
/// then *centred* by the stack — which for a half arc in a half-height frame
/// put the drawing somewhere other than the coordinates the hit-testing maths
/// assumed. The thumb (positioned absolutely) and the track (centred) drifted
/// apart, so a drag resolved against the wrong geometry and snapped to an end
/// stop. Canvas draws in exact view coordinates, so the picture and the
/// gesture finally agree.
struct ArcYearDial: View {
    @Binding var year: Double
    let minYear: Double
    let maxYear: Double
    /// Set once the answer is in — freezes interaction and paints the true
    /// year as a second marker so the gap is visible rather than described.
    var answerYear: Int? = nil

    private let diameter: CGFloat = 260
    private let stroke: CGFloat = 14
    private var height: CGFloat { diameter / 2 + 40 }
    private var radius: CGFloat { diameter / 2 - stroke / 2 - 10 }
    /// Sits on the baseline of the half circle, inset by the stroke so the end
    /// caps are not clipped.
    private var center: CGPoint { CGPoint(x: diameter / 2, y: diameter / 2) }

    /// SwiftUI arc angles: 0° is 3 o'clock, increasing clockwise on screen, so
    /// the upper half runs 180° → 360°.
    private let startDeg: Double = 180
    private let spanDeg: Double = 180

    private var progress: Double {
        guard maxYear > minYear else { return 0 }
        return min(1, max(0, (year - minYear) / (maxYear - minYear)))
    }

    private func point(_ p: Double) -> CGPoint {
        let rad: Double = (startDeg + p * spanDeg) * .pi / 180
        return CGPoint(x: center.x + radius * CGFloat(Foundation.cos(rad)),
                       y: center.y + radius * CGFloat(Foundation.sin(rad)))
    }

    /// Map a touch to a position on the sweep.
    ///
    /// The end stops are the whole difficulty. Below the baseline there is no
    /// arc to be on, so a naive angle wraps and the thumb teleports to the
    /// opposite end mid-drag. Anything below the centre line resolves to the
    /// nearer end by which side of the dial it is on, never by raw angle.
    private func progress(at pt: CGPoint) -> Double {
        let dx = pt.x - center.x
        let dy = pt.y - center.y
        if dy >= 0 { return dx >= 0 ? 1 : 0 }
        var deg = atan2(dy, dx) * 180 / .pi     // (-180, 0) above the baseline
        if deg < 0 { deg += 360 }               // → (180, 360)
        return min(1, max(0, (deg - startDeg) / spanDeg))
    }

    private var isLocked: Bool { answerYear != nil }

    private var answerProgress: Double? {
        guard let answerYear, maxYear > minYear else { return nil }
        return min(1, max(0, (Double(answerYear) - minYear) / (maxYear - minYear)))
    }

    var body: some View {
        ZStack {
            Canvas { ctx, _ in
                func arc(_ p0: Double, _ p1: Double) -> Path {
                    Path { p in
                        p.addArc(center: center, radius: radius,
                                 startAngle: .degrees(startDeg + p0 * spanDeg),
                                 endAngle: .degrees(startDeg + p1 * spanDeg),
                                 clockwise: false)
                    }
                }

                ctx.stroke(arc(0, 1),
                           with: .color(AppColors.ink.hairline.opacity(0.55)),
                           style: StrokeStyle(lineWidth: stroke, lineCap: .round))

                for t in centuryTicks {
                    let pt = point(t)
                    ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 1.5, y: pt.y - 1.5, width: 3, height: 3)),
                             with: .color(AppColors.ink.primary.opacity(0.28)))
                }

                if progress > 0.001 {
                    ctx.stroke(arc(0, progress),
                               with: .color(isLocked ? AppColors.accent.opacity(0.35) : AppColors.accent),
                               style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                }

                if let ap = answerProgress {
                    let pt = point(ap)
                    ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 10, y: pt.y - 10, width: 20, height: 20)),
                             with: .color(.white))
                    ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 7, y: pt.y - 7, width: 14, height: 14)),
                             with: .color(AppColors.accent))
                }

                let tp = point(progress)
                ctx.fill(Path(ellipseIn: CGRect(x: tp.x - 13, y: tp.y - 13, width: 26, height: 26)),
                         with: .color(isLocked ? AppColors.ink.hairline : AppColors.accent))
                ctx.fill(Path(ellipseIn: CGRect(x: tp.x - 9, y: tp.y - 9, width: 18, height: 18)),
                         with: .color(.white))
            }
            .frame(width: diameter, height: height)

            VStack(spacing: 2) {
                Text(String(Int(year.rounded())))
                    .font(.appDisplaySM)
                    .contentTransition(.numericText())
                    .monospacedDigit()
                if !isLocked {
                    Text("DRAG THE ARC")
                        .font(.appMonospacedCaption(size: 9, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .tracking(1.2)
                }
            }
            .position(x: center.x, y: center.y - 26)
            .frame(width: diameter, height: height)
            .allowsHitTesting(false)
        }
        .frame(width: diameter, height: height)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    guard !isLocked else { return }
                    let p = progress(at: g.location)
                    let next = (minYear + p * (maxYear - minYear)).rounded()
                    if next != year { year = next }
                }
        )
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: answerYear)
    }

    private var centuryTicks: [Double] {
        guard maxYear > minYear else { return [] }
        let first = (Int(minYear) / 100 + 1) * 100
        return stride(from: first, through: Int(maxYear), by: 100)
            .map { (Double($0) - minYear) / (maxYear - minYear) }
    }
}

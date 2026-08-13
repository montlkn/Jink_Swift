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
struct ArcYearDial: View {
    @Binding var year: Double
    let minYear: Double
    let maxYear: Double
    /// Set once the answer is in — freezes interaction and paints the true
    /// year as a second marker so the gap is visible rather than described.
    var answerYear: Int? = nil

    private let diameter: CGFloat = 260
    private let stroke: CGFloat = 14
    private var radius: CGFloat { diameter / 2 - stroke / 2 - 10 }
    private var center: CGPoint { CGPoint(x: diameter / 2, y: diameter / 2) }

    /// SwiftUI Path angles: 0° is 3 o'clock and increases clockwise on screen,
    /// so the upper half runs 180° → 360°.
    private let startDeg: Double = 180
    private let spanDeg: Double = 180

    private var progress: Double {
        guard maxYear > minYear else { return 0 }
        return (year - minYear) / (maxYear - minYear)
    }

    private func point(atProgress p: Double) -> CGPoint {
        let rad: Double = (startDeg + p * spanDeg) * .pi / 180
        return CGPoint(x: center.x + radius * CGFloat(Foundation.cos(rad)),
                       y: center.y + radius * CGFloat(Foundation.sin(rad)))
    }

    private func progress(at pt: CGPoint) -> Double {
        // atan2 with screen-down y, mapped back into the 180°…360° sweep.
        var deg = atan2(pt.y - center.y, pt.x - center.x) * 180 / .pi
        if deg < 0 { deg += 360 }
        // Below the horizontal: snap to whichever end is nearer rather than
        // letting the thumb jump across the gap.
        if deg < startDeg { return deg < 90 ? 1 : 0 }
        return min(1, max(0, (deg - startDeg) / spanDeg))
    }

    private func arc(from p0: Double, to p1: Double) -> Path {
        Path { p in
            p.addArc(center: center, radius: radius,
                     startAngle: .degrees(startDeg + p0 * spanDeg),
                     endAngle: .degrees(startDeg + p1 * spanDeg),
                     clockwise: false)
        }
    }

    private var isLocked: Bool { answerYear != nil }

    var body: some View {
        ZStack {
            arc(from: 0, to: 1)
                .stroke(AppColors.ink.hairline.opacity(0.55),
                        style: StrokeStyle(lineWidth: stroke, lineCap: .round))

            // Century ticks — enough to orient, not so many they read as a ruler.
            ForEach(centuryTicks, id: \.self) { p in
                let pt = point(atProgress: p)
                Circle()
                    .fill(AppColors.ink.primary.opacity(0.28))
                    .frame(width: 3, height: 3)
                    .position(pt)
            }

            arc(from: 0, to: progress)
                .stroke(isLocked ? AppColors.accent.opacity(0.35) : AppColors.accent,
                        style: StrokeStyle(lineWidth: stroke, lineCap: .round))

            if let answerYear {
                let ap = min(1, max(0, (Double(answerYear) - minYear) / (maxYear - minYear)))
                Circle()
                    .fill(AppColors.accent)
                    .frame(width: 18, height: 18)
                    .overlay(Circle().stroke(.white, lineWidth: 3))
                    .position(point(atProgress: ap))
                    .shadow(color: AppColors.accent.opacity(0.4), radius: 6)
            }

            Circle()
                .fill(.white)
                .frame(width: 26, height: 26)
                .overlay(Circle().stroke(isLocked ? AppColors.ink.hairline : AppColors.accent, lineWidth: 3))
                .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                .position(point(atProgress: progress))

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
            .position(x: center.x, y: center.y - 6)
        }
        .frame(width: diameter, height: diameter / 2 + 34, alignment: .top)
        .clipped()
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    guard !isLocked else { return }
                    let p = progress(at: g.location)
                    year = (minYear + p * (maxYear - minYear)).rounded()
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

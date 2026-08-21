import SwiftUI

/// The wheel: the orb in the middle, four activities around the top of it.
///
/// This replaces the mood pills, and the change is not cosmetic. The old
/// detents were `curious / restless / contemplative` — abstractions nobody
/// picks a Thursday evening with. A detent has to name something a stranger
/// already has a word for; the archaeology is the reward for turning up, not
/// the price of entry.
///
/// Inverting the order is the whole fix: vibe first, commitment second. The old
/// flow made you choose a duration and a mood in `WalkStartView` — a commitment
/// ceremony that ran *before* any payoff — and then showed you what you'd get.
/// Here you turn a dial, see what the city offers, and only then decide.
///
/// The orb is the button. It is the app's one recurring form and already means
/// "Kit"; making it the trigger means the wheel needs no separate CTA competing
/// with it for the centre of the screen.
struct IntentWheel: View {
    @Binding var selection: JinkIntent
    let aesthetic: AestheticProfile
    let isBuilding: Bool
    let onStart: () -> Void
    let onDismiss: () -> Void

    private let diameter: CGFloat = 300
    private let trackInset: CGFloat = 26
    private var radius: CGFloat { diameter / 2 - trackInset }
    private var center: CGPoint { CGPoint(x: diameter / 2, y: diameter / 2) }

    /// A 200° sweep across the top — wide enough to separate four detents,
    /// short enough that none of them sit behind the orb.
    private let startDeg: Double = 170
    private let spanDeg: Double = 200

    private var intents: [JinkIntent] { JinkIntent.allCases }

    private func progress(of intent: JinkIntent) -> Double {
        guard let i = intents.firstIndex(of: intent), intents.count > 1 else { return 0.5 }
        return Double(i) / Double(intents.count - 1)
    }

    private func point(_ p: Double) -> CGPoint {
        let rad: Double = (startDeg + p * spanDeg) * .pi / 180
        return CGPoint(x: center.x + radius * CGFloat(Foundation.cos(rad)),
                       y: center.y + radius * CGFloat(Foundation.sin(rad)))
    }

    /// Nearest detent to a touch. Snapping rather than free travel: there are
    /// four answers, not a continuum, and a dial that lands between two of them
    /// would be lying about what it does.
    private func nearestIntent(to pt: CGPoint) -> JinkIntent {
        intents.min { a, b in
            hypot(point(progress(of: a)).x - pt.x, point(progress(of: a)).y - pt.y)
                < hypot(point(progress(of: b)).x - pt.x, point(progress(of: b)).y - pt.y)
        } ?? selection
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.6)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            VStack(spacing: 18) {
                Spacer(minLength: 0)

                ZStack {
                    Canvas { ctx, _ in
                        ctx.stroke(
                            Path { p in
                                p.addArc(center: center, radius: radius,
                                         startAngle: .degrees(startDeg),
                                         endAngle: .degrees(startDeg + spanDeg),
                                         clockwise: false)
                            },
                            with: .color(.white.opacity(0.16)),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round)
                        )
                    }
                    .frame(width: diameter, height: diameter)

                    ForEach(intents) { intent in
                        detent(intent)
                            .position(point(progress(of: intent)))
                    }
                    .frame(width: diameter, height: diameter)

                    orb
                }
                .frame(width: diameter, height: diameter)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            // Ignore the orb itself so starting a jink is never
                            // mistaken for turning the dial.
                            guard hypot(g.location.x - center.x, g.location.y - center.y) > 74 else { return }
                            let next = nearestIntent(to: g.location)
                            if next != selection {
                                selection = next
                                UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
                            }
                        }
                )

                VStack(spacing: 4) {
                    Text(selection.label.uppercased())
                        .font(.appMonospacedCaption(size: 12, weight: .black))
                        .tracking(1.6)
                        .foregroundStyle(.white)
                    Text(selection.hint)
                        .font(.appSubheadline)
                        .foregroundStyle(.white.opacity(0.6))
                }
                .animation(.easeOut(duration: 0.18), value: selection)

                Spacer(minLength: 0)
            }
        }
    }

    private func detent(_ intent: JinkIntent) -> some View {
        let on = intent == selection
        return Image(systemName: intent.symbol)
            .font(.system(size: on ? 19 : 15, weight: .semibold))
            .foregroundStyle(on ? .white : .white.opacity(0.45))
            .frame(width: 46, height: 46)
            .background(
                Circle().fill(on ? AppColors.accent : .white.opacity(0.10))
            )
            .overlay(
                Circle().stroke(.white.opacity(on ? 0.9 : 0.0), lineWidth: 1.5)
            )
            .animation(.spring(response: 0.28, dampingFraction: 0.7), value: selection)
    }

    private var orb: some View {
        Button(action: onStart) {
            ZStack {
                ArchetypeOrb(aesthetic: aesthetic, size: 120, animatedGlow: !isBuilding)
                    .frame(width: 140, height: 140)
                if isBuilding {
                    Circle().fill(.black.opacity(0.35)).frame(width: 140, height: 140)
                    ProgressView().tint(.white)
                } else {
                    Text("GO")
                        .font(.appMonospacedCaption(size: 13, weight: .black))
                        .tracking(2)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 4)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(isBuilding)
    }
}

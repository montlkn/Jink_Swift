import SwiftUI

struct ArchetypeOrb: View {
    let aesthetic: AestheticProfile
    let size: CGFloat
    var tapAction: (() -> Void)? = nil
    var doubleTapAction: (() -> Void)? = nil
    var namespace: Namespace.ID? = nil
    var matchedGeometryId: String? = nil
    /// When false, the multi-layer pulsing blur glow collapses to a single
    /// static soft halo (no `repeatForever` animation, no stacked blurs). Used
    /// by the docked map orb, which is always on screen and otherwise burns GPU
    /// competing with map compositing. Passport keeps the full animated glow.
    var animatedGlow: Bool = true
    @State private var pulse = false
    @State private var orbScale: Double = 1.0
    @State private var isSquishing = false
    @State private var breathe: Bool = false
    @State private var orbRotation: SIMD2<Float> = .zero
    @State private var isRotating = false
    @State private var rotationBase: SIMD2<Float> = .zero

    init(
        aesthetic: AestheticProfile,
        size: CGFloat = 260,
        tapAction: (() -> Void)? = nil,
        doubleTapAction: (() -> Void)? = nil,
        namespace: Namespace.ID? = nil,
        matchedGeometryId: String? = nil,
        animatedGlow: Bool = true
    ) {
        self.aesthetic = aesthetic
        self.size = size
        self.tapAction = tapAction
        self.doubleTapAction = doubleTapAction
        self.namespace = namespace
        self.matchedGeometryId = matchedGeometryId
        self.animatedGlow = animatedGlow
    }
    
    // Pre-create haptic generators to avoid first-tap freeze
    private let heavyHaptic = UIImpactFeedbackGenerator(style: .heavy)
    private let lightHaptic = UIImpactFeedbackGenerator(style: .light)

    private func handleTap(action: (() -> Void)?) {
        guard let action, !isSquishing else { return }
        isSquishing = true

        // Stage 1: Heavy thud on squish
        heavyHaptic.impactOccurred()

        // Slow, weighted squish down
        withAnimation(.easeInOut(duration: 0.18)) {
            orbScale = 0.84
        }

        // Stage 2: Ease back with soft overshoot + light click
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            lightHaptic.impactOccurred()
            withAnimation(.spring(response: 0.55, dampingFraction: 0.5, blendDuration: 0)) {
                orbScale = 1.0
            }
        }

        // Delay action so user sees the full weighted squish cycle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            isSquishing = false
            action()
        }
    }

var topThree: [(name: String, score: Double, color: Color, bio: String)] {
        let all = aesthetic.all
        let sorted = all.sorted { $0.score > $1.score }
        let first3 = Array(sorted.prefix(3))
        return first3
    }
    var dominantColor: Color { topThree.first?.color ?? AppColors.accent }
    var secondaryColor: Color { topThree.count > 1 ? topThree[1].color : AppColors.accent }
    var orbColors: [Color] {
        var c = topThree.map { $0.color }
        while c.count < 3 { c.append(AppColors.accent) }
        return c
    }
    var orbWeights: [Float] {
        let scores = topThree.map { Float($0.score) }
        let total = scores.reduce(0, +)
        var w = total > 0 ? scores.map { $0 / total } : [Float](repeating: 1.0/3.0, count: scores.count)
        while w.count < 3 { w.append(0) }
        return w
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                if animatedGlow {
                    // === MULTI-LAYER EBBING GLOW ===
                    // Kept tight to the sphere: the halo should suggest the orb
                    // is lit from within, not wash the page around it.
                    // Layer 1: Outermost — large, slow, dominant color
                    Circle()
                        .fill(dominantColor.opacity(0.10))
                        .frame(width: size + 40, height: size + 40)
                        .blur(radius: 30)
                        .scaleEffect(pulse ? 1.06 : 0.95)
                        .opacity(pulse ? 0.18 : 0.08)
                        .animation(.easeInOut(duration: 5.0).repeatForever(autoreverses: true), value: pulse)

                    // Layer 2: Secondary tint, offset phase
                    Circle()
                        .fill(secondaryColor.opacity(0.08))
                        .frame(width: size + 26, height: size + 26)
                        .blur(radius: 22)
                        .scaleEffect(pulse ? 0.97 : 1.04)
                        .opacity(pulse ? 0.20 : 0.30)
                        .animation(.easeInOut(duration: 3.5).repeatForever(autoreverses: true), value: pulse)

                    // Layer 3: Mid glow, dominant color, faster rhythm
                    Circle()
                        .fill(dominantColor.opacity(0.12))
                        .frame(width: size + 16, height: size + 16)
                        .blur(radius: 15)
                        .scaleEffect(pulse ? 1.03 : 0.98)
                        .opacity(pulse ? 0.24 : 0.12)
                        .animation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true), value: pulse)

                    // Layer 4: Tight inner halo
                    Circle()
                        .fill(dominantColor.opacity(0.06))
                        .frame(width: size + 6, height: size + 6)
                        .blur(radius: 8)
                        .scaleEffect(pulse ? 1.02 : 0.99)
                        .animation(.easeInOut(duration: 2.0).repeatForever(autoreverses: true), value: pulse)

                    // Slow breath glow — passport only, ebbs between dim and bright
                    if tapAction != nil {
                        Circle()
                            .fill(dominantColor.opacity(breathe ? 0.10 : 0.04))
                            .frame(width: size + 32, height: size + 32)
                            .blur(radius: 28)
                            .scaleEffect(breathe ? 1.05 : 0.97)
                            .animation(.easeInOut(duration: 4.0).repeatForever(autoreverses: true), value: breathe)
                    }
                } else {
                    // Static halo — docked map orb. Single soft blur, no
                    // animation, no layer stacking. Keeps the tinted aura
                    // without the per-frame GPU cost of the pulsing version.
                    Circle()
                        .fill(dominantColor.opacity(0.18))
                        .frame(width: size + 30, height: size + 30)
                        .blur(radius: 18)
                }

                // Metal orb
                MetalOrbView(colors: orbColors, weights: orbWeights, dominantColor: dominantColor, size: size,
                             rotation: orbRotation, isDragging: isRotating)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .shadow(color: dominantColor.opacity(0.15), radius: 20, x: 0, y: 4)
                    .shadow(color: Color.black.opacity(0.12), radius: 10, x: 0, y: 6)
                    .scaleEffect(orbScale)
            }
            .frame(width: size + 80, height: size + 80)
            .modifier(MatchedGeometryModifier(namespace: namespace, id: matchedGeometryId))
            .transition(.asymmetric(
                insertion: .scale(scale: 0.6).combined(with: .opacity),
                removal: .scale(scale: 0.6).combined(with: .opacity)
            ))
            .contentShape(Circle().inset(by: 40))
            .onAppear {
                if animatedGlow {
                    pulse = true
                    breathe = true
                }
                heavyHaptic.prepare()
                lightHaptic.prepare()
            }
            .simultaneousGesture(
                // Spin the sphere like a globe: drag → yaw/pitch. Minimum
                // distance keeps taps (squish) working untouched.
                DragGesture(minimumDistance: 12)
                    .onChanged { v in
                        if !isRotating {
                            isRotating = true
                            rotationBase = orbRotation
                        }
                        let yaw = rotationBase.x + Float(v.translation.width / size) * 1.1
                        let pitch = max(-0.9, min(0.9, rotationBase.y + Float(-v.translation.height / size) * 0.85))
                        orbRotation = SIMD2(yaw, pitch)
                    }
                    .onEnded { _ in isRotating = false }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                handleTap(action: doubleTapAction)
            })
            .onTapGesture(count: 1) {
                handleTap(action: tapAction)
            }
        }
    }
}

// MARK: - MatchedGeometryModifier

private struct MatchedGeometryModifier: ViewModifier {
    var namespace: Namespace.ID?
    var id: String?

    func body(content: Content) -> some View {
        if let ns = namespace, let id = id {
            content.matchedGeometryEffect(id: id, in: ns)
        } else {
            content
        }
    }
}

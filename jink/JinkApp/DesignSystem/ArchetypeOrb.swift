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
    /// competing with map compositing. Now the default everywhere: the pulsing
    /// version ran two blurred `repeatForever` layers, each a full offscreen
    /// pass per frame, for as long as Passport or Profile stayed open.
    var animatedGlow: Bool = false
    /// Lets the screen grab the live orb's frame for a share card.
    var snapshotter: OrbSnapshotter? = nil
    @Environment(\.scenePhase) private var scenePhase
    @State private var isOnScreen = false
    @State private var pulse = false
    @State private var orbScale: Double = 1.0
    @State private var isSquishing = false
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
        animatedGlow: Bool = false,
        snapshotter: OrbSnapshotter? = nil
    ) {
        self.aesthetic = aesthetic
        self.size = size
        self.tapAction = tapAction
        self.doubleTapAction = doubleTapAction
        self.namespace = namespace
        self.matchedGeometryId = matchedGeometryId
        self.animatedGlow = animatedGlow
        self.snapshotter = snapshotter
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
                    // === EBBING GLOW ===
                    // Two blurred layers instead of five. Each animated `.blur()`
                    // is its own offscreen GPU pass per frame, so the old stack
                    // cost as much as the orb itself. An outer secondary-tinted
                    // halo plus a tighter dominant mid keeps the lit-from-within
                    // depth with a fraction of the compositing work.
                    // Layer 1: Outermost — large, slow, dominant color
                    Circle()
                        .fill(dominantColor.opacity(0.10))
                        .frame(width: size + 40, height: size + 40)
                        .blur(radius: 30)
                        .scaleEffect(pulse ? 1.06 : 0.95)
                        .opacity(pulse ? 0.14 : 0.07)
                        .animation(.easeInOut(duration: 5.0).repeatForever(autoreverses: true), value: pulse)

                    // Layer 2: Mid glow, secondary tint for the two-tone read,
                    // faster rhythm so the halo still breathes.
                    Circle()
                        .fill(secondaryColor.opacity(0.12))
                        .frame(width: size + 18, height: size + 18)
                        .blur(radius: 18)
                        .scaleEffect(pulse ? 1.03 : 0.98)
                        .opacity(pulse ? 0.18 : 0.10)
                        .animation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true), value: pulse)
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
                             rotation: orbRotation, isDragging: isRotating,
                             paused: !isOnScreen || scenePhase != .active,
                             snapshotter: snapshotter)
                    .frame(width: size, height: size)
                    // No drop shadows. A black shadow under clear glass reads
                    // as a dark ring around the ball; the tinted halo behind it
                    // already grounds the orb.
                    .clipShape(Circle())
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
                isOnScreen = true
                if animatedGlow {
                    pulse = true
                }
                heavyHaptic.prepare()
                lightHaptic.prepare()
            }
            .onDisappear { isOnScreen = false }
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

// MARK: - Mini orb

/// A static orb for lists: the archetype colour as a lit sphere, drawn with
/// gradients only. The live `ArchetypeOrb` is a GPU view, too heavy to run
/// once per row.
struct MiniOrb: View {
    let archetype: String?
    var size: CGFloat = 40

    var body: some View {
        let base = AppColors.archetypeColor(for: archetype ?? "")
        ZStack {
            Circle().fill(base)
            Circle().fill(RadialGradient(
                colors: [.white.opacity(0.75), .white.opacity(0)],
                center: UnitPoint(x: 0.32, y: 0.28), startRadius: 0, endRadius: size * 0.45))
            Circle().fill(RadialGradient(
                colors: [.clear, .black.opacity(0.28)],
                center: .center, startRadius: size * 0.25, endRadius: size * 0.55))
        }
        .frame(width: size, height: size)
        .shadow(color: base.opacity(0.45), radius: size * 0.15)
        .accessibilityHidden(true)
    }
}

extension Color {
    /// True when black text reads better on this colour than white.
    var prefersDarkText: Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.62
    }
}

/// Someone's orb by user id, for rows that only know who wrote them
/// (comments). Each person is looked up once per launch and shared by every
/// row, so a thread of twenty comments from three people costs three calls.
@MainActor
@Observable
final class UserOrbCache {
    static let shared = UserOrbCache()
    private(set) var archetypes: [String: String] = [:]
    private var requested: Set<String> = []

    func archetype(for userId: String) -> String? { archetypes[userId.lowercased()] }

    func load(_ userId: String) async {
        let key = userId.lowercased()
        guard requested.insert(key).inserted else { return }
        if let name = await SocialService.shared.orb(of: key)?.dominant?.name {
            archetypes[key] = name
        }
    }
}

/// A person's orb in place of a letter avatar. Neutral until it loads.
struct UserOrb: View {
    let userId: String
    var size: CGFloat = 24

    var body: some View {
        MiniOrb(archetype: UserOrbCache.shared.archetype(for: userId), size: size)
            .task(id: userId) { await UserOrbCache.shared.load(userId) }
    }
}

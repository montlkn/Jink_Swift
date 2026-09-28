import SwiftUI

/// One reusable, version-keyed, dismissible coach overlay. Unlike the deleted
/// onboarding carousel it never runs before the user has arrived somewhere: it
/// annotates a surface that is already on screen and already being used, which
/// is why it survived the cut. Pages through `steps`; on finish it
/// stamps `surfaceKey` with OnboardingVersion.current so it won't show again until
/// the onboarding version bumps. Derive `steps` dynamically at the call site so
/// labels never drift from what the surface actually renders.
struct CoachStep: Identifiable {
    let id = UUID()
    let icon: String
    let title: String
    let body: String
}

struct SpotlightCoachOverlay: View {
    let surfaceKey: String
    let steps: [CoachStep]
    @Binding var isPresented: Bool

    @State private var step = 0
    @State private var opacity: CGFloat = 0
    @State private var offset: CGFloat = 16

    private var current: CoachStep { steps[step] }
    private var isLast: Bool { step == steps.count - 1 }

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture { }  // swallow taps; don't dismiss accidentally

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                card
                    .opacity(opacity)
                    .offset(y: offset)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 120)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { animateIn() }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: current.icon)
                    .font(.appTitle2.bold())
                    .foregroundStyle(AppColors.accent)
                    .frame(width: 44, height: 44)
                    .background(AppColors.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(current.title).font(.appHeadline.bold())
                    HStack(spacing: 5) {
                        ForEach(0..<steps.count, id: \.self) { i in
                            Circle()
                                .fill(i == step ? AppColors.accent : Color(.systemGray4))
                                .frame(width: i == step ? 8 : 6, height: i == step ? 8 : 6)
                                .animation(.spring(duration: 0.3), value: step)
                        }
                    }
                }
                Spacer()
            }
            Text(current.body)
                .font(.appSubheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Button(action: dismiss) {
                    Text("Skip").font(.appSubheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Color(.systemGray5), in: Capsule())
                }
                Button(action: { isLast ? dismiss() : advance() }) {
                    Text(isLast ? "Got it" : "Next").font(.appSubheadlineBold)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(AppColors.accent, in: Capsule()).foregroundStyle(.white)
                }
            }
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.2), radius: 24, x: 0, y: 8)
    }

    private func advance() {
        withAnimation(.easeIn(duration: 0.18)) { opacity = 0; offset = -8 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            step += 1; animateIn()
        }
    }

    private func dismiss() {
        SpotlightCoachOverlay.markSeen(surfaceKey)
        withAnimation(.easeIn(duration: 0.18)) { opacity = 0; offset = -8 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { isPresented = false }
    }

    private func animateIn() {
        opacity = 0; offset = 16
        withAnimation(.spring(response: 0.45, dampingFraction: 0.72)) { opacity = 1; offset = 0 }
    }

    // MARK: Version-keyed gating

    private static func key(_ s: String) -> String { "coach_\(s)_version_seen" }

    static func markSeen(_ surfaceKey: String) {
        UserDefaults.standard.set(OnboardingVersion.current, forKey: key(surfaceKey))
    }

    static func shouldShow(_ surfaceKey: String) -> Bool {
        UserDefaults.standard.integer(forKey: key(surfaceKey)) < OnboardingVersion.current
    }
}

// MARK: - Map tour (show, don't tell)

/// One beat of the map tour. The caller moves the camera so the beat's
/// subject sits at the exact center of the map; the overlay draws there.
struct MapTourBeat {
    enum Kind { case pick, pulse, press }
    let kind: Kind
    let label: String
    var tint: Color = AppColors.accent
}

/// Plays on the live map, on the person's own pins: the map dims except a
/// window at its center, a short animation shows what the thing there does,
/// and a two-to-four word tag names it. No paragraphs, no buttons; any tap ends it.
struct MapTourOverlay: View {
    let beats: [MapTourBeat]
    /// Called at the start of each beat so the map can move the camera.
    let onBeat: (Int) -> Void
    let onFinish: () -> Void

    @State private var index = 0
    @State private var beatStart = Date()
    @State private var shown = false
    @State private var finished = false

    private static let beatSeconds: Double = 3.2

    var body: some View {
        GeometryReader { geo in
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            TimelineView(.animation) { timeline in
                let t = timeline.date.timeIntervalSince(beatStart)
                ZStack {
                    dim(size: geo.size, center: c)
                    if beats.indices.contains(index) {
                        beatArt(beats[index], t: t)
                            .position(c)
                        tag(beats[index].label)
                            .position(x: c.x, y: c.y + 64)
                    }
                    Text("TAP TO SKIP")
                        .font(.appMonospacedCaption(size: 9, weight: .semibold))
                        .tracking(1.2)
                        .foregroundStyle(.white.opacity(0.7))
                        .position(x: c.x, y: c.y + 98)
                }
            }
        }
        .ignoresSafeArea()
        .opacity(shown ? 1 : 0)
        .contentShape(Rectangle())
        .onTapGesture { finish() }
        .task { await run() }
    }

    /// Dims everything but a window around the center. Even-odd fill punches
    /// the hole so the real pin shows through.
    private func dim(size: CGSize, center c: CGPoint) -> some View {
        Canvas { ctx, sz in
            var path = Path(CGRect(origin: .zero, size: sz))
            path.addRoundedRect(
                in: CGRect(x: c.x - 110, y: c.y - 58, width: 220, height: 96),
                cornerSize: CGSize(width: 22, height: 22)
            )
            ctx.fill(path, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func beatArt(_ beat: MapTourBeat, t: Double) -> some View {
        switch beat.kind {
        case .pick:
            // Two rings drawing the eye to the pill.
            ZStack {
                ForEach(0..<2, id: \.self) { i in
                    let p = ((t + Double(i) * 0.7).truncatingRemainder(dividingBy: 1.4)) / 1.4
                    Circle()
                        .stroke(beat.tint, lineWidth: 2)
                        .frame(width: 40 + 90 * p, height: 40 + 90 * p)
                        .opacity(1 - p)
                }
            }
        case .pulse:
            // Faster, filled pulses: the glow a standout pin carries on the map.
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    let p = ((t + Double(i) * 0.33).truncatingRemainder(dividingBy: 1.0))
                    // Open rings, so the pin itself stays visible in the middle.
                    Circle()
                        .stroke(beat.tint.opacity(0.6 * (1 - p)), lineWidth: 6)
                        .frame(width: 26 + 70 * p, height: 26 + 70 * p)
                }
            }
        case .press:
            pressArt(t: t)
        }
    }

    /// A fingertip presses, holds while a ring fills, and a pin drops.
    private func pressArt(t: Double) -> some View {
        let loop = t.truncatingRemainder(dividingBy: 2.6)
        let pressing = loop > 0.3 && loop < 1.4
        let hold = min(max((loop - 0.3) / 1.1, 0), 1)
        let dropped = loop >= 1.4
        let drop = min(max((loop - 1.4) / 0.25, 0), 1)
        return ZStack {
            Circle()
                .trim(from: 0, to: hold)
                .stroke(AppColors.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 62, height: 62)
                .opacity(dropped ? 0 : 1)
            Circle()
                .fill(.white.opacity(0.9))
                .overlay(Circle().stroke(AppColors.ink.primary.opacity(0.25), lineWidth: 1))
                .frame(width: 38, height: 38)
                .scaleEffect(pressing ? 0.82 : 1)
                .opacity(dropped ? 0 : 1)
            Image(systemName: "mappin")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(AppColors.accent)
                .offset(y: -14 - 40 * (1 - drop))
                .opacity(dropped ? drop : 0)
        }
        .animation(.easeOut(duration: 0.12), value: pressing)
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.appMonospacedCaption(size: 11, weight: .bold))
            .tracking(1.4)
            .foregroundStyle(AppColors.ink.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(AppColors.paper.card, in: Capsule())
            .id(text)
            .transition(.opacity.combined(with: .offset(y: 6)))
    }

    private func run() async {
        withAnimation(.easeOut(duration: 0.3)) { shown = true }
        for i in beats.indices {
            guard !finished else { return }
            onBeat(i)
            withAnimation(.easeOut(duration: 0.25)) { index = i }
            beatStart = Date()
            try? await Task.sleep(nanoseconds: UInt64(Self.beatSeconds * 1_000_000_000))
        }
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        withAnimation(.easeIn(duration: 0.25)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { onFinish() }
    }
}

// MARK: - Dossier tour

/// The building card's sections, in the order the tour walks them.
enum DossierTourStop: String, CaseIterable {
    case read, facts, lore, actions

    var tag: String {
        switch self {
        case .read: return "KIT'S READ · WHY IT'S WORTH A LOOK"
        case .facts: return "THE FACTS · TAP ONE FOR MORE LIKE IT"
        case .lore: return "THE STORY"
        case .actions: return "LIKE / PASS TEACHES KIT YOUR TASTE"
        }
    }
}

extension View {
    /// Outlines this section and hangs its tag while the tour is on it.
    func dossierTourMark(_ stop: DossierTourStop, active: DossierTourStop?) -> some View {
        self
            // Scroll target at the section's top edge, so a section taller than
            // the screen still shows its tag.
            .background(alignment: .top) {
                Color.clear.frame(height: 1).id(stop.rawValue)
            }
            .overlay(alignment: .topLeading) {
                if active == stop {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(AppColors.accent, lineWidth: 2)
                        .padding(-8)
                        .overlay(alignment: .topLeading) {
                            Text(stop.tag)
                                .font(.appMonospacedCaption(size: 9, weight: .bold))
                                .tracking(1.1)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(AppColors.accent, in: Capsule())
                                .offset(x: -2, y: -20)
                        }
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
    }
}

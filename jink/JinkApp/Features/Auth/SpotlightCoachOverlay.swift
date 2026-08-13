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

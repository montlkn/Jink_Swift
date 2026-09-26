import SwiftUI

/// One-time card shown to returning users when the app has changed under them
/// (their stored onboarding version is older than `OnboardingVersion.current`).
/// Kit-voiced: introduces the reframe without a full coach-mark walkthrough.
/// Dismiss stamps the current version so it never shows again.
struct KitManifestoView: View {
    @Binding var isPresented: Bool
    /// True for a brand-new install (no prior onboarding version stamped).
    /// Same card, same demo — only the two copy lines change, since "changed
    /// while you were away" makes no sense to someone who was never here.
    var isFirstRun: Bool = false
    @Environment(AppState.self) private var appState

    @State private var opacity: CGFloat = 0
    @State private var offset: CGFloat = 16

    private var aesthetic: AestheticProfile {
        appState.aestheticProfile ?? .default
    }

    private var eyebrow: String { isFirstRun ? "HOW JINK WORKS" : "JINK GOT DEEPER" }
    private var headline: String {
        isFirstRun ? "I'm Kit. Here's the idea." : "I'm Kit. A lot changed while you were away."
    }
    private var caption: String {
        isFirstRun
            ? "Buildings that fit you light up. Tap in for the fragment, verify stops in AR to log XP."
            : "Every building gets a fragment tailored to you. Verify stops in AR to log XP."
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(eyebrow)
                        .font(.appMonospacedCaption(size: 13, weight: .bold))
                        .foregroundStyle(AppColors.accent)

                    Text(headline)
                        .font(.appHeadline.bold())
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                GlowRevealDemo(aesthetic: aesthetic)

                Text(caption)
                    .font(.appSubheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Button(action: dismiss) {
                    Text("Show me")
                        .font(.appSubheadlineBold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(AppColors.accent, in: Capsule())
                        .foregroundStyle(.white)
                }
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(0.2), radius: 24, x: 0, y: 8)
            .padding(.horizontal, 24)
            .opacity(opacity)
            .offset(y: offset)
        }
        .onAppear {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) {
                opacity = 1
                offset = 0
            }
        }
    }

    private func dismiss() {
        OnboardingVersion.markSeen()
        withAnimation(.easeIn(duration: 0.2)) {
            opacity = 0
            offset = -8
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            isPresented = false
        }
    }
}

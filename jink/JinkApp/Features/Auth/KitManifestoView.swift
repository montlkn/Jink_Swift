import SwiftUI

/// One-time card shown to returning users when the app has changed under them
/// (their stored onboarding version is older than `OnboardingVersion.current`).
/// Kit-voiced: introduces the reframe without a full coach-mark walkthrough.
/// Dismiss stamps the current version so it never shows again.
struct KitManifestoView: View {
    @Binding var isPresented: Bool
    @Environment(AppState.self) private var appState

    @State private var opacity: CGFloat = 0
    @State private var offset: CGFloat = 16

    private var aesthetic: AestheticProfile {
        appState.aestheticProfile ?? .default
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                ArchetypeOrb(aesthetic: aesthetic, size: 120, animatedGlow: false)
                    .frame(width: 140, height: 140)

                VStack(alignment: .leading, spacing: 14) {
                    Text("THE MAP LEADS NOW")
                        .font(.appMonospacedCaption(size: 13, weight: .bold))
                        .foregroundStyle(AppColors.accent)

                    Text("I'm Kit. The app changed while you were away.")
                        .font(.appHeadline.bold())
                        .fixedSize(horizontal: false, vertical: true)

                    Text("""
                    Walks are jinks now — quick, mood-led, no commitment. The map opens first and has an opinion: I pick what's worth your time, you zoom in for the rest. Your passport is your fragments — what you've found, asked, and kept.

                    No points, no streaks to chase. Just the city, with the noise removed.
                    """)
                    .font(.appSubheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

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

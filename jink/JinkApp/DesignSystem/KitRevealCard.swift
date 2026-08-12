import SwiftUI

/// Kit narrating a staged reveal.
///
/// The reveal is behavioural — a tab or an offer appears because of something
/// the user just did. Left silent that reads as a glitch, so every advance in
/// `RevealStage` comes out of Kit's mouth with the reason attached. Same orb and
/// register as `KitManifestoView`, sized down: this interrupts a session rather
/// than opening one.
struct KitRevealCard: View {
    let stage: RevealStage
    /// Primary action label and handler. For `.guess` this is the quiz
    /// invitation; for `.full` it is the trip to the newly-present Passport.
    let onAccept: () -> Void
    let onDismiss: () -> Void

    @Environment(AppState.self) private var appState

    @State private var opacity: CGFloat = 0
    @State private var offset: CGFloat = 20

    private var aesthetic: AestheticProfile { appState.aestheticProfile ?? .default }

    private var eyebrow: String {
        switch stage {
        case .cold: return ""
        case .guess: return "KIT"
        case .full: return "PASSPORT OPEN"
        }
    }

    private var headline: String {
        switch stage {
        case .cold: return ""
        case .guess: return "You've met your first one."
        case .full: return "I know enough about you now."
        }
    }

    private var body_: String {
        switch stage {
        case .cold: return ""
        case .guess:
            return "Here's the game. I show you a building, you guess when it went up. You'll be wrong, and then you'll walk past it and remember."
        case .full:
            return "Your passport is in the tab bar now. Everything you find lands there — buildings, stamps, the lot. Go look."
        }
    }

    private var acceptTitle: String {
        switch stage {
        case .cold: return ""
        case .guess: return "Try one"
        case .full: return "Show me"
        }
    }

    private var dismissTitle: String {
        stage == .guess ? "Not now" : "Later"
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { dismiss(onDismiss) }

            VStack(spacing: 18) {
                ArchetypeOrb(aesthetic: aesthetic, size: 88, animatedGlow: false)
                    .frame(width: 104, height: 104)

                VStack(alignment: .leading, spacing: 12) {
                    Text(eyebrow)
                        .font(.appMonospacedCaption(size: 12, weight: .bold))
                        .foregroundStyle(AppColors.accent)
                        .tracking(1.2)

                    Text(headline)
                        .font(.appHeadline.bold())
                        .fixedSize(horizontal: false, vertical: true)

                    Text(body_)
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 8) {
                    Button { dismiss(onAccept) } label: {
                        Text(acceptTitle)
                            .font(.appSubheadlineBold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(AppColors.accent, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    Button { dismiss(onDismiss) } label: {
                        Text(dismissTitle)
                            .font(.appSubheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                }
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(0.2), radius: 24, x: 0, y: 8)
            .padding(.horizontal, 28)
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

    private func dismiss(_ then: @escaping () -> Void) {
        withAnimation(.easeIn(duration: 0.2)) {
            opacity = 0
            offset = -8
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { then() }
    }
}

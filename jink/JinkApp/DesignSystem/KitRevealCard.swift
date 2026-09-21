import SwiftUI

/// Kit making the offer that a stage advance has earned.
///
/// The bar for showing this is deliberately high, because it is the same shape
/// as the deleted onboarding carousel — modal, dimmed, prose — and the carousel
/// was skipped 100% of the time. What separates the two is that a carousel slide
/// only ever *told*, and arrived before the user had done anything. This card
/// only appears after a specific action, and always asks for something the user
/// can accept or decline.
///
/// Anything that fails that test does not belong here; see the note in
/// `RevealStore.refresh` on why `.full` shows no card at all. Both buttons are
/// instrumented, so "is this being skipped like the carousel was" is a question
/// with an answer rather than an argument.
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

    // Copy for the one stage that shows a card. Written flat rather than as a
    // switch over every stage: an empty arm sitting there waiting to be filled
    // in is how a two-card reveal becomes a seven-slide carousel again.
    //
    // This offers the *archetype quiz* — the swipe deck that fits a taste
    // vector — not the guessing game. Plain language at the surface: "which of
    // these you'd stop for", never "seed your aesthetic vector".
    private let eyebrow = "KIT"
    private let headline = "Three in. I'm starting to see it."
    private let body_ = "Show me which buildings you'd stop for and which you'd walk past. Takes a minute, and after it I stop guessing what to point you at."
    private let acceptTitle = "Show me buildings"
    private let dismissTitle = "Not now"

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { record("dismissed_backdrop"); dismiss(onDismiss) }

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
                    Button { record("accepted"); dismiss(onAccept) } label: {
                        Text(acceptTitle)
                            .font(.appSubheadlineBold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(AppColors.accent, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    Button { record("declined"); dismiss(onDismiss) } label: {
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
            PostHogService.shared.capture("reveal_card_shown", properties: ["stage": stage.rawValue])
            withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) {
                opacity = 1
                offset = 0
            }
        }
    }

    /// The carousel's 100% skip rate was only knowable because someone asked
    /// users directly. This makes the same question answerable from data.
    private func record(_ outcome: String) {
        PostHogService.shared.capture(
            "reveal_card_resolved",
            properties: ["stage": stage.rawValue, "outcome": outcome]
        )
    }

    private func dismiss(_ then: @escaping () -> Void) {
        withAnimation(.easeIn(duration: 0.2)) {
            opacity = 0
            offset = -8
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { then() }
    }
}

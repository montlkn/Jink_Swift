import SwiftUI

// MARK: - Slide data

private struct OnboardingSlide {
    let title: String
    let body: String
    let icon: String
    let accentColor: Color
}

private let slides: [OnboardingSlide] = [
    OnboardingSlide(
        title: "New York has a secret layer.",
        body: "Jink reads the city architecturally — buildings, stories, and what Kit thinks you'll love. I'm Kit.",
        icon: "building.columns.fill",
        accentColor: AppColors.accent
    ),
    OnboardingSlide(
        title: "The map leads.",
        body: "Kit's picks float on the map. Zoom in and the full archive opens. Tap me anytime to start a Jink.",
        icon: "map",
        accentColor: AppColors.accent
    ),
    OnboardingSlide(
        title: "Point. Tap. No shutter.",
        body: "Aim your camera at a building. Labels appear automatically — tap one to log it to your passport.",
        icon: "camera.viewfinder",
        accentColor: AppColors.accent
    ),
    OnboardingSlide(
        title: "Kit writes the story.",
        body: "Every building you tap gets a lore fragment — history, scandal, mythology — tailored to your aesthetic.",
        icon: "text.book.closed",
        accentColor: AppColors.accent
    ),
    OnboardingSlide(
        title: "Your aesthetic, your lens.",
        body: "As you scan and like, Kit gets more accurate. The quiz below seeds it before you've logged anything.",
        icon: "eye",
        accentColor: AppColors.accent
    ),
    OnboardingSlide(
        title: "Earn your passport.",
        body: "Stamps, Scans, Passages, Lists — your city record. Past Jinks save here too.",
        icon: "book.closed.fill",
        accentColor: AppColors.accent
    ),
    OnboardingSlide(
        title: "Start a Jink anytime.",
        body: "Pick a mood on the map, set a time, and Kit builds a route. Verify each stop to earn XP.",
        icon: "figure.walk",
        accentColor: AppColors.accent
    ),
]

// MARK: - OnboardingCarouselView

struct OnboardingCarouselView: View {
    @Binding var isPresented: Bool
    @Environment(AppState.self) private var appState

    @State private var step = 0
    @State private var slideOpacity: CGFloat = 0
    @State private var slideOffset: CGFloat = 24
    @State private var showQuiz = false

    private var slide: OnboardingSlide { slides[step] }
    private var isLast: Bool { step == slides.count - 1 }

    var body: some View {
        ZStack {
            // Full-screen illustration area — fills the whole background
            slide.accentColor
                .opacity(0.08)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Illustration area (top ~55%)
                illustrationArea
                    .frame(maxWidth: .infinity)
                    .frame(maxHeight: .infinity)

                // Content card (bottom ~45%)
                contentCard
                    .background(.regularMaterial)
            }
            .opacity(slideOpacity)
            .offset(y: slideOffset)
        }
        .ignoresSafeArea(edges: .bottom)
        .onAppear { animateIn() }
        .fullScreenCover(isPresented: $showQuiz) {
            OnboardingQuizView(isPresented: $isPresented)
                .navigationBarBackButtonHidden(true)
        }
    }

    // MARK: Illustration area

    private var illustrationArea: some View {
        ZStack {
            LinearGradient(
                colors: [slide.accentColor.opacity(0.18), slide.accentColor.opacity(0.04)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)

            VStack(spacing: 20) {
                Spacer()
                Image(systemName: slide.icon)
                    .font(.system(size: 80, weight: .light))
                    .foregroundStyle(slide.accentColor)
                    .symbolRenderingMode(.hierarchical)
                Spacer()
            }
        }
    }

    // MARK: Content card

    private var contentCard: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Pager dots
            HStack(spacing: 6) {
                ForEach(0..<slides.count, id: \.self) { i in
                    Capsule()
                        .fill(i == step ? AppColors.accent : Color(.systemGray4))
                        .frame(width: i == step ? 20 : 6, height: 6)
                        .animation(.spring(duration: 0.35), value: step)
                }
                Spacer()
            }

            // Text
            VStack(alignment: .leading, spacing: 10) {
                Text(slide.title)
                    .font(.appTitle2.bold())
                    .fixedSize(horizontal: false, vertical: true)

                Text(slide.body)
                    .font(.appSubheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            // Buttons
            if isLast {
                VStack(spacing: 10) {
                    Button(action: { markSeen(); showQuiz = true }) {
                        Text("Tune your lens")
                            .font(.appSubheadlineBold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(AppColors.accent, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    Button(action: skipAll) {
                        Text("Skip for now")
                            .font(.appSubheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    Button(action: skipAll) {
                        Text("Skip")
                            .font(.appSubheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Color(.systemGray5), in: Capsule())
                    }
                    Button(action: advance) {
                        Text("Next")
                            .font(.appSubheadlineBold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(AppColors.accent, in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 24)
        .padding(.bottom, 36)
    }

    // MARK: Actions

    private func advance() {
        animateOut {
            step += 1
            animateIn()
        }
    }

    private func skipAll() {
        animateOut {
            markSeen()
            isPresented = false
        }
    }

    private func markSeen() {
        OnboardingVersion.markSeen()
    }

    private func animateIn() {
        slideOpacity = 0
        slideOffset = 24
        withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) {
            slideOpacity = 1
            slideOffset = 0
        }
    }

    private func animateOut(completion: @escaping () -> Void) {
        withAnimation(.easeIn(duration: 0.18)) {
            slideOpacity = 0
            slideOffset = -12
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { completion() }
    }
}

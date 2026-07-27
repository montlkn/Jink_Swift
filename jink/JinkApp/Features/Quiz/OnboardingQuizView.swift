import SwiftUI
import Auth

// MARK: - OnboardingQuizView

struct OnboardingQuizView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Binding var isPresented: Bool
    var retake: Bool = false
    @State private var vm = QuizViewModel()
    @State private var showResults = false

    @ViewBuilder private var quizContent: some View {
        if vm.isLoading {
            ProgressView("Loading deck…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.isAllDone {
            QuizAllDoneView { isPresented = false }
        } else if vm.deck.isEmpty && !vm.isLoading {
            VStack(spacing: 16) {
                Text("Could not load quiz.")
                    .foregroundStyle(.secondary)
                if let err = vm.errorMessage {
                    Text(err).font(.appCaption).foregroundStyle(.red)
                }
                Button("Retry") {
                    Task {
                        if let userId = appState.currentUser?.id.uuidString {
                            await vm.fetchQuestions(userId: userId, retake: retake)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.showKeepGoing {
            QuizKeepGoingView(
                answered: vm.servedCount,
                onKeepGoing: { withAnimation { vm.keepGoing() } },
                onDone: { showResults = true }
            )
        } else {
            SwipeDeckContainer(
                vm: vm,
                // XP only shows on a first-ever run, where it's actually awarded.
                showsXP: vm.isFirstTimeUser,
                onFinish: finishDeck
            )
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TerminalHeader(
                    title: "Aesthetic Quiz",
                    context: .sheet,
                    rightView: {
                        AnyView(Button("Close") { isPresented = false }
                            .font(.appCaptionBold)
                            .foregroundStyle(.secondary))
                    }
                )
                quizContent
            }
            .terminalHeaderScreenChrome()
            .navigationDestination(isPresented: $showResults) {
                QuizResultsView(isFirstTime: vm.isFirstQuizSubmission, onComplete: { isPresented = false })
            }
        }
        .task {
            if let userId = appState.currentUser?.id.uuidString {
                await vm.fetchQuestions(userId: userId, retake: retake)
                prefetchImages(for: vm.allOptionImageURLs)
            }
        }
    }

    /// Submits the current deck, then either reveals the profile or offers another deck.
    private func finishDeck() {
        Task {
            guard let userId = appState.currentUser?.id.uuidString else { return }
            await vm.submit(userId: userId)
            if vm.isDone { showResults = true }
            // If vm.showKeepGoing flipped, the body switches to the keep-going view.
        }
    }

    /// Warms the cache for every card image so later decks render from cache too.
    private func prefetchImages(for urls: [URL]) {
        Task {
            await withTaskGroup(of: Void.self) { group in
                for url in urls {
                    group.addTask { await RemoteImageCache.prefetch(url: url) }
                }
            }
        }
    }
}

// MARK: - SwipeDeckContainer

private struct SwipeDeckContainer: View {
    @Bindable var vm: QuizViewModel
    let showsXP: Bool
    let onFinish: () -> Void

    /// Offset of the top card — driven by both the drag gesture and the buttons.
    @State private var offset: CGSize = .zero
    @State private var xpBumpScale: CGFloat = 1.0

    private let flingThreshold: CGFloat = 110

    var body: some View {
        VStack(spacing: 0) {
            progressZone

            ZStack {
                if let item = vm.currentItem {
                    switch item {
                    case .swipe(let card):
                        swipeStack(card: card)
                    case .choice(let question):
                        ChoiceCardView(question: question) { optionId in
                            vm.chooseOption(optionId)
                            checkFinished()
                        }
                        .padding(.horizontal, 20)
                        .transition(.opacity)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 8)

            bottomBar
        }
    }

    // MARK: Card stack

    @ViewBuilder
    private func swipeStack(card: SwipeCard) -> some View {
        GeometryReader { geo in
            ZStack {
                // Peek at the next card if it's also a swipe card.
                if case .swipe(let next)? = vm.deck[safe: vm.currentIndex + 1] {
                    SwipeCardFace(card: next)
                        .scaleEffect(0.94 + 0.06 * min(1, abs(offset.width) / flingThreshold))
                        .opacity(0.9)
                }

                SwipeCardFace(card: card, dragWidth: offset.width, threshold: flingThreshold)
                    .offset(offset)
                    .rotationEffect(.degrees(Double(offset.width / 16)))
                    .gesture(
                        DragGesture()
                            .onChanged { offset = $0.translation }
                            .onEnded { value in
                                if value.translation.width > flingThreshold {
                                    fling(.right, width: geo.size.width)
                                } else if value.translation.width < -flingThreshold {
                                    fling(.left, width: geo.size.width)
                                } else {
                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { offset = .zero }
                                }
                            }
                    )
                    .id(card.id)
            }
        }
        .padding(.horizontal, 20)
    }

    /// Animates the top card off-screen, then records the swipe and re-centers.
    private func fling(_ direction: SwipeDirection, width: CGFloat) {
        let travel = direction == .right ? width * 1.6 : -width * 1.6
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.7)
        withAnimation(.easeIn(duration: 0.26)) {
            offset = CGSize(width: travel, height: offset.height * 0.4)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            offset = .zero              // re-center for the incoming card
            vm.swipeCard(direction)
            checkFinished()
        }
    }

    private func buttonFling(_ direction: SwipeDirection) {
        // A synthetic width so the button-triggered throw travels off-screen too.
        fling(direction, width: UIScreen.main.bounds.width)
    }

    private func checkFinished() {
        if vm.currentItem == nil { onFinish() }
    }

    // MARK: Progress zone

    private var progressZone: some View {
        VStack(spacing: 14) {
            HStack(spacing: 0) {
                Text("\(min(vm.currentIndex + 1, vm.deck.count)) OF \(vm.deck.count)")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .kerning(1)

                Spacer()

                if showsXP {
                    HStack(spacing: 5) {
                        Image(systemName: "star.fill").font(.appCaption2Bold)
                        Text("+\(vm.earnedXP) XP")
                            .font(.appCaptionBold)
                            .contentTransition(.numericText())
                    }
                    .foregroundStyle(AppColors.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(AppColors.accent.opacity(0.12), in: Capsule())
                    .scaleEffect(xpBumpScale)
                    .onChange(of: vm.earnedXP) { _, _ in
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { xpBumpScale = 1.2 }
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.5).delay(0.12)) { xpBumpScale = 1.0 }
                    }
                }

                Spacer()

                // Early exit once the seed is usable.
                if vm.canStopEarly {
                    Button("Done") { onFinish() }
                        .font(.appCaptionBold)
                        .foregroundStyle(AppColors.accent)
                }
            }
            .frame(maxWidth: .infinity)

            WalkerProgressBar(progress: vm.progress, steps: vm.deck.count)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
    }

    // MARK: Bottom bar

    @ViewBuilder
    private var bottomBar: some View {
        if case .swipe? = vm.currentItem {
            HStack(spacing: 28) {
                CircleButton(system: "xmark", tint: .red) { buttonFling(.left) }
                CircleButton(system: "arrow.uturn.forward", tint: .secondary, small: true) {
                    vm.skipCurrent(); checkFinished()
                }
                CircleButton(system: "heart.fill", tint: AppColors.accent) { buttonFling(.right) }
            }
            .frame(height: 92)
        } else {
            Color.clear.frame(height: 92)
        }
    }
}

// MARK: - SwipeCardFace

/// The visual card: full-bleed image with like/nope overlays. No archetype label —
/// the read is meant to be a gut yes/no on the image itself.
private struct SwipeCardFace: View {
    let card: SwipeCard
    var dragWidth: CGFloat = 0
    var threshold: CGFloat = 110

    private let corner: CGFloat = 20

    var body: some View {
        ZStack {
            if let url = URL(string: card.imageUrl) {
                Color.clear.overlay { CachedAsyncImage(url: url) }.clipped()
            } else {
                Color(.secondarySystemGroupedBackground)
            }

            // Optional caption for context, kept quiet at the base of the card.
            if let text = card.caption, !text.isEmpty {
                VStack {
                    Spacer()
                    Text(text)
                        .font(.appCalloutSemi)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(
                            LinearGradient(colors: [.clear, .black.opacity(0.55)],
                                           startPoint: .top, endPoint: .bottom)
                        )
                }
            }

            // LIKE / NOPE stamps track the drag.
            stamp(text: "LIKE", color: AppColors.accent, show: dragWidth > 0, angle: -18, align: .topLeading)
            stamp(text: "NOPE", color: .red, show: dragWidth < 0, angle: 18, align: .topTrailing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: corner))
        .overlay(RoundedRectangle(cornerRadius: corner).stroke(Color(.systemGray5), lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
    }

    private func stamp(text: String, color: Color, show: Bool, angle: Double, align: Alignment) -> some View {
        Text(text)
            .font(.appHeadline.bold())
            .kerning(2)
            .foregroundStyle(color)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(color, lineWidth: 3))
            .rotationEffect(.degrees(angle))
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: align)
            .opacity(show ? Double(min(1, abs(dragWidth) / threshold)) : 0)
    }
}

// MARK: - ChoiceCardView

/// The two forced-choice cards (Q17/Q18) spliced into the deck. Tap to pick.
private struct ChoiceCardView: View {
    let question: QuizQuestion
    let onChoose: (String) -> Void
    @State private var chosen: String? = nil

    var body: some View {
        VStack(spacing: 20) {
            Text(question.questionText)
                .font(.appTitle3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .padding(.top, 8)

            VStack(spacing: 12) {
                ForEach(Array(question.options.enumerated()), id: \.element.id) { index, option in
                    Button {
                        chosen = option.id
                        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.7)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { onChoose(option.id) }
                    } label: {
                        HStack(alignment: .center, spacing: 14) {
                            Text(String(Character(UnicodeScalar(UInt8(65 + min(index, 25))))))
                                .font(.appMonospacedCaption(size: 12, weight: .bold))
                                .foregroundStyle(chosen == option.id ? .white : .secondary)
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(chosen == option.id ? AppColors.accent : Color(.systemGray6)))
                            Text(option.optionText ?? "")
                                .font(.appBodySemibold)
                                .multilineTextAlignment(.leading)
                                .foregroundStyle(chosen == option.id ? AppColors.accent : .primary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 18)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(chosen == option.id ? AppColors.accent : Color(.systemGray5),
                                        lineWidth: chosen == option.id ? 2 : 1)
                        )
                    }
                    .buttonStyle(OptionPressStyle())
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - CircleButton

private struct CircleButton: View {
    let system: String
    let tint: Color
    var small: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: small ? 20 : 26, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: small ? 52 : 64, height: small ? 52 : 64)
                .background(Circle().fill(Color(.secondarySystemGroupedBackground)))
                .overlay(Circle().stroke(Color(.systemGray5), lineWidth: 1))
                .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
        }
        .buttonStyle(OptionPressStyle())
    }
}

// MARK: - QuizAllDoneView

private struct QuizAllDoneView: View {
    let onDone: () -> Void
    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(AppColors.accent)
            Text("All Done!").font(.appDisplaySM)
            Text("You've swiped through everything for now. Check back later for more.")
                .font(.appBody)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 32)
            Button("Done") { onDone() }
                .font(.appHeadline)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(AppColors.accent, in: Capsule())
                .foregroundStyle(.white)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - QuizKeepGoingView

/// Shown between decks on a retake. Answers are already saved, so Done just
/// moves to the reveal — nothing is lost by stopping here.
private struct QuizKeepGoingView: View {
    let answered: Int
    let onKeepGoing: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(AppColors.accent)
            VStack(spacing: 12) {
                Text("\(answered) swiped").font(.appDisplaySM)
                Text("Your profile is saved and updating. Keep going for a sharper read, or stop here.")
                    .font(.appBody)
                    .multilineTextAlignment(.center)
                    .lineSpacing(5)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 36)
            }
            Spacer()
            VStack(spacing: 12) {
                Button(action: onKeepGoing) {
                    Text("KEEP GOING")
                        .font(.appHeadline.bold())
                        .kerning(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .foregroundStyle(.white)
                        .background(AppColors.accent, in: Capsule())
                }
                Button(action: onDone) {
                    Text("SEE MY PROFILE")
                        .font(.appSubheadlineBold)
                        .kerning(1)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 32)
        }
    }
}

// MARK: - WalkerProgressBar

/// Track with the walker riding on top of the fill, clamped at both ends.
private struct WalkerProgressBar: View {
    let progress: Double
    let steps: Int

    private let trackHeight: CGFloat = 9
    private let walkerSize: CGFloat = 17

    var body: some View {
        GeometryReader { geo in
            let clamped = min(max(progress, 0), 1)
            let travel = max(0, geo.size.width - walkerSize)

            ZStack(alignment: .leading) {
                Capsule().fill(Color(.systemGray5)).frame(height: trackHeight)

                if steps > 1 {
                    HStack(spacing: 0) {
                        ForEach(1..<steps, id: \.self) { _ in
                            Spacer()
                            Circle()
                                .fill(Color(.systemBackground).opacity(0.9))
                                .frame(width: 3, height: 3)
                        }
                        Spacer()
                    }
                    .frame(height: trackHeight)
                }

                Capsule()
                    .fill(AppColors.accent)
                    .frame(width: geo.size.width * clamped, height: trackHeight)

                Image(systemName: "figure.walk")
                    .font(.appCaption2Bold)
                    .foregroundStyle(.white)
                    .frame(width: walkerSize, height: walkerSize)
                    .background(AppColors.accent, in: Circle())
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 1.5))
                    .offset(x: travel * clamped)
            }
            .frame(height: walkerSize)
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: clamped)
        }
        .frame(height: walkerSize)
    }
}

// MARK: - OptionPressStyle

private struct OptionPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Safe subscript

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

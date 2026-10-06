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
        } else if vm.rounds.isEmpty && !vm.isLoading {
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
        } else if vm.isSubmitting || vm.submitFailed || vm.isFinished {
            // The deck has nothing left to draw. Never fall through to an empty
            // card stack — show scoring progress, or a recoverable failure.
            QuizSubmitStateView(
                isSubmitting: vm.isSubmitting,
                errorMessage: vm.submitFailed ? (vm.errorMessage ?? "Could not save your answers.") : nil,
                onRetry: finishDeck,
                onContinue: {
                    vm.continueWithoutSaving()
                    showResults = true
                },
                onBackToDeck: { withAnimation { vm.resumeDeck() } }
            )
        } else {
            SwipeDeckContainer(
                vm: vm,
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
            // Guests included — the deck is the payoff that earns the account,
            // so it cannot be behind one.
            await vm.fetchQuestions(userId: appState.currentUser?.id.uuidString, retake: retake)
            prefetchImages(for: vm.allOptionImageURLs)
        }
    }

    private func finishDeck() {
        // Already scored (e.g. the user swiped back from the results screen):
        // re-show results instead of submitting a second time.
        if vm.isDone { showResults = true; return }
        Task {
            guard let userId = appState.currentUser?.id.uuidString else {
                // A guest just finished the deck. Bank the swipes and ask for
                // the account here, where it buys something concrete: the
                // result they can see they just produced. AppState submits the
                // banked deck the moment the account exists.
                GuestActivityStore.shared.recordQuiz(vm.responses.map {
                    .init(questionId: $0.questionId, optionId: $0.optionId,
                          timeMs: $0.timeMs, swipe: $0.swipe.rawValue)
                })
                // Banked in GuestActivityStore for sign-up; the in-progress
                // copy is no longer needed.
                QuizViewModel.clearSavedProgress()
                isPresented = false
                appState.requireAccount(toDo: "keep your results")
                return
            }
            await vm.submit(userId: userId)
            if vm.isDone {
                RevealStore.shared.recordQuizPlayed()
                appState.hasTakenQuiz = true
                showResults = true
            }
        }
    }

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

    private let flingThreshold: CGFloat = 100

    var body: some View {
        VStack(spacing: 0) {
            progressZone
            promptHeader
            cardArea
            bottomBar
        }
    }

    // MARK: Prompt

    private var promptHeader: some View {
        Text(vm.currentRound?.question.questionText ?? "")
            .font(.appTitle3)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 2)
            .id(vm.currentRound?.id)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.25), value: vm.currentRound?.id)
    }

    // MARK: Card area

    @ViewBuilder private var cardArea: some View {
        if vm.isChoiceRound, let round = vm.currentRound {
            VStack {
                ChoiceCardView(question: round.question) { optionId in
                    vm.chooseOption(optionId); checkFinished()
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let card = vm.currentCard {
            VStack(spacing: 14) {
                Spacer(minLength: 6)
                swipeStack(card: card)
                if vm.cardsInRound > 1 { roundDots }
                Spacer(minLength: 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // No card and no choice: the round pointer ran past the deck. Show a
            // wrap-up affordance rather than an empty white body.
            VStack(spacing: 18) {
                Spacer()
                ProgressView()
                Text("Wrapping up…")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                Button("Finish") { onFinish() }
                    .font(.appHeadline)
                    .foregroundStyle(AppColors.accent)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { onFinish() }
        }
    }

    @ViewBuilder
    private func swipeStack(card: SwipeCard) -> some View {
        GeometryReader { geo in
            ZStack {
                if let next = vm.nextCardInRound {
                    SwipeCardFace(card: next)
                        .scaleEffect(0.95 + 0.05 * min(1, abs(offset.width) / flingThreshold))
                        .opacity(0.9)
                }

                SwipeCardFace(card: card, dragWidth: offset.width, threshold: flingThreshold)
                    .offset(offset)
                    .rotationEffect(.degrees(Double(offset.width / 18)))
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
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .frame(maxHeight: 440)
        .padding(.horizontal, 28)
    }

    private var roundDots: some View {
        HStack(spacing: 6) {
            ForEach(0..<vm.cardsInRound, id: \.self) { i in
                let active = i == vm.cardPositionInRound
                Circle()
                    .fill(active ? AppColors.accent : Color(.systemGray4))
                    .frame(width: active ? 7 : 6, height: active ? 7 : 6)
            }
        }
    }

    private func fling(_ direction: SwipeDirection, width: CGFloat) {
        let travel = direction == .right ? width * 1.6 : -width * 1.6
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.7)
        withAnimation(.easeIn(duration: 0.26)) {
            offset = CGSize(width: travel, height: offset.height * 0.4)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            offset = .zero
            vm.swipeCard(direction)
            checkFinished()
        }
    }

    private func buttonFling(_ direction: SwipeDirection) {
        fling(direction, width: UIScreen.main.bounds.width)
    }

    private func checkFinished() {
        if vm.isFinished { onFinish() }
    }

    // MARK: Progress zone

    private var progressZone: some View {
        VStack(spacing: 14) {
            HStack(spacing: 0) {
                Text("ROUND \(vm.roundNumber) OF \(vm.roundCount)")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .kerning(1)

                Spacer()

                if showsXP && XPEconomy.spendingEnabled {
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

                if vm.canStopEarly {
                    Button("Done") { onFinish() }
                        .font(.appCaptionBold)
                        .foregroundStyle(AppColors.accent)
                }
            }
            .frame(maxWidth: .infinity)

            WalkerProgressBar(progress: vm.progress, steps: vm.roundCount)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
    }

    // MARK: Bottom bar

    @ViewBuilder
    private var bottomBar: some View {
        if !vm.isChoiceRound && vm.currentCard != nil {
            HStack(spacing: 28) {
                CircleButton(system: "xmark", tint: .red) { buttonFling(.left) }
                CircleButton(system: "arrow.uturn.forward", tint: .secondary, small: true) {
                    vm.skipCurrent(); checkFinished()
                }
                CircleButton(system: "heart.fill", tint: AppColors.accent) { buttonFling(.right) }
            }
            .frame(height: 96)
        } else {
            Color.clear.frame(height: 96)
        }
    }
}

// MARK: - SwipeCardFace

/// The visual card: full-bleed image with like/nope overlays. No label — the
/// round's prompt above the card carries the context; the read is a gut yes/no.
private struct SwipeCardFace: View {
    let card: SwipeCard
    var dragWidth: CGFloat = 0
    var threshold: CGFloat = 100

    private let corner: CGFloat = 20

    var body: some View {
        ZStack {
            if let url = URL(string: card.imageUrl) {
                Color.clear.overlay { CachedAsyncImage(url: url) }.clipped()
            } else {
                Color(.secondarySystemGroupedBackground)
            }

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

/// The two forced-choice rounds (Q17/Q18). The prompt is shown by the header
/// above; this view is just the tappable options.
private struct ChoiceCardView: View {
    let question: QuizQuestion
    let onChoose: (String) -> Void
    @State private var chosen: String? = nil

    var body: some View {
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

// MARK: - QuizSubmitStateView

/// Shown once the deck is exhausted: scoring progress, or a recoverable error.
private struct QuizSubmitStateView: View {
    let isSubmitting: Bool
    let errorMessage: String?
    let onRetry: () -> Void
    let onContinue: () -> Void
    let onBackToDeck: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            if let errorMessage {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(.orange)
                Text("Couldn't save your swipes").font(.appDisplaySM)
                Text(errorMessage)
                    .font(.appBody)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 32)
                Spacer()
                VStack(spacing: 12) {
                    Button(action: onRetry) {
                        Text("TRY AGAIN")
                            .font(.appHeadline.bold())
                            .kerning(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .foregroundStyle(.white)
                            .background(AppColors.accent, in: Capsule())
                    }
                    Button(action: onContinue) {
                        Text("SEE MY PROFILE ANYWAY")
                            .font(.appSubheadlineBold)
                            .kerning(1)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    Button(action: onBackToDeck) {
                        Text("BACK TO SWIPING")
                            .font(.appSubheadlineBold)
                            .kerning(1)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                }
                .padding(.horizontal, 32)
                .padding(.bottom, 32)
            } else {
                ProgressView()
                Text("Scoring your swipes…")
                    .font(.appBody)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            // Self-heal: if we landed here without a submit in flight, start one.
            if !isSubmitting && errorMessage == nil { onRetry() }
        }
    }
}

// MARK: - QuizKeepGoingView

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

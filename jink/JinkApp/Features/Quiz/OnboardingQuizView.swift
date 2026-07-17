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
    @State private var showPreScreen = false

    @ViewBuilder private var quizContent: some View {
        if vm.isLoading {
            ProgressView("Loading quiz…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.isAllDone {
            VStack(spacing: 24) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(AppColors.accent)
                Text("All Done!")
                    .font(.appDisplaySM)
                Text("You've answered all available questions for now. Check back later for more.")
                    .font(.appBody)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 32)
                Button("Done") { isPresented = false }
                    .font(.appHeadline)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
                    .background(AppColors.accent, in: Capsule())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 40)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.questions.isEmpty && !vm.isLoading {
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
        } else if showPreScreen {
            QuizPreScreenView(onStart: {
                withAnimation { showPreScreen = false }
            })
        } else if vm.showKeepGoing {
            QuizKeepGoingView(
                answered: vm.servedCount,
                onKeepGoing: { withAnimation { vm.keepGoing() } },
                onDone: { showResults = true }
            )
        } else if let question = vm.currentQuestion {
            QuizQuestionView(
                vm: vm,
                question: question,
                // Show XP only where XP is actually awarded: a first-ever run.
                // `retake` alone is the wrong signal — the Kit nudge in MapView
                // launches with retake=false for users who already completed.
                showsXP: vm.isFirstTimeUser,
                onNext: {
                    if vm.isLastQuestion {
                        Task {
                            if let userId = appState.currentUser?.id.uuidString {
                                await vm.submit(userId: userId)
                                if vm.isDone { showResults = true }
                            }
                        }
                    } else {
                        vm.advance()
                    }
                }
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
                if vm.isFirstTimeUser { showPreScreen = true }
                prefetchImages(for: vm.allOptionImageURLs)
            }
        }
    }

    /// Warms the cache for every option image in the bank, so later batches
    /// (Keep going) render from cache too.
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

// MARK: - QuizPreScreenView

private struct QuizPreScreenView: View {
    let onStart: () -> Void

    var body: some View {
        VStack(spacing: 32) {
            Spacer()
            
            Image(systemName: "sparkles")
                .font(.system(size: 60))
                .foregroundStyle(AppColors.accent)
            
            VStack(spacing: 16) {
                Text("Finding Your Vibe")
                    .font(.appDisplaySM)
                
                Text("Don't worry about whether you \"like\" the specific example shown—just focus on whether the aesthetic or vibe feels like you.")
                    .font(.appBody)
                    .multilineTextAlignment(.center)
                    .lineSpacing(6)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 32)
            }
            
            Spacer()
            
            Button(action: onStart) {
                Text("GOT IT")
                    .font(.appHeadline.bold())
                    .kerning(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .foregroundStyle(.white)
                    .background(AppColors.accent, in: Capsule())
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 40)
        }
    }
}

// MARK: - QuizKeepGoingView

/// Shown between retake batches. Answers are already saved at this point, so
/// Done just moves to the reveal — nothing is lost by stopping here.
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
                Text("\(answered) answered")
                    .font(.appDisplaySM)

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

// MARK: - QuizQuestionView

private struct QuizQuestionView: View {
    @Bindable var vm: QuizViewModel
    let question: QuizQuestion
    /// XP is only shown when it will actually be awarded — see `OnboardingQuizView`.
    let showsXP: Bool
    let onNext: () -> Void

    @State private var xpBumpScale: CGFloat = 1.0

    // Image questions: 2-col grid. Text-only: single column.
    private var hasImages: Bool { question.options.contains { $0.imageUrl != nil } }
    private var columns: [GridItem] {
        hasImages
            ? [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
            : [GridItem(.flexible())]
    }

    /// Long questions step down so the options still clear the fold.
    private var questionFont: Font {
        question.questionText.count > 48 ? .appTitle3 : .appTitle2
    }

    var body: some View {
        VStack(spacing: 0) {
            progressZone

            // ── Question ──────────────────────────────────────────
            Text(question.questionText)
                .font(questionFont)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 22)
                .id(question.id)
                .transition(.opacity)

            // ── Options ───────────────────────────────────────────
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(Array(question.options.enumerated()), id: \.element.id) { index, option in
                        OptionCard(
                            option: option,
                            label: Self.optionLabel(for: index),
                            isSelected: vm.selectedOptionId == option.id,
                            hasImages: hasImages,
                            onTap: { select(option.id) }
                        )
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
            .scrollBounceBehavior(.basedOnSize)

            bottomBar
        }
    }

    // MARK: Progress zone

    private var progressZone: some View {
        VStack(spacing: 14) {
            HStack(spacing: 0) {
                Text("\(min(vm.currentIndex + 1, vm.questions.count)) OF \(vm.questions.count)")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .kerning(1)

                Spacer()

                if showsXP {
                    HStack(spacing: 5) {
                        Image(systemName: "star.fill")
                            .font(.appCaption2Bold)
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

                Button("Skip") {
                    if vm.isLastQuestion { onNext() } else { vm.skip() }
                }
                .font(.appCaptionBold)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)

            WalkerProgressBar(progress: vm.progress, steps: vm.questions.count)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        // Fixed height so the screen doesn't jump when SUBMIT appears.
        HStack(spacing: 12) {
            if vm.canGoBack {
                Button { vm.goBack() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("Back")
                    }
                    .font(.appSubheadlineBold)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 16)
                    .padding(.horizontal, 4)
                }
            }

            if vm.isLastQuestion {
                Button(action: onNext) {
                    Group {
                        if vm.isSubmitting {
                            ProgressView().tint(.white)
                        } else {
                            Text("SUBMIT")
                                .font(.appHeadline.bold())
                                .kerning(1)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .foregroundStyle(.white)
                    .background(
                        vm.selectedOptionId != nil ? AppColors.accent : Color(.systemGray4),
                        in: Capsule()
                    )
                }
                .disabled(vm.selectedOptionId == nil || vm.isSubmitting)
            } else {
                Spacer()
            }
        }
        .animation(.easeOut(duration: 0.2), value: vm.isLastQuestion)
        .frame(height: 76)
        .padding(.horizontal, 20)
    }

    // MARK: Actions

    private func select(_ optionId: String) {
        vm.selectOption(optionId)
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.7)
        // Brief pause so the selected state registers before moving on.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            withAnimation(.easeInOut(duration: 0.22)) { onNext() }
        }
    }

    private static func optionLabel(for index: Int) -> String {
        String(Character(UnicodeScalar(UInt8(65 + min(index, 25)))))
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
                Capsule()
                    .fill(Color(.systemGray5))
                    .frame(height: trackHeight)

                // Step ticks so position reads without decoding the walker.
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

// MARK: - OptionCard

private struct OptionCard: View {
    let option: QuestionOption
    let label: String
    let isSelected: Bool
    let hasImages: Bool
    let onTap: () -> Void

    private let corner: CGFloat = 14

    var body: some View {
        Button(action: onTap) {
            Group {
                if let imageUrl = option.imageUrl, let url = URL(string: imageUrl) {
                    imageCard(url: url)
                } else {
                    textCard
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: corner))
            .overlay(
                RoundedRectangle(cornerRadius: corner)
                    .stroke(isSelected ? AppColors.accent : Color(.systemGray5), lineWidth: isSelected ? 2 : 1)
            )
            .shadow(color: .black.opacity(isSelected ? 0.10 : 0.04), radius: isSelected ? 8 : 3, y: 2)
            .animation(.easeOut(duration: 0.18), value: isSelected)
        }
        .buttonStyle(OptionPressStyle())
    }

    // Image option: photo fills the card, letter badge overlays the corner.
    private func imageCard(url: URL) -> some View {
        VStack(spacing: 0) {
            // A `.fill` image reports its natural (oversized) width to the layout
            // system, so a wide photo widens the grid column no matter what frame
            // is proposed — .clipped() only masks the draw, it doesn't undo that.
            // Sizing off a Color.clear placeholder instead makes the cell own the
            // geometry; the image rides along in an overlay and is clipped to it.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 150)
                .overlay {
                    CachedAsyncImage(url: url)
                }
                .clipped()
                .overlay(alignment: .topLeading) {
                    LetterBadge(label: label, isSelected: isSelected)
                        .padding(8)
                }

            if let text = option.optionText, !text.isEmpty {
                Text(text)
                    .font(.appCalloutSemi)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(isSelected ? AppColors.accent : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: corner))
    }

    // Text option: badge in a fixed leading column, copy beside it.
    private var textCard: some View {
        HStack(alignment: .center, spacing: 14) {
            LetterBadge(label: label, isSelected: isSelected)

            Text(option.optionText ?? "")
                .font(.appBodySemibold)
                .multilineTextAlignment(.leading)
                .foregroundStyle(isSelected ? AppColors.accent : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 18)
        .clipShape(RoundedRectangle(cornerRadius: corner))
    }
}

// MARK: - LetterBadge

private struct LetterBadge: View {
    let label: String
    let isSelected: Bool

    var body: some View {
        Text(label)
            .font(.appMonospacedCaption(size: 12, weight: .bold))
            .foregroundStyle(isSelected ? .white : .secondary)
            .frame(width: 26, height: 26)
            .background(
                Circle().fill(isSelected ? AppColors.accent : Color(.systemGray6))
            )
            .overlay(
                Circle().stroke(isSelected ? Color.clear : Color(.systemGray4), lineWidth: 1)
            )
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

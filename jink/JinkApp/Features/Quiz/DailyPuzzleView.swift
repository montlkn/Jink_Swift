import SwiftUI
import Auth

/// The day's five questions, one at a time, then the score.
///
/// Photo-first on purpose. The plan's rule is to lead with what is visible and
/// make the term the reward — you can see brick versus cast iron without
/// knowing a style name. The building's *name* is withheld until after the
/// answer, because naming it turns an observation into a trivia lookup.
///
/// The photograph is resolved server-side by `quiz_image_gate` and travels with
/// the question. `buildings_full_merge_scanning` carries no imagery at all
/// (`hero_image_url` is empty on every one of its 35,382 rows), and the runtime
/// provider chain ends in Apple Look Around — a street-level drive-by that is
/// fine for orienting someone standing outside and useless as the subject of a
/// guess. Resolving on device would also hand different players different
/// pictures of the same question, which is the one thing a shared daily cannot
/// do.
struct DailyPuzzleView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var service = DailyQuizService.shared

    @State private var index = 0
    @State private var answers: [DailyQuizAnswer] = []
    @State private var chosenChoice: String? = nil
    @State private var revealed = false
    @State private var finished = false

    /// Choices this question's hint has struck out. Cleared per question.
    @State private var eliminated: Set<String> = []
    /// `qIndex` of every question the player bought a hint on, so the score
    /// can pay those at the reduced rate and the square can be marked.
    @State private var hintedIndices: Set<Int> = []
    @State private var hintBusy = false
    /// Why a hint didn't happen — insufficient XP, or signed out.
    @State private var hintNote: String? = nil
    @State private var economy = XPEconomy.shared

    private var questions: [DailyQuizQuestion] { service.questions }
    private var question: DailyQuizQuestion? {
        index < questions.count ? questions[index] : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "Today's Puzzle",
                context: .sheet,
                rightView: {
                    AnyView(Button("Close") { dismiss() }
                        .font(.appCaptionBold)
                        .foregroundStyle(.secondary))
                }
            )

            if service.isLoading {
                Spacer()
                ProgressView("Loading today's five…")
                Spacer()
            } else if let message = service.errorMessage, questions.isEmpty {
                Spacer()
                VStack(spacing: 12) {
                    Text(message).font(.appBody).foregroundStyle(.secondary)
                    Button("Try again") { Task { await service.loadToday() } }
                        .font(.appHeadline)
                        .foregroundStyle(AppColors.accent)
                }
                Spacer()
            } else if finished || service.hasPlayedToday {
                resultBody
            } else if let question {
                questionBody(question)
            } else {
                Spacer()
                ProgressView()
                Spacer()
            }
        }
        .terminalHeaderScreenChrome()
        .task {
            await service.loadToday()
            resetForCurrentQuestion()
        }
    }

    // MARK: - Question

    @ViewBuilder
    private func questionBody(_ q: DailyQuizQuestion) -> some View {
        ScrollView {
            VStack(spacing: 20) {
                progressRow

                // The gate resolved this URL when the pool was built. Do NOT
                // fall back to BuildingImageProvider here: its chain ends in
                // Apple Look Around, and a client quietly showing a different
                // photograph would break the one promise the daily makes.
                Color.clear
                    .frame(height: 280)
                    .overlay {
                        CachedAsyncImage(url: q.imageUrl.flatMap(URL.init(string:)))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16)
                        .stroke(AppColors.ink.hairline.opacity(0.6), lineWidth: 1))
                    .padding(.horizontal, 20)

                // The name is the reward, not the prompt.
                if revealed {
                    VStack(spacing: 8) {
                        // Lore already names itself in the answer, so repeating
                        // the title above it would just be the same line twice.
                        if q.mode != .lore {
                            Text(q.buildingName)
                                .font(.appTitle4)
                                .multilineTextAlignment(.center)
                        }
                        Text(q.revealedAnswer)
                            .font(.appHeadline)
                            .foregroundStyle(AppColors.accent)
                            .multilineTextAlignment(.center)
                        if let detail = q.revealDetail {
                            Text(detail)
                                .font(.appSubheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .lineSpacing(3)
                        }
                    }
                    .padding(.horizontal, 24)
                    .transition(.opacity)
                }

                Text(q.mode.prompt)
                    .font(.appTitle5)

                choiceControls(q)
            }
            .padding(.vertical, 16)
        }
    }

    private var progressRow: some View {
        HStack(spacing: 6) {
            ForEach(questions.indices, id: \.self) { i in
                Capsule()
                    .fill(i == index ? AppColors.accent
                          : (i < index ? AppColors.accent.opacity(0.35) : Color(.systemGray5)))
                    .frame(width: i == index ? 22 : 8, height: 5)
            }
        }
        .animation(.spring(duration: 0.3), value: index)
    }

    @ViewBuilder
    private func choiceControls(_ q: DailyQuizQuestion) -> some View {
        VStack(spacing: 10) {
            ForEach(q.choices ?? [], id: \.self) { choice in
                let isAnswer = choice.caseInsensitiveCompare(q.choiceAnswer ?? "") == .orderedSame
                let isChosen = choice == chosenChoice
                let isStruck = eliminated.contains(choice)
                Button {
                    if !revealed && !isStruck { chosenChoice = choice }
                } label: {
                    HStack {
                        Text(q.mode == .lore ? choice : choice.capitalized)
                            .font(.appBodySemibold)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .strikethrough(isStruck)
                            .foregroundStyle(isStruck ? Color.secondary : Color.primary)
                        Spacer()
                        if revealed && isAnswer {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(AppColors.accent)
                        } else if revealed && isChosen {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(strokeColor(revealed: revealed, isAnswer: isAnswer, isChosen: isChosen),
                                    lineWidth: (isChosen || (revealed && isAnswer)) ? 2 : 1)
                    )
                }
                .buttonStyle(.plain)
                .opacity(isStruck ? 0.45 : 1)
                .disabled(isStruck && !revealed)
            }
            .padding(.horizontal, 20)

            hintControl(q)

            primaryButton(enabled: chosenChoice != nil) { submitOrAdvance(q) }
        }
    }

    /// The hint. One per question, struck out rather than removed so the
    /// player can see what the XP bought.
    ///
    /// Priced against the question it helps: a hint costs 15 and a hinted
    /// correct answer pays 5 instead of 10, so it never makes the day's XP go
    /// up. What it buys is the STREAK — and that is the only reason anyone
    /// spends on it, which is why the streak is printed right next to it.
    @ViewBuilder
    private func hintControl(_ q: DailyQuizQuestion) -> some View {
        if !revealed {
            VStack(spacing: 6) {
                if let hintNote {
                    Text(hintNote)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                Button { buyHint(q) } label: {
                    HStack(spacing: 6) {
                        if hintBusy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "lightbulb")
                                .font(.appCaptionBold)
                        }
                        Text(hintedIndices.contains(q.qIndex)
                             ? "HINT USED"
                             : "HINT · \(XPEconomy.Sink.quizHint.cost) XP")
                            .font(.appMonospacedCaption(size: 12, weight: .bold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .overlay(Capsule().stroke(Color(.systemGray4), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(hintBusy || hintedIndices.contains(q.qIndex) || (q.choices?.count ?? 0) <= 2)
            }
            .padding(.top, 2)
        }
    }

    /// Charge, then strike one wrong answer.
    ///
    /// The struck choice is picked at random from the wrong ones rather than
    /// "the first wrong option": a deterministic elimination is learnable, and
    /// a learnable hint is a free answer on the second day.
    private func buyHint(_ q: DailyQuizQuestion) {
        guard let choices = q.choices, let answer = q.choiceAnswer else { return }
        let wrong = choices.filter {
            !eliminated.contains($0) && $0.caseInsensitiveCompare(answer) != .orderedSame
        }
        guard let victim = wrong.randomElement() else { return }

        hintBusy = true
        hintNote = nil
        Task { @MainActor in
            defer { hintBusy = false }
            let outcome = await economy.spend(
                .quizHint,
                userId: appState.currentUser?.id.uuidString,
                context: "\(DailyQuizService.dayKey()):q\(q.qIndex)"
            )
            switch outcome {
            case .needsAccount:
                hintNote = "Hints cost XP, and XP needs an account."
                return
            case .short(let by):
                hintNote = "\(by) XP short. A new building scan is 50."
                return
            case .free, .paid:
                break
            }
            withAnimation(.easeOut(duration: 0.2)) {
                _ = eliminated.insert(victim)
                hintedIndices.insert(q.qIndex)
                // A struck-out choice the player had already selected must not
                // stay selected — they would lock in an answer the app has
                // just told them is wrong.
                if chosenChoice == victim { chosenChoice = nil }
            }
        }
    }

    private func strokeColor(revealed: Bool, isAnswer: Bool, isChosen: Bool) -> Color {
        if revealed && isAnswer { return AppColors.accent }
        if revealed && isChosen { return .red }
        if isChosen { return AppColors.accent }
        return Color(.systemGray5)
    }

    private func primaryButton(enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(revealed ? (index == questions.count - 1 ? "SEE SCORE" : "NEXT") : "LOCK IT IN")
                .font(.appHeadline.bold())
                .kerning(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .foregroundStyle(.white)
                .background(enabled ? AppColors.accent : Color(.systemGray4), in: Capsule())
        }
        .disabled(!enabled)
        .padding(.horizontal, 24)
        .padding(.top, 6)
    }

    // MARK: - Result

    private var resultBody: some View {
        let shown = service.result()
            ?? DailyQuizResult(day: DailyQuizService.dayKey(), answers: answers)
        return VStack(spacing: 22) {
            Spacer()
            Text(shown.answers.sorted { $0.qIndex < $1.qIndex }
                    .map(\.shareSquare).joined(separator: " "))
                .font(.system(size: 30))
            Text("\(shown.correct) of \(shown.total)")
                .font(.appDisplaySM)
            // Always shown, including at one day. The streak is the thing a
            // hint is bought to protect, so it cannot be a number that only
            // appears once it is already worth something.
            Text(service.streak <= 1 ? "Day 1" : "\(service.streak) days running")
                .font(.appSubheadlineBold)
                .foregroundStyle(AppColors.accent)
            Text("Everyone got the same five today.")
                .font(.appSubheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
            ShareLink(item: shown.shareText) {
                Text("SHARE")
                    .font(.appHeadline.bold())
                    .kerning(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .foregroundStyle(.white)
                    .background(AppColors.accent, in: Capsule())
            }
            .padding(.horizontal, 24)
            Button("Done") { dismiss() }
                .font(.appSubheadlineBold)
                .foregroundStyle(.secondary)
                .padding(.bottom, 28)
        }
    }

    // MARK: - Flow

    private func submitOrAdvance(_ q: DailyQuizQuestion) {
        if !revealed {
            withAnimation { revealed = true }
            answers.append(score(q))
            return
        }
        if index == questions.count - 1 {
            let result = DailyQuizResult(day: DailyQuizService.dayKey(), answers: answers)
            Task { await service.save(result, userId: appState.currentUser?.id.uuidString) }
            withAnimation { finished = true }
        } else {
            index += 1
            resetForCurrentQuestion()
        }
    }

    private func score(_ q: DailyQuizQuestion) -> DailyQuizAnswer {
        let guess = chosenChoice ?? ""
        return DailyQuizAnswer(
            qIndex: q.qIndex,
            guess: guess,
            correct: DailyQuizScoring.isCorrect(guess: guess, answer: q.choiceAnswer ?? ""),
            bin: q.bin,
            buildingName: q.buildingName,
            latitude: q.latitude,
            longitude: q.longitude,
            answerText: q.revealedAnswer,
            prompt: q.mode.prompt,
            hinted: hintedIndices.contains(q.qIndex)
        )
    }

    private func resetForCurrentQuestion() {
        revealed = false
        chosenChoice = nil
        // Per-question state. `hintedIndices` deliberately survives — it is
        // the record the score is paid from.
        eliminated = []
        hintNote = nil
    }
}

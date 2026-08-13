import SwiftUI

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
    @State private var service = DailyQuizService.shared

    @State private var index = 0
    @State private var answers: [DailyQuizAnswer] = []
    @State private var yearGuess: Double = 1900
    @State private var chosenChoice: String? = nil
    @State private var revealed = false
    @State private var finished = false

    private var questions: [DailyQuizQuestion] { service.questions }
    private var question: DailyQuizQuestion? {
        index < questions.count ? questions[index] : nil
    }

    /// The guessable span. Upper bound comes off the clock so it cannot rot,
    /// lower bound is the oldest structure the dataset actually holds.
    private let earliestYear = 1650.0
    private var latestYear: Double {
        Double(Calendar.current.component(.year, from: Date()))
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
                    Text(q.buildingName)
                        .font(.appTitle4)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .transition(.opacity)
                }

                Text(q.mode.prompt)
                    .font(.appTitle5)

                if q.mode == .year {
                    yearControls(q)
                } else {
                    choiceControls(q)
                }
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
    private func yearControls(_ q: DailyQuizQuestion) -> some View {
        VStack(spacing: 14) {
            ArcYearDial(
                year: $yearGuess,
                minYear: earliestYear,
                maxYear: latestYear,
                answerYear: revealed ? q.yearAnswer : nil
            )

            if revealed, let answer = q.yearAnswer {
                let off = abs(Int(yearGuess) - answer)
                VStack(spacing: 4) {
                    Text("Built \(String(answer))")
                        .font(.appHeadline)
                        .foregroundStyle(AppColors.accent)
                    Text(off == 0 ? "Exactly right."
                         : "\(off) year\(off == 1 ? "" : "s") off.")
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                }
                .transition(.opacity)
            }

            primaryButton(enabled: true) { submitOrAdvance(q) }
        }
    }

    @ViewBuilder
    private func choiceControls(_ q: DailyQuizQuestion) -> some View {
        VStack(spacing: 10) {
            ForEach(q.choices ?? [], id: \.self) { choice in
                let isAnswer = choice.caseInsensitiveCompare(q.choiceAnswer ?? "") == .orderedSame
                let isChosen = choice == chosenChoice
                Button {
                    if !revealed { chosenChoice = choice }
                } label: {
                    HStack {
                        Text(choice.capitalized)
                            .font(.appBodySemibold)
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
            }
            .padding(.horizontal, 20)

            primaryButton(enabled: chosenChoice != nil) { submitOrAdvance(q) }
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
        let shown = service.result() ?? DailyQuizResult(
            day: DailyQuizService.dayKey(),
            answers: answers,
            total: answers.reduce(0) { $0 + $1.points },
            maxTotal: questions.count * DailyQuizScoring.maxPointsPerQuestion
        )
        return VStack(spacing: 22) {
            Spacer()
            Text(shown.answers.sorted { $0.qIndex < $1.qIndex }
                    .map(\.shareSquare).joined(separator: " "))
                .font(.system(size: 30))
            Text("\(shown.total) of \(shown.maxTotal)")
                .font(.appDisplaySM)
            if service.streak > 1 {
                Text("\(service.streak) days running")
                    .font(.appSubheadline)
                    .foregroundStyle(.secondary)
            }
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
            let result = DailyQuizResult(
                day: DailyQuizService.dayKey(),
                answers: answers,
                total: answers.reduce(0) { $0 + $1.points },
                maxTotal: questions.count * DailyQuizScoring.maxPointsPerQuestion
            )
            service.save(result)
            withAnimation { finished = true }
        } else {
            index += 1
            resetForCurrentQuestion()
        }
    }

    private func score(_ q: DailyQuizQuestion) -> DailyQuizAnswer {
        switch q.mode {
        case .year:
            let guess = Int(yearGuess)
            return DailyQuizAnswer(
                qIndex: q.qIndex, yearGuess: guess, choiceGuess: nil,
                points: DailyQuizScoring.yearPoints(guess: guess, answer: q.yearAnswer ?? guess)
            )
        case .material, .style:
            let guess = chosenChoice ?? ""
            return DailyQuizAnswer(
                qIndex: q.qIndex, yearGuess: nil, choiceGuess: guess,
                points: DailyQuizScoring.choicePoints(guess: guess, answer: q.choiceAnswer ?? "")
            )
        }
    }

    private func resetForCurrentQuestion() {
        revealed = false
        chosenChoice = nil
        // Start the dial at the middle of the city's actual building stock
        // rather than the middle of the slider — the median year built is 1892,
        // so a centred 1830s default would bias every first nudge upward.
        yearGuess = 1892
    }
}

import Foundation
import Supabase

// MARK: - QuizResponse record

private struct QuizResponseRow: Encodable {
    let userId: String
    let questionId: String
    let selectedOptionId: String
    let responseTimeMs: Int
    let responseTimestamp: String

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case questionId = "question_id"
        case selectedOptionId = "selected_option_id"
        case responseTimeMs = "response_time_ms"
        case responseTimestamp = "response_timestamp"
    }
}

// MARK: - QuizViewModel

@Observable
final class QuizViewModel {
    var questions: [QuizQuestion] = []
    var currentIndex: Int = 0
    var selectedOptionId: String? = nil
    var responses: [(questionId: String, optionId: String, timeMs: Int)] = []
    var isLoading = false
    var isSubmitting = false
    var isDone = false
    var isAllDone = false
    var isFirstTimeUser = false
    var errorMessage: String? = nil
    var isFirstQuizSubmission = false
    /// Set after a batch submits on a retake, so the view can offer Done / Keep going
    /// instead of jumping straight to the profile reveal.
    var showKeepGoing = false

    private var questionStartTime: Date = Date()
    /// True when this run re-answers questions the user has already seen.
    private var isRetake = false
    /// Question IDs served in earlier batches of this session, so Keep going draws fresh ones.
    private var servedQuestionIds: Set<String> = []
    private var allQuestions: [QuizQuestion] = []
    /// Guards against a double `submit()` double-awarding XP.
    private var hasAwardedXP = false

    /// Questions per batch. The first run and each retake batch both use this.
    private static let batchSize = 6

    var currentQuestion: QuizQuestion? { questions[safe: currentIndex] }
    /// Answered-based so the bar can actually reach 1.0 on the last question.
    var progress: Double {
        guard !questions.isEmpty else { return 0 }
        return Double(answeredCount) / Double(questions.count)
    }
    /// Number of questions answered in the current batch (skips don't count).
    var answeredCount: Int {
        questions.reduce(into: 0) { count, q in
            if responses.contains(where: { $0.questionId == q.id }) { count += 1 }
        }
    }
    /// XP the pill should promise — always equal to what `submit()` actually awards.
    var earnedXP: Int {
        guard !questions.isEmpty else { return 0 }
        return Int(Double(ProgressService.quizCompletionXP) * Double(answeredCount) / Double(questions.count))
    }
    var isLastQuestion: Bool { currentIndex == questions.count - 1 }
    var canGoBack: Bool { currentIndex > 0 }

    func fetchQuestions(userId: String, retake: Bool = false) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let fetched: [QuizQuestion] = try await SupabaseService.shared.client
                .from("quiz_questions")
                .select("id, question_text, image_url, question_order, question_options(id, option_text, image_url, aesthetic_scores)")
                .order("question_order", ascending: true)
                .execute()
                .value

            struct ResponseRow: Decodable {
                let questionId: String
                enum CodingKeys: String, CodingKey { case questionId = "question_id" }
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    if let intId = try? c.decode(Int.self, forKey: .questionId) {
                        questionId = String(intId)
                    } else {
                        questionId = try c.decode(String.self, forKey: .questionId)
                    }
                }
            }
            let pastResponses: [ResponseRow] = try await SupabaseService.shared.client
                .from("quiz_responses")
                .select("question_id")
                .eq("user_id", value: userId)
                .execute()
                .value

            let answeredIds = Set(pastResponses.map(\.questionId))
            isFirstTimeUser = answeredIds.isEmpty
            isRetake = retake
            allQuestions = fetched
            servedQuestionIds = []

            // A retake re-answers questions the user has already seen, so it draws
            // from the whole bank; a first run only offers unanswered ones.
            let pool = retake ? fetched : fetched.filter { !answeredIds.contains($0.id) }
            let batch = Self.sampleBatch(from: pool)

            if batch.isEmpty {
                isAllDone = true
                questions = []
            } else {
                isAllDone = false
                loadBatch(batch)
            }
            questionStartTime = Date()
        } catch {
            errorMessage = error.userMessage
            print("[QuizViewModel] Fetch error: \(error)")
        }
    }

    /// Picks a batch weighted toward image questions, with one text question up
    /// front so a run never opens on a wall of photos. Shared by the first run
    /// and every retake batch.
    private static func sampleBatch(from pool: [QuizQuestion]) -> [QuizQuestion] {
        guard !pool.isEmpty else { return [] }
        var textQuestions = pool.filter { q in !q.options.contains(where: { $0.imageUrl != nil }) }.shuffled()
        var imageQuestions = pool.filter { q in q.options.contains(where: { $0.imageUrl != nil }) }.shuffled()

        var selected: [QuizQuestion] = []
        if let textQ = textQuestions.popLast() { selected.append(textQ) }
        while selected.count < batchSize, let imgQ = imageQuestions.popLast() { selected.append(imgQ) }
        while selected.count < batchSize, let textQ = textQuestions.popLast() { selected.append(textQ) }
        return selected.shuffled()
    }

    private func loadBatch(_ batch: [QuizQuestion]) {
        questions = batch
        servedQuestionIds.formUnion(batch.map(\.id))
        currentIndex = 0
        responses = []
        selectedOptionId = nil
        showKeepGoing = false
        questionStartTime = Date()
    }

    /// Retake only: serve another batch drawn from questions not yet seen this session.
    func keepGoing() {
        let pool = allQuestions.filter { !servedQuestionIds.contains($0.id) }
        let batch = Self.sampleBatch(from: pool)
        if batch.isEmpty {
            isAllDone = true
            showKeepGoing = false
        } else {
            loadBatch(batch)
        }
    }

    /// True when more unseen questions remain to offer.
    var hasMoreQuestions: Bool {
        allQuestions.contains { !servedQuestionIds.contains($0.id) }
    }

    /// Questions served across all batches this session — what the Keep going screen reports.
    var servedCount: Int { servedQuestionIds.count }

    /// Every option image in the bank, for cache warming across batches.
    var allOptionImageURLs: [URL] {
        allQuestions.flatMap(\.options).compactMap(\.imageUrl).compactMap(URL.init(string:))
    }

    func selectOption(_ optionId: String) {
        selectedOptionId = optionId
    }

    /// Records an answer, keeping the original response time if the user came back
    /// and changed their mind — revisit time isn't decision time.
    private func recordAnswer(question: QuizQuestion, optionId: String) {
        let timeMs = Int(Date().timeIntervalSince(questionStartTime) * 1000)
        if let idx = responses.firstIndex(where: { $0.questionId == question.id }) {
            responses[idx] = (questionId: question.id, optionId: optionId, timeMs: responses[idx].timeMs)
        } else {
            responses.append((questionId: question.id, optionId: optionId, timeMs: timeMs))
        }
    }

    func advance() {
        guard let question = currentQuestion, let optionId = selectedOptionId else { return }
        recordAnswer(question: question, optionId: optionId)
        if currentIndex < questions.count - 1 {
            currentIndex += 1
            selectedOptionId = nil
            questionStartTime = Date()
        }
    }

    func skip() {
        if currentIndex < questions.count - 1 {
            currentIndex += 1
            selectedOptionId = nil
            questionStartTime = Date()
        }
    }

    func goBack() {
        guard canGoBack else { return }
        currentIndex -= 1
        // Restore previous selection if any
        let prevQuestion = questions[currentIndex]
        selectedOptionId = responses.first(where: { $0.questionId == prevQuestion.id })?.optionId
        questionStartTime = Date()
    }

    func submit(userId: String) async {
        // A queued auto-advance can race the SUBMIT button; without this the
        // second call re-runs the award path.
        guard !isSubmitting else { return }

        // Record the last answer
        if let question = currentQuestion, let optionId = selectedOptionId {
            recordAnswer(question: question, optionId: optionId)
        }

        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        do {
            // Detect first-time submission before upserting
            let existingCount = (try? await SupabaseService.shared.client
                .from("quiz_responses")
                .select("user_id", head: true, count: .exact)
                .eq("user_id", value: userId)
                .execute()
                .count) ?? 0
            isFirstQuizSubmission = (existingCount == 0)

            let now = ISO8601DateFormatter().string(from: Date())
            let rows = responses.map { r in
                QuizResponseRow(
                    userId: userId,
                    questionId: r.questionId,
                    selectedOptionId: r.optionId,
                    responseTimeMs: r.timeMs,
                    responseTimestamp: now
                )
            }
            try await SupabaseService.shared.client
                .from("quiz_responses")
                .upsert(rows, onConflict: "user_id,question_id")
                .execute()

            // Call RPC to calculate aesthetic profile — retry up to 2 times on failure
            var rpcError: Error?
            for attempt in 1...3 {
                do {
                    try await SupabaseService.shared.client
                        .rpc("calculate_aesthetic_profile", params: ["p_user_id": AnyJSON.string(userId)])
                        .execute()
                    rpcError = nil
                    break
                } catch {
                    rpcError = error
                    print("[QuizViewModel] calculate_aesthetic_profile attempt \(attempt) failed: \(error)")
                    if attempt < 3 {
                        try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
                    }
                }
            }
            if let rpcError {
                // Responses saved — profile will recalculate on next scan/load. Don't block completion.
                print("[QuizViewModel] Profile RPC failed after 3 attempts: \(rpcError). Proceeding.")
            }

            // First completion only — retakes and Keep going batches award nothing.
            // `hasAwardedXP` covers re-entry within this session; ProgressService
            // re-checks `xp_transactions` so a reinstall can't re-award either.
            if isFirstQuizSubmission && !hasAwardedXP {
                hasAwardedXP = true
                await ProgressService.shared.awardQuizCompletionXP(userId: userId)
            }

            PostHogService.shared.capture("quiz_completed", properties: ["first_time": isFirstQuizSubmission])

            // On a retake, offer another batch instead of going straight to the
            // reveal. The first run finishes as it always has.
            if isRetake && hasMoreQuestions {
                showKeepGoing = true
            } else {
                isDone = true
            }
        } catch {
            errorMessage = error.userMessage
            print("[QuizViewModel] Submit error: \(error)")
        }
    }

}

// MARK: - Safe subscript

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

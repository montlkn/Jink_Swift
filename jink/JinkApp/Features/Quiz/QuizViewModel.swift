import Foundation
import Supabase

// MARK: - Deck models

enum SwipeDirection: String, Codable {
    case right, left, skip
}

/// One image card in a round. Wraps a single question_option.
/// Carries display fields and the option id only — the scoring vector for an
/// option stays server-side, and the swipe is scored from `selected_option_id`.
struct SwipeCard: Identifiable {
    let optionId: String
    let questionId: String
    let imageUrl: String
    let isJoke: Bool
    var id: String { optionId }
}

/// A themed round: a question shown once above its images (swipe round), or a
/// forced-choice question with no images (choice round).
struct DeckRound: Identifiable {
    let question: QuizQuestion
    let imageCards: [SwipeCard]
    var id: String { question.id }
    var isChoice: Bool { imageCards.isEmpty }
}

// MARK: - QuizResponse record

private struct QuizResponseRow: Encodable {
    let userId: String
    let questionId: String
    let selectedOptionId: String
    let responseTimeMs: Int
    let responseTimestamp: String
    let swipe: String

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case questionId = "question_id"
        case selectedOptionId = "selected_option_id"
        case responseTimeMs = "response_time_ms"
        case responseTimestamp = "response_timestamp"
        case swipe
    }
}

// MARK: - QuizViewModel

@Observable
final class QuizViewModel {
    struct Response {
        let questionId: String
        let optionId: String
        let timeMs: Int
        let swipe: SwipeDirection
    }

    // MARK: Saved progress
    //
    // A deck in progress survives the app being closed. It used to live only
    // in memory, so backgrounding long enough to be killed (or just closing
    // the app) threw away every swipe and started a fresh, reshuffled deck.
    private struct SavedDeck: Codable {
        struct SavedResponse: Codable {
            let questionId: String, optionId: String, timeMs: Int, swipe: SwipeDirection
        }
        let rounds: [[String]]        // per round: [questionId, optionId...]
        let roundIndex: Int
        let cardIndex: Int
        let responses: [SavedResponse]
    }
    private static let savedKey = "quiz_deck_in_progress_v1"

    /// A started, unfinished deck is waiting. RootView reopens the quiz on
    /// launch when this is true.
    static var hasSavedProgress: Bool {
        guard let data = UserDefaults.standard.data(forKey: savedKey),
              let saved = try? JSONDecoder().decode(SavedDeck.self, from: data) else { return false }
        return !saved.responses.isEmpty && saved.roundIndex < saved.rounds.count
    }

    private func saveProgress() {
        guard !rounds.isEmpty, !isRetake else { return }
        let saved = SavedDeck(
            rounds: rounds.map { [$0.question.id] + $0.imageCards.map(\.optionId) },
            roundIndex: roundIndex,
            cardIndex: cardIndex,
            responses: responses.map { .init(questionId: $0.questionId, optionId: $0.optionId, timeMs: $0.timeMs, swipe: $0.swipe) }
        )
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: Self.savedKey)
        }
    }

    static func clearSavedProgress() {
        UserDefaults.standard.removeObject(forKey: savedKey)
    }

    /// Rebuild the saved deck in its saved order. Nil if the questions have
    /// changed underneath it (a card removed, a question deleted); a partial
    /// restore would score answers against the wrong deck.
    private func restoreSavedDeck(from questions: [QuizQuestion]) -> Bool {
        guard let data = UserDefaults.standard.data(forKey: Self.savedKey),
              let saved = try? JSONDecoder().decode(SavedDeck.self, from: data),
              saved.roundIndex < saved.rounds.count else { return false }
        let byId = Dictionary(uniqueKeysWithValues: questions.map { ($0.id, $0) })
        var rebuilt: [DeckRound] = []
        for entry in saved.rounds {
            guard let qid = entry.first, let q = byId[qid] else { Self.clearSavedProgress(); return false }
            let opts = Dictionary(uniqueKeysWithValues: q.options.map { ($0.id, $0) })
            var cards: [SwipeCard] = []
            for oid in entry.dropFirst() {
                guard let o = opts[oid], let img = o.imageUrl, !img.isEmpty else { Self.clearSavedProgress(); return false }
                cards.append(SwipeCard(optionId: o.id, questionId: q.id, imageUrl: img, isJoke: o.isJoke))
            }
            rebuilt.append(DeckRound(question: q, imageCards: cards))
        }
        rounds = rebuilt
        rebuilt.forEach { servedQuestionIds.insert($0.question.id) }
        roundIndex = saved.roundIndex
        cardIndex = min(saved.cardIndex, max(0, (rounds[safe: roundIndex]?.imageCards.count ?? 1) - 1))
        responses = saved.responses.map { Response(questionId: $0.questionId, optionId: $0.optionId, timeMs: $0.timeMs, swipe: $0.swipe) }
        showKeepGoing = false
        cardStartTime = Date()
        return true
    }

    var rounds: [DeckRound] = []
    var roundIndex: Int = 0
    var cardIndex: Int = 0
    var responses: [Response] = []
    var isLoading = false
    var isSubmitting = false
    var isDone = false
    var isAllDone = false
    var isFirstTimeUser = false
    var errorMessage: String? = nil
    var isFirstQuizSubmission = false
    var showKeepGoing = false
    /// Set when a submit attempt failed. Drives the retry screen so the deck
    /// never dead-ends on a blank view.
    var submitFailed = false

    private var cardStartTime: Date = Date()
    private var isRetake = false
    /// Questions (rounds) served in earlier decks this session, so Keep going draws fresh ones.
    private var servedQuestionIds: Set<String> = []
    private var allQuestions: [QuizQuestion] = []
    private var sessionAnswered = 0
    private var hasAwardedXP = false

    /// Aim for roughly this many swipes worth of rounds per deck.
    private static let targetSwipes = 20
    /// The user may bail out once they've given us a usable seed.
    private static let minBeforeStop = 12
    /// Rounds where the two forced-choice cards splice in.
    private static let choiceSlots = [2, 4]

    // MARK: Derived state

    var currentRound: DeckRound? { rounds[safe: roundIndex] }
    var isChoiceRound: Bool { currentRound?.isChoice ?? false }
    var currentCard: SwipeCard? {
        guard let r = currentRound, !r.isChoice else { return nil }
        return r.imageCards[safe: cardIndex]
    }
    /// The next card in the same round, for the peek behind the top card.
    var nextCardInRound: SwipeCard? {
        guard let r = currentRound, !r.isChoice else { return nil }
        return r.imageCards[safe: cardIndex + 1]
    }
    var isFinished: Bool { roundIndex >= rounds.count }

    var roundNumber: Int { min(roundIndex + 1, rounds.count) }
    var roundCount: Int { rounds.count }
    var cardsInRound: Int { currentRound?.imageCards.count ?? 0 }
    var cardPositionInRound: Int { cardIndex }

    /// Fine-grained: whole rounds done + progress within the current round.
    var progress: Double {
        guard !rounds.isEmpty else { return 0 }
        let per = 1.0 / Double(rounds.count)
        let within = cardsInRound > 0 ? Double(cardIndex) / Double(cardsInRound) * per : 0
        return min(1, Double(roundIndex) * per + within)
    }
    var answeredCount: Int { responses.filter { $0.swipe != .skip }.count }
    var canStopEarly: Bool { (sessionAnswered + answeredCount) >= Self.minBeforeStop }

    /// XP the pill promises — proportional to answered / total cards this deck.
    var earnedXP: Int {
        let totalCards = rounds.reduce(0) { $0 + max($1.imageCards.count, $1.isChoice ? 1 : 0) }
        guard totalCards > 0 else { return 0 }
        return Int(Double(ProgressService.quizCompletionXP) * Double(min(answeredCount, totalCards)) / Double(totalCards))
    }

    var allOptionImageURLs: [URL] {
        allQuestions.flatMap(\.options).compactMap(\.imageUrl).compactMap(URL.init(string:))
    }

    // MARK: Fetch + deck build

    /// `userId` is optional so a guest can play. Without one there is no
    /// response history to read, which is exactly the first-time-user case.
    func fetchQuestions(userId: String?, retake: Bool = false) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let fetched: [QuizQuestion] = try await SupabaseService.shared.client
                .from("quiz_questions")
                .select("id, question_text, image_url, question_order, question_options(id, option_text, image_url, is_joke)")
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
            var pastResponses: [ResponseRow] = []
            if let userId {
                pastResponses = try await SupabaseService.shared.client
                    .from("quiz_responses")
                    .select("question_id")
                    .eq("user_id", value: userId)
                    .execute()
                    .value
            }

            isFirstTimeUser = pastResponses.isEmpty
            isRetake = retake
            servedQuestionIds = []
            sessionAnswered = 0
            allQuestions = fetched

            if !retake, restoreSavedDeck(from: fetched) {
                isAllDone = false
                return
            }
            let built = Self.buildRounds(questions: fetched, served: servedQuestionIds)
            if built.isEmpty {
                isAllDone = true
                rounds = []
            } else {
                isAllDone = false
                loadRounds(built)
            }
        } catch {
            errorMessage = error.userMessage
            print("[QuizViewModel] Fetch error: \(error)")
        }
    }

    /// Builds shuffled themed rounds until ~targetSwipes cards are covered, then
    /// splices the two forced-choice questions in at fixed slots.
    /// Cut: Q16. Choice: Q17/Q18. Everything else with images becomes a round.
    private static func buildRounds(questions: [QuizQuestion], served: Set<String>) -> [DeckRound] {
        func cards(for q: QuizQuestion) -> [SwipeCard] {
            q.options.compactMap { opt in
                guard let img = opt.imageUrl, !img.isEmpty else { return nil }
                return SwipeCard(
                    optionId: opt.id,
                    questionId: q.id,
                    imageUrl: img,
                    isJoke: opt.isJoke
                )
            }
        }

        let imageQs = questions
            .filter { ![16, 17, 18].contains($0.questionOrder) }
            .filter { !served.contains($0.id) }
            .filter { !cards(for: $0).isEmpty }
            .shuffled()

        var imageRounds: [DeckRound] = []
        var swipeCount = 0
        for q in imageQs {
            let c = cards(for: q)
            imageRounds.append(DeckRound(question: q, imageCards: c))
            swipeCount += c.count
            if swipeCount >= targetSwipes { break }
        }
        if imageRounds.isEmpty { return [] }

        // A round containing a joke card, pulled toward the front for early levity.
        if let jokeRoundIdx = imageRounds.firstIndex(where: { $0.imageCards.contains { $0.isJoke } }), jokeRoundIdx > 1 {
            let r = imageRounds.remove(at: jokeRoundIdx)
            imageRounds.insert(r, at: min(1, imageRounds.count))
        }

        var out = imageRounds
        let choiceQs = questions
            .filter { [17, 18].contains($0.questionOrder) && !served.contains($0.id) }
            .filter { $0.options.contains { ($0.imageUrl ?? "").isEmpty } }
        for (choice, slot) in zip(choiceQs, choiceSlots) {
            out.insert(DeckRound(question: choice, imageCards: []), at: min(slot, out.count))
        }
        return out
    }

    private func loadRounds(_ items: [DeckRound]) {
        rounds = items
        items.forEach { servedQuestionIds.insert($0.question.id) }
        roundIndex = 0
        cardIndex = 0
        responses = []
        showKeepGoing = false
        cardStartTime = Date()
        saveProgress()
    }

    /// Retake only: serve another deck of unseen rounds.
    func keepGoing() {
        let built = Self.buildRounds(questions: allQuestions, served: servedQuestionIds)
        if built.isEmpty {
            isAllDone = true
            showKeepGoing = false
        } else {
            loadRounds(built)
        }
    }

    var hasMoreRounds: Bool {
        allQuestions
            .filter { ![16, 17, 18].contains($0.questionOrder) }
            .contains { q in
                !servedQuestionIds.contains(q.id) && q.options.contains { !($0.imageUrl ?? "").isEmpty }
            }
    }
    var servedCount: Int { sessionAnswered + answeredCount }

    // MARK: Recording

    private func record(questionId: String, optionId: String, swipe: SwipeDirection) {
        let timeMs = Int(Date().timeIntervalSince(cardStartTime) * 1000)
        if let idx = responses.firstIndex(where: { $0.optionId == optionId }) {
            responses[idx] = Response(questionId: questionId, optionId: optionId, timeMs: responses[idx].timeMs, swipe: swipe)
        } else {
            responses.append(Response(questionId: questionId, optionId: optionId, timeMs: timeMs, swipe: swipe))
        }
        saveProgress()
    }

    func swipeCard(_ direction: SwipeDirection) {
        guard let card = currentCard else { return }
        if direction != .skip {
            record(questionId: card.questionId, optionId: card.optionId, swipe: direction)
        }
        cardIndex += 1
        if cardIndex >= cardsInRound { nextRound() } else { cardStartTime = Date(); saveProgress() }
    }

    func chooseOption(_ optionId: String) {
        guard let r = currentRound, r.isChoice else { return }
        record(questionId: r.question.id, optionId: optionId, swipe: .right)
        nextRound()
    }

    func skipCurrent() {
        if isChoiceRound { nextRound(); return }
        cardIndex += 1
        if cardIndex >= cardsInRound { nextRound() } else { cardStartTime = Date(); saveProgress() }
    }

    private func nextRound() {
        roundIndex += 1
        cardIndex = 0
        cardStartTime = Date()
        saveProgress()
    }

    // MARK: Submit

    func submit(userId: String) async {
        guard !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        submitFailed = false
        defer { isSubmitting = false }

        do {
            let existingCount = (try? await SupabaseService.shared.client
                .from("quiz_responses")
                .select("user_id", head: true, count: .exact)
                .eq("user_id", value: userId)
                .execute()
                .count) ?? 0
            isFirstQuizSubmission = (existingCount == 0)

            let now = ISO8601DateFormatter().string(from: Date())
            // One row per OPTION, not per question: a themed round produces several
            // swipes that all share a question_id, so the conflict target must be the
            // option. Dedupe defensively so a batch can never carry the same option twice.
            var seen = Set<String>()
            let rows = responses.compactMap { r -> QuizResponseRow? in
                guard seen.insert(r.optionId).inserted else { return nil }
                return QuizResponseRow(
                    userId: userId,
                    questionId: r.questionId,
                    selectedOptionId: r.optionId,
                    responseTimeMs: r.timeMs,
                    responseTimestamp: now,
                    swipe: r.swipe.rawValue
                )
            }
            if !rows.isEmpty {
                try await saveResponses(rows, userId: userId)
            }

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
                print("[QuizViewModel] Profile RPC failed after 3 attempts: \(rpcError). Proceeding.")
            }

            if isFirstQuizSubmission && !hasAwardedXP {
                hasAwardedXP = true
                await ProgressService.shared.awardQuizCompletionXP(userId: userId)
            }

            PostHogService.shared.capture("quiz_completed", properties: ["first_time": isFirstQuizSubmission])
            // Saved on the account now; nothing left to resume.
            Self.clearSavedProgress()

            sessionAnswered += answeredCount
            if isRetake && hasMoreRounds {
                showKeepGoing = true
            } else {
                isDone = true
            }
        } catch {
            errorMessage = error.userMessage
            submitFailed = true
            print("[QuizViewModel] Submit error: \(error)")
        }
    }

    /// Writes the swipe rows. Primary path is an upsert keyed on the option.
    /// If the DB still carries the legacy one-row-per-question unique constraint
    /// (or is missing the option-level one), the upsert fails; fall back to a
    /// delete-then-insert for exactly the options in this batch so the user is
    /// not blocked on a migration they have not run yet.
    private func saveResponses(_ rows: [QuizResponseRow], userId: String) async throws {
        do {
            try await SupabaseService.shared.client
                .from("quiz_responses")
                .upsert(rows, onConflict: "user_id,selected_option_id")
                .execute()
        } catch {
            print("[QuizViewModel] Option-keyed upsert failed (\(error)); falling back to delete+insert")
            let optionIds = rows.map(\.selectedOptionId)
            _ = try? await SupabaseService.shared.client
                .from("quiz_responses")
                .delete()
                .eq("user_id", value: userId)
                .in("selected_option_id", values: optionIds)
                .execute()
            try await SupabaseService.shared.client
                .from("quiz_responses")
                .insert(rows)
                .execute()
        }
    }

    /// Escape hatch from the failure screen: go to results with whatever profile
    /// already exists rather than trapping the user in the deck.
    func continueWithoutSaving() {
        submitFailed = false
        errorMessage = nil
        isDone = true
    }

    /// Lets the user swipe again after a failed submit instead of staring at a
    /// finished deck with nothing left to interact with.
    func resumeDeck() {
        submitFailed = false
        errorMessage = nil
        if roundIndex >= rounds.count && !rounds.isEmpty {
            roundIndex = max(0, rounds.count - 1)
            cardIndex = max(0, (currentRound?.imageCards.count ?? 1) - 1)
            cardStartTime = Date()
        }
    }
}

// MARK: - Safe subscript

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

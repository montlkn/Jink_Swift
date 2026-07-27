import Foundation
import Supabase

// MARK: - Deck models

enum SwipeDirection: String {
    case right, left, skip
}

/// One image card in the swipe deck. Wraps a single question_option — scoring
/// and deck-building key off the option, not its parent question.
struct SwipeCard: Identifiable {
    let optionId: String
    let questionId: String
    let imageUrl: String
    let caption: String?
    let vector: [String: Double]
    let primaryArchetype: String
    let isJoke: Bool
    var id: String { optionId }
}

/// The deck is mostly swipe cards with the two forced-choice cards spliced in.
enum DeckItem: Identifiable {
    case swipe(SwipeCard)
    case choice(QuizQuestion)

    var id: String {
        switch self {
        case .swipe(let c): return "s-\(c.optionId)"
        case .choice(let q): return "c-\(q.id)"
        }
    }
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

    var deck: [DeckItem] = []
    var currentIndex: Int = 0
    var responses: [Response] = []
    var isLoading = false
    var isSubmitting = false
    var isDone = false
    var isAllDone = false
    var isFirstTimeUser = false
    var errorMessage: String? = nil
    var isFirstQuizSubmission = false
    /// Set after a deck finishes on a retake, so the view can offer Done / Keep going
    /// instead of jumping straight to the profile reveal.
    var showKeepGoing = false

    private var cardStartTime: Date = Date()
    private var isRetake = false
    /// Cards served in earlier decks this session, so Keep going draws fresh ones.
    private var servedCardIds: Set<String> = []
    private var allImageCards: [SwipeCard] = []
    private var choiceQuestions: [QuizQuestion] = []
    private var hasAwardedXP = false

    /// Image cards per deck. Round-robin over 9 archetypes lands ~2–3 each.
    private static let deckSize = 24
    /// The user may bail out once they've given us a usable seed.
    private static let minBeforeStop = 12
    /// Where the two forced-choice cards splice into a fresh deck.
    private static let choiceSlots = [8, 16]

    var currentItem: DeckItem? { deck[safe: currentIndex] }

    var progress: Double {
        guard !deck.isEmpty else { return 0 }
        return Double(min(currentIndex, deck.count)) / Double(deck.count)
    }
    /// Cards the user has actually responded to (right/left/pick). Skips don't count.
    var answeredCount: Int {
        responses.filter { $0.swipe != .skip }.count
    }
    var canStopEarly: Bool { answeredCount >= Self.minBeforeStop }
    var isLastCard: Bool { currentIndex >= deck.count - 1 }

    /// XP the pill should promise — proportional to answered / deck, matching submit().
    var earnedXP: Int {
        guard !deck.isEmpty else { return 0 }
        return Int(Double(ProgressService.quizCompletionXP) * Double(min(answeredCount, deck.count)) / Double(deck.count))
    }

    /// Every image URL in the bank, for cache warming across decks.
    var allOptionImageURLs: [URL] {
        allImageCards.compactMap { URL(string: $0.imageUrl) }
    }

    // MARK: Fetch + deck build

    func fetchQuestions(userId: String, retake: Bool = false) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let fetched: [QuizQuestion] = try await SupabaseService.shared.client
                .from("quiz_questions")
                .select("id, question_text, image_url, question_order, question_options(id, option_text, image_url, aesthetic_scores, is_joke)")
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

            isFirstTimeUser = pastResponses.isEmpty
            isRetake = retake
            servedCardIds = []

            // Flatten every image-bearing option into a standalone card.
            allImageCards = fetched.flatMap { q in
                q.options.compactMap { opt -> SwipeCard? in
                    guard let img = opt.imageUrl, !img.isEmpty,
                          let primary = opt.primaryArchetype else { return nil }
                    return SwipeCard(
                        optionId: opt.id,
                        questionId: q.id,
                        imageUrl: img,
                        caption: opt.optionText,
                        vector: opt.aestheticScores,
                        primaryArchetype: primary,
                        isJoke: opt.isJoke
                    )
                }
            }

            // The two forced-choice cards: the reworded text questions (order 17/18).
            // Q16 is cut; the hidden container (999) holds only image cards.
            choiceQuestions = fetched
                .filter { [17, 18].contains($0.questionOrder) }
                .filter { $0.options.contains { ($0.imageUrl ?? "").isEmpty } }

            let deck = Self.buildDeck(
                imageCards: allImageCards,
                choices: choiceQuestions,
                servedIds: servedCardIds
            )
            if deck.isEmpty {
                isAllDone = true
                self.deck = []
            } else {
                isAllDone = false
                loadDeck(deck)
            }
        } catch {
            errorMessage = error.userMessage
            print("[QuizViewModel] Fetch error: \(error)")
        }
    }

    /// Builds a balanced deck: round-robin over archetypes for evenness, a joke
    /// card guaranteed in the first five, choice cards spliced at fixed slots.
    private static func buildDeck(imageCards: [SwipeCard], choices: [QuizQuestion], servedIds: Set<String>) -> [DeckItem] {
        let pool = imageCards.filter { !servedIds.contains($0.optionId) }
        guard !pool.isEmpty else { return [] }

        // Group by primary archetype, cards shuffled within each bucket.
        var byArch: [String: [SwipeCard]] = [:]
        for card in pool.shuffled() { byArch[card.primaryArchetype, default: []].append(card) }

        // Round-robin: take one card per archetype per pass (archetype order
        // reshuffled each pass) until we hit the target or run dry. This yields
        // 2–3 per archetype without clustering same-archetype cards together.
        var picked: [SwipeCard] = []
        while picked.count < deckSize {
            let archs = byArch.keys.filter { !(byArch[$0]?.isEmpty ?? true) }.shuffled()
            if archs.isEmpty { break }
            for arch in archs where picked.count < deckSize {
                if let card = byArch[arch]?.popLast() { picked.append(card) }
            }
        }

        // Guarantee a joke card in the first five.
        if let jokeIdx = picked.firstIndex(where: { $0.isJoke }), jokeIdx >= 5 {
            let target = Int.random(in: 0..<5)
            picked.swapAt(jokeIdx, target)
        }

        var items: [DeckItem] = picked.map { .swipe($0) }

        // Splice the choice cards in at their slots (first deck only — there are
        // just two, and they're consumed once served).
        let freshChoices = choices.filter { !servedIds.contains("c-\($0.id)") }
        for (choice, slot) in zip(freshChoices, choiceSlots) {
            let idx = min(slot, items.count)
            items.insert(.choice(choice), at: idx)
        }
        return items
    }

    private func loadDeck(_ items: [DeckItem]) {
        deck = items
        for item in items {
            switch item {
            case .swipe(let c): servedCardIds.insert(c.optionId)
            case .choice(let q): servedCardIds.insert("c-\(q.id)")
            }
        }
        currentIndex = 0
        responses = []
        showKeepGoing = false
        cardStartTime = Date()
    }

    /// Retake only: serve another deck from cards not yet seen this session.
    func keepGoing() {
        let items = Self.buildDeck(imageCards: allImageCards, choices: choiceQuestions, servedIds: servedCardIds)
        if items.isEmpty {
            isAllDone = true
            showKeepGoing = false
        } else {
            loadDeck(items)
        }
    }

    var hasMoreCards: Bool {
        allImageCards.contains { !servedCardIds.contains($0.optionId) }
    }
    var servedCount: Int { servedCardIds.filter { !$0.hasPrefix("c-") }.count }

    // MARK: Recording

    private func record(questionId: String, optionId: String, swipe: SwipeDirection) {
        let timeMs = Int(Date().timeIntervalSince(cardStartTime) * 1000)
        if let idx = responses.firstIndex(where: { $0.optionId == optionId }) {
            responses[idx] = Response(questionId: questionId, optionId: optionId, timeMs: responses[idx].timeMs, swipe: swipe)
        } else {
            responses.append(Response(questionId: questionId, optionId: optionId, timeMs: timeMs, swipe: swipe))
        }
    }

    /// Swipe a card. Records direction (skip stores nothing) and advances.
    func swipeCard(_ direction: SwipeDirection) {
        guard case .swipe(let card)? = currentItem else { return }
        if direction != .skip {
            record(questionId: card.questionId, optionId: card.optionId, swipe: direction)
        }
        advance()
    }

    /// Pick an option on a forced-choice card. Always a positive (right) signal.
    func chooseOption(_ optionId: String) {
        guard case .choice(let q)? = currentItem else { return }
        record(questionId: q.id, optionId: optionId, swipe: .right)
        advance()
    }

    /// Skip whatever the current item is.
    func skipCurrent() { advance() }

    private func advance() {
        if currentIndex < deck.count { currentIndex += 1 }
        cardStartTime = Date()
    }

    // MARK: Submit

    func submit(userId: String) async {
        guard !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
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
            let rows = responses.map { r in
                QuizResponseRow(
                    userId: userId,
                    questionId: r.questionId,
                    selectedOptionId: r.optionId,
                    responseTimeMs: r.timeMs,
                    responseTimestamp: now,
                    swipe: r.swipe.rawValue
                )
            }
            if !rows.isEmpty {
                try await SupabaseService.shared.client
                    .from("quiz_responses")
                    .upsert(rows, onConflict: "user_id,question_id")
                    .execute()
            }

            // Recalculate the aesthetic profile — retry up to 2 times on failure.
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

            if isRetake && hasMoreCards {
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

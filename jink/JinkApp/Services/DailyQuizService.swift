import Foundation
import Supabase

/// Fetches the day's puzzle and remembers what the player scored on it.
///
/// The puzzle is a pure function of the date server-side, so there is nothing
/// to store remotely and no per-user generation: everyone opening the app today
/// gets the same five buildings. That is the property that makes a score worth
/// posting — an infinite random quiz has no shared reference and never travels.
///
/// Reads go through `buildingsClient`, which is anon by architecture, so a guest
/// can play without an account. That is deliberate: guessing is the front door,
/// and putting a signup in front of it would rebuild the wall this whole phase
/// exists to remove.
@Observable
final class DailyQuizService {
    static let shared = DailyQuizService()

    private let defaults = UserDefaults.standard
    private let resultPrefix = "daily_quiz_result_"

    private(set) var questions: [DailyQuizQuestion] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String? = nil

    private init() {}

    /// The day key. Local calendar on purpose — "today's puzzle" should mean
    /// the user's today, not UTC's.
    static func dayKey(for date: Date = Date()) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    // MARK: - Fetch

    @discardableResult
    func loadToday(size: Int = 5) async -> [DailyQuizQuestion] {
        let day = Self.dayKey()
        if !questions.isEmpty { return questions }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let response = try await SupabaseService.shared.buildingsClient
                .rpc("daily_quiz", params: ["p_date": AnyJSON.string(day),
                                            "p_size": AnyJSON.integer(size)])
                .execute()
            let rows = try JSONDecoder().decode([DailyQuizQuestion].self, from: response.data)
            questions = rows.sorted { $0.qIndex < $1.qIndex }
            return questions
        } catch {
            print("[DailyQuizService] load failed: \(error)")
            errorMessage = "Couldn't load today's puzzle."
            return []
        }
    }

    // MARK: - Result

    func result(for day: String = DailyQuizService.dayKey()) -> DailyQuizResult? {
        guard let data = defaults.data(forKey: resultPrefix + day) else { return nil }
        return try? JSONDecoder().decode(DailyQuizResult.self, from: data)
    }

    var hasPlayedToday: Bool { result() != nil }

    /// Store the finished day, bank the XP, and queue the misses for the ping.
    ///
    /// Written once — a puzzle everyone shares only means something if it
    /// cannot be replayed for a better number, and the XP must not be
    /// farmable by reopening the sheet.
    func save(_ result: DailyQuizResult, userId: String?) async {
        guard self.result(for: result.day) == nil else { return }
        guard let data = try? JSONEncoder().encode(result) else { return }
        defaults.set(data, forKey: resultPrefix + result.day)

        // A wrong answer is a debt the player created themselves. Queue the
        // building so walking past it later can settle it — the one
        // self-triggering offer the plan allows, precisely because it is a
        // callback rather than a cold suggestion.
        QuizMissStore.shared.record(result.answers.filter { !$0.correct })

        PostHogService.shared.capture("daily_quiz_completed", properties: [
            "day": result.day,
            "correct": result.correct,
            "total": result.total,
            "xp": result.xpEarned
        ])

        // Guests keep the squares and the streak but not the XP: there is no
        // profile to bank it against. That is the honest version of the
        // signup prompt rather than a promise the app cannot keep.
        guard let userId, result.xpEarned > 0 else { return }
        await ProgressService.shared.awardXP(
            userId: userId,
            amount: result.xpEarned,
            reason: "daily_quiz"
        )
    }

    /// XP a guest has run up but cannot bank yet. Drives the signup ask.
    var unbankedXP: Int {
        var total = 0
        var date = Date()
        for _ in 0..<30 {
            if let r = result(for: Self.dayKey(for: date)) { total += r.xpEarned }
            guard let prev = Calendar.current.date(byAdding: .day, value: -1, to: date) else { break }
            date = prev
        }
        return total
    }

    /// Consecutive days played, counting back from today. Cheap because it
    /// stops at the first gap rather than scanning storage.
    var streak: Int {
        var n = 0
        var date = Date()
        // Today not yet played is not a broken streak — yesterday still counts.
        if result(for: Self.dayKey(for: date)) == nil {
            date = Calendar.current.date(byAdding: .day, value: -1, to: date) ?? date
        }
        while result(for: Self.dayKey(for: date)) != nil {
            n += 1
            guard let prev = Calendar.current.date(byAdding: .day, value: -1, to: date) else { break }
            date = prev
        }
        return n
    }
}

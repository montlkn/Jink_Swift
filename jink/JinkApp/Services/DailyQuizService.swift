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

    /// Store the finished day. Written once — a puzzle everyone shares only
    /// means something if it cannot be replayed for a better number.
    func save(_ result: DailyQuizResult) {
        guard self.result(for: result.day) == nil else { return }
        guard let data = try? JSONEncoder().encode(result) else { return }
        defaults.set(data, forKey: resultPrefix + result.day)
        PostHogService.shared.capture("daily_quiz_completed", properties: [
            "day": result.day,
            "score": result.total,
            "max": result.maxTotal
        ])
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

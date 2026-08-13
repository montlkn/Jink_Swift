import Foundation

/// One question in the day's puzzle, as returned by the `daily_quiz` RPC on
/// BUILDINGS. The answer travels with the question because scoring is local:
/// there is no cheating incentive worth a round trip in a game whose whole
/// point is that everyone already has the same five buildings.
struct DailyQuizQuestion: Codable, Identifiable, Equatable {
    enum Mode: String, Codable {
        /// Guess the year. Scored on proximity — no multiple choice and no
        /// distractor curation needed, which is why it is the spine of the day.
        case year
        /// Guess the primary material from four options.
        case material
        /// Guess the architectural style from four options.
        case style

        var prompt: String {
            switch self {
            case .year:     return "When did it go up?"
            case .material: return "What's it made of?"
            case .style:    return "What style is this?"
            }
        }
    }

    let qIndex: Int
    let mode: Mode
    let bin: String
    let buildingName: String
    let latitude: Double?
    let longitude: Double?
    let yearAnswer: Int?
    /// The answer for every multiple-choice mode. Generic on purpose: a fourth
    /// axis should be a deck and a slot in SQL, not another nullable field here
    /// and another branch in the view.
    let choiceAnswer: String?
    let choices: [String]?
    /// Resolved server-side by `quiz_image_gate`, never on device. The daily is
    /// the same five buildings for everyone, so the *picture* has to be the same
    /// too — re-running a provider chain per client would show different people
    /// different photographs of the same question.
    let imageUrl: String?

    var id: Int { qIndex }

    enum CodingKeys: String, CodingKey {
        case qIndex = "q_index"
        case mode
        case bin
        case buildingName = "building_name"
        case latitude
        case longitude
        case yearAnswer = "year_answer"
        case choiceAnswer = "choice_answer"
        case choices
        case imageUrl = "image_url"
    }
}

/// What the player did on one question, and what it was worth.
struct DailyQuizAnswer: Codable, Equatable {
    let qIndex: Int
    /// The year guessed, or the option chosen. One is always nil.
    let yearGuess: Int?
    let choiceGuess: String?
    let points: Int

    /// Wordle-style square for the share card. The whole point of a shared
    /// daily is that the result is postable without spoiling the answer.
    var shareSquare: String {
        switch points {
        case DailyQuizScoring.maxPointsPerQuestion: return "🟩"
        case 1...: return "🟨"
        default: return "⬜️"
        }
    }
}

enum DailyQuizScoring {
    static let maxPointsPerQuestion = 100

    /// Within two years is a bullseye — nobody dates a façade to the exact
    /// year, and demanding it would make the flagship mode feel arbitrary.
    /// After that it decays 3 points a year, so a 1920s guess on an 1890s
    /// building still scores something and a century out scores nothing.
    static func yearPoints(guess: Int, answer: Int) -> Int {
        let off = abs(guess - answer)
        if off <= 2 { return maxPointsPerQuestion }
        return max(0, maxPointsPerQuestion - (off - 2) * 3)
    }

    static func choicePoints(guess: String, answer: String) -> Int {
        guess.caseInsensitiveCompare(answer) == .orderedSame ? maxPointsPerQuestion : 0
    }
}

/// A finished day. Persisted locally so the card can show the result and the
/// puzzle cannot be replayed for a better score.
struct DailyQuizResult: Codable, Equatable {
    let day: String          // ISO yyyy-MM-dd, the same key the RPC is asked for
    let answers: [DailyQuizAnswer]
    let total: Int
    let maxTotal: Int

    var shareText: String {
        let squares = answers.sorted { $0.qIndex < $1.qIndex }.map(\.shareSquare).joined()
        return "Jink \(day)\n\(squares) \(total)/\(maxTotal)"
    }
}

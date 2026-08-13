import Foundation

/// One question in the day's puzzle, as returned by the `daily_quiz` RPC on
/// BUILDINGS. The answer travels with the question because scoring is local:
/// there is no cheating incentive worth a round trip in a game whose whole
/// point is that everyone already has the same five buildings.
struct DailyQuizQuestion: Codable, Identifiable, Equatable {
    enum Mode: String, Codable {
        case year
        case material
        case style
        /// Which of these four things happened at this place. Sourced from
        /// `lore_events` on MAIN rather than the buildings table, so it arrives
        /// via its own RPC and is merged in as the last question.
        case lore

        var prompt: String {
            switch self {
            case .year:     return "When did it go up?"
            case .material: return "What's it made of?"
            case .style:    return "What style is this?"
            case .lore:     return "What happened here?"
            }
        }
    }

    let qIndex: Int
    let mode: Mode
    let bin: String
    let buildingName: String
    let latitude: Double?
    let longitude: Double?
    /// Kept for the ping and for display; the graded answer is `choiceAnswer`.
    let yearAnswer: Int?
    /// The answer for every mode — year included, now that a year is picked
    /// from four options rather than dialled in. One interaction model for the
    /// whole day is faster to play and makes one square mean one thing.
    let choiceAnswer: String?
    let choices: [String]?
    /// Resolved server-side by `quiz_image_gate`, never on device. The daily is
    /// the same five buildings for everyone, so the *picture* has to be the same
    /// too — re-running a provider chain per client would show different people
    /// different photographs of the same question.
    let imageUrl: String?
    /// Lore only: the summary, held back until after the guess.
    var detail: String? = nil

    var id: Int { qIndex }

    /// How the answer reads once revealed. Years stay bare; the rest are
    /// vocabulary the player is meant to walk away with, so they get capitals.
    var revealedAnswer: String {
        guard let a = choiceAnswer else { return "" }
        switch mode {
        case .year, .lore: return a          // a year, or an already-cased title
        case .material, .style: return a.capitalized
        }
    }

    /// Shown under the answer once revealed. Lore is the one mode where the
    /// payoff is the story, not the label.
    var revealDetail: String? { mode == .lore ? detail : nil }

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

/// What the player did on one question.
struct DailyQuizAnswer: Codable, Equatable {
    let qIndex: Int
    let guess: String
    let correct: Bool
    /// Kept so a miss can be redeemed in person later — the ping needs to know
    /// which building the player owes a second look, where it is, and what the
    /// right answer was.
    let bin: String
    let buildingName: String
    let latitude: Double?
    let longitude: Double?
    let answerText: String
    let prompt: String

    var shareSquare: String { correct ? "🟩" : "⬜️" }
}

enum DailyQuizScoring {
    /// XP for each correct answer. Small on purpose: the daily is meant to be a
    /// habit, and a habit that pays more than a scan would quietly turn the
    /// game into the fastest way to farm a passport you never left home for.
    static let xpPerCorrect = 10

    static func isCorrect(guess: String, answer: String) -> Bool {
        guess.caseInsensitiveCompare(answer) == .orderedSame
    }
}

/// A finished day. Persisted locally so the card can show the result and the
/// puzzle cannot be replayed for a better score.
struct DailyQuizResult: Codable, Equatable {
    let day: String          // ISO yyyy-MM-dd, the same key the RPC is asked for
    let answers: [DailyQuizAnswer]

    var correct: Int { answers.filter(\.correct).count }
    var total: Int { answers.count }
    var xpEarned: Int { correct * DailyQuizScoring.xpPerCorrect }

    /// Buildings the player got wrong. These are the debts the proximity ping
    /// redeems — a callback to something they did, never a cold offer.
    var missedBins: [String] { answers.filter { !$0.correct }.map(\.bin) }

    var shareText: String {
        let squares = answers.sorted { $0.qIndex < $1.qIndex }.map(\.shareSquare).joined()
        return "Jink \(day)\n\(squares) \(correct)/\(total)"
    }
}

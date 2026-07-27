import Foundation

// MARK: - QuizQuestion

struct QuizQuestion: Decodable, Identifiable {
    let id: String
    let questionText: String
    let imageUrl: String?
    let questionOrder: Int
    let options: [QuestionOption]

    enum CodingKeys: String, CodingKey {
        case id
        case questionText = "question_text"
        case imageUrl = "image_url"
        case questionOrder = "question_order"
        case options = "question_options"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let intId = try? c.decode(Int.self, forKey: .id) {
            id = String(intId)
        } else {
            id = try c.decode(String.self, forKey: .id)
        }
        questionText = try c.decode(String.self, forKey: .questionText)
        imageUrl = try? c.decodeIfPresent(String.self, forKey: .imageUrl)
        questionOrder = try c.decode(Int.self, forKey: .questionOrder)
        options = try c.decode([QuestionOption].self, forKey: .options)
    }
}

// MARK: - QuestionOption

struct QuestionOption: Decodable, Identifiable {
    let id: String
    let optionText: String?
    let imageUrl: String?
    let aestheticScores: [String: Double]
    let isJoke: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case optionText = "option_text"
        case imageUrl = "image_url"
        case aestheticScores = "aesthetic_scores"
        case isJoke = "is_joke"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let intId = try? c.decode(Int.self, forKey: .id) {
            id = String(intId)
        } else {
            id = try c.decode(String.self, forKey: .id)
        }
        optionText = try? c.decodeIfPresent(String.self, forKey: .optionText)
        imageUrl = try? c.decodeIfPresent(String.self, forKey: .imageUrl)
        aestheticScores = (try? c.decode([String: Double].self, forKey: .aestheticScores)) ?? [:]
        isJoke = (try? c.decodeIfPresent(Bool.self, forKey: .isJoke)) ?? false
    }

    /// Dominant archetype, ghost-folded to the 9-archetype model so the deck
    /// builder buckets a card the same way the scoring RPC does.
    var primaryArchetype: String? {
        let folded = aestheticScores.reduce(into: [String: Double]()) { acc, kv in
            let key: String
            switch kv.key {
            case "naturalist": key = "vernacularist"
            case "infrastructuralist": key = "industrialist"
            default: key = kv.key
            }
            acc[key, default: 0] += kv.value
        }
        return folded.max(by: { $0.value < $1.value })?.key
    }
}

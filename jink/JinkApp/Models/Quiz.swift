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

/// Display fields only. The per-option 9-dim `aesthetic_scores` vector is the
/// quiz answer key: it is what `calculate_aesthetic_profile` sums server-side to
/// build the profile. It is deliberately NOT modelled or selected here — a
/// client that holds it can pick the exact swipes that produce any profile it
/// wants, and nothing on this side ever needed it.
struct QuestionOption: Decodable, Identifiable {
    let id: String
    let optionText: String?
    let imageUrl: String?
    let isJoke: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case optionText = "option_text"
        case imageUrl = "image_url"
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
        isJoke = (try? c.decodeIfPresent(Bool.self, forKey: .isJoke)) ?? false
    }
}

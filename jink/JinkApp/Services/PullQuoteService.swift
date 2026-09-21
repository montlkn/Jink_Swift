import Foundation

enum PullQuoteService {
    static func extract(from answer: String) async -> String? {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 40 else { return nil }
        let prompt = """
        From the following architectural lore answer, pull a SINGLE evocative \
        line — verbatim or near-verbatim — that would work as a pull quote on \
        a card. Maximum 120 characters. Prefer concrete imagery, named people, \
        or a striking turn of phrase over generic summary. No quotation marks \
        in your reply. Just the line itself.

        Answer:
        \(String(trimmed.prefix(1500)))
        """
        guard let raw = await KitAIService.generate(
            prompt: prompt, maxTokens: 60, temperature: 0.3
        ) else { return nil }
        let stripChars = CharacterSet(charactersIn: "\"'\u{201C}\u{201D}\u{2018}\u{2019}")
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: stripChars)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 20, cleaned.count <= 200 else { return nil }
        return cleaned
    }

    static func heuristic(from answer: String) -> String? {
        let stripped = answer
            .replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = stripped.split(separator: ".").first else { return nil }
        let sentence = first.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sentence.count >= 20 else { return nil }
        return String(sentence.prefix(140))
    }
}

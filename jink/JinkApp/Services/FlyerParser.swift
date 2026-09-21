import Foundation
import UIKit
import Vision

/// What a flyer photo yields when we read it. Every field is optional on
/// purpose: club flyers are designed to be hard to read, so a partial result is
/// the normal case and a total miss is not a failure. The compose sheet treats
/// this as a pre-fill, never as truth — the user confirms every field.
struct EventDraft: Sendable, Equatable {
    var title: String?
    var startsAt: Date?
    /// Whether `startsAt` carries a real clock time or just a day. A flyer that
    /// names a date but no time would otherwise silently claim midnight.
    var hasTime: Bool = false
    var venue: String?
    var lineup: String?

    var isEmpty: Bool {
        title == nil && startsAt == nil && venue == nil && lineup == nil
    }
}

/// On-device OCR for event flyers. Vision is a system framework — no
/// dependency, no network, no per-call cost — so this runs entirely on the
/// photo already in memory and never leaves the phone.
enum FlyerParser {

    /// One recognised line of flyer text plus where it sat on the page.
    /// Geometry is the whole point: flyer hierarchy is spatial, so the biggest
    /// text near the top is the title far more reliably than any string
    /// heuristic would tell us.
    private struct Line {
        let text: String
        let box: CGRect      // Vision's normalised coords, origin bottom-left
        var height: CGFloat { box.height }
        var top: CGFloat { box.maxY }
    }

    /// Read a flyer. Returns an empty draft rather than throwing — a photo that
    /// isn't a flyer is an ordinary outcome, not an error to report.
    static func parse(image: UIImage) async -> EventDraft {
        guard let cgImage = image.cgImage else { return EventDraft() }

        let lines = await recognizeLines(in: cgImage)
        guard !lines.isEmpty else { return EventDraft() }

        var draft = EventDraft()

        // ── Date ─────────────────────────────────────────────────────────
        // Run this first so the line it consumed can be excluded from the
        // title hunt below.
        let dateHit = detectDate(in: lines)
        draft.startsAt = dateHit?.date
        draft.hasTime = dateHit?.hasTime ?? false

        // ── Venue ────────────────────────────────────────────────────────
        // Only the explicit "@ SOMEWHERE" / "AT SOMEWHERE" form. Anything
        // looser guesses wrong often enough to be worse than an empty field,
        // and the compose sheet's place search is a better second pass.
        draft.venue = detectVenue(in: lines, excluding: dateHit?.lineIndex)

        // ── Title ────────────────────────────────────────────────────────
        var consumed = Set<Int>()
        if let i = dateHit?.lineIndex { consumed.insert(i) }
        draft.title = detectTitle(in: lines, excluding: consumed)

        // ── Lineup ───────────────────────────────────────────────────────
        draft.lineup = detectLineup(in: lines, excluding: consumed, title: draft.title)

        return draft
    }

    // MARK: - OCR

    private static func recognizeLines(in cgImage: CGImage) async -> [Line] {
        await withCheckedContinuation { continuation in
            // Vision is synchronous and CPU-bound; keep it off the main actor
            // so the sheet can animate open while this runs.
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                // OFF, deliberately. Flyers are proper nouns, venue names and
                // DJ handles; language correction rewrites them into dictionary
                // words and quietly destroys exactly the text we came for.
                request.usesLanguageCorrection = false

                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up)
                try? handler.perform([request])

                let observations = request.results ?? []
                let lines: [Line] = observations.compactMap { obs in
                    guard let candidate = obs.topCandidates(1).first else { return nil }
                    let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return nil }
                    return Line(text: text, box: obs.boundingBox)
                }
                continuation.resume(returning: lines)
            }
        }
    }

    // MARK: - Date

    private struct DateHit {
        let date: Date
        let hasTime: Bool
        let lineIndex: Int?
    }

    /// `NSDataDetector` is the same machinery Mail uses for "add to calendar",
    /// so it already handles "SAT SEPT 27", "9.27" and "27/09" without a
    /// hand-written format table.
    private static func detectDate(in lines: [Line]) -> DateHit? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else {
            return nil
        }

        // Per line rather than over the joined blob: a match tells us which
        // line to exclude from the title, and joining invents adjacencies that
        // the flyer's layout never had.
        for (index, line) in lines.enumerated() {
            for variant in [line.text, line.text.lowercased()] {
                let range = NSRange(variant.startIndex..., in: variant)
                guard let match = detector.firstMatch(in: variant, range: range),
                      let date = match.date else { continue }

                let hasTime = containsClockTime(line.text)
                return DateHit(date: rollForwardIfPast(date), hasTime: hasTime, lineIndex: index)
            }
        }

        // Nothing on one line. A date split across two ("SATURDAY" above
        // "SEPT 27") is common enough to be worth one joined retry.
        let joined = lines.map(\.text).joined(separator: " ")
        let range = NSRange(joined.startIndex..., in: joined)
        if let match = detector.firstMatch(in: joined, range: range), let date = match.date {
            return DateHit(date: rollForwardIfPast(date), hasTime: containsClockTime(joined), lineIndex: nil)
        }
        return nil
    }

    /// Flyers almost never print the year, so the detector supplies the current
    /// one — which reads a December flyer for a January party as ten months
    /// ago. Anything meaningfully in the past is therefore next year's.
    private static func rollForwardIfPast(_ date: Date) -> Date {
        let grace: TimeInterval = -36 * 3600
        guard date.timeIntervalSinceNow < grace else { return date }
        return Calendar.current.date(byAdding: .year, value: 1, to: date) ?? date
    }

    private static let clockTimeRegex = try? NSRegularExpression(
        pattern: #"\b\d{1,2}\s*(:\s*\d{2})?\s*(am|pm)\b|\b\d{1,2}:\d{2}\b"#,
        options: .caseInsensitive
    )

    /// Did the text actually name a clock time, or only a day? Without this a
    /// date-only flyer would present itself as starting at midnight.
    private static func containsClockTime(_ text: String) -> Bool {
        guard let regex = clockTimeRegex else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    // MARK: - Venue

    private static func detectVenue(in lines: [Line], excluding dateIndex: Int?) -> String? {
        for (index, line) in lines.enumerated() where index != dateIndex {
            let text = line.text

            if let atRange = text.range(of: "@") {
                let candidate = text[atRange.upperBound...].trimmingCharacters(in: .whitespaces)
                if isPlausibleVenue(candidate) { return candidate }
            }

            // "AT HOUSE OF YES" — but not a line that merely starts with a word
            // like "ATTENTION", hence the explicit space.
            let upper = text.uppercased()
            if upper.hasPrefix("AT ") {
                let candidate = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if isPlausibleVenue(candidate) { return candidate }
            }
        }
        return nil
    }

    private static func isPlausibleVenue(_ s: String) -> Bool {
        let count = s.count
        guard count >= 3, count <= 60 else { return false }
        // A handle like "@someone" is an Instagram credit, not a venue.
        return s.rangeOfCharacter(from: .whitespaces) != nil || !s.allSatisfy { $0.isLowercase }
    }

    // MARK: - Title

    /// The largest text on the flyer, preferring the upper half. Size is the
    /// signal; the top-half tiebreak only separates equals, because plenty of
    /// flyers set the title large but low.
    private static func detectTitle(in lines: [Line], excluding consumed: Set<Int>) -> String? {
        let candidates = lines.enumerated()
            .filter { !consumed.contains($0.offset) }
            .filter { isPlausibleTitle($0.element.text) }

        guard !candidates.isEmpty else { return nil }

        let tallest = candidates.max { a, b in
            if abs(a.element.height - b.element.height) > 0.005 {
                return a.element.height < b.element.height
            }
            return a.element.top < b.element.top
        }
        return tallest?.element.text
    }

    private static func isPlausibleTitle(_ s: String) -> Bool {
        let count = s.count
        guard count >= 3, count <= 80 else { return false }
        // A line that is mostly digits is a price, an age limit or an address.
        let digits = s.filter(\.isNumber).count
        return Double(digits) / Double(count) < 0.5
    }

    // MARK: - Lineup

    /// Artist names, which on a flyer are the comma- or bullet-separated run of
    /// text that isn't the title or the date. This is the softest of the four
    /// reads, so it stays conservative and returns nothing when unsure.
    private static func detectLineup(in lines: [Line], excluding consumed: Set<Int>, title: String?) -> String? {
        let separators = CharacterSet(charactersIn: ",•|/")

        let names = lines.enumerated()
            .filter { !consumed.contains($0.offset) }
            .map(\.element.text)
            .filter { $0 != title }
            .filter { $0.rangeOfCharacter(from: separators) != nil }
            .filter { $0.count >= 5 && $0.count <= 120 }

        guard let best = names.max(by: { $0.count < $1.count }) else { return nil }
        return best
    }
}

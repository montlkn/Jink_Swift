import Foundation

/// User-declared preference for which kinds of lore Kit should lead with.
/// Empty `picks` means no preference — Kit falls back to "most striking fact".
/// Persisted as a jsonb column on `profiles.lore_taste`.
struct LoreTaste: Codable, Sendable, Equatable {
    var picks: [LoreEvent.Category]

    static let empty = LoreTaste(picks: [])

    var isEmpty: Bool { picks.isEmpty }
}

// LoreEvent.Category already conforms to Decodable + RawRepresentable<String>.
// Encodable is synthesized for free via RawValue. Equatable likewise.
extension LoreEvent.Category: Encodable, Equatable {}

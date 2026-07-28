import Foundation

// A single community-contributed fact: a field-level correction/addition that
// lives ALONGSIDE the canonical DB record, never overwriting it. Keyed by
// (entityType, entityId, fieldKey) so any surface that already speaks
// SavedRef.Kind can carry contributions. See CommunityContributionService.
struct CommunityContribution: Identifiable, Decodable, Sendable, Equatable {
    let id: String
    let entityType: String          // SavedRef.Kind.rawValue
    let entityId: String            // clean bin, or lore/place UUID
    let fieldKey: String            // ContributableField.key, or "note"
    let value: String
    let userId: String
    /// Denormalised at write time (username, else "explorer").
    let authorName: String
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case entityType = "entity_type"
        case entityId = "entity_id"
        case fieldKey = "field_key"
        case value
        case userId = "user_id"
        case authorName = "author_name"
        case createdAt = "created_at"
    }

    /// "@handle" for a real username, else a plain "explorer" label.
    var authorLabel: String {
        let n = authorName.trimmingCharacters(in: .whitespaces)
        if n.isEmpty || n == "explorer" { return "explorer" }
        return "@\(n)"
    }
}

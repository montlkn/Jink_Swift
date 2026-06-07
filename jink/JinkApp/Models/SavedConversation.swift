import Foundation

struct SavedConversation: Identifiable, Codable {
    let id: UUID
    let userId: UUID
    let contextTitle: String
    let contextSubtitle: String
    let contextType: String
    /// BIN of the building this conversation is about, when context_type
    /// is "building". Null for legacy rows (saved before Phase 4.3) and
    /// for non-building chats (lore, pin, aesthetic_profile).
    let bin: String?
    /// Single evocative line pulled from the assistant answer at save time
    /// (Phase 4.1). NULL on legacy rows until the backfill task fills them.
    let pullQuote: String?
    /// Reverse-geocoded neighborhood for the building. NULL for non-building
    /// chats and on legacy rows until backfill.
    let neighborhood: String?
    let messages: [[String: String]]
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case userId = "user_id"
        case contextTitle = "context_title"
        case contextSubtitle = "context_subtitle"
        case contextType = "context_type"
        case bin
        case pullQuote = "pull_quote"
        case neighborhood
        case messages
        case createdAt = "created_at"
    }
}

import Foundation

struct SavedConversation: Identifiable, Codable {
    let id: UUID
    let userId: UUID
    let contextTitle: String
    let contextSubtitle: String
    let contextType: String
    let messages: [[String: String]]
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case userId = "user_id"
        case contextTitle = "context_title"
        case contextSubtitle = "context_subtitle"
        case contextType = "context_type"
        case messages
        case createdAt = "created_at"
    }
}

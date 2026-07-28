import Foundation

// A single photo attached to a CommunityContribution (field_key == "photo").
// Many rows can share one contribution_id — one per uploaded image, ordered
// by `position`. See CommunityContributionPhotos migration + service.
struct CommunityContributionPhoto: Identifiable, Decodable, Sendable, Equatable {
    let id: String
    let contributionId: String
    let imageUrl: String
    let position: Int
    let userId: String
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case contributionId = "contribution_id"
        case imageUrl = "image_url"
        case position
        case userId = "user_id"
        case createdAt = "created_at"
    }
}

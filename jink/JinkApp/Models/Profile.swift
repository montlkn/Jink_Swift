import Foundation

struct Profile: Codable, Identifiable {
    let id: String
    let username: String?
    let totalXp: Int
    let level: Int
    let levelTitle: String?
    let levelTier: String?
    let streakCount: Int
    let createdAt: Date?
    // MARK: - Social (added for the follow/privacy design, 2026-09-28).
    // Nil-safe on decode: these columns don't exist on MAIN yet. Once
    // 20260928_social_graph_MAIN_DB.sql is applied every row has an
    // `is_private` (default false), so `isPrivate` reads false, not nil,
    // even before a user has visited a privacy setting.
    let bio: String?
    let avatarUrl: String?
    let isPrivate: Bool

    enum CodingKeys: String, CodingKey {
        case id, username, level, bio
        case totalXp = "total_xp"
        case levelTitle = "level_title"
        case levelTier = "level_tier"
        case streakCount = "daily_streak_count"
        case createdAt = "created_at"
        case avatarUrl = "avatar_url"
        case isPrivate = "is_private"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        username = try c.decodeIfPresent(String.self, forKey: .username)
        totalXp = try c.decodeIfPresent(Int.self, forKey: .totalXp) ?? 0
        level = max(1, try c.decodeIfPresent(Int.self, forKey: .level) ?? 1)
        levelTitle = try c.decodeIfPresent(String.self, forKey: .levelTitle)
        levelTier = try c.decodeIfPresent(String.self, forKey: .levelTier)
        streakCount = try c.decodeIfPresent(Int.self, forKey: .streakCount) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        bio = try c.decodeIfPresent(String.self, forKey: .bio)
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
    }

    init(id: String, username: String?, totalXp: Int, level: Int, levelTitle: String?,
         levelTier: String?, dailyStreakCount: Int, createdAt: Date? = nil,
         bio: String? = nil, avatarUrl: String? = nil, isPrivate: Bool = false) {
        self.id = id
        self.username = username
        self.totalXp = totalXp
        self.level = max(1, level)
        self.levelTitle = levelTitle
        self.levelTier = levelTier
        self.streakCount = dailyStreakCount
        self.createdAt = createdAt
        self.bio = bio
        self.avatarUrl = avatarUrl
        self.isPrivate = isPrivate
    }
}

struct ScannedBuilding: Identifiable, Codable {
    let id: UUID
    let bin: String
    let name: String?
    let address: String?
    let photoUrl: String?
    let scannedAt: Date?
    let style: String?
    /// The pipeline's archetype for this building, carried straight from the
    /// buildings DB. Before this existed the scans list re-derived an archetype
    /// from `style` with a keyword list, which was right 21.7% of the time and
    /// showed "unread" for 45% of the corpus — including every "not determined"
    /// style, where the DB has a perfectly good value.
    let primaryAesthetic: String?
    let yearBuilt: String?
    let architect: String?
    let heroImageUrl: String?
    let latitude: Double?
    let longitude: Double?

    init(bin: String, name: String?, address: String?, photoUrl: String?,
         scannedAt: Date?, style: String?, primaryAesthetic: String? = nil,
         yearBuilt: String?, architect: String?,
         heroImageUrl: String? = nil, latitude: Double? = nil, longitude: Double? = nil) {
        self.id = UUID()
        self.bin = bin
        self.name = name
        self.address = address
        self.photoUrl = photoUrl
        self.scannedAt = scannedAt
        self.style = style
        self.primaryAesthetic = primaryAesthetic
        self.yearBuilt = yearBuilt
        self.architect = architect
        self.heroImageUrl = heroImageUrl
        self.latitude = latitude
        self.longitude = longitude
    }

    var displayName: String {
        if let n = name, !n.isEmpty, n != "0" { return n }
        if let a = address, !a.isEmpty { return a }
        return "Unknown Building"
    }
}


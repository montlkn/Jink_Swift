import Foundation
import CoreLocation

// MARK: - Stamp Definitions

struct StampDefinition: Identifiable {
    let id: String
    let slug: String
    let title: String
    let description: String
    let rarity: StampRarity
    let series: String
}

enum StampRarity: String {
    case common, rare, epic, legendary

    var displayName: String {
        rawValue.capitalized
    }
}

// MARK: - Achievement Definitions

struct AchievementDefinition: Identifiable {
    let id: String
    let title: String
    let description: String
    let xpReward: Int
    let icon: String
    let isMissable: Bool
    let verificationText: String?
    let conditionType: String?
    let conditionValue: [String: String]?  // jsonb decoded as string map

    init(id: String, title: String, description: String, xpReward: Int, icon: String, isMissable: Bool, verificationText: String? = nil, conditionType: String? = nil, conditionValue: [String: String]? = nil) {
        self.id = id; self.title = title; self.description = description; self.xpReward = xpReward
        self.icon = icon; self.isMissable = isMissable; self.verificationText = verificationText
        self.conditionType = conditionType; self.conditionValue = conditionValue
    }

    var requirementText: String {
        guard let type = conditionType else {
            // No condition type — try to infer from slug/title
            return inferredRequirement ?? (description.isEmpty ? title : description)
        }
        let val = conditionValue ?? [:]
        let min = val["min"] ?? ""
        switch type {
        case "scan_count":
            return "Scan \(min) unique buildings"
        case "style_explorer":
            if let style = val["style"] {
                return "Scan \(min) \(style) buildings"
            }
            // Infer style from slug or title
            if let inferred = inferStyleFromId() {
                return "Scan \(min.isEmpty ? "10" : min) \(inferred) buildings"
            }
            return "Scan \(min) buildings of a specific style"
        case "daily_streak":
            return "Maintain a \(min)-day daily streak"
        case "walk_distance":
            return "Walk \(min) km total"
        case "walk_count":
            return "Complete \(min) walks"
        case "walk_duration":
            return "Complete a walk lasting \(min)+ minutes"
        case "unique_boroughs":
            return "Scan buildings in \(min) NYC boroughs"
        case "unique_neighborhoods":
            return "Explore \(min) different neighborhoods"
        case "contribution_count", "building_contributions":
            return "Contribute data for \(min) buildings"
        case "photo_contributions":
            return "Submit \(min) building photos"
        case "early_bird", "dawn_completion":
            if let hour = val["hour"] {
                return "Scan a building before \(hour):00am"
            }
            return "Scan a building in the early morning"
        case "late_completion":
            if let hour = val["hour"] {
                return "Scan a building after \(hour):00pm"
            }
            return "Scan a building late at night"
        case "first_scan":
            return "Scan your first building"
        case "achievement_count":
            return "Unlock \(min) achievements"
        case "stamp_count":
            return "Collect \(min) stamps"
        case "visas_earned":
            return "Earn \(min) visas"
        case "quests_completed":
            return "Complete \(min) quests"
        case "reviews_submitted":
            return "Submit \(min) reviews"
        case "reviews_verified":
            return "Have \(min) of your reviews verified by the community"
        case "review_upvotes":
            return "Get \(min) upvotes on your reviews"
        case "shared_walk_completed":
            return "Complete a shared walk with another user"
        case "successful_referrals":
            return "Refer \(min) friend(s) to Jink"
        case "walks_published":
            return "Publish \(min) walk(s)"
        case "perfect_week":
            return "Scan a building every day for 7 days straight"
        default:
            return inferredRequirement ?? (description.isEmpty ? title : description)
        }
    }

    /// Infer style name from slug/title for style_explorer achievements
    private func inferStyleFromId() -> String? {
        let slug = id.lowercased()
        if slug.contains("art_deco") || slug.contains("deco") { return "Art Deco" }
        if slug.contains("gothic") { return "Gothic Revival" }
        if slug.contains("modern") { return "Modernist" }
        if slug.contains("brutalist") { return "Brutalist" }
        if slug.contains("beaux") { return "Beaux-Arts" }
        if slug.contains("renaissance") { return "Renaissance Revival" }
        if slug.contains("colonial") { return "Colonial" }
        if slug.contains("romanesque") { return "Romanesque" }
        if slug.contains("tudor") { return "Tudor" }
        if slug.contains("victorian") { return "Victorian" }
        if slug.contains("neo_classical") || slug.contains("neoclassical") { return "Neo-Classical" }
        // Try from title
        let titleLower = title.lowercased()
        if titleLower.contains("art deco") { return "Art Deco" }
        if titleLower.contains("gothic") { return "Gothic Revival" }
        if titleLower.contains("modern") { return "Modernist" }
        if titleLower.contains("brutalist") { return "Brutalist" }
        if titleLower.contains("beaux") { return "Beaux-Arts" }
        return nil
    }

    /// Last-resort inferred requirement from slug patterns
    private var inferredRequirement: String? {
        let slug = id.lowercased()
        if slug.contains("first_scan") { return "Scan your first building" }
        if slug.contains("master") || slug.contains("style_explorer") {
            if let style = inferStyleFromId() { return "Scan 10 \(style) buildings" }
        }
        if slug.contains("scan") { return "Scan buildings to earn this achievement" }
        if slug.contains("walk") { return "Complete walks to earn this achievement" }
        if slug.contains("streak") { return "Maintain a scanning streak" }
        if slug.contains("dawn") || slug.contains("early") { return "Scan a building in the early morning" }
        return nil
    }
}


// MARK: - Passport List Definitions

struct PassportListBuilding: Identifiable {
    let id: String
    let bin: String
    let name: String
    let address: String
    let latitude: Double
    let longitude: Double
}

struct PassportListDefinition: Identifiable {
    let id: String
    let name: String
    let tagline: String
    let mood: String
    let buildings: [PassportListBuilding]
}

// MARK: - Tour Definitions

enum CheckpointType: String {
    case building, waypoint, viewpoint
}

struct TourCheckpoint: Identifiable {
    let id: String
    let type: CheckpointType
    let name: String
    let latitude: Double
    let longitude: Double
    let narrative: String
    let funFact: String
    let action: String
    let bin: String?
    let address: String?
}

struct TourDefinition: Identifiable, Hashable {
    static func == (lhs: TourDefinition, rhs: TourDefinition) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    let id: String
    let name: String
    let subtitle: String
    let difficulty: String
    let durationMinutes: Int
    let distanceMiles: Double
    let xpReward: Int
    let badgeId: String
    let badgeName: String
    let checkpoints: [TourCheckpoint]
    let summaryText: String
}

// MARK: - Static Content

enum PassportContent {

    // MARK: Stamps
    static let stampCollection: [StampDefinition] = [
        StampDefinition(
            id: "achievement_first_scan",
            slug: "achievement_first_scan",
            title: "Achievement: First Scan",
            description: "You scanned your very first building. The city is your oyster.",
            rarity: .common,
            series: "achievement"
        ),
        StampDefinition(
            id: "achievement_weekly_warrior",
            slug: "achievement_weekly_warrior",
            title: "Achievement: Weekly Warrior",
            description: "Scanned buildings every day for a full week. Dedication personified.",
            rarity: .legendary,
            series: "achievement"
        ),
        StampDefinition(
            id: "collection_master",
            slug: "collection_master",
            title: "Collection Master",
            description: "Collected every stamp in a complete series. Legendary explorer.",
            rarity: .legendary,
            series: "achievement"
        ),
    ]

    // MARK: Achievements
    static let achievementLedger: [AchievementDefinition] = [
        // Scan milestones
        AchievementDefinition(
            id: "first_scan",
            title: "First Scan",
            description: "Scan your first building",
            xpReward: 25,
            icon: "camera.viewfinder",
            isMissable: false,
            verificationText: "Automatically verified on first scan"
        ),
        AchievementDefinition(
            id: "early_explorer",
            title: "Early Explorer",
            description: "Scan 10 buildings",
            xpReward: 100,
            icon: "binoculars.fill",
            isMissable: false,
            verificationText: "Verified by scan count"
        ),
        AchievementDefinition(
            id: "dedicated_scanner",
            title: "Dedicated Scanner",
            description: "Scan 50 buildings",
            xpReward: 250,
            icon: "building.fill",
            isMissable: false,
            verificationText: "Verified by scan count"
        ),
        AchievementDefinition(
            id: "100_scans",
            title: "Century Scanner",
            description: "Scan 100 unique buildings",
            xpReward: 500,
            icon: "building.2.fill",
            isMissable: false,
            verificationText: "Verified by scan count"
        ),
        AchievementDefinition(
            id: "power_scanner",
            title: "Power Scanner",
            description: "Scan 250 buildings",
            xpReward: 1000,
            icon: "bolt.fill",
            isMissable: false,
            verificationText: "Verified by scan count"
        ),
        AchievementDefinition(
            id: "legend",
            title: "Legend",
            description: "Scan 500 buildings",
            xpReward: 2000,
            icon: "crown.fill",
            isMissable: false,
            verificationText: "Verified by scan count"
        ),
        // Streaks
        AchievementDefinition(
            id: "streak_starter",
            title: "Streak Starter",
            description: "Maintain a 3-day scanning streak",
            xpReward: 100,
            icon: "flame",
            isMissable: false,
            verificationText: "Verified by daily streak"
        ),
        AchievementDefinition(
            id: "weekly_warrior",
            title: "Weekly Warrior",
            description: "Maintain a 7-day scanning streak",
            xpReward: 200,
            icon: "flame.fill",
            isMissable: false,
            verificationText: "Verified by daily streak"
        ),
        AchievementDefinition(
            id: "dedicated_explorer",
            title: "Dedicated Explorer",
            description: "Maintain a 30-day scanning streak",
            xpReward: 1000,
            icon: "calendar.badge.clock",
            isMissable: false,
            verificationText: "Verified by daily streak"
        ),
        AchievementDefinition(
            id: "monthly_master",
            title: "Monthly Master",
            description: "Maintain a 60-day scanning streak",
            xpReward: 2500,
            icon: "medal.fill",
            isMissable: false,
            verificationText: "Verified by daily streak"
        ),
        AchievementDefinition(
            id: "centurion",
            title: "Centurion",
            description: "Maintain a 100-day scanning streak",
            xpReward: 5000,
            icon: "shield.fill",
            isMissable: false,
            verificationText: "Verified by daily streak"
        ),
        // Neighborhoods & geography
        AchievementDefinition(
            id: "neighborhood_explorer",
            title: "Neighborhood Explorer",
            description: "Scan buildings in 5 different neighborhoods",
            xpReward: 300,
            icon: "map.fill",
            isMissable: false,
            verificationText: "Verified by unique neighborhoods"
        ),
        AchievementDefinition(
            id: "borough_master",
            title: "Borough Master",
            description: "Scan buildings in all 5 NYC boroughs",
            xpReward: 500,
            icon: "mappin.and.ellipse",
            isMissable: false,
            verificationText: "Verified by unique boroughs"
        ),
        AchievementDefinition(
            id: "first_visa",
            title: "First Visa",
            description: "Earn your first neighborhood visa",
            xpReward: 100,
            icon: "doc.text.fill",
            isMissable: false,
            verificationText: "Verified by visas earned"
        ),
        // Architectural styles
        AchievementDefinition(
            id: "art_deco_expert",
            title: "Art Deco Expert",
            description: "Scan 10 Art Deco buildings",
            xpReward: 200,
            icon: "diamond.fill",
            isMissable: false,
            verificationText: "Verified by style scans"
        ),
        AchievementDefinition(
            id: "modernist_maven",
            title: "Modernist Maven",
            description: "Scan 10 Modernist buildings",
            xpReward: 200,
            icon: "square.stack.3d.up.fill",
            isMissable: false,
            verificationText: "Verified by style scans"
        ),
        AchievementDefinition(
            id: "gothic_scholar",
            title: "Gothic Scholar",
            description: "Scan 10 Gothic Revival buildings",
            xpReward: 200,
            icon: "archivebox.fill",
            isMissable: false,
            verificationText: "Verified by style scans"
        ),
        AchievementDefinition(
            id: "beaux_arts_buff",
            title: "Beaux-Arts Buff",
            description: "Scan 10 Beaux-Arts buildings",
            xpReward: 200,
            icon: "building.columns.fill",
            isMissable: false,
            verificationText: "Verified by style scans"
        ),
        AchievementDefinition(
            id: "brutalist_believer",
            title: "Brutalist Believer",
            description: "Scan 10 Brutalist buildings",
            xpReward: 200,
            icon: "rectangle.3.group.fill",
            isMissable: false,
            verificationText: "Verified by style scans"
        ),
        // Walks
        AchievementDefinition(
            id: "dedicated_traveler",
            title: "Dedicated Traveler",
            description: "Complete a walk lasting 90+ minutes",
            xpReward: 200,
            icon: "figure.walk",
            isMissable: false,
            verificationText: "Verified by walk duration"
        ),
        AchievementDefinition(
            id: "long_walker",
            title: "Long Walker",
            description: "Complete a walk lasting 120+ minutes",
            xpReward: 300,
            icon: "figure.walk.motion",
            isMissable: false,
            verificationText: "Verified by walk duration"
        ),
        // Time-based
        AchievementDefinition(
            id: "dawn_scanner",
            title: "Dawn Scanner",
            description: "Scan a building before 8am",
            xpReward: 150,
            icon: "sunrise.fill",
            isMissable: true,
            verificationText: "Verified by scan timestamp"
        ),
        AchievementDefinition(
            id: "night_owl",
            title: "Night Owl",
            description: "Scan a building after 10pm",
            xpReward: 150,
            icon: "moon.stars.fill",
            isMissable: true,
            verificationText: "Verified by scan timestamp"
        ),
    ]


    // MARK: Passport Lists
    static let passportLists: [PassportListDefinition] = [
        PassportListDefinition(
            id: "deco_giants",
            name: "Deco Giants",
            tagline: "The gilded peaks of Manhattan",
            mood: "Opulent",
            buildings: [
                PassportListBuilding(id: "chrysler", bin: "1001830", name: "Chrysler Building", address: "405 Lexington Ave", latitude: 40.7516, longitude: -73.9755),
                PassportListBuilding(id: "empire_state", bin: "1001028", name: "Empire State Building", address: "350 Fifth Ave", latitude: 40.7484, longitude: -73.9857),
                PassportListBuilding(id: "rockefeller", bin: "1001830", name: "30 Rockefeller Plaza", address: "30 Rockefeller Plaza", latitude: 40.7587, longitude: -73.9787),
                PassportListBuilding(id: "one_wall_st", bin: "1000484", name: "One Wall Street", address: "1 Wall St", latitude: 40.7071, longitude: -74.0121),
                PassportListBuilding(id: "woolworth", bin: "1001831", name: "Woolworth Building", address: "233 Broadway", latitude: 40.7128, longitude: -74.0080),
            ]
        ),
        PassportListDefinition(
            id: "industrial_poetics",
            name: "Industrial Poetics",
            tagline: "Where iron meets sky",
            mood: "Raw",
            buildings: [
                PassportListBuilding(id: "high_line_1", bin: "1008882", name: "Standard High Line", address: "848 Washington St", latitude: 40.7393, longitude: -74.0084),
                PassportListBuilding(id: "chelsea_market", bin: "1008390", name: "Chelsea Market", address: "75 9th Ave", latitude: 40.7424, longitude: -74.0044),
                PassportListBuilding(id: "domino", bin: "3007685", name: "Domino Sugar Factory", address: "1 S 1st St, Brooklyn", latitude: 40.7140, longitude: -73.9625),
                PassportListBuilding(id: "brooklyn_navy", bin: "3050000", name: "Brooklyn Navy Yard", address: "63 Flushing Ave, Brooklyn", latitude: 40.6982, longitude: -73.9732),
            ]
        ),
        PassportListDefinition(
            id: "brutalist_beacons",
            name: "Brutalist Beacons",
            tagline: "Concrete poetry in motion",
            mood: "Bold",
            buildings: [
                PassportListBuilding(id: "ford_foundation", bin: "1001893", name: "Ford Foundation Building", address: "320 E 43rd St", latitude: 40.7505, longitude: -73.9739),
                PassportListBuilding(id: "bobst", bin: "1009847", name: "Bobst Library NYU", address: "70 Washington Square S", latitude: 40.7294, longitude: -73.9977),
                PassportListBuilding(id: "paul_hall", bin: "1009000", name: "Paul Hall Center", address: "17 Battery Pl", latitude: 40.7032, longitude: -74.0145),
                PassportListBuilding(id: "breuer", bin: "1001640", name: "Whitney Museum (Breuer)", address: "945 Madison Ave", latitude: 40.7729, longitude: -73.9634),
            ]
        ),
        PassportListDefinition(
            id: "seaside_escape",
            name: "Seaside Escape",
            tagline: "Where the city meets the water",
            mood: "Serene",
            buildings: [
                PassportListBuilding(id: "battery_park_1", bin: "1000001", name: "Castle Clinton", address: "Battery Park", latitude: 40.7034, longitude: -74.0170),
                PassportListBuilding(id: "pier17", bin: "1000002", name: "Pier 17", address: "89 South St", latitude: 40.7062, longitude: -74.0030),
                PassportListBuilding(id: "brooklyn_heights", bin: "3000100", name: "Brooklyn Heights Promenade", address: "Columbia Heights, Brooklyn", latitude: 40.6960, longitude: -73.9965),
                PassportListBuilding(id: "governors_island", bin: "5000100", name: "Fort Jay", address: "Governors Island", latitude: 40.6900, longitude: -74.0166),
            ]
        ),
    ]
}

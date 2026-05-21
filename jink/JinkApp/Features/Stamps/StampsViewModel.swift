import Foundation
import Supabase

enum StampTab: String, CaseIterable {
    case all, building, quest, achievement

    var displayName: String {
        switch self {
        case .all: return "All"
        case .building: return "Buildings"
        case .quest: return "Quests"
        case .achievement: return "Achievements"
        }
    }
}

struct UserStamp: Identifiable {
    let id: String
    let stampId: String
    let issuedAt: Date?
    let sourceType: String?
    let bin: String?   // building BIN stored in metadata.bin at award time
}

struct StampWithDefinition: Identifiable {
    let id: String
    let userStamp: UserStamp?
    let definition: StampDefinition?

    var title: String { definition?.title ?? "Stamp" }
    var description: String { definition?.description ?? "" }
    var rarity: StampRarity { definition?.rarity ?? .common }
    var series: String { definition?.series ?? "building" }
    var stampSlug: String { definition?.slug ?? "" }
    var earnedAt: Date? { userStamp?.issuedAt }
    var isUnlocked: Bool { userStamp != nil }
    var bin: String? { userStamp?.bin }
}

@Observable
final class StampsViewModel {
    var stamps: [StampWithDefinition] = []
    var isLoading = false
    var errorMessage: String? = nil
    var selectedTab: StampTab = .all
    private var isLoaded = false

    var filteredStamps: [StampWithDefinition] {
        guard selectedTab != .all else { return stamps }
        return stamps.filter { $0.series == selectedTab.rawValue }
    }

    func load(userId: String, force: Bool = false) async {
        guard !isLoaded || force else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            // Fetch user's stamps — decode flexibly for bigint/UUID columns
            struct RawUserStamp: Decodable {
                let id: FlexId
                let stamp_id: FlexId
                let issued_at: String?
                let source_type: String?
                let metadata: [String: AnyCodable]?

                struct AnyCodable: Decodable {
                    let stringValue: String?
                    init(from decoder: Decoder) throws {
                        let c = try decoder.singleValueContainer()
                        stringValue = try? c.decode(String.self)
                    }
                }
            }
            let response = try await SupabaseService.shared.client
                .from("user_stamps")
                .select("id, stamp_id, issued_at, source_type, metadata")
                .eq("user_id", value: userId)
                .order("issued_at", ascending: false)
                .execute()
            let rawStamps = try JSONDecoder().decode([RawUserStamp].self, from: response.data)

            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let userStamps = rawStamps.map { raw in
                UserStamp(
                    id: raw.id.stringValue,
                    stampId: raw.stamp_id.stringValue,
                    issuedAt: raw.issued_at.flatMap { iso.date(from: $0) },
                    sourceType: raw.source_type,
                    bin: raw.metadata?["bin"]?.stringValue
                )
            }

            // Fetch stamp definitions with full display data from DB
            struct StampDefRow: Decodable {
                let id: FlexId
                let slug: String
                let title: String?
                let description: String?
                let rarity: String?
                let series: String?
            }
            let defsResponse = try await SupabaseService.shared.client
                .from("stamps_def")
                .select("id, slug, title, description, rarity, series")
                .execute()
            let stampDefs = try JSONDecoder().decode([StampDefRow].self, from: defsResponse.data)

            // Build definition map keyed by stamp slug
            let hardcodedMap = Dictionary(
                uniqueKeysWithValues: PassportContent.stampCollection.map { ($0.slug, $0) }
            )

            stamps = stampDefs.map { defRow in
                let hardcoded = hardcodedMap[defRow.slug]
                let rarity: StampRarity = StampRarity(rawValue: defRow.rarity ?? "") ?? hardcoded?.rarity ?? .common
                let def = StampDefinition(
                    id: defRow.id.stringValue,
                    slug: defRow.slug,
                    title: defRow.title ?? hardcoded?.title ?? defRow.slug.replacingOccurrences(of: "_", with: " ").capitalized,
                    description: defRow.description ?? hardcoded?.description ?? "",
                    rarity: rarity,
                    series: defRow.series ?? hardcoded?.series ?? "achievement"
                )
                
                let userStamp = userStamps.first { $0.stampId == defRow.id.stringValue }
                
                return StampWithDefinition(
                    id: defRow.id.stringValue,
                    userStamp: userStamp,
                    definition: def
                )
            }.sorted { a, b in
                let aUnlocked = a.userStamp != nil
                let bUnlocked = b.userStamp != nil
                if aUnlocked != bUnlocked { return aUnlocked }
                return a.title < b.title
            }
            isLoaded = true
        } catch {
            errorMessage = error.localizedDescription
            print("[StampsViewModel] Error: \(error)")
        }
    }

    static func crestType(for slug: String) -> Int {
        if slug.contains("first_scan") { return 0 }
        if slug.contains("scan") || slug.contains("milestone") { return 1 }
        if slug.contains("quest") { return 2 }
        if slug.contains("streak") { return 3 }
        if slug.contains("style") || slug.contains("explorer") { return 4 }
        if slug.contains("collection") || slug.contains("master") { return 5 }
        if slug.contains("walk") { return 6 }
        if slug.contains("dawn") { return 7 }
        return 0
    }

    static func iconName(for slug: String) -> String {
        if slug.contains("first_scan") { return "camera.viewfinder" }
        if slug.contains("scan") { return "camera.circle.fill" }
        if slug.contains("walk") || slug.contains("travel") { return "figure.walk" }
        if slug.contains("streak") { return "flame.fill" }
        if slug.contains("style") || slug.contains("explorer") { return "eye.fill" }
        if slug.contains("collection") || slug.contains("master") { return "crown.fill" }
        if slug.contains("quest") { return "flag.fill" }
        if slug.contains("dawn") || slug.contains("sunrise") { return "sunrise.fill" }
        if slug.contains("milestone") { return "star.fill" }
        if slug.contains("building") { return "building.columns.fill" }
        if slug.contains("deco") || slug.contains("art") { return "paintpalette.fill" }
        if slug.contains("modern") { return "building.2.fill" }
        if slug.contains("brutalist") { return "square.stack.3d.up.fill" }
        return "mappin.circle.fill"
    }

    static func requirementText(for slug: String, description: String) -> String {
        switch slug {
        case "explorer": return "Scan your first building"
        case "curious": return "Scan 10 unique buildings"
        case "dedicated": return "Scan 50 unique buildings"
        case "power_user": return "Scan 100 unique buildings"
        case "power_scanner": return "Scan 250 unique buildings"
        case "legend": return "Scan 500 unique buildings"
        case "centurion": return "Scan 100 unique buildings"
        case "consistent": return "Scan every day for 3 days in a row"
        case "weekly_warrior": return "Maintain a 7-day scanning streak"
        case "dedicated_explorer": return "Maintain a 14-day scanning streak"
        case "monthly_master": return "Maintain a 30-day scanning streak"
        case "creator": return "Contribute data or photos for buildings"
        case "data_validator": return "Validate building data submitted by other users"
        case "early_bird": return "Scan a building before 7:00 AM"
        default:
            // Style master slugs: art_deco_master, gothic_master, etc.
            if slug.contains("art_deco") { return "Scan 10 Art Deco style buildings to master this architectural movement" }
            if slug.contains("gothic") { return "Scan 10 Gothic Revival buildings to claim this stamp" }
            if slug.contains("modern") { return "Scan 10 Modernist buildings to claim this stamp" }
            if slug.contains("brutalist") { return "Scan 10 Brutalist buildings to claim this stamp" }
            if slug.contains("beaux") { return "Scan 10 Beaux-Arts buildings to claim this stamp" }
            if slug.contains("renaissance") { return "Scan 10 Renaissance Revival buildings to claim this stamp" }
            if slug.contains("colonial") { return "Scan 10 Colonial style buildings to claim this stamp" }
            if slug.contains("romanesque") { return "Scan 10 Romanesque buildings to claim this stamp" }
            if slug.contains("neo_classical") || slug.contains("neoclassical") { return "Scan 10 Neo-Classical buildings to claim this stamp" }
            if slug.contains("tudor") { return "Scan 10 Tudor style buildings to claim this stamp" }
            if slug.contains("victorian") { return "Scan 10 Victorian buildings to claim this stamp" }
            // Generic style master fallback
            if slug.contains("master") {
                let styleName = slug.replacingOccurrences(of: "_master", with: "")
                    .replacingOccurrences(of: "_", with: " ").capitalized
                return "Scan 10 \(styleName) style buildings"
            }
            if slug.contains("walk") { return "Complete a jink to claim this stamp" }
            if slug.contains("quest") { return "Complete a quest to claim this stamp" }
            if slug.contains("streak") { return "Maintain a daily scanning streak" }
            return description.isEmpty ? "Explore the city to claim this stamp" : description
        }
    }

    static func rarityIndex(for rarity: StampRarity) -> Int {
        switch rarity {
        case .common: return 0
        case .rare: return 1
        case .epic: return 2
        case .legendary: return 3
        }
    }
}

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
    var progress: Int? = nil  // current count toward goal (nil = no progress tracking)
    var goal: Int? = nil      // target count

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
                return StampWithDefinition(id: defRow.id.stringValue, userStamp: userStamp, definition: def)
            }.sorted { a, b in
                let aUnlocked = a.userStamp != nil
                let bUnlocked = b.userStamp != nil
                if aUnlocked != bUnlocked { return aUnlocked }
                return a.title < b.title
            }

            // Populate progress counters for locked stamps
            await loadProgress(userId: userId)
            isLoaded = true
        } catch {
            errorMessage = error.localizedDescription
            print("[StampsViewModel] Error: \(error)")
        }
    }

    // MARK: - Progress loading

    /// Fetches per-user counts from scan_metadata and achievements_def, then patches progress onto locked stamps.
    private func loadProgress(userId: String) async {
        do {
            // Fetch achievement definitions to know slug→conditionType + goal
            struct AchDef: Decodable {
                let slug: String
                let condition_type: String
                let condition_value: CondVal
                let stamp_slug: String?
                struct CondVal: Decodable {
                    let min: Int?
                    let style: String?
                    let bin: String?
                }
            }
            let achResponse = try await SupabaseService.shared.client
                .from("achievements_def")
                .select("slug, condition_type, condition_value, stamp_slug")
                .execute()
            let achDefs = try JSONDecoder().decode([AchDef].self, from: achResponse.data)

            // Fetch scan_metadata counts in one query
            struct MetaRow: Decodable {
                let is_landmark: Bool?
                let style: String?
                let borough: String?
                let architect: String?
                let historic_district: String?
                let bin: String?
            }
            let metaRows: [MetaRow] = try await SupabaseService.shared.client
                .from("scan_metadata")
                .select("is_landmark, style, borough, architect, historic_district, bin")
                .eq("user_id", value: userId)
                .execute()
                .value

            // Precompute aggregates
            let landmarkCount = metaRows.filter { $0.is_landmark == true }.count
            let boroughCount = Set(metaRows.compactMap { $0.borough }.filter { !$0.isEmpty }).count
            let architectCount = Set(metaRows.compactMap { $0.architect }.filter { !$0.isEmpty }).count
            let districtCount = Set(metaRows.compactMap { $0.historic_district }.filter { !$0.isEmpty }).count
            let scannedBins = Set(metaRows.compactMap { $0.bin })

            // Also fetch scan_count from buildings DB for those achievements
            struct CountRow: Decodable {
                let confirmedBin: String?
                enum CodingKeys: String, CodingKey { case confirmedBin = "confirmed_bin" }
            }
            let scanRows: [CountRow] = (try? await SupabaseService.shared.buildingsClient
                .from("scans")
                .select("confirmed_bin")
                .eq("user_id", value: userId)
                .not("confirmed_bin", operator: .is, value: "null")
                .execute()
                .value) ?? []
            let scanCount = Set(scanRows.compactMap { $0.confirmedBin }).count

            // Build stampSlug → (current, goal) map
            var progressMap: [String: (current: Int, goal: Int)] = [:]
            for ach in achDefs {
                guard let stampSlug = ach.stamp_slug, !stampSlug.isEmpty else { continue }
                let goal = ach.condition_value.min ?? 1
                let current: Int
                switch ach.condition_type {
                case "landmark_count":
                    current = min(landmarkCount, goal)
                case "style_count", "style_explorer":
                    if let style = ach.condition_value.style {
                        current = min(metaRows.filter { ($0.style ?? "").localizedCaseInsensitiveContains(style) }.count, goal)
                    } else { continue }
                case "borough_count":
                    current = min(boroughCount, goal)
                case "architect_count":
                    current = min(architectCount, goal)
                case "historic_district_count":
                    current = min(districtCount, goal)
                case "scan_count":
                    current = min(scanCount, goal)
                case "specific_bin":
                    guard let bin = ach.condition_value.bin else { continue }
                    current = scannedBins.contains(bin) ? 1 : 0
                    progressMap[stampSlug] = (current: current, goal: 1)
                    continue
                default:
                    continue
                }
                // Keep highest goal if same stamp appears in multiple achievements
                if let existing = progressMap[stampSlug] {
                    if goal > existing.goal { progressMap[stampSlug] = (current: current, goal: goal) }
                } else {
                    progressMap[stampSlug] = (current: current, goal: goal)
                }
            }

            // Patch progress onto locked stamps only
            stamps = stamps.map { stamp in
                guard !stamp.isUnlocked, let prog = progressMap[stamp.stampSlug] else { return stamp }
                var updated = stamp
                updated.progress = prog.current
                updated.goal = prog.goal
                return updated
            }
        } catch {
            print("[StampsViewModel] loadProgress error: \(error)")
        }
    }

    // MARK: - Display helpers

    /// Short title for use in the unlock toast (slug → human name).
    static func toastTitle(for slug: String) -> String {
        // Check hardcoded fallbacks first
        if let def = PassportContent.stampCollection.first(where: { $0.slug == slug }) {
            return def.title
        }
        // Fallback: prettify slug
        return slug.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func crestType(for slug: String) -> Int {
        if slug.contains("first_scan") { return 0 }
        if slug.contains("scan") || slug.contains("milestone") { return 1 }
        if slug.hasPrefix("stamp_") { return 3 }
        if slug.contains("landmark") || slug.contains("district") { return 2 }
        if slug.contains("streak") { return 3 }
        if slug.contains("style") || slug.contains("explorer") || slug.contains("initiate") || slug.contains("_eye") { return 4 }
        if slug.contains("collection") || slug.contains("master") { return 5 }
        if slug.contains("walk") { return 6 }
        if slug.contains("dawn") || slug.contains("architect") || slug.contains("attribution") { return 7 }
        return 0
    }

    static func iconName(for slug: String) -> String {
        if slug.contains("first_scan") { return "camera.viewfinder" }
        if slug.contains("scan") { return "camera.circle.fill" }
        if slug.contains("walk") || slug.contains("travel") { return "figure.walk" }
        if slug.contains("streak") { return "flame.fill" }
        if slug.hasPrefix("stamp_") { return "building.columns.fill" }
        if slug.contains("landmark") || slug.contains("preservationist") { return "building.columns.fill" }
        if slug.contains("district") || slug.contains("cartographer") { return "map.fill" }
        if slug.contains("architect") || slug.contains("attribution") { return "person.text.rectangle.fill" }
        if slug.contains("daily_find") { return "star.circle.fill" }
        if slug.contains("style") || slug.contains("_eye") || slug.contains("initiate") { return "eye.fill" }
        if slug.contains("collection") || slug.contains("master") { return "crown.fill" }
        if slug.contains("quest") { return "flag.fill" }
        if slug.contains("dawn") || slug.contains("sunrise") { return "sunrise.fill" }
        if slug.contains("milestone") { return "star.fill" }
        if slug.contains("deco") || slug.contains("art") { return "paintpalette.fill" }
        if slug.contains("modern") { return "building.2.fill" }
        if slug.contains("brutalist") { return "square.stack.3d.up.fill" }
        if slug.contains("borough") || slug.contains("five_borough") { return "mappin.and.ellipse" }
        return "mappin.circle.fill"
    }

    static func requirementText(for slug: String, description: String) -> String {
        switch slug {
        case "explorer":          return "Scan your first building"
        case "curious":           return "Scan 10 unique buildings"
        case "dedicated":         return "Scan 50 unique buildings"
        case "power_user":        return "Scan 100 unique buildings"
        case "power_scanner":     return "Scan 250 unique buildings"
        case "legend":            return "Scan 500 unique buildings"
        case "centurion":         return "Scan 100 unique buildings"
        case "consistent":        return "Scan every day for 3 days in a row"
        case "weekly_warrior":    return "Maintain a 7-day scanning streak"
        case "dedicated_explorer":return "Maintain a 14-day scanning streak"
        case "monthly_master":    return "Maintain a 30-day scanning streak"
        case "early_bird":        return "Scan a building before 8:00 AM"
        case "night_owl":         return "Scan a building after 10:00 PM"
        case "first_landmark":    return "Scan any NYC-designated landmark"
        case "five_landmarks":    return "Scan 5 NYC-designated landmarks"
        case "landmark_hunter":   return "Scan 20 NYC-designated landmarks"
        case "first_district":    return "Scan a building inside a NYC historic district"
        case "five_districts":    return "Scan buildings in 5 different historic districts"
        case "architect_hunter":  return "Scan buildings by 10 different architects"
        case "daily_find":            return "Scan today's featured building"
        case "stamp_woolworth":       return "Scan the Woolworth Building at 233 Broadway"
        case "stamp_chrysler":        return "Scan the Chrysler Building at 405 Lexington Ave"
        case "stamp_flatiron":        return "Scan the Flatiron Building at 175 Fifth Ave"
        case "stamp_grand_central":   return "Scan Grand Central Terminal at 89 E 42nd St"
        case "stamp_empire_state":    return "Scan the Empire State Building at 350 Fifth Ave"
        case "stamp_brooklyn_bridge": return "Scan the Brooklyn Bridge towers from the Manhattan or Brooklyn side"
        case "deco_initiate":     return "Scan 5 Art Deco buildings"
        case "modernist_eye":     return "Scan 5 Modernist buildings"
        case "brutalist_eye":     return "Scan 5 Brutalist buildings"
        case "beaux_arts_eye":    return "Scan 5 Beaux-Arts buildings"
        case "gothic_eye":        return "Scan 5 Gothic Revival buildings"
        case "five_borough_explorer": return "Scan buildings in all 5 NYC boroughs"
        default:
            if slug.contains("art_deco") { return "Scan 10 Art Deco buildings" }
            if slug.contains("gothic")   { return "Scan 10 Gothic Revival buildings" }
            if slug.contains("modern")   { return "Scan 10 Modernist buildings" }
            if slug.contains("brutalist"){ return "Scan 10 Brutalist buildings" }
            if slug.contains("beaux")    { return "Scan 10 Beaux-Arts buildings" }
            if slug.contains("master") {
                let styleName = slug.replacingOccurrences(of: "_master", with: "")
                    .replacingOccurrences(of: "_", with: " ").capitalized
                return "Scan 10 \(styleName) style buildings"
            }
            if slug.contains("walk")   { return "Complete a jink to claim this stamp" }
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

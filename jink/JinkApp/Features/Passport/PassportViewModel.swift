import Foundation
import Supabase

@Observable
final class PassportViewModel {
    var profile: Profile? = nil
    var aestheticProfile: AestheticProfile? = nil
    var stampCount: Int = 0
    var achievementCount: Int = 0
    var scanCount: Int = 0
    var walkSummaries: [WalkSummary] = []
    var scannedBuildings: [ScannedBuilding] = []
    var featuredBuilding: Building? = nil
    var contributions: [CommunityPost] = []
    var isLoading = false
    var errorMessage: String? = nil
    private(set) var hasLoadedOnce = false

    private var userId: String? = nil
    private var buildingInfoCache: [String: BuildingInfo] = [:]

    private struct BuildingInfo {
        var name: String?
        var address: String?
        var style: String?
        var yearBuilt: String?
        var architect: String?
    }

    var passportNumber: String {
        guard let userId = userId else { return "AR-0000-0000" }
        let raw = userId.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "", options: .regularExpression).uppercased()
        guard raw.count >= 8 else { return "AR-0000-0000" }
        return "AR-\(raw.prefix(4))-\(raw.dropFirst(4).prefix(4))"
    }

    var issueDateLabel: String? {
        guard let date = profile?.createdAt else { return nil }
        let fmt = DateFormatter()
        fmt.dateFormat = "dd MMM yyyy"
        return fmt.string(from: date).uppercased()
    }

    func load(userId: String, appState: AppState? = nil) async {
        self.userId = userId
        // Show cached data immediately, skip spinner if we have it
        loadFromCache(userId: userId)
        if !hasLoadedOnce { isLoading = true }
        errorMessage = nil
        defer { isLoading = false }

        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.fetchProfile(userId: userId) }
            group.addTask { await self.fetchAestheticProfile(userId: userId) }
            group.addTask { await self.fetchStampCount(userId: userId) }
            group.addTask { await self.fetchAchievementCount(userId: userId) }
            group.addTask { await self.fetchWalkSummaries(userId: userId) }
            group.addTask { await self.fetchScannedBuildings(userId: userId) }
            group.addTask { await self.fetchFeaturedBuilding(appState: appState) }
            group.addTask { await self.fetchContributions(userId: userId) }
        }

        hasLoadedOnce = true
        saveToCache(userId: userId)

        // Retroactively check and award achievements, only re-fetch counts if new ones were awarded
        Task.detached { [weak self] in
            let newCount = await ProgressService.shared.checkAndAwardAchievementsPublic(userId: userId)
            if newCount > 0 {
                await self?.fetchAchievementCount(userId: userId)
                await self?.fetchStampCount(userId: userId)
            }
        }
    }

    // MARK: - Cache

    private func cacheKey(_ suffix: String, userId: String) -> String { "passport_\(userId)_\(suffix)" }

    private func loadFromCache(userId: String) {
        let d = UserDefaults.standard
        if let data = d.data(forKey: cacheKey("profile", userId: userId)),
           let p = try? JSONDecoder().decode(Profile.self, from: data) {
            profile = p
        }
        stampCount = d.integer(forKey: cacheKey("stamps", userId: userId))
        achievementCount = d.integer(forKey: cacheKey("achievements", userId: userId))
        scanCount = d.integer(forKey: cacheKey("scans", userId: userId))
        if let data = d.data(forKey: cacheKey("walks", userId: userId)),
           let w = try? JSONDecoder().decode([WalkSummary].self, from: data) {
            walkSummaries = w
        }
    }

    private func saveToCache(userId: String) {
        let d = UserDefaults.standard
        if let data = try? JSONEncoder().encode(profile) { d.set(data, forKey: cacheKey("profile", userId: userId)) }
        d.set(stampCount, forKey: cacheKey("stamps", userId: userId))
        d.set(achievementCount, forKey: cacheKey("achievements", userId: userId))
        d.set(scanCount, forKey: cacheKey("scans", userId: userId))
        if let data = try? JSONEncoder().encode(walkSummaries) { d.set(data, forKey: cacheKey("walks", userId: userId)) }
    }

    // MARK: - Fetchers

    private func fetchProfile(userId: String) async {
        do {
            let rows: [Profile] = try await SupabaseService.shared.client
                .from("profiles")
                .select("id, username, total_xp, level, level_title, level_tier, daily_streak_count")
                .eq("id", value: userId)
                .execute()
                .value
            if let row = rows.first {
                profile = row
                print("[PassportViewModel] Profile loaded: \(row.totalXp) XP, level \(row.level)")
            }
        } catch {
            print("[PassportViewModel] Profile fetch error: \(error)")
        }
    }

    private func fetchAchievementCount(userId: String) async {
        do {
            let data = try await SupabaseService.shared.client
                .from("user_achievements")
                .select("id", head: true, count: .exact)
                .eq("user_id", value: userId)
                .execute()
            achievementCount = data.count ?? 0
        } catch {
            print("[PassportViewModel] Achievement count error: \(error)")
        }
    }

    private func fetchAestheticProfile(userId: String) async {
        do {
            struct AestheticRow: Decodable {
                let normalizedScores: AestheticProfile?
                enum CodingKeys: String, CodingKey {
                    case normalizedScores = "normalized_scores"
                }
            }
            let rows: [AestheticRow] = try await SupabaseService.shared.client
                .from("user_aesthetic_profiles")
                .select("normalized_scores")
                .eq("user_id", value: userId)
                .execute()
                .value
            if let first = rows.first {
                aestheticProfile = first.normalizedScores
                print("[PassportViewModel] Aesthetic profile loaded: \(aestheticProfile?.dominant?.name ?? "none")")
            }
        } catch {
            print("[PassportViewModel] Aesthetic profile error: \(error)")
        }
    }

    private func fetchStampCount(userId: String) async {
        do {
            let data = try await SupabaseService.shared.client
                .from("user_stamps")
                .select("id", head: true, count: .exact)
                .eq("user_id", value: userId)
                .execute()
            stampCount = data.count ?? 0
        } catch {
            print("[PassportViewModel] Stamps count error: \(error)")
        }
    }

    private func fetchScannedBuildings(userId: String) async {
        do {
            let uniqueScans = try await fetchRawScans(userId: userId)

            // Phase 1: Build filtered list with cached data
            scannedBuildings = buildScannedList(from: uniqueScans, infoMap: buildingInfoCache)
            scanCount = scannedBuildings.count

            // Phase 2: Enrich uncached BINs in background
            let uncachedBins = uniqueScans.map(\.bin).filter { buildingInfoCache[$0] == nil }
            if !uncachedBins.isEmpty {
                Task {
                    let newInfo = await self.enrichBuildings(bins: uncachedBins)
                    await MainActor.run {
                        for (bin, info) in newInfo {
                            self.buildingInfoCache[bin] = info
                        }
                        self.scannedBuildings = self.buildScannedList(from: uniqueScans, infoMap: self.buildingInfoCache)
                        self.scanCount = self.scannedBuildings.count
                    }
                }
            }
        } catch {
            print("[PassportViewModel] Scanned buildings error: \(error)")
        }
    }

    private func fetchRawScans(userId: String) async throws -> [(bin: String, photoUrl: String?, address: String?, date: Date?)] {
        struct ScanRow: Decodable {
            let confirmedBin: String?
            let userPhotoUrl: String?
            let userContributedAddress: String?
            let createdAt: Date?
            enum CodingKeys: String, CodingKey {
                case confirmedBin = "confirmed_bin"
                case userPhotoUrl = "user_photo_url"
                case userContributedAddress = "user_contributed_address"
                case createdAt = "created_at"
            }
        }
        let rows: [ScanRow] = try await SupabaseService.shared.buildingsClient
            .from("scans")
            .select("confirmed_bin, user_photo_url, user_contributed_address, created_at")
            .eq("user_id", value: userId)
            .not("confirmed_bin", operator: .is, value: "null")
            .neq("confirmed_bin", value: "")
            .neq("confirmed_bin", value: "0")
            .order("created_at", ascending: false)
            .execute()
            .value

        var seenBins = Set<String>()
        var uniqueScans: [(bin: String, photoUrl: String?, address: String?, date: Date?)] = []
        for row in rows {
            guard let bin = row.confirmedBin, !bin.isEmpty, bin != "0", bin != "null", !seenBins.contains(bin) else { continue }
            seenBins.insert(bin)
            uniqueScans.append((bin: bin, photoUrl: row.userPhotoUrl, address: row.userContributedAddress, date: row.createdAt))
        }
        return uniqueScans
    }

    private func enrichBuildings(bins: [String]) async -> [String: BuildingInfo] {
        struct BuildingRow: Decodable {
            let bin: String
            let buildingName: String?
            let address: String?
            let style: String?
            let architect: String?
            let yearBuilt: String?
            enum CodingKeys: String, CodingKey {
                case bin
                case buildingName = "building_name"
                case address, style, architect
                case yearBuilt = "year_built"
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                if let binInt = try? c.decode(Int.self, forKey: .bin) {
                    bin = String(binInt)
                } else if let binDouble = try? c.decode(Double.self, forKey: .bin) {
                    bin = String(Int(binDouble))
                } else {
                    bin = (try? c.decode(String.self, forKey: .bin)) ?? ""
                }
                buildingName = try c.decodeIfPresent(String.self, forKey: .buildingName)
                address = try c.decodeIfPresent(String.self, forKey: .address)
                style = try c.decodeIfPresent(String.self, forKey: .style)
                architect = try c.decodeIfPresent(String.self, forKey: .architect)
                yearBuilt = try c.decodeIfPresent(String.self, forKey: .yearBuilt)
            }
        }

        let binSuffixed = bins.map { "\($0).0" }
        let allBins = bins + binSuffixed

        var result: [String: BuildingInfo] = [:]
        guard let buildingRows: [BuildingRow] = try? await SupabaseService.shared.buildingsClient
            .from("buildings_full_merge_scanning")
            .select("bin, building_name, address, style, architect, year_built")
            .in("bin", values: allBins)
            .execute()
            .value else { return result }

        for row in buildingRows {
            let cleanBin = row.bin.replacingOccurrences(of: ".0", with: "")
            let name = row.buildingName.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }
            let addr = row.address.flatMap { $0.isEmpty ? nil : $0 }
            let style = row.style.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
            let year = row.yearBuilt.flatMap { $0.isEmpty || $0 == "0" ? nil : $0.replacingOccurrences(of: ".0", with: "") }
            let arch = row.architect.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
            result[cleanBin] = BuildingInfo(name: name, address: addr, style: style, yearBuilt: year, architect: arch)
        }
        print("[PassportViewModel] Enriched \(result.count) buildings for \(bins.count) BINs")
        return result
    }

    private func buildScannedList(from scans: [(bin: String, photoUrl: String?, address: String?, date: Date?)], infoMap: [String: BuildingInfo]) -> [ScannedBuilding] {
        scans.compactMap { scan in
            let info = infoMap[scan.bin]
            let building = ScannedBuilding(
                bin: scan.bin,
                name: info?.name,
                address: scan.address ?? info?.address,
                photoUrl: scan.photoUrl,
                scannedAt: scan.date,
                style: info?.style,
                yearBuilt: info?.yearBuilt,
                architect: info?.architect
            )

            // If enrichment ran but found nothing useful, this is an unsuccessful scan
            if info != nil {
                let hasName = building.name != nil && !building.name!.isEmpty && building.name != "0"
                let hasAddress = building.address != nil && !building.address!.isEmpty
                // Must have at least a name or address to be a valid scan
                if !hasName && !hasAddress { return nil }
            } else if scan.address == nil || scan.address?.isEmpty == true {
                // No enrichment yet AND no user-contributed address — skip
                return nil
            }

            return building
        }
    }

    private func fetchWalkSummaries(userId: String) async {
        do {
            let summaries: [WalkSummary] = try await SupabaseService.shared.client
                .from("walk_summaries")
                .select("id, started_at, ended_at, distance_km, borough, origin_lat, origin_lng, xp_earned")
                .eq("user_id", value: userId)
                .order("ended_at", ascending: false)
                .limit(5)
                .execute()
                .value
            walkSummaries = summaries
        } catch {
            print("[PassportViewModel] Walk summaries error: \(error)")
        }
    }

    private func fetchContributions(userId: String) async {
        do {
            contributions = try await CommunityPostService.shared.fetchUserPosts(userId: userId)
        } catch {
            print("[PassportViewModel] Contributions fetch error: \(error)")
        }
    }

    @MainActor
    func deleteContribution(id: String) async {
        do {
            try await CommunityPostService.shared.deletePost(id: id)
            contributions.removeAll { $0.id == id }
        } catch {
            print("[PassportViewModel] Delete contribution error: \(error)")
        }
    }

    private func fetchFeaturedBuilding(appState: AppState? = nil) async {
        // Use cached value if it's from today
        if let appState,
           let cached = appState.featuredBuilding,
           let cachedDate = appState.featuredBuildingDate,
           Calendar.current.isDateInToday(cachedDate) {
            featuredBuilding = cached
            return
        }

        do {
            let fields = "bin, bbl, building_name, address, architect, year_built, style, storytelling, landmark, mat_prim, building_type, geocoded_lat, geocoded_lng, primary_aesthetic, secondary_aesthetic, normalized_profile, borough"

            // Use a task with timeout to avoid cold-TCP hangs on buildingsClient
            let queryTask = Task<[Building], Error> {
                try await SupabaseService.shared.buildingsClient
                    .from("buildings_full_merge_scanning")
                    .select(fields)
                    .not("landmark", operator: .is, value: "null")
                    .neq("landmark", value: "0")
                    .not("building_name", operator: .is, value: "null")
                    .order("bin", ascending: true)
                    .limit(30)
                    .execute()
                    .value
            }
            let timeoutTask = Task<[Building], Error> {
                try await Task.sleep(nanoseconds: 8_000_000_000)
                queryTask.cancel()
                throw URLError(.timedOut)
            }
            let rows: [Building]
            do {
                rows = try await queryTask.value
                timeoutTask.cancel()
                print("[PassportViewModel] Featured building query returned \(rows.count) landmarks")
            } catch {
                timeoutTask.cancel()
                print("[PassportViewModel] Featured building query failed/timed out: \(error)")
                rows = []
            }

            if rows.isEmpty {
                // Fallback: try multiple well-known BINs
                let fallbackBins = ["1015383", "1001830", "1001028", "1000484"]
                for fallbackBin in fallbackBins {
                    if let fallback = try? await SupabaseService.shared.buildingsClient
                        .from("buildings_full_merge_scanning")
                        .select(fields)
                        .eq("bin", value: fallbackBin)
                        .limit(1)
                        .execute()
                        .value as [Building],
                       let building = fallback.first {
                        featuredBuilding = building
                        appState?.featuredBuilding = building
                        appState?.featuredBuildingDate = Date()
                        print("[PassportViewModel] Featured building fallback success: \(building.displayName)")
                        return
                    }
                }
                print("[PassportViewModel] All featured building fallbacks failed")
                return
            }

            let dayOfYear = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 0
            let result = rows[dayOfYear % rows.count]

            featuredBuilding = result
            appState?.featuredBuilding = result
            appState?.featuredBuildingDate = Date()
            print("[PassportViewModel] Featured building: \(result.displayName)")
        } catch {
            print("[PassportViewModel] Featured building error: \(error)")
        }
    }
}

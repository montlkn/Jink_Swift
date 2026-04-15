import Foundation
import Supabase

@Observable
@MainActor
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
    private var cachedFeaturedBuilding: Building? = nil
    private var cachedFeaturedBuildingDate: Date? = nil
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

    func load(userId: String, force: Bool = false) async {
        guard !hasLoadedOnce || force else { return }
        self.userId = userId
        // Clear enrichment cache on force reload so stale BIN→name mappings don't persist
        if force { buildingInfoCache = [:] }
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
            group.addTask { await self.fetchFeaturedBuilding() }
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
        // Restore the full scannedBuildings array so the sheet isn't empty on first open
        if let data = d.data(forKey: cacheKey("scannedBuildings", userId: userId)),
           let buildings = try? JSONDecoder().decode([ScannedBuilding].self, from: data) {
            scannedBuildings = buildings
        }
        if let data = d.data(forKey: cacheKey("walks", userId: userId)),
           let w = try? JSONDecoder().decode([WalkSummary].self, from: data) {
            walkSummaries = w.filter { ($0.durationSeconds ?? 0) >= 120 && ($0.scanCount ?? 0) >= 1 }
        }
    }

    private func saveToCache(userId: String) {
        let d = UserDefaults.standard
        if let data = try? JSONEncoder().encode(profile) { d.set(data, forKey: cacheKey("profile", userId: userId)) }
        d.set(stampCount, forKey: cacheKey("stamps", userId: userId))
        d.set(achievementCount, forKey: cacheKey("achievements", userId: userId))
        d.set(scanCount, forKey: cacheKey("scans", userId: userId))
        // Persist the full list so ScannedBuildingsSheet is populated on cold launch
        if let data = try? JSONEncoder().encode(scannedBuildings) { d.set(data, forKey: cacheKey("scannedBuildings", userId: userId)) }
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

            // Only filter if enrichment has actually run for this BIN (info != nil).
            // If info == nil, the BIN is not in the cache yet (Phase 1) — keep it.
            if let info {
                let hasName    = !(building.name?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
                                 && building.name != "0"
                let hasAddress = !(building.address?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
                // Drop only when enrichment returned a row but that row has no useful identity.
                // If the user scanned it, we keep it unless both name AND address are definitively empty.
                let enrichmentFoundNothing = info.name == nil && info.address == nil
                                             && info.style == nil && info.yearBuilt == nil
                if enrichmentFoundNothing && !hasName && !hasAddress {
                    return nil
                }
            }
            // Phase 1 (info == nil): always keep — enrichment will refine the list momentarily.

            return building
        }
    }

    private func fetchWalkSummaries(userId: String) async {
        do {
            let summaries: [WalkSummary] = try await SupabaseService.shared.client
                .from("walks")
                .select("id, started_at, ended_at, distance_km, borough, origin_lat, origin_lng, duration_sec, scan_count")
                .eq("user_id", value: userId)
                .not("ended_at", operator: .is, value: AnyJSON.null)
                .order("ended_at", ascending: false)
                .limit(20)
                .execute()
                .value
            // Gate: must be >= 2 min AND have at least 1 verified scanned building
            walkSummaries = summaries.filter { walk in
                guard let secs = walk.durationSeconds, secs >= 120 else { return false }
                guard let scans = walk.scanCount, scans >= 1 else { return false }
                return true
            }.prefix(5).map { $0 }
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

    private static func persistFeaturedBuilding(_ building: Building) {
        let d = UserDefaults.standard
        if let data = try? JSONEncoder().encode(building) {
            d.set(data, forKey: "featuredBuilding_data")
            d.set(Date(), forKey: "featuredBuilding_date")
        }
    }

    private func fetchFeaturedBuilding() async {
        // Use in-memory cache if it's from today
        if let cached = cachedFeaturedBuilding,
           let cachedDate = cachedFeaturedBuildingDate,
           Calendar.current.isDateInToday(cachedDate) {
            featuredBuilding = cached
            return
        }

        // Try UserDefaults persistence across cold launches
        let d = UserDefaults.standard
        if let storedDate = d.object(forKey: "featuredBuilding_date") as? Date,
           Calendar.current.isDateInToday(storedDate),
           let storedData = d.data(forKey: "featuredBuilding_data"),
           let storedBuilding = try? JSONDecoder().decode(Building.self, from: storedData) {
            featuredBuilding = storedBuilding
            cachedFeaturedBuilding = storedBuilding
            cachedFeaturedBuildingDate = storedDate
            print("[PassportViewModel] Featured building loaded from UserDefaults: \(storedBuilding.displayName)")
            return
        }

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
                        cachedFeaturedBuilding = building
                        cachedFeaturedBuildingDate = Date()
                        Self.persistFeaturedBuilding(building)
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
            cachedFeaturedBuilding = result
            cachedFeaturedBuildingDate = Date()
            Self.persistFeaturedBuilding(result)
            print("[PassportViewModel] Featured building: \(result.displayName)")
    }

    func walkSummaryText(for walk: WalkSummary, userId: String) async -> String? {
        guard let start = walk.startedAt, let end = walk.endedAt else { return nil }
        struct ScanRow: Decodable {
            let confirmed_bin: String?
            let building_name: String?
            let style: String?
            let primary_aesthetic: String?
        }
        let fmt = ISO8601DateFormatter()
        let rows: [ScanRow] = (try? await SupabaseService.shared.buildingsClient
            .from("scans")
            .select("confirmed_bin, building_name, style, primary_aesthetic")
            .eq("user_id", value: userId)
            .gte("scanned_at", value: fmt.string(from: start))
            .lte("scanned_at", value: fmt.string(from: end))
            .limit(20).execute().value) ?? []

        let descs = rows.compactMap { r -> String? in
            guard let bin = r.confirmed_bin else { return nil }
            let name = r.building_name.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 } ?? "Building \(bin)"
            let style = r.style.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
            let aesthetic = r.primary_aesthetic.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
            return [name, style, aesthetic].compactMap { $0 }.joined(separator: " — ")
        }
        guard !descs.isEmpty else { return nil }

        let secs = walk.durationSeconds ?? 0
        let h = secs / 3600; let m = (secs % 3600) / 60
        let dur = h > 0 ? "\(h)h \(m)m" : "\(m)m"
        let borough = walk.borough.flatMap { $0.isEmpty ? nil : $0 } ?? "New York"
        let prompt = """
        Write a 2–3 sentence evocative walk debrief for an architecture enthusiast who completed a \(dur) walk in \(borough), NYC.
        Buildings encountered:
        \(descs.joined(separator: "\n"))

        Rules: authoritative tone, no exclamation marks, no markdown, no invented facts. Open with the architectural character of the walk, close with what made it distinctive.
        """
        return await GeminiService.generate(prompt: prompt, maxTokens: 120)
    }
}

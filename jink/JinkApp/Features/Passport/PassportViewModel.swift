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
    var featuredBuilding: Building? = nil
    /// The user's community POSTS — a photo + caption pinned on the map.
    /// A different object from `fieldContributionCount` below; see PostsView.
    var posts: [CommunityPost] = []
    var loreContributions: [LoreContributionService.MyContribution] = []
    var listCount: Int = 0
    var conversationCount: Int = 0
    /// Everything the user has hearted, all kinds — drives the Liked stat.
    var likedCount: Int = 0
    /// Field-level CONTRIBUTIONS the user has filed (a field_key/value merged
    /// into a building or lore record). Drives the Added stat, which opens
    /// MyContributionsView. Distinct from `posts` above.
    var fieldContributionCount: Int = 0
    /// Follow graph counts, from `profile_summary` on your own id.
    var followerCount: Int = 0
    var followingCount: Int = 0
    /// Pending requests to follow you. Only a private account gets them.
    var followRequestCount: Int = 0

    /// What the Added stat shows: everything on the contributions ledger, which
    /// is field-level contributions PLUS lore submissions. Computed rather than
    /// stored because the two are fetched concurrently.
    var contributionCount: Int { fieldContributionCount + loreContributions.count }
    var isLoading = false
    var errorMessage: String? = nil
    private(set) var hasLoadedOnce = false

    private var userId: String? = nil
    private var cachedFeaturedBuilding: Building? = nil
    private var cachedFeaturedBuildingDate: Date? = nil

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
            group.addTask { await self.fetchScannedBuildings(userId: userId, force: force) }
            group.addTask { await self.fetchFeaturedBuilding() }
            group.addTask { await self.fetchPosts(userId: userId) }
            group.addTask { await self.fetchLoreContributions(userId: userId) }
            group.addTask { await self.fetchConversationCount(userId: userId) }
            group.addTask { await self.fetchListCount() }
            group.addTask { await self.fetchLikedCount(userId: userId) }
            group.addTask { await self.fetchFieldContributionCount(userId: userId) }
            group.addTask { await self.fetchSocialCounts(userId: userId) }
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

        // Events pay out after their date has passed, so the payout has to be
        // reconciled rather than fired at submission. The Passport is where a
        // user goes to look at their XP, which makes it the right place to
        // settle up. The reason key makes repeated calls harmless.
        Task.detached { [weak self] in
            let awarded = await ProgressService.shared.reconcileEventXP(userId: userId)
            if awarded > 0 {
                await self?.fetchProfile(userId: userId)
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
            walkSummaries = w.filter { ($0.durationSeconds ?? 0) >= 120 && ($0.scanCount ?? 0) >= 1 }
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
                .select("id, username, total_xp, level, level_title, level_tier, daily_streak_count, is_private")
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
        struct IdRow: Decodable { let id: FlexId }
        do {
            let rows: [IdRow] = try await SupabaseService.shared.client
                .from("user_achievements")
                .select("id")
                .eq("user_id", value: userId)
                .execute()
                .value
            achievementCount = rows.count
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
        // Count actual rows rather than relying on the PostgREST count header,
        // which can come back nil and silently zero the count (mismatching the
        // Stamps screen, which row-counts). Only overwrite on success — never
        // zero a cached value on error.
        struct IdRow: Decodable { let id: FlexId }
        do {
            let rows: [IdRow] = try await SupabaseService.shared.client
                .from("user_stamps")
                .select("id")
                .eq("user_id", value: userId)
                .execute()
                .value
            stampCount = rows.count
        } catch {
            print("[PassportViewModel] Stamps count error: \(error)")
        }
    }

    private func fetchScannedBuildings(userId: String, force: Bool = false) async {
        await BuildingCacheService.shared.loadScannedBuildings(userId: userId, force: force)
        scanCount = BuildingCacheService.shared.scannedBuildings.count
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

    private func fetchConversationCount(userId: String) async {
        do {
            let data = try await SupabaseService.shared.client
                .from("saved_conversations")
                .select("id", head: true, count: .exact)
                .eq("user_id", value: userId)
                .execute()
            conversationCount = data.count ?? 0
        } catch {
            print("[PassportViewModel] Conversation count error: \(error)")
        }
    }

    private func fetchListCount() async {
        // +1 for the fixed Wishlist folder on the Lists page.
        listCount = ListStorageService.shared.getAllLists().count + 1
    }

    /// Liked = building likes. Loading them here doubles as the warm-up for
    /// LikedView, so the page opens on real rows. The wishlist is warmed too:
    /// Want state on every sheet reads it.
    private func fetchLikedCount(userId: String) async {
        async let wishlist = WishlistService.shared.loadAll(userId: userId)
        likedCount = await LikesService.shared.loadAll(userId: userId).count
        _ = await wishlist
    }

    private func fetchFieldContributionCount(userId: String) async {
        await CommunityContributionService.shared.loadMine(userId: userId)
        fieldContributionCount = CommunityContributionService.shared.mine.count
    }

    func fetchSocialCounts(userId: String) async {
        guard let summary = try? await SocialService.shared.summary(of: userId) else { return }
        followerCount = summary.followerCount
        followingCount = summary.followingCount
        if summary.isPrivate {
            followRequestCount = await SocialService.shared.followRequests().count
        } else {
            followRequestCount = 0
        }
    }

    /// Flip your account between public and private. Returns an error to show
    /// inline, nil on success. Going public accepts every pending request.
    @discardableResult
    func setPrivate(_ isPrivate: Bool) async -> String? {
        guard let current = profile else { return "Couldn't save. Try again." }
        do {
            try await SocialService.shared.setPrivate(isPrivate)
            profile = Profile(
                id: current.id, username: current.username, totalXp: current.totalXp,
                level: current.level, levelTitle: current.levelTitle,
                levelTier: current.levelTier, dailyStreakCount: current.streakCount,
                createdAt: current.createdAt, isPrivate: isPrivate
            )
            await fetchSocialCounts(userId: current.id)
            return nil
        } catch {
            return (error as? SocialError ?? .failed).errorDescription
        }
    }

    private func fetchPosts(userId: String) async {
        do {
            posts = try await CommunityPostService.shared.fetchUserPosts(userId: userId)
        } catch {
            print("[PassportViewModel] Posts fetch error: \(error)")
        }
    }

    @MainActor
    func deletePost(id: String) async {
        do {
            try await CommunityPostService.shared.deletePost(id: id)
            posts.removeAll { $0.id == id }
        } catch {
            print("[PassportViewModel] Delete post error: \(error)")
        }
    }

    /// Refresh just the lore submissions — the contributions ledger opens
    /// directly and needs them current without a whole Passport reload.
    @MainActor
    func reloadLoreContributions(userId: String) async {
        await fetchLoreContributions(userId: userId)
    }

    private func fetchLoreContributions(userId: String) async {
        loreContributions = await LoreContributionService.fetchMine(userId: userId)
    }

    @MainActor
    func updateLoreContribution(_ item: LoreContributionService.MyContribution, narrative: String) async {
        let ok = await LoreContributionService.updateMine(
            submissionId: item.id, publishedEventId: item.publishedEventId, narrative: narrative
        )
        if ok, let userId = userId { await fetchLoreContributions(userId: userId) }
    }

    @MainActor
    func deleteLoreContribution(_ item: LoreContributionService.MyContribution) async {
        let ok = await LoreContributionService.deleteMine(
            submissionId: item.id, publishedEventId: item.publishedEventId
        )
        if ok { loreContributions.removeAll { $0.id == item.id } }
    }

    @MainActor
    func updatePost(id: String, caption: String, placeName: String?, linkUrl: String? = nil) async {
        do {
            try await CommunityPostService.shared.updatePost(id: id, caption: caption, placeName: placeName, linkUrl: linkUrl)
            // Refetch the user's posts so the edited row reflects DB truth.
            if let userId = userId {
                posts = try await CommunityPostService.shared.fetchUserPosts(userId: userId)
            }
        } catch {
            print("[PassportViewModel] Update post error: \(error)")
        }
    }

    /// Updates the username via the `set_username` RPC (validates format +
    /// uniqueness server-side, RLS-safe: it can only ever touch `auth.uid()`).
    /// Returns an error string to show inline on failure, nil on success.
    @discardableResult
    func setUsername(_ newValue: String) async -> String? {
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: "^[a-zA-Z0-9_]{3,20}$", options: .regularExpression) != nil else {
            return "3-20 characters: letters, numbers, underscore only."
        }
        do {
            try await SupabaseService.shared.client
                .rpc("set_username", params: ["p_username": AnyJSON.string(trimmed)])
                .execute()
            if let current = profile {
                profile = Profile(
                    id: current.id, username: trimmed, totalXp: current.totalXp,
                    level: current.level, levelTitle: current.levelTitle,
                    levelTier: current.levelTier, dailyStreakCount: current.streakCount,
                    createdAt: current.createdAt, isPrivate: current.isPrivate
                )
            }
            return nil
        } catch {
            let message = "\(error)"
            if message.contains("username taken") { return "That username is taken." }
            return "Couldn't save. Try again."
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
            Self.prefetchNarrative(for: cached)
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
            Self.prefetchNarrative(for: storedBuilding)
            return
        }

        let fields = "bin, bbl, building_name, address, architect, year_built, style, storytelling, landmark, mat_prim, building_type, geocoded_lat, geocoded_lng, primary_aesthetic, secondary_aesthetic, normalized_profile, borough"

        // Use a task with timeout to avoid cold-TCP hangs on buildingsClient
        let queryTask = Task<[Building], Error> {
                try await SupabaseService.shared.buildingsClient
                    .rpc("buildings_landmarks", params: ["p_limit": AnyJSON.integer(30)])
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
                        .rpc("buildings_by_bins", params: ["p_bins": AnyJSON.array([.string(fallbackBin.replacingOccurrences(of: ".0", with: ""))])])
                        .execute()
                        .value as [Building],
                       let building = fallback.first {
                        featuredBuilding = building
                        cachedFeaturedBuilding = building
                        cachedFeaturedBuildingDate = Date()
                        Self.persistFeaturedBuilding(building)
                        print("[PassportViewModel] Featured building fallback success: \(building.displayName)")
                        Self.prefetchNarrative(for: building)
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
            Self.prefetchNarrative(for: result)
    }

    /// Warm the `grok_narratives` cache for the featured building the moment
    /// it's resolved, so the near-certain subsequent tap into its detail view
    /// is a cache hit instead of paying the (up to 90s) cold Grok call live.
    /// Fire-and-forget: narrative fetch/caching failures are handled the same
    /// way the on-tap path already handles them (RETRY affordance), this is
    /// purely a best-effort warm-up.
    private static func prefetchNarrative(for building: Building) {
        Task.detached(priority: .utility) {
            _ = await BuildingNarrativeService.fetch(for: building)
        }
    }

    func walkSummaryText(for walk: WalkSummary, userId: String) async -> String? {
        guard let start = walk.startedAt, let end = walk.endedAt else { return nil }

        // This used to select building_name / style / primary_aesthetic from
        // `scans` and filter on `scanned_at`. None of those four columns exist
        // on that table, so the request always errored, `try?` swallowed it,
        // and the summary was unconditionally nil — which is why no walk
        // summary has ever rendered. Get the BINs from the scan RPC, then read
        // the descriptive fields off the buildings table where they live.
        let bins = Array(
            await ScanQueryService.shared.scannedBins(userId: userId, from: start, to: end)
        ).prefix(20)
        guard !bins.isEmpty else { return nil }

        var descs: [String] = []
        for bin in bins {
            guard let b = await BuildingCacheService.shared.fetchFull(bin: bin) else { continue }
            let name = b.name.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 } ?? "Building \(bin)"
            let style = b.style.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
            let aesthetic = b.primaryAesthetic.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
            descs.append([name, style, aesthetic].compactMap { $0 }.joined(separator: " — "))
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
        return await KitAIService.generate(prompt: prompt, maxTokens: 120, temperature: 0.5)
    }
}

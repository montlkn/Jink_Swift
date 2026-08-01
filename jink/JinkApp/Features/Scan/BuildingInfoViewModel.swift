import SwiftUI
import Auth
import Supabase

// MARK: - ViewModel

@Observable
final class BuildingInfoViewModel {
    var building: Building? = nil
    var isLoading = false
    var errorMessage: String? = nil
    var isLiked = false
    var isDisliked = false
    var contributedMaterials: String? = nil
    var userPhotoUrl: String? = nil
    var carouselPage: Int = 0
    var grokNarrative: String? = nil
    var isGeneratingNarrative = false
    /// Live web-search status while a cold narrative generates. nil = no
    /// search activity yet; "" = searching, query unknown; else the query
    /// text. Rendered under the lore skeleton so the long pre-prose search
    /// phase shows what Kit is doing instead of a silent placeholder.
    var narrativeSearchStatus: String? = nil
    /// True when the last narrative fetch failed at the network/API layer
    /// (vs. Grok genuinely having nothing). Drives a RETRY affordance so a
    /// transient outage isn't a permanent "nothing yet" dead-end.
    var narrativeFailed = false
    /// Most recent saved Kit conversation about this building, if any. Rendered
    /// as the distinct "YOUR PASSAGE" card (PriorFragmentCard) — the memory
    /// layer is additive and separate from the stable cached lore prose.
    var priorConversation: SavedConversation? = nil

    /// Fetch the most recent saved conversation for this building so the scan
    /// view can surface the same memory card the map popup shows.
    func fetchPriorConversation(userId: String) async {
        guard let bin = building?.bin, !bin.isEmpty else { return }
        priorConversation = await SavedConversationBinsService.fetchMostRecent(
            forBin: bin, userId: userId
        )
    }

    func fetchUserPhotoUrl(userId: String, bin: String) async {
        struct ScanRow: Decodable {
            let userPhotoUrl: String?
            enum CodingKeys: String, CodingKey { case userPhotoUrl = "user_photo_url" }
        }
        let cleanBin = bin.replacingOccurrences(of: ".0", with: "")
        let rows: [ScanRow]? = try? await SupabaseService.shared.buildingsClient
            .from("scans")
            .select("user_photo_url")
            .eq("user_id", value: userId)
            .eq("confirmed_bin", value: cleanBin)
            .not("user_photo_url", operator: .is, value: "null")
            // Rows written before the photo upload lands carry an empty string,
            // not NULL — without this the newest such row wins and the sheet
            // falls back to the placeholder even though a photo exists.
            .neq("user_photo_url", value: "")
            .order("created_at", ascending: false)
            // A few candidates, not one: many pre-AR rows point at R2 objects
            // that no longer exist, and an older surviving photo beats none.
            .limit(5)
            .execute()
            .value
        // Scan photos live under R2's /scans/ prefix. An older guard nil'd
        // exactly those URLs (back when the bucket 404'd), which silently
        // discarded every contributed scan photo on revisit. The bucket serves
        // current photos fine, so resolve to the newest URL that still exists —
        // an unreachable one would render as a permanent spinner card.
        let candidates = (rows ?? []).compactMap { $0.userPhotoUrl }.filter { !$0.isEmpty }
        var resolved: String? = nil
        for candidate in candidates {
            guard let url = URL(string: candidate) else { continue }
            if await Self.resourceExists(url) { resolved = candidate; break }
        }
        await MainActor.run { self.userPhotoUrl = resolved }
    }

    /// Cheap HEAD probe. Photo hosting is a plain public bucket, so a dead
    /// object is a 404 rather than an error the image loader can distinguish.
    private static func resourceExists(_ url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 5
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
    }

/// Instantly populate building from scan match data (no network)
    func loadFromMatch(_ match: ScanMatch) {
        guard building == nil else { return }
        building = Building.placeholder(
            bin: match.bin,
            bbl: match.bbl,
            name: match.name ?? "",
            address: match.address ?? "",
            latitude: match.latitude,
            longitude: match.longitude,
            style: match.style,
            yearBuilt: match.yearBuilt,
            architect: match.architect,
            materials: match.materials
        )
    }

    func load(bin: String? = nil, name: String? = nil, latitude: Double? = nil, longitude: Double? = nil, userId: String? = nil, preloadedBuilding: Building? = nil) async {
        if let preloadedBuilding {
            building = preloadedBuilding
            await fetchContributedMaterials()
            if let userId { await fetchLikeState(userId: userId) }
            return
        }

        let hadPrefetch = building != nil
        if !hadPrefetch { isLoading = true }
        errorMessage = nil
        defer { isLoading = false }

        let fetched = await BuildingCacheService.shared.fetch(
            bin: bin, name: name, latitude: latitude, longitude: longitude, userId: userId
        )

        if let fetched {
            // Belt-and-suspenders: if loadFromMatch set a good placeholder name but the
            // cache returned a record with null name, preserve the placeholder's name.
            let placeholderName = building?.name
            let dbNameIsEmpty = fetched.name.map { $0.isEmpty || $0 == "0" } ?? true
            let hasGoodPlaceholder = placeholderName.map { !$0.isEmpty && $0 != "0" } ?? false
            building = (dbNameIsEmpty && hasGoodPlaceholder)
                ? fetched.withName(placeholderName!)
                : fetched
            await fetchContributedMaterials()
            if let userId { await fetchLikeState(userId: userId) }
        } else {
            errorMessage = "Building data unavailable"
        }
    }

    /// Streams in progressively on a genuine cold Grok call (the common case
    /// when opening straight from a fresh scan); a cache hit still resolves
    /// instantly and whole via `onComplete` — `BuildingNarrativeService`
    /// itself decides which happens, never fake-streaming already-cached text.
    func fetchGrokNarrative(aesthetic: AestheticProfile? = nil) async {
        guard let building else { return }
        isGeneratingNarrative = true
        narrativeFailed = false
        narrativeSearchStatus = nil
        defer {
            isGeneratingNarrative = false
            narrativeSearchStatus = nil
        }
        // `streamBuildingNarrative` already invokes both callbacks via
        // `MainActor.run` internally and in strict arrival order. Mutating
        // state directly here (no re-wrap in a fresh `Task`) keeps that same
        // order — spawning a new unstructured Task per chunk would let a
        // late chunk's Task land after onComplete's Task, scrambling the
        // final text with a stray trailing fragment.
        await BuildingNarrativeService.fetchOutcomeStreaming(
            for: building,
            aesthetic: aesthetic,
            onStatus: { [weak self] query in
                self?.narrativeSearchStatus = query
            },
            onChunk: { [weak self] chunk in
                guard let self else { return }
                // Reveal the first chunk immediately — the skeleton
                // placeholder must drop as soon as real prose starts
                // arriving, not wait for the whole stream to finish.
                self.isGeneratingNarrative = false
                self.narrativeSearchStatus = nil
                self.grokNarrative = (self.grokNarrative ?? "") + chunk
            },
            onComplete: { [weak self] outcome in
                guard let self else { return }
                switch outcome {
                case .narrative(let s):
                    // Final text supersedes the streamed-in prefix — it's
                    // the fully re-parsed version with real citations
                    // spliced in, not just the raw concatenated chunks.
                    self.grokNarrative = s
                case .empty:
                    self.grokNarrative = nil
                case .failed:
                    // Keep whatever prose streamed in if any did — a
                    // transport hiccup after partial text arrived is
                    // still more useful than discarding it. Only show the
                    // RETRY affordance when nothing streamed at all.
                    if self.grokNarrative == nil { self.narrativeFailed = true }
                }
            }
        )
    }

    private func fetchContributedMaterials() async {
        guard let b = building, b.materials == nil || (b.materials?.isEmpty == true) else { return }
        if let contributed = try? await SupabaseService.shared.client
            .from("building_contributions")
            .select("mat_prim")
            .eq("confirmed_bin", value: b.bin)
            .not("mat_prim", operator: .is, value: "null")
            .order("created_at", ascending: false)
            .limit(1)
            .execute()
            .value as [[String: String?]],
           let mat = contributed.first?["mat_prim"] as? String, !mat.isEmpty {
            self.contributedMaterials = mat
        }
    }

    func toggleLike(userId: String, appState: AppState) {
        guard let building = building else { return }
        let bbl = (building.bbl ?? building.bin).replacingOccurrences(of: ".0", with: "")
        if isLiked {
            // Un-like: remove row only, no aesthetic event
            isLiked = false
            Task {
                try? await SupabaseService.shared.client
                    .from("user_building_likes")
                    .delete()
                    .eq("user_id", value: userId)
                    .eq("building_bbl", value: bbl)
                    .execute()
            }
        } else {
            isLiked = true
            isDisliked = false
            PostHogService.shared.capture("building_liked", properties: ["building_bin": building.bin])
            Task {
                struct LikeRow: Encodable {
                    let user_id: String
                    let building_bbl: String
                }
                do {
                    try await SupabaseService.shared.client
                        .from("user_building_likes")
                        .insert(LikeRow(user_id: userId, building_bbl: bbl))
                        .execute()
                    // Insert succeeded → new like → fire aesthetic event
                    sendAestheticEvent(userId: userId, building: building, subtype: "like", appState: appState)
                } catch {
                    // Primary key violation → already liked → skip duplicate event
                    print("[BuildingInfoViewModel] Like already exists, skipping event")
                }
            }
        }
    }

    func toggleDislike(userId: String, appState: AppState) {
        guard let building = building else { return }
        if isDisliked {
            isDisliked = false
        } else {
            isDisliked = true
            isLiked = false
            PostHogService.shared.capture("building_disliked", properties: ["building_bin": building.bin])
            sendAestheticEvent(userId: userId, building: building, subtype: "dislike", appState: appState)
        }
    }

    private func fetchLikeState(userId: String) async {
        guard let bbl = (building?.bbl ?? building?.bin)?
            .replacingOccurrences(of: ".0", with: "") else { return }
        let rows: [[String: String]]? = try? await SupabaseService.shared.client
            .from("user_building_likes")
            .select("building_bbl")
            .eq("user_id", value: userId)
            .eq("building_bbl", value: bbl)
            .limit(1)
            .execute()
            .value
        await MainActor.run { self.isLiked = (rows?.isEmpty == false) }
    }

    func recordDwellTime(userId: String, timeSpentSeconds: TimeInterval, appState: AppState) {
        guard timeSpentSeconds >= 15, let building = building else { return }
        sendAestheticEvent(userId: userId, building: building, subtype: "dwell", appState: appState)
    }

    private func sendAestheticEvent(userId: String, building: Building, subtype: String, appState: AppState) {
        Task {
            do {
                try await AestheticService.shared.insertScanEvent(
                    userId: userId,
                    buildingBbl: building.bbl ?? building.bin,
                    aestheticVector: building.aestheticProfile.map { profile in
                        var dict: [String: Double] = [:]
                        for item in profile.all { dict[item.name.lowercased()] = item.score }
                        return dict
                    },
                    subtype: subtype
                )
                // Process the event into the profile (triggers the RPC aggregation)
                _ = await AestheticService.shared.processProfile(userId: userId)
                // Refresh the local profile state + trigger passport reload
                await appState.refreshAestheticProfile()
                await MainActor.run { appState.passportRefreshTrigger += 1 }
            } catch {
                print("[BuildingInfoViewModel] Failed to send aesthetic event: \(error)")
            }
        }
    }
}

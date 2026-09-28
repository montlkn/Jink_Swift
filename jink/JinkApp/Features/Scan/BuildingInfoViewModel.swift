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
    var kitNarrative: String? = nil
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

    func fetchUserPhotoUrl(bin: String) async {
        // A few candidates, not one: many pre-AR rows point at R2 objects that
        // no longer exist, and an older surviving photo beats none. The RPC
        // already drops NULL and empty urls (rows written before the photo
        // upload lands carry an empty string, not NULL) and orders newest-first.
        // Cross-user: any confirmed scan photo of this building counts, so
        // better shots from other users surface instead of hiding behind
        // whichever user happens to be looking.
        //
        // An older guard nil'd every URL under R2's `scans/` prefix, silently
        // discarding all saved photos on revisit. Those photos now upload to
        // `contributions/` instead — `scans/` carries a 3-day expiry rule, so
        // anything still pointing there is long gone. Resolve to the newest URL
        // that actually exists; an unreachable one renders as a stuck spinner.
        let candidates = await ScanQueryService.shared
            .photoCandidates(bin: bin, limit: 5)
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
            // Paint immediately with whatever the caller had (map/search results
            // are thin projections), then upgrade to the full DB row — the map
            // primes THIN buildings (architect/year nil) into the cache, so a
            // preloaded object can't be trusted as complete on its own.
            building = preloadedBuilding
            if let full = await BuildingCacheService.shared.fetchFull(bin: preloadedBuilding.bin) {
                let dbNameIsEmpty = full.name.map { $0.isEmpty || $0 == "0" } ?? true
                let hasGoodPlaceholder = preloadedBuilding.name.map { !$0.isEmpty && $0 != "0" } ?? false
                building = (dbNameIsEmpty && hasGoodPlaceholder) ? full.withName(preloadedBuilding.name!) : full
            }
            await fetchContributedMaterials()
            if let userId { await fetchLikeState(userId: userId) } else { loadGuestVerdict() }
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
            if let userId { await fetchLikeState(userId: userId) } else { loadGuestVerdict() }
        } else {
            errorMessage = "Building data unavailable"
        }
    }

    /// Streams in progressively on a genuine cold Grok call (the common case
    /// when opening straight from a fresh scan); a cache hit still resolves
    /// instantly and whole via `onComplete` — `BuildingNarrativeService`
    /// itself decides which happens, never fake-streaming already-cached text.
    func fetchKitNarrative(aesthetic: AestheticProfile? = nil) async {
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
                self.kitNarrative = (self.kitNarrative ?? "") + chunk
            },
            onComplete: { [weak self] outcome in
                guard let self else { return }
                switch outcome {
                case .narrative(let s):
                    // Final text supersedes the streamed-in prefix — it's
                    // the fully re-parsed version with real citations
                    // spliced in, not just the raw concatenated chunks.
                    self.kitNarrative = s
                case .empty:
                    self.kitNarrative = nil
                case .failed:
                    // Keep whatever prose streamed in if any did — a
                    // transport hiccup after partial text arrived is
                    // still more useful than discarding it. Only show the
                    // RETRY affordance when nothing streamed at all.
                    if self.kitNarrative == nil { self.narrativeFailed = true }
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

    /// `userId` is optional because a guest may like a building. The verdict is
    /// held in `GuestActivityStore` and replayed on sign-up — the same contract
    /// scans already have. Silently doing nothing without an account (which is
    /// what a non-optional id here used to mean at the call site) turned the
    /// most-used control in the app into a dead button.
    func toggleLike(userId: String?, appState: AppState) {
        guard let building = building else { return }
        let bbl = (building.bbl ?? building.bin).replacingOccurrences(of: ".0", with: "")
        RevealStore.shared.recordAction(verb: "like", subject: building.bin)
        guard let userId else {
            isLiked.toggle()
            if isLiked { isDisliked = false }
            GuestActivityStore.shared.recordOpinion(
                bin: building.bin, bbl: bbl, verdict: isLiked ? "like" : nil
            )
            return
        }
        if isLiked {
            // Un-like: remove row only, no aesthetic event
            isLiked = false
            LikesService.shared.noteUnliked(bbl: bbl)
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
                    let building_bin: String
                }
                let bin = building.bin.replacingOccurrences(of: ".0", with: "")
                do {
                    try await SupabaseService.shared.client
                        .from("user_building_likes")
                        .insert(LikeRow(user_id: userId, building_bbl: bbl, building_bin: bin))
                        .execute()
                    LikesService.shared.noteLiked(building, bbl: bbl)
                    // Insert succeeded → new like → fire aesthetic event
                    sendAestheticEvent(userId: userId, building: building, subtype: "like", appState: appState)
                } catch {
                    // Primary key violation → already liked → skip duplicate event
                    print("[BuildingInfoViewModel] Like already exists, skipping event")
                }
            }
        }
    }

    func toggleDislike(userId: String?, appState: AppState) {
        guard let building = building else { return }
        RevealStore.shared.recordAction(verb: "pass", subject: building.bin)
        guard let userId else {
            isDisliked.toggle()
            if isDisliked { isLiked = false }
            let bbl = (building.bbl ?? building.bin).replacingOccurrences(of: ".0", with: "")
            GuestActivityStore.shared.recordOpinion(
                bin: building.bin, bbl: bbl, verdict: isDisliked ? "pass" : nil
            )
            return
        }
        if isDisliked {
            isDisliked = false
        } else {
            isDisliked = true
            isLiked = false
            PostHogService.shared.capture("building_disliked", properties: ["building_bin": building.bin])
            sendAestheticEvent(userId: userId, building: building, subtype: "dislike", appState: appState)
        }
    }

    /// A guest's own like/pass, so the control renders their state across sheet
    /// dismissals instead of resetting to neutral every time.
    private func loadGuestVerdict() {
        guard let bin = building?.bin else { return }
        switch GuestActivityStore.shared.verdict(forBin: bin) {
        case "like": isLiked = true;  isDisliked = false
        case "pass": isDisliked = true; isLiked = false
        default:     isLiked = false; isDisliked = false
        }
    }

    private func fetchLikeState(userId: String) async {
        guard let bbl = (building?.bbl ?? building?.bin)?
            .replacingOccurrences(of: ".0", with: "") else { return }
        struct Row: Decodable { let building_bin: String? }
        let rows: [Row]? = try? await SupabaseService.shared.client
            .from("user_building_likes")
            .select("building_bin")
            .eq("user_id", value: userId)
            .eq("building_bbl", value: bbl)
            .limit(1)
            .execute()
            .value
        await MainActor.run { self.isLiked = (rows?.isEmpty == false) }

        // Older likes were stored by BBL only. Opening the building fills in
        // its BIN so the Liked page can show it without a lot lookup.
        if let row = rows?.first, row.building_bin == nil,
           let bin = building?.bin.replacingOccurrences(of: ".0", with: ""), !bin.isEmpty {
            _ = try? await SupabaseService.shared.client
                .from("user_building_likes")
                .update(["building_bin": bin])
                .eq("user_id", value: userId)
                .eq("building_bbl", value: bbl)
                .execute()
        }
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
                    buildingBin: building.bin,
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

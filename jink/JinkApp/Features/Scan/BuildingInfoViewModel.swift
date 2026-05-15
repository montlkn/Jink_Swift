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
    var streetViewUrl: String? = nil
    var carouselPage: Int = 0
    var grokNarrative: String? = nil
    var isGeneratingNarrative = false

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
            .order("created_at", ascending: false)
            .limit(1)
            .execute()
            .value
        let url = rows?.first?.userPhotoUrl
        await MainActor.run { self.userPhotoUrl = url?.contains("/scans/") == true ? nil : url }
    }

    func buildStreetViewUrl(building: Building) {
        guard let key = Bundle.main.infoDictionary?["MAPS_API_KEY"] as? String,
              !key.isEmpty, !key.hasPrefix("$(") else { return }
        let location: String
        if let address = building.address, !address.isEmpty {
            location = "\(address) New York NY"
                .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            guard !location.isEmpty else { return }
        } else if let lat = building.latitude, let lng = building.longitude {
            location = "\(lat),\(lng)"
        } else { return }
        streetViewUrl = "https://maps.googleapis.com/maps/api/streetview?size=800x400&location=\(location)&fov=90&pitch=30&source=outdoor&key=\(key)"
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

    func fetchGrokNarrative() async {
        guard let building else { return }
        let bin = building.bin

        isGeneratingNarrative = true
        defer { isGeneratingNarrative = false }

        // Check cache first
        struct NarrativeRow: Decodable {
            let narrative: String
        }
        if let rows: [NarrativeRow] = try? await SupabaseService.shared.client
            .from("grok_narratives")
            .select("narrative")
            .eq("bin", value: bin)
            .limit(1)
            .execute()
            .value,
           let cached = rows.first {
            grokNarrative = cached.narrative
            return
        }

        // Generate fresh narrative
        guard let raw = await GrokService.generateBuildingNarrative(for: building) else { return }
        let narrative = raw
            .replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        grokNarrative = narrative

        // Persist to cache
        struct NarrativeInsert: Encodable {
            let bin: String
            let narrative: String
        }
        _ = try? await SupabaseService.shared.client
            .from("grok_narratives")
            .upsert(NarrativeInsert(bin: bin, narrative: narrative))
            .execute()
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

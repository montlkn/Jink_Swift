import Foundation
import Supabase


struct DisplayList: Identifiable, Hashable {
    /// Contents count toward equality: with id alone, a list that gained an
    /// entry compared equal to its old self and the detail screen kept
    /// showing the old one until it was reopened. Hash stays on id.
    static func == (lhs: DisplayList, rhs: DisplayList) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.tagline == rhs.tagline
            && lhs.isPublic == rhs.isPublic
            && lhs.buildings.map(\.id) == rhs.buildings.map(\.id)
            && lhs.buildings.map(\.descriptors) == rhs.buildings.map(\.descriptors)
            && lhs.lore.map(\.id) == rhs.lore.map(\.id)
            && lhs.lore.map(\.descriptors) == rhs.lore.map(\.descriptors)
            && lhs.venues.map(\.id) == rhs.venues.map(\.id)
            && lhs.venues.map(\.descriptors) == rhs.venues.map(\.descriptors)
    }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    let id: String
    let name: String
    let tagline: String
    let mood: String
    let buildings: [DisplayBuilding]
    let lore: [DisplayLore]
    let venues: [StoredVenue]
    let isPublic: Bool

    var entryCount: Int { buildings.count + lore.count + venues.count }
    var isEmpty: Bool { entryCount == 0 }
    /// Everything that can carry descriptors, in display order.
    var describables: [DescribeTarget] {
        venues.map(DescribeTarget.init(venue:))
            + lore.filter(\.takesDescriptors).map(DescribeTarget.init(lore:))
            + buildings.map(DescribeTarget.init(building:))
    }
    /// Entries that block publishing: on a public list each needs a descriptor.
    var undescribed: [DescribeTarget] { describables.filter { !$0.isDescribed } }
}

struct DisplayBuilding: Identifiable {
    let id: String
    let bin: String
    let name: String
    let address: String
    let latitude: Double?
    let longitude: Double?
    let descriptors: [String]
    let comment: String?
}

struct DisplayLore: Identifiable {
    let id: String
    let loreEventId: String
    let title: String
    let summary: String
    let category: String
    let address: String?
    let latitude: Double?
    let longitude: Double?
    let sourceURL: String?
    let imageURL: String?
    let descriptors: [String]
    let comment: String?

    var takesDescriptors: Bool { kind == .place }

    /// Which detail sheet this reopens to, derived from `category`.
    var kind: SavedRef.Kind {
        switch category.lowercased() {
        case "plaque":                            return .plaque
        case "wikipedia", "atlasobscura", "wiki": return .wiki
        case "park", "cemetery", "landmark", "place": return .place
        default:                                  return .lore
        }
    }
}

@Observable
@MainActor
final class ListsViewModel {
    var lists: [DisplayList] = []
    var isLoading = false
    var showCreateSheet = false
    var newListName = ""
    var newListTagline = ""
    var newListMood = ""

    private let storage = ListStorageService.shared

    func load() {
        isLoading = true

        lists = storage.getAllLists().map { stored in
            let buildings = storage.getBuildings(for: stored.id).map {
                DisplayBuilding(id: $0.id, bin: $0.bin, name: $0.name, address: $0.address, latitude: $0.latitude, longitude: $0.longitude,
                                descriptors: $0.descriptors, comment: $0.comment)
            }
            let lore = storage.getLore(for: stored.id).map {
                DisplayLore(id: $0.id, loreEventId: $0.loreEventId, title: $0.title, summary: $0.summary, category: $0.category, address: $0.address, latitude: $0.latitude, longitude: $0.longitude, sourceURL: $0.sourceURL, imageURL: $0.imageURL,
                            descriptors: $0.descriptors, comment: $0.comment)
            }
            return DisplayList(id: stored.id, name: stored.name, tagline: stored.tagline, mood: stored.mood,
                               buildings: buildings, lore: lore,
                               venues: storage.getVenues(for: stored.id), isPublic: stored.isPublic)
        }
        isLoading = false
    }

    func createList() {
        guard !newListName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        _ = storage.createList(name: newListName, tagline: newListTagline, mood: newListMood)
        newListName = ""
        newListTagline = ""
        newListMood = ""
        showCreateSheet = false
        load()
    }

    func deleteList(id: String) {
        storage.deleteList(id: id)
        load()
    }

    func addBuilding(_ building: StoredBuilding, to listId: String) {
        storage.addBuilding(building, to: listId)
        load()
    }

    func removeBuilding(buildingId: String, from listId: String) {
        storage.removeBuilding(buildingId: buildingId, from: listId)
        load()
    }

    func addLore(_ lore: StoredLore, to listId: String) {
        storage.addLore(lore, to: listId)
        load()
    }

    func removeLore(loreId: String, from listId: String) {
        storage.removeLore(loreId: loreId, from: listId)
        load()
    }

    func addVenue(_ venue: StoredVenue, to listId: String) {
        storage.addVenue(venue, to: listId)
        load()
    }

    func removeVenue(rowId: String, from listId: String) {
        storage.removeVenue(rowId: rowId, from: listId)
        load()
    }

    func updateNotes(_ target: DescribeTarget, in listId: String, descriptors: [String], comment: String?) {
        switch target.kind {
        case .venue:    storage.updateVenueNotes(rowId: target.rowId, in: listId, descriptors: descriptors, comment: comment)
        case .building: storage.updateBuildingNotes(rowId: target.rowId, in: listId, descriptors: descriptors, comment: comment)
        case .place:    storage.updateLoreNotes(rowId: target.rowId, in: listId, descriptors: descriptors, comment: comment)
        }
        load()
    }

    func setPublic(_ isPublic: Bool, listId: String) async throws {
        try await storage.setPublic(isPublic, listId: listId)
        load()
    }

    func reorderBuildings(listId: String, orderedIds: [String]) {
        storage.updateOrder(listId: listId, buildingIds: orderedIds)
        load()
    }

    // Returns results directly — caller owns display state to avoid mid-keystroke re-renders
    // Known architect abbreviations → full names for better matching
    // Abbreviation expansions for architect names where DB stores the full name differently
    private static let architectAbbreviations: [String: String] = [
        "som": "Skidmore",   // DB stores "Skidmore, Owings & Merrill" — partial match sufficient
        "kpf": "Kohn Pedersen Fox",
    ]

    func searchBuildings(query: String) async -> [StoredBuilding] {
        guard query.count >= 2 else { return [] }
        // Expand abbreviations before searching
        let expandedQuery = Self.architectAbbreviations[query.lowercased().trimmingCharacters(in: .whitespaces)] ?? query

        struct BuildingSearchRow: Decodable {
            let bin: String?
            let buildingName: String?
            let address: String?
            enum CodingKeys: String, CodingKey {
                case bin
                case buildingName = "building_name"
                case address
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                if let binInt = try? c.decode(Int.self, forKey: .bin) {
                    bin = String(binInt)
                } else if let binDouble = try? c.decode(Double.self, forKey: .bin) {
                    bin = String(Int(binDouble))
                } else {
                    bin = try? c.decode(String.self, forKey: .bin)
                }
                buildingName = try? c.decode(String.self, forKey: .buildingName)
                address = try? c.decode(String.self, forKey: .address)
            }
        }

        func toStoredBuildings(_ rows: [BuildingSearchRow]) -> [StoredBuilding] {
            rows.compactMap { row in
                guard let bin = row.bin, !bin.isEmpty else { return nil }
                let name = row.buildingName.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }
                let addr = row.address.flatMap { $0.isEmpty ? nil : $0 }
                guard name != nil || addr != nil else { return nil }
                return StoredBuilding(bin: bin, name: name ?? addr ?? bin, address: addr ?? "")
            }
        }

        let db = SupabaseService.shared.buildingsClient!

        // Two parallel queries, kept parallel: the RPC ORs name/address/
        // architect/style/colloquial in one pass, but the expanded query (an
        // abbreviation expansion) is a genuinely different term, so it still
        // deserves its own call.
        let archQuery = expandedQuery != query ? expandedQuery : query
        async let nameAddrRows: [BuildingSearchRow] = (try? await db
            .rpc("buildings_text_search", params: [
                "p_query": AnyJSON.string(query),
                "p_limit": AnyJSON.integer(30),
            ]).execute().value) ?? []
        async let archStyleRows: [BuildingSearchRow] = (try? await db
            .rpc("buildings_text_search", params: [
                "p_query": AnyJSON.string(archQuery),
                "p_limit": AnyJSON.integer(20),
            ]).execute().value) ?? []

        let (nar, asr) = await (nameAddrRows, archStyleRows)

        var seen = Set<String>()
        var merged: [BuildingSearchRow] = []
        for row in nar + asr {
            guard let bin = row.bin, !bin.isEmpty, seen.insert(bin).inserted else { continue }
            merged.append(row)
        }
        return toStoredBuildings(merged)
    }

    // MARK: - Suggestions

    func fetchSuggestions(for list: DisplayList, userId: String? = nil) async -> [StoredBuilding] {
        struct ProfileRow: Decodable {
            let bin: String?
            let buildingName: String?
            let address: String?
            let primaryAesthetic: String?
            let normalizedProfile: AestheticProfile?
            enum CodingKeys: String, CodingKey {
                case bin
                case buildingName = "building_name"
                case address
                case primaryAesthetic = "primary_aesthetic"
                case normalizedProfile = "normalized_profile"
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                if let i = try? c.decode(Int.self, forKey: .bin) { bin = String(i) }
                else if let d = try? c.decode(Double.self, forKey: .bin) { bin = String(Int(d)) }
                else { bin = try? c.decode(String.self, forKey: .bin) }
                buildingName = try? c.decode(String.self, forKey: .buildingName)
                address = try? c.decode(String.self, forKey: .address)
                primaryAesthetic = try? c.decode(String.self, forKey: .primaryAesthetic)
                normalizedProfile = try? c.decode(AestheticProfile.self, forKey: .normalizedProfile)
            }
        }

        let db = SupabaseService.shared.buildingsClient!
        let existingBins = list.buildings.map { $0.bin.replacingOccurrences(of: ".0", with: "") }

        do {
            var avgVector: AestheticProfile
            var topAesthetics: [String]

            if existingBins.isEmpty {
                // No buildings in list — derive target vector from user's own aesthetic profile
                avgVector = await fetchUserAestheticProfile(userId: userId) ?? .default
                topAesthetics = avgVector.all.sorted { $0.score > $1.score }.prefix(3).map { $0.name.lowercased() }
            } else {
                // Fetch profiles for buildings already in the list
                let binVariants = Array(Set(existingBins + existingBins.map { "\($0).0" }))
                let profileRows: [ProfileRow] = (try? await db
                    .rpc("buildings_by_bins", params: ["p_bins": AnyJSON.array(binVariants.map { .string($0.replacingOccurrences(of: ".0", with: "")) })])
                    .execute()
                    .value) ?? []

                guard !profileRows.isEmpty else { return [] }

                var sumC = 0.0, sumRo = 0.0, sumSt = 0.0, sumMo = 0.0, sumIn = 0.0
                var sumVi = 0.0, sumPo = 0.0, sumVe = 0.0, sumAu = 0.0
                var vectorCount = 0
                var aestheticCounts: [String: Int] = [:]
                for row in profileRows {
                    if let p = row.normalizedProfile {
                        sumC += p.classicist; sumRo += p.romantic; sumSt += p.stylist
                        sumMo += p.modernist; sumIn += p.industrialist; sumVi += p.visionary
                        sumPo += p.popCulturalist; sumVe += p.vernacularist; sumAu += p.austerist
                        vectorCount += 1
                    }
                    if let a = row.primaryAesthetic, !a.isEmpty { aestheticCounts[a, default: 0] += 1 }
                }
                guard vectorCount > 0 else { return [] }
                let n = Double(vectorCount)
                avgVector = AestheticProfile(
                    classicist: sumC / n, romantic: sumRo / n, stylist: sumSt / n,
                    modernist: sumMo / n, industrialist: sumIn / n, visionary: sumVi / n,
                    popCulturalist: sumPo / n, vernacularist: sumVe / n, austerist: sumAu / n
                )
                topAesthetics = aestheticCounts.sorted { $0.value > $1.value }.prefix(3).map { $0.key }
                guard !topAesthetics.isEmpty else { return [] }
            }

            // Fetch candidates from buildingsClient matching top aesthetics, scored in Swift
            let candidates: [ProfileRow] = (try? await db
                .rpc("buildings_by_archetypes", params: [
                    "p_aesthetics": AnyJSON.array(topAesthetics.map { .string($0) }),
                    "p_limit": AnyJSON.integer(60),
                ])
                .execute()
                .value) ?? []

            let excludeSet = Set(existingBins + existingBins.map { "\($0).0" })

            return candidates
                .filter { row in
                    guard let bin = row.bin, !bin.isEmpty else { return false }
                    return !excludeSet.contains(bin) && !excludeSet.contains(bin.replacingOccurrences(of: ".0", with: ""))
                }
                .compactMap { row -> (StoredBuilding, Double)? in
                    guard let bin = row.bin, let p = row.normalizedProfile else { return nil }
                    let score = p.classicist * avgVector.classicist + p.romantic * avgVector.romantic
                        + p.stylist * avgVector.stylist + p.modernist * avgVector.modernist
                        + p.industrialist * avgVector.industrialist + p.visionary * avgVector.visionary
                        + p.popCulturalist * avgVector.popCulturalist + p.vernacularist * avgVector.vernacularist
                        + p.austerist * avgVector.austerist
                    let name = row.buildingName.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }
                    let addr = row.address.flatMap { $0.isEmpty ? nil : $0 }
                    guard name != nil || addr != nil else { return nil }
                    let cleanBin = bin.replacingOccurrences(of: ".0", with: "")
                    return (StoredBuilding(bin: cleanBin, name: name ?? addr ?? cleanBin, address: addr ?? ""), score)
                }
                .sorted { $0.1 > $1.1 }
                .prefix(5)
                .map { $0.0 }
        }
    }

    private func fetchUserAestheticProfile(userId: String?) async -> AestheticProfile? {
        guard let userId else { return nil }
        // Decode normalized_scores as a raw JSON string then parse manually
        struct AestheticRow: Decodable {
            let normalizedScores: String?
            enum CodingKeys: String, CodingKey { case normalizedScores = "normalized_scores" }
        }
        guard let rows: [AestheticRow] = try? await SupabaseService.shared.client
            .from("user_aesthetic_profiles")
            .select("normalized_scores")
            .eq("user_id", value: userId)
            .limit(1)
            .execute()
            .value,
            let str = rows.first?.normalizedScores,
            let data = str.data(using: .utf8),
            let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        func dbl(_ k: String) -> Double {
            let v: Double
            if let d = parsed[k] as? Double { v = d }
            else if let s = parsed[k] as? String, let d = Double(s) { v = d }
            else { return 0 }
            return v > 1.0 ? v / 100.0 : v
        }
        let profile = AestheticProfile(
            classicist: dbl("classicist"), romantic: dbl("romantic"), stylist: dbl("stylist"),
            modernist: dbl("modernist"), industrialist: dbl("industrialist"), visionary: dbl("visionary"),
            popCulturalist: dbl("pop_culturalist"), vernacularist: dbl("vernacularist"), austerist: dbl("austerist")
        )
        let sum = profile.classicist + profile.romantic + profile.stylist + profile.modernist
            + profile.industrialist + profile.visionary + profile.popCulturalist + profile.vernacularist + profile.austerist
        return sum > 0 ? profile : nil
    }
}

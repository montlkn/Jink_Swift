import Foundation
import Supabase


struct DisplayList: Identifiable, Hashable {
    static func == (lhs: DisplayList, rhs: DisplayList) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    let id: String
    let name: String
    let tagline: String
    let mood: String
    let buildings: [DisplayBuilding]
}

struct DisplayBuilding: Identifiable {
    let id: String
    let bin: String
    let name: String
    let address: String
    let latitude: Double?
    let longitude: Double?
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
                DisplayBuilding(id: $0.id, bin: $0.bin, name: $0.name, address: $0.address, latitude: $0.latitude, longitude: $0.longitude)
            }
            return DisplayList(id: stored.id, name: stored.name, tagline: stored.tagline, mood: stored.mood, buildings: buildings)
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

        let pattern = "%\(query)%"
        let expandedPattern = "%\(expandedQuery)%"
        let select = "bin, building_name, address"
        let db = SupabaseService.shared.buildingsClient!

        // Each query individually resilient — (try? ...) ?? [] so no single failure kills the batch
        async let nameRows: [BuildingSearchRow] = (try? await db
            .from("buildings_full_merge_scanning").select(select)
            .ilike("building_name", pattern: pattern).limit(25).execute().value) ?? []
        async let architectRows: [BuildingSearchRow] = (try? await db
            .from("buildings_full_merge_scanning").select(select)
            .ilike("architect", pattern: pattern).limit(25).execute().value) ?? []
        async let architectExpandedRows: [BuildingSearchRow] = {
            guard expandedQuery != query else { return [] }
            return (try? await db.from("buildings_full_merge_scanning").select(select)
                .ilike("architect", pattern: expandedPattern).limit(25).execute().value) ?? []
        }()
        async let addressRows: [BuildingSearchRow] = (try? await db
            .from("buildings_full_merge_scanning").select(select)
            .ilike("address", pattern: pattern).limit(15).execute().value) ?? []
        async let styleRows: [BuildingSearchRow] = (try? await db
            .from("buildings_full_merge_scanning").select(select)
            .ilike("style", pattern: pattern).limit(15).execute().value) ?? []

        // No `try` — each async let already handles its own error
        let (nr, ar, aer, adr, sr) = await (nameRows, architectRows, architectExpandedRows, addressRows, styleRows)

        var seen = Set<String>()
        var merged: [BuildingSearchRow] = []
        for row in nr + ar + aer + adr + sr {
            guard let bin = row.bin, !bin.isEmpty, seen.insert(bin).inserted else { continue }
            merged.append(row)
        }
        print("[ListsViewModel] searchBuildings '\(query)': \(nr.count) name + \(ar.count) arch + \(adr.count) addr + \(sr.count) style = \(merged.count) unique")
        return toStoredBuildings(merged)
    }

    // MARK: - Suggestions

    func fetchSuggestions(for list: DisplayList) async -> [StoredBuilding] {
        let existingBins = list.buildings.map { $0.bin }
        guard !existingBins.isEmpty else { return [] }

        struct ProfileRow: Decodable {
            let primaryAesthetic: String?
            let aestheticProfile: AestheticProfile?
            enum CodingKeys: String, CodingKey {
                case primaryAesthetic = "primary_aesthetic"
                case aestheticProfile = "normalized_profile"
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                primaryAesthetic = try? c.decode(String.self, forKey: .primaryAesthetic)
                aestheticProfile = try? c.decodeIfPresent(AestheticProfile.self, forKey: .aestheticProfile)
            }
        }

        struct RpcResult: Decodable {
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
                // bin comes back as text "1033936.0" from the function
                let raw = try? c.decode(String.self, forKey: .bin)
                bin = raw.map { $0.replacingOccurrences(of: ".0", with: "") }
                buildingName = try? c.decode(String.self, forKey: .buildingName)
                address = try? c.decode(String.self, forKey: .address)
            }
        }

        do {
            // 1. Fetch profiles for buildings in the list to compute avg vector + top aesthetics
            let cleanBins = existingBins.map { $0.replacingOccurrences(of: ".0", with: "") }
            let allBinVariants = Array(Set(cleanBins + cleanBins.map { "\($0).0" }))

            let profileRows: [ProfileRow] = try await SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select("primary_aesthetic, normalized_profile")
                .in("bin", values: allBinVariants)
                .execute()
                .value

            guard !profileRows.isEmpty else { return [] }

            // 2. Compute avg vector (0–100 scale to match DB) + top 3 aesthetics by count
            var sumC = 0.0, sumRo = 0.0, sumSt = 0.0, sumMo = 0.0, sumIn = 0.0
            var sumVi = 0.0, sumPo = 0.0, sumVe = 0.0, sumAu = 0.0
            var vectorCount = 0
            var aestheticCounts: [String: Int] = [:]

            for row in profileRows {
                if let p = row.aestheticProfile {
                    // AestheticProfile normalizes to 0–1 on decode; scale back to 0–100 for RPC
                    sumC += p.classicist * 100; sumRo += p.romantic * 100; sumSt += p.stylist * 100
                    sumMo += p.modernist * 100; sumIn += p.industrialist * 100; sumVi += p.visionary * 100
                    sumPo += p.popCulturalist * 100; sumVe += p.vernacularist * 100; sumAu += p.austerist * 100
                    vectorCount += 1
                }
                if let a = row.primaryAesthetic, !a.isEmpty { aestheticCounts[a, default: 0] += 1 }
            }

            guard vectorCount > 0 else { return [] }

            let n = Double(vectorCount)
            let topAesthetics = aestheticCounts.sorted { $0.value > $1.value }.prefix(3).map { $0.key }
            guard !topAesthetics.isEmpty else { return [] }

            // Exclude bins in DB format (with .0 suffix)
            let excludeBins = cleanBins.map { "\($0).0" }

            // 3. Single RPC call — DB does dot-product ranking across all matching buildings
            let rpcParams: [String: AnyJSON] = [
                "p_classicist":      .double(sumC / n),
                "p_romantic":        .double(sumRo / n),
                "p_stylist":         .double(sumSt / n),
                "p_modernist":       .double(sumMo / n),
                "p_industrialist":   .double(sumIn / n),
                "p_visionary":       .double(sumVi / n),
                "p_pop_culturalist": .double(sumPo / n),
                "p_vernacularist":   .double(sumVe / n),
                "p_austerist":       .double(sumAu / n),
                "p_aesthetics":      .array(topAesthetics.map { .string($0) }),
                "p_exclude_bins":    .array(excludeBins.map { .string($0) }),
                "p_limit":           .integer(5),
            ]
            let results: [RpcResult] = try await SupabaseService.shared.buildingsClient
                .rpc("suggest_buildings_by_profile", params: rpcParams)
                .execute().value

            return results.compactMap { row in
                guard let bin = row.bin, !bin.isEmpty else { return nil }
                let name = row.buildingName.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }
                let addr = row.address.flatMap { $0.isEmpty ? nil : $0 }
                guard name != nil || addr != nil else { return nil }
                return StoredBuilding(bin: bin, name: name ?? addr ?? bin, address: addr ?? "")
            }
        } catch {
            print("[ListsViewModel] Suggestions error: \(error)")
            return []
        }
    }
}

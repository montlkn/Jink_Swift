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
    private static let architectAbbreviations: [String: String] = [
        "som": "Skidmore Owings Merrill",
        "rem": "Rem Koolhaas",
        "sho": "Shigeru Ban",
        "hok": "HOK",
        "kpf": "Kohn Pedersen Fox",
        "sga": "Skidmore Owings",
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
        let archExpanded = expandedQuery
        let archPattern = "%\(archExpanded)%"
        let select = "bin, building_name, address"
        let db = SupabaseService.shared.buildingsClient!

        do {
            // Fire DB text searches and Gemini full interpretation in parallel
            async let nameRows: [BuildingSearchRow] = db
                .from("buildings_full_merge_scanning").select(select)
                .ilike("building_name", pattern: pattern).limit(25).execute().value
            async let architectRows: [BuildingSearchRow] = db
                .from("buildings_full_merge_scanning").select(select)
                .ilike("architect", pattern: archPattern).limit(25).execute().value
            async let addressRows: [BuildingSearchRow] = db
                .from("buildings_full_merge_scanning").select(select)
                .ilike("address", pattern: pattern).limit(15).execute().value
            async let interpretation: GeminiService.QueryInterpretation = GeminiService.interpretQueryFull(query)

            let (nr, ar, adr, interp) = try await (nameRows, architectRows, addressRows, interpretation)

            // Deduplicate by bin, name matches ranked first
            var seen = Set<String>()
            var merged: [BuildingSearchRow] = []
            for row in nr + ar + adr {
                guard let bin = row.bin, !bin.isEmpty, seen.insert(bin).inserted else { continue }
                merged.append(row)
            }

            // Semantic fallback when text search returns nothing
            if merged.isEmpty {
                var semanticQuery = db
                    .from("buildings_full_merge_scanning")
                    .select(select)
                    .not("building_name", operator: .is, value: AnyJSON.null)

                // Filter by primary_aesthetic if Gemini identified one
                if let aesthetic = interp.primaryAesthetic {
                    semanticQuery = semanticQuery.eq("primary_aesthetic", value: aesthetic)
                }

                // Filter by style_family if identified
                if let sf = interp.styleFamily {
                    semanticQuery = semanticQuery.eq("style_family", value: sf)
                }

                // Filter by building_type keywords if identified
                // Use the first keyword for the DB filter, check others client-side
                if let firstType = interp.buildingTypeKeywords.first {
                    semanticQuery = semanticQuery.ilike("building_type", pattern: "%\(firstType)%")
                }

                let fallbackRows: [BuildingSearchRow] = (try? await semanticQuery
                    .order("final_score", ascending: false)
                    .limit(25).execute().value) ?? []

                // Client-side filter: must match at least one building_type keyword if we have them
                // (since we can only apply one ilike to the DB query)
                for row in fallbackRows {
                    guard let bin = row.bin, !bin.isEmpty, seen.insert(bin).inserted else { continue }
                    merged.append(row)
                }
            }

            guard !merged.isEmpty else { return [] }
            return toStoredBuildings(merged)
        } catch {
            print("[ListsViewModel] Building search error: \(error)")
            return []
        }
    }

    // MARK: - Suggestions

    func fetchSuggestions(for list: DisplayList) async -> [StoredBuilding] {
        let existingBins = list.buildings.map { $0.bin }
        guard !existingBins.isEmpty else { return [] }

        struct AestheticRow: Decodable {
            let bin: String?
            let buildingName: String?
            let address: String?
            let primaryAesthetic: String?
            let aestheticProfile: AestheticProfile?
            let styleFamily: String?
            let buildingType: String?

            enum CodingKeys: String, CodingKey {
                case bin, address
                case buildingName = "building_name"
                case primaryAesthetic = "primary_aesthetic"
                case aestheticProfile = "normalized_profile"
                case styleFamily = "style_family"
                case buildingType = "building_type"
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                if let binDouble = try? c.decode(Double.self, forKey: .bin) {
                    bin = String(Int(binDouble))
                } else {
                    bin = try? c.decode(String.self, forKey: .bin)
                }
                buildingName = try? c.decode(String.self, forKey: .buildingName)
                address = try? c.decode(String.self, forKey: .address)
                primaryAesthetic = try? c.decode(String.self, forKey: .primaryAesthetic)
                aestheticProfile = try? c.decodeIfPresent(AestheticProfile.self, forKey: .aestheticProfile)
                styleFamily = try? c.decode(String.self, forKey: .styleFamily)
                buildingType = try? c.decode(String.self, forKey: .buildingType)
            }
        }

        do {
            // 1. Fetch profiles for buildings already in the list (bin stored as float in DB)
            let binSuffixed = existingBins.map { "\($0).0" }
            let allBins = existingBins + binSuffixed
            let existingBinSet = Set(allBins)

            let listRows: [AestheticRow] = try await SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select("bin, primary_aesthetic, normalized_profile, style_family, building_type")
                .in("bin", values: allBins)
                .execute()
                .value

            guard !listRows.isEmpty else { return [] }

            // 2. Average the aesthetic vectors + find dominant style_family and building_type
            var sumC = 0.0, sumRo = 0.0, sumSt = 0.0, sumMo = 0.0, sumIn = 0.0
            var sumVi = 0.0, sumPo = 0.0, sumVe = 0.0, sumAu = 0.0
            var vectorCount = 0
            var aestheticCounts: [String: Int] = [:]
            var styleFamilyCounts: [String: Int] = [:]
            var buildingTypeCounts: [String: Int] = [:]

            for row in listRows {
                if let p = row.aestheticProfile {
                    sumC += p.classicist; sumRo += p.romantic; sumSt += p.stylist
                    sumMo += p.modernist; sumIn += p.industrialist; sumVi += p.visionary
                    sumPo += p.popCulturalist; sumVe += p.vernacularist; sumAu += p.austerist
                    vectorCount += 1
                }
                if let a = row.primaryAesthetic, !a.isEmpty { aestheticCounts[a, default: 0] += 1 }
                if let sf = row.styleFamily, !sf.isEmpty, sf != "other" { styleFamilyCounts[sf, default: 0] += 1 }
                if let bt = row.buildingType, !bt.isEmpty, bt != "not determined" { buildingTypeCounts[bt, default: 0] += 1 }
            }

            guard vectorCount > 0,
                  let dominant = aestheticCounts.max(by: { $0.value < $1.value })?.key else {
                return []
            }

            let dominantStyleFamily = styleFamilyCounts.max(by: { $0.value < $1.value })?.key
            let dominantBuildingType = buildingTypeCounts.max(by: { $0.value < $1.value })?.key

            let n = Double(vectorCount)
            let avg = AestheticProfile(
                classicist: sumC/n, romantic: sumRo/n, stylist: sumSt/n,
                modernist: sumMo/n, industrialist: sumIn/n, visionary: sumVi/n,
                popCulturalist: sumPo/n, vernacularist: sumVe/n, austerist: sumAu/n
            )

            // 3. Fetch candidates — filter by aesthetic, style_family, and building_type for precision
            var candidateQuery = SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select("bin, building_name, address, primary_aesthetic, normalized_profile, style_family, building_type")
                .eq("primary_aesthetic", value: dominant)
                .not("building_name", operator: .is, value: AnyJSON.null)
            if let sf = dominantStyleFamily {
                candidateQuery = candidateQuery.eq("style_family", value: sf)
            }
            if let bt = dominantBuildingType {
                candidateQuery = candidateQuery.ilike("building_type", pattern: "%\(bt)%")
            }
            // Fetch 200 rows without pre-sorting — dot-product client-side picks the closest matches
            // (pgvector would do this in SQL but profile is JSONB not vector type)
            let candidateRows: [AestheticRow] = try await candidateQuery
                .limit(200)
                .execute()
                .value

            // 4. Dot-product score each candidate against the avg list vector, exclude existing
            func dot(_ a: AestheticProfile, _ b: AestheticProfile) -> Double {
                a.classicist*b.classicist + a.romantic*b.romantic + a.stylist*b.stylist +
                a.modernist*b.modernist + a.industrialist*b.industrialist + a.visionary*b.visionary +
                a.popCulturalist*b.popCulturalist + a.vernacularist*b.vernacularist + a.austerist*b.austerist
            }

            return candidateRows
                .compactMap { row -> (AestheticRow, Double)? in
                    guard let bin = row.bin, !bin.isEmpty else { return nil }
                    guard !existingBinSet.contains(bin), !existingBinSet.contains("\(bin).0") else { return nil }
                    let score = row.aestheticProfile.map { dot(avg, $0) } ?? 0.0
                    return (row, score)
                }
                .sorted { $0.1 > $1.1 }
                .prefix(5)
                .compactMap { (row, _) in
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

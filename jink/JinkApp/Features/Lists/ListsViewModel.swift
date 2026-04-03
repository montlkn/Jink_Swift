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
        // For architect search use expanded query with word-boundary patterns
        let archExpanded = expandedQuery
        let archPatterns = ["%\(archExpanded)%", "\(archExpanded) %", "% \(archExpanded) %"]
        let archPattern = archPatterns[0] // primary pattern; DB ilike with expanded name
        let select = "bin, building_name, address"
        let db = SupabaseService.shared.buildingsClient!

        do {
            // Fire DB searches and Gemini interpretation in parallel
            async let nameRows: [BuildingSearchRow] = db
                .from("buildings_full_merge_scanning").select(select)
                .ilike("building_name", pattern: pattern).limit(25).execute().value
            async let architectRows: [BuildingSearchRow] = db
                .from("buildings_full_merge_scanning").select(select)
                .ilike("architect", pattern: archPattern).limit(25).execute().value
            async let addressRows: [BuildingSearchRow] = db
                .from("buildings_full_merge_scanning").select(select)
                .ilike("address", pattern: pattern).limit(15).execute().value
            async let geminiVector: [String: Double] = GeminiService.interpretQuery(query)

            let (nr, ar, adr, targetVector) = try await (nameRows, architectRows, addressRows, geminiVector)

            // Deduplicate by bin, name matches ranked first
            var seen = Set<String>()
            var merged: [BuildingSearchRow] = []
            for row in nr + ar + adr {
                guard let bin = row.bin, !bin.isEmpty, seen.insert(bin).inserted else { continue }
                merged.append(row)
            }

            // If no text matches but Gemini returned a vector, do a semantic fallback query
            if merged.isEmpty, !targetVector.isEmpty {
                let dominantAesthetic = targetVector.max(by: { $0.value < $1.value })?.key
                if let aesthetic = dominantAesthetic {
                    // Map Gemini key to DB primary_aesthetic value
                    let aestheticMap: [String: String] = [
                        "classicist": "Classicist", "romantic": "Romantic", "stylist": "Stylist",
                        "modernist": "Modernist", "industrialist": "Industrialist", "visionary": "Visionary",
                        "popCulturalist": "Pop Culturalist", "vernacularist": "Vernacularist", "austerist": "Austerist"
                    ]
                    if let dbAesthetic = aestheticMap[aesthetic] {
                        let fallbackRows: [BuildingSearchRow] = (try? await db
                            .from("buildings_full_merge_scanning").select(select)
                            .eq("primary_aesthetic", value: dbAesthetic)
                            .not("building_name", operator: .is, value: AnyJSON.null)
                            .order("bin", ascending: true)
                            .limit(20).execute().value) ?? []
                        for row in fallbackRows {
                            guard let bin = row.bin, !bin.isEmpty, seen.insert(bin).inserted else { continue }
                            merged.append(row)
                        }
                    }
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

            enum CodingKeys: String, CodingKey {
                case bin, address
                case buildingName = "building_name"
                case primaryAesthetic = "primary_aesthetic"
                case aestheticProfile = "normalized_profile"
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
            }
        }

        do {
            // 1. Fetch profiles for buildings already in the list (bin stored as float in DB)
            let binSuffixed = existingBins.map { "\($0).0" }
            let allBins = existingBins + binSuffixed
            let existingBinSet = Set(allBins)

            let listRows: [AestheticRow] = try await SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select("bin, primary_aesthetic, normalized_profile")
                .in("bin", values: allBins)
                .execute()
                .value

            guard !listRows.isEmpty else { return [] }

            // 2. Average the aesthetic vectors across all list buildings
            var sumC = 0.0, sumRo = 0.0, sumSt = 0.0, sumMo = 0.0, sumIn = 0.0
            var sumVi = 0.0, sumPo = 0.0, sumVe = 0.0, sumAu = 0.0
            var vectorCount = 0
            var aestheticCounts: [String: Int] = [:]

            for row in listRows {
                if let p = row.aestheticProfile {
                    // AestheticProfile decoder already divides DB 0–100 values by 100
                    sumC += p.classicist; sumRo += p.romantic; sumSt += p.stylist
                    sumMo += p.modernist; sumIn += p.industrialist; sumVi += p.visionary
                    sumPo += p.popCulturalist; sumVe += p.vernacularist; sumAu += p.austerist
                    vectorCount += 1
                }
                if let a = row.primaryAesthetic, !a.isEmpty { aestheticCounts[a, default: 0] += 1 }
            }

            guard vectorCount > 0,
                  let dominant = aestheticCounts.max(by: { $0.value < $1.value })?.key else {
                return []
            }

            let n = Double(vectorCount)
            let avg = AestheticProfile(
                classicist: sumC/n, romantic: sumRo/n, stylist: sumSt/n,
                modernist: sumMo/n, industrialist: sumIn/n, visionary: sumVi/n,
                popCulturalist: sumPo/n, vernacularist: sumVe/n, austerist: sumAu/n
            )

            // 3. Fetch candidates from DB with same dominant aesthetic — ordered for determinism
            let candidateRows: [AestheticRow] = try await SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select("bin, building_name, address, primary_aesthetic, normalized_profile")
                .eq("primary_aesthetic", value: dominant)
                .not("building_name", operator: .is, value: AnyJSON.null)
                .order("bin", ascending: true)
                .limit(80)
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

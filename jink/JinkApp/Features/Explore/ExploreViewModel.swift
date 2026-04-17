import Foundation
import CoreLocation
import Supabase
import MapKit

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10.0, Double(places))
        return (self * factor).rounded() / factor
    }
}

@Observable
@MainActor
final class ExploreViewModel {
    var buildings: [Building] = []
    var searchResults: [Building] = []
    var searchSuggestions: [Building] = []
    var selectedBuilding: Building? = nil
    var isLoading = false
    var userAestheticVector: [String: Double] = [:]
    var loadCenter: CLLocationCoordinate2D?

    // Lore layer
    var loreItems: [LoreItem] = []
    var loreEvents: [LoreEvent] = []
    var plaques: [PlaqueMark] = []
    var raEvents: [RAEvent] = []
    var showWikipedia = false
    var showLoreEvents = false
    var showPlaques = false
    var showResidentAdvisor = false
    var activeLoreCategories: Set<LoreEvent.Category> = Set(LoreEvent.Category.allCases)

    var filteredLoreEvents: [LoreEvent] {
        loreEvents.filter { activeLoreCategories.contains($0.category) }
    }

    func loadLoreItems(near coord: CLLocationCoordinate2D) async {
        guard showWikipedia || showLoreEvents || showPlaques || showResidentAdvisor else { return }
        async let wikipedia = LoreService.shared.fetchLoreItems(near: coord)
        async let events   = LoreService.shared.fetchLoreEvents(near: coord)
        async let plaquesFetch = LoreService.shared.fetchPlaques(near: coord)
        async let raFetch = RAService.shared.fetchEvents(near: coord)

        if showWikipedia   { loreItems = await wikipedia }     else { _ = await wikipedia }
        if showLoreEvents  { loreEvents = await events }       else { _ = await events }
        if showPlaques     { plaques = await plaquesFetch }    else { _ = await plaquesFetch }
        if showResidentAdvisor { raEvents = await raFetch }    else { _ = await raFetch }
    }

    func load(near coordinate: CLLocationCoordinate2D, userId: String? = nil) async {
        isLoading = true
        defer { isLoading = false }
        loadCenter = coordinate
        searchResults = [] // Clear search results when just browsing

        // Pre-populate from in-memory cache for instant map render
        let cached = GPSGridCacheService.shared.allBuildings
        if !cached.isEmpty {
            buildings = cached
        }

        // Run profile fetch and building fetch in parallel
        async let profileFetch: Void = {
            if let uid = userId { await self.fetchUserProfile(userId: uid) }
        }()

        do {
            let params: [String: AnyJSON] = [
                "lat": .double(coordinate.latitude),
                "lng": .double(coordinate.longitude),
                "radius_km": .double(2.0),
                "max_results": .integer(150)
            ]
            
            struct BuildingRow: Decodable {
                let bin: String?
                let bbl: String?
                let building_name: String?
                let address: String?
                let style: String?
                let storytelling: String?
                let primary_aesthetic: String?
                let geocoded_lat: String?
                let geocoded_lng: String?
                let architect: String?
                let year_built: String?
                let mat_prim: String?
                let normalized_profile: AnyValue?
            }
            
            let rows: [BuildingRow] = try await SupabaseService.shared.buildingsClient
                .rpc("nearby_buildings", params: params)
                .execute()
                .value
            
            let nearby = rows.compactMap { row -> Building? in
                guard let bLat = row.geocoded_lat.flatMap(Double.init),
                      let bLng = row.geocoded_lng.flatMap(Double.init) else { return nil }
                let name = (row.building_name != nil && row.building_name != "0" && !row.building_name!.isEmpty)
                    ? row.building_name! : row.address ?? "Building"
                return Building.placeholder(
                    bin: row.bin ?? "", bbl: row.bbl, name: name,
                    address: row.address ?? "", latitude: bLat, longitude: bLng,
                    primaryAesthetic: row.primary_aesthetic, secondaryAesthetic: nil,
                    storytelling: row.storytelling, style: row.style, yearBuilt: row.year_built,
                    architect: row.architect, materials: row.mat_prim,
                    aestheticProfile: buildAestheticProfile(from: row.normalized_profile)
                )
            }
            
            // Deduplicate by BIN (primary key) — O(n) via dictionary
            var seen = [String: Building]()
            for b in nearby {
                let key = b.bin
                if let existing = seen[key] {
                    if (b.description?.count ?? 0) > (existing.description?.count ?? 0) { seen[key] = b }
                } else {
                    seen[key] = b
                }
            }
            let uniqueBuildings = Array(seen.values)
            
            print("[ExploreViewModel]  fetched \(uniqueBuildings.count) unique buildings via RPC (from \(nearby.count) raw)")
            buildings = uniqueBuildings
            GPSGridCacheService.shared.mergeBuildings(uniqueBuildings)
        } catch {
            print("[ExploreViewModel]  nearby_buildings RPC failed: \(error)")
        }

        await profileFetch
    }

    enum AnyValue: Decodable {
        case string(String)
        case dictionary([String: Double])
        case fallback

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let dictValue = try? container.decode([String: Double].self) {
                self = .dictionary(dictValue)
            } else if let stringValue = try? container.decode(String.self) {
                self = .string(stringValue)
            } else {
                self = .fallback
            }
        }
    }

    private func fetchUserProfile(userId: String) async {
        do {
            struct AestheticRow: Decodable {
                let normalizedScores: AnyValue?
                enum CodingKeys: String, CodingKey { case normalizedScores = "normalized_scores" }
            }
            let rows: [AestheticRow] = try await SupabaseService.shared.client
                .from("user_aesthetic_profiles")
                .select("normalized_scores")
                .eq("user_id", value: userId)
                .execute()
                .value
            
            guard let val = rows.first?.normalizedScores else {
                return
            }

            var dict: [String: Double] = [:]
            switch val {
            case .string(let str):
                if let data = str.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Double] {
                    dict = parsed
                }
            case .dictionary(let d):
                dict = d
            case .fallback:
                break
            }

            var vec: [String: Double] = [:]
            for (key, val) in dict {
                let normalizedKey = key.lowercased()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: " ", with: "")
                    .replacingOccurrences(of: "_", with: "")
                
                vec[normalizedKey] = val > 1.0 ? val / 100.0 : val
            }
            userAestheticVector = vec
            print("[ExploreViewModel]  fetchUserProfile loaded vector: \(vec.count) keys")
        } catch {
            print("[ExploreViewModel]  fetchUserProfile failed: \(error)")
        }
    }

    func matchScore(for building: Building) -> Double {
        guard !userAestheticVector.isEmpty else { return 0 }
        let score = calculateScore(for: building, against: userAestheticVector)
        // Extremely generous power curve (pow ^ 0.25)
        return pow(score, 0.25)
    }

    // MARK: - Quick Search (suggestions dropdown, name-only, no Gemini)

    func quickSearch(query: String) async {
        guard query.count >= 2 else { searchSuggestions = []; return }
        let pattern = "%\(query)%"
        guard let results: [Building] = try? await SupabaseService.shared.buildingsClient!
            .from("buildings_full_merge_scanning")
            .select("bin, building_name, address, geocoded_lat, geocoded_lng, primary_aesthetic, style")
            .or("building_name.ilike.\(pattern),address.ilike.\(pattern),architect.ilike.\(pattern),style.ilike.\(pattern)")
            .not("geocoded_lat", operator: .is, value: AnyJSON.null)
            .limit(6)
            .execute()
            .value else { return }
        searchSuggestions = results
    }

    // MARK: - Search

    /// Converts an aesthetic dict to a 9-element array in canonical DB column order.
    nonisolated private func orderedVector(_ v: [String: Double]) -> [Double] {
        let keys = ["classicist","romantic","stylist","modernist","industrialist",
                    "visionary","popCulturalist","vernacularist","austerist"]
        return keys.map { v[$0] ?? 0.0 }
    }

    /// Normalizes a street address for loose matching (lowercase, abbreviate, strip punctuation).
    private func normalizeAddr(_ s: String) -> String {
        s.lowercased()
         .replacingOccurrences(of: "street", with: "st")
         .replacingOccurrences(of: "avenue", with: "ave")
         .replacingOccurrences(of: "boulevard", with: "blvd")
         .components(separatedBy: .punctuationCharacters).joined()
         .components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func fetchByArchitecturalQuery(_ archQuery: String, fields: String, table: String) async -> [Building] {
        let terms = archQuery.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let orClauses = terms.flatMap { term -> [String] in
            let p = "%\(term)%"
            return ["architect.ilike.\(p)", "style.ilike.\(p)", "building_name.ilike.\(p)"]
        }.joined(separator: ",")
        return (try? await SupabaseService.shared.buildingsClient
            .from(table).select(fields)
            .or(orClauses)
            .not("geocoded_lat", operator: .is, value: AnyJSON.null)
            .limit(40).execute().value) ?? []
    }

    func search(query: String, center: CLLocationCoordinate2D? = nil) async {
        guard !query.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }

        let searchCenter = center ?? loadCenter ?? CLLocationCoordinate2D(latitude: 40.7128, longitude: -74.0060)
        let cleanQuery = query.trimmingCharacters(in: .whitespaces)
        let queryLower = cleanQuery.lowercased()

        let fields = "bin, bbl, building_name, address, architect, year_built, style, storytelling, landmark, mat_prim, building_type, geocoded_lat, geocoded_lng, primary_aesthetic, secondary_aesthetic, normalized_profile"
        let table = "buildings_full_merge_scanning"

        // 1. Interpret query and kick off POI search concurrently
        async let interpretFetch = GeminiService.interpretQueryFull(cleanQuery)

            let interpretation = await interpretFetch

            // 2. Kick off POI search + all four building query tracks concurrently
            let aestheticVec = interpretation.aestheticVector

            // Track A: architectural/style ilike (architect, style, building_name)
            async let trackA: [Building] = {
                guard let archQuery = interpretation.architecturalQuery, !archQuery.isEmpty else { return [] }
                return await self.fetchByArchitecturalQuery(archQuery, fields: fields, table: table)
            }()

            // Track B: style_family exact match — fast indexed column, no vector needed
            async let trackB: [Building] = {
                guard let sf = interpretation.styleFamily else { return [] }
                return (try? await SupabaseService.shared.buildingsClient
                    .from(table).select(fields)
                    .eq("style_family", value: sf)
                    .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                    .limit(60).execute().value) ?? []
            }()

            // Track C: vector RPC (bonus — kept but not load-bearing)
            // Pre-compute on MainActor before handing off to async let closure
            let vecForRPC = orderedVector(aestheticVec)
            let vecJSONForRPC = AnyJSON.array(vecForRPC.map { .double($0) })
            let vecRadiusKm = interpretation.poiQuery != nil ? 3.0 : 5.0
            async let trackC: [Building] = {
                guard !aestheticVec.isEmpty else { return [] }
                let params: [String: AnyJSON] = [
                    "query_vector": vecJSONForRPC,
                    "center_lat": .double(searchCenter.latitude),
                    "center_lng": .double(searchCenter.longitude),
                    "radius_km": .double(vecRadiusKm)
                ]
                print("[ExploreViewModel] [vector] query='\(cleanQuery)' vec=\(vecForRPC.map { String(format: "%.2f", $0) })")
                struct VectorRow: Decodable {
                    let bin: String?; let bbl: String?; let building_name: String?; let address: String?
                    let architect: String?; let year_built: String?; let style: String?; let storytelling: String?
                    let landmark: String?; let mat_prim: String?; let building_type: String?
                    let geocoded_lat: String?; let geocoded_lng: String?
                    let primary_aesthetic: String?; let secondary_aesthetic: String?
                    let normalized_profile: AnyValue?; let similarity: Double?
                }
                let rows: [VectorRow] = (try? await SupabaseService.shared.buildingsClient
                    .rpc("search_buildings_by_vector", params: params).execute().value) ?? []
                print("[ExploreViewModel] [vector] returned \(rows.count)")
                return rows.compactMap { row -> Building? in
                    guard let bLat = row.geocoded_lat.flatMap(Double.init),
                          let bLng = row.geocoded_lng.flatMap(Double.init) else { return nil }
                    let name = (row.building_name != nil && row.building_name != "0" && !row.building_name!.isEmpty)
                        ? row.building_name! : row.address ?? "Building"
                    return Building.placeholder(bin: row.bin ?? "", bbl: row.bbl, name: name,
                        address: row.address ?? "", latitude: bLat, longitude: bLng,
                        primaryAesthetic: row.primary_aesthetic, secondaryAesthetic: row.secondary_aesthetic,
                        storytelling: row.storytelling, style: row.style, yearBuilt: row.year_built,
                        architect: row.architect, materials: row.mat_prim,
                        aestheticProfile: buildAestheticProfile(from: row.normalized_profile))
                }
            }()

            // Track D: broad ilike safety net — always runs
            async let trackD: [Building] = {
                let p = "%\(cleanQuery)%"
                return (try? await SupabaseService.shared.buildingsClient
                    .from(table).select(fields)
                    .or("building_name.ilike.\(p),address.ilike.\(p),architect.ilike.\(p),style.ilike.\(p),mat_prim.ilike.\(p)")
                    .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                    .limit(40).execute().value) ?? []
            }()

            // Await all four tracks and merge — arch results rank first
            let (a, b, c, d) = await (trackA, trackB, trackC, trackD)
            print("[ExploreViewModel] tracks: A=\(a.count) B=\(b.count) C=\(c.count) D=\(d.count)")
            var results: [Building] = []
            var seenBins = Set<String>()
            for building in a + b + c + d {
                if seenBins.insert(building.bin).inserted { results.append(building) }
            }
            print("[ExploreViewModel] merged \(results.count) unique buildings")

            // 3. Apply structured filters (material, year, building type, style)
            let materials = interpretation.materialKeywords.map { $0.lowercased() }
            let buildingTypes = interpretation.buildingTypeKeywords.map { $0.lowercased() }
            // Parse comma-separated architecturalQuery into style terms for soft post-filter
            let styleTerms: [String] = interpretation.architecturalQuery
                .map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } } ?? []

            if !materials.isEmpty || interpretation.yearFrom != nil || interpretation.yearTo != nil || !buildingTypes.isEmpty {
                results = results.filter { bld in
                    // Material filter
                    if !materials.isEmpty {
                        let mat = (bld.materials ?? "").lowercased()
                        if !materials.contains(where: { mat.contains($0) }) { return false }
                    }
                    // Year filter
                    if let from = interpretation.yearFrom, let yearStr = bld.yearBuilt, let year = Int(yearStr.replacingOccurrences(of: ".0", with: "")) {
                        if year < from { return false }
                    }
                    if let to = interpretation.yearTo, let yearStr = bld.yearBuilt, let year = Int(yearStr.replacingOccurrences(of: ".0", with: "")) {
                        if year > to { return false }
                    }
                    // Building type filter
                    if !buildingTypes.isEmpty {
                        let bType = (bld.use ?? "").lowercased()
                        if !buildingTypes.contains(where: { bType.contains($0) || $0.contains(bType) }) { return false }
                    }
                    return true
                }
                print("[ExploreViewModel] After structured filters: \(results.count) buildings (mat=\(materials) year=\(interpretation.yearFrom?.description ?? "-")–\(interpretation.yearTo?.description ?? "-") type=\(buildingTypes))")
            }

            // Soft style filter — if style terms present and we have >10 results, prefer matches
            // Guard: don't apply if it would eliminate architectural ilike results (track A)
            if !styleTerms.isEmpty && results.count > 10 {
                let styleMatches = results.filter { b in
                    let bStyle = (b.style ?? "").lowercased()
                    let bArch = (b.architect ?? "").lowercased()
                    return styleTerms.contains(where: { bStyle.contains($0) || bArch.contains($0) })
                }
                if styleMatches.count >= a.count && !styleMatches.isEmpty { results = styleMatches }
            }

            // 3b. No-results citywide fallback — ilike without geo restriction
            if results.isEmpty {
                print("[ExploreViewModel] All tracks returned 0 — citywide ilike fallback")
                let p = "%\(cleanQuery)%"
                async let cwArch: [Building] = {
                    guard let archQuery = interpretation.architecturalQuery, !archQuery.isEmpty else { return [] }
                    return await self.fetchByArchitecturalQuery(archQuery, fields: fields, table: table)
                }()
                async let cwIlike: [Building] = (try? await SupabaseService.shared.buildingsClient
                    .from(table).select(fields)
                    .or("building_name.ilike.\(p),architect.ilike.\(p),style.ilike.\(p)")
                    .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                    .limit(40).execute().value) ?? []
                let (cwa, cwi) = await (cwArch, cwIlike)
                var cwSeen = Set<String>()
                var cwMerged: [Building] = []
                for building in cwa + cwi {
                    if cwSeen.insert(building.bin).inserted { cwMerged.append(building) }
                }
                results = cwMerged
                print("[ExploreViewModel] Citywide ilike fallback: \(results.count) buildings")
            }

            // 4. POI filter — for each style-matched building, check if MapKit finds the POI inside it
            // Style is primary; POI is a filter applied on top of style results
            if let poiQuery = interpretation.poiQuery, !results.isEmpty {
                let candidates = results  // check all style buildings, not just nearest 20
                print("[ExploreViewModel] POI filter '\(poiQuery)' against \(candidates.count) style buildings")

                // Fire all MapKit searches concurrently — one per candidate building
                var matched: [(Building, String?)] = []
                await withTaskGroup(of: (Building, String?)?.self) { group in
                    for building in candidates {
                        group.addTask {
                            guard let lat = building.latitude, let lng = building.longitude else { return nil }
                            let bLoc = CLLocation(latitude: lat, longitude: lng)
                            let req = MKLocalSearch.Request()
                            req.naturalLanguageQuery = poiQuery
                            req.region = MKCoordinateRegion(
                                center: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                                latitudinalMeters: 80, longitudinalMeters: 80)
                            guard let items = try? await MKLocalSearch(request: req).start().mapItems else { return nil }
                            let hit = items.first {
                                let pLoc = CLLocation(latitude: $0.placemark.coordinate.latitude,
                                                      longitude: $0.placemark.coordinate.longitude)
                                let dist = bLoc.distance(from: pLoc)
                                return dist <= 40
                            }
                            if let hit {
                                print("[ExploreViewModel] ✓ '\(building.name ?? building.address ?? building.bin)' has '\(hit.name ?? "?")' at \(String(format: "%.0f", bLoc.distance(from: CLLocation(latitude: hit.placemark.coordinate.latitude, longitude: hit.placemark.coordinate.longitude))))m")
                            }
                            return hit.map { (building, $0.name ?? poiQuery) }
                        }
                    }
                    for await result in group {
                        if let (bld, venueName) = result {
                            matched.append((bld, venueName))
                        }
                    }
                }

                print("[ExploreViewModel] POI filter: \(matched.count)/\(candidates.count) buildings have '\(poiQuery)' inside")
                if matched.isEmpty {
                    print("[ExploreViewModel] No POI matches — showing style results unfiltered")
                    // results unchanged — fall through to ranking
                } else {
                    results = matched.map { (bld, venue) in
                        var tagged = bld
                        tagged.poiName = venue
                        return tagged
                    }
                }
            }

            // 4. Ranking
            let mapCenter = CLLocation(latitude: searchCenter.latitude, longitude: searchCenter.longitude)
            let vectorToMatch = aestheticVec.isEmpty ? userAestheticVector : aestheticVec
            let hasPOI = interpretation.poiQuery != nil

            results.sort { b1, b2 in
                if hasPOI {
                    let d1 = b1.latitude.map { mapCenter.distance(from: CLLocation(latitude: $0, longitude: b1.longitude ?? 0)) } ?? Double.infinity
                    let d2 = b2.latitude.map { mapCenter.distance(from: CLLocation(latitude: $0, longitude: b2.longitude ?? 0)) } ?? Double.infinity
                    if abs(d1 - d2) > 15 { return d1 < d2 }
                }
                let n1 = b1.name?.lowercased() ?? ""
                let n2 = b2.name?.lowercased() ?? ""
                let exact1 = n1 == queryLower ? 1 : 0
                let exact2 = n2 == queryLower ? 1 : 0
                if exact1 != exact2 { return exact1 > exact2 }
                let match1 = calculateScore(for: b1, against: vectorToMatch)
                let match2 = calculateScore(for: b2, against: vectorToMatch)
                if abs(match1 - match2) > 0.05 { return match1 > match2 }
                let d1 = b1.latitude.map { mapCenter.distance(from: CLLocation(latitude: $0, longitude: b1.longitude ?? 0)) } ?? Double.infinity
                let d2 = b2.latitude.map { mapCenter.distance(from: CLLocation(latitude: $0, longitude: b2.longitude ?? 0)) } ?? Double.infinity
                return d1 < d2
            }

        buildings = results
        searchResults = Array(results.prefix(20))
    }

    nonisolated private func buildAestheticProfile(from val: AnyValue?) -> AestheticProfile? {
        guard let val else { return nil }
        var dict: [String: Double] = [:]
        switch val {
        case .string(let str):
            if let data = str.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (k, v) in parsed {
                    if let d = v as? Double { dict[k] = d }
                    else if let s = v as? String, let d = Double(s) { dict[k] = d }
                }
            }
        case .dictionary(let d): dict = d
        case .fallback: break
        }
        guard !dict.isEmpty else { return nil }
        let sum = dict.values.reduce(0, +)
        let factor = sum > 1.0 ? sum : 1.0
        func score(_ key: String) -> Double {
            let raw = dict[key] ?? 0.0
            return sum > 1.0 ? raw / factor : raw
        }
        return AestheticProfile(
            classicist: score("classicist"), romantic: score("romantic"), stylist: score("stylist"),
            modernist: score("modernist"), industrialist: score("industrialist"), visionary: score("visionary"),
            popCulturalist: score("pop_culturalist"), vernacularist: score("vernacularist"), austerist: score("austerist")
        )
    }

    private func calculateScore(for building: Building, against vector: [String: Double]) -> Double {
        var rawScore = 0.0
        if let profile = building.aestheticProfile {
            var dot = 0.0
            for item in profile.all {
                let key = item.name.lowercased()
                    .replacingOccurrences(of: " ", with: "")
                    .replacingOccurrences(of: "_", with: "")
                dot += item.score * (vector[key] ?? 0)
            }
            rawScore = dot
        } else {
            let aesthetic = (building.primaryAesthetic ?? building.style)?.lowercased() ?? ""
            
            func bucketMatch(_ keywords: [String], _ key: String) -> Double {
                for k in keywords { if aesthetic.contains(k) { return vector[key] ?? 0 } }
                return 0
            }
            
            rawScore = [
                bucketMatch(["vernacular", "local", "colonial", "neighborhood", "garden", "revival", "brick", "wood"], "vernacularist"),
                bucketMatch(["modern", "international", "steel", "glass"], "modernist"),
                bucketMatch(["classic", "beaux", "greek", "roman", "renaissance", "stone", "marble"], "classicist"),
                bucketMatch(["gothic", "tudor", "romantic", "queen anne", "atmospheric"], "romantic"),
                bucketMatch(["deco", "nouveau", "stylist", "elegant", "decorative"], "stylist"),
                bucketMatch(["industrial", "factory", "warehouse", "exposed"], "industrialist"),
                bucketMatch(["visionary", "future", "experimental"], "visionary"),
                bucketMatch(["minimal", "brutalist", "austerist", "simple", "concrete"], "austerist")
            ].max() ?? 0
        }
        
        if let lm = building.landmark, !lm.isEmpty, lm.lowercased() != "0", lm.lowercased() != "none" {
            rawScore += 0.05
        }
        return min(max(rawScore, 0), 1)
    }
}

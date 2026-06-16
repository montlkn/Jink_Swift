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

struct BuildingHint: Identifiable {
    let id: String  // bin
    let name: String
    let style: String?
    let lat: Double?
    let lng: Double?
}

/// Construction-era buckets for the map's year-built filter. Breakpoints
/// follow standard NYC architectural periods. `range == nil` means open-ended.
enum Era: String, CaseIterable, Hashable {
    case pre1900, prewar, midcentury, contemporary

    var label: String {
        switch self {
        case .pre1900:      return "pre-1900"
        case .prewar:       return "prewar"
        case .midcentury:   return "midcentury"
        case .contemporary: return "contemporary"
        }
    }

    var icon: String {
        switch self {
        case .pre1900:      return "building.columns"
        case .prewar:       return "building.2"
        case .midcentury:   return "building"
        case .contemporary: return "building.fill"
        }
    }

    /// Inclusive lower bound / exclusive upper bound, evaluated in `contains`.
    func contains(year: Int) -> Bool {
        switch self {
        case .pre1900:      return year < 1900
        case .prewar:       return year >= 1900 && year < 1945
        case .midcentury:   return year >= 1945 && year < 1975
        case .contemporary: return year >= 1975
        }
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

    // Search cancellation
    private var currentSearchTask: Task<Void, Never>?
    private var currentSuggestionTask: Task<Void, Never>?
    private var currentToken: UUID = UUID()

    // Client-side name index for instant suggestions
    private var hintIndex: [BuildingHint] = []
    private var hintIndexLoaded = false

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

    // Forgotten City layer. When false (default), demolished/unbuilt/
    // transformed entries are hidden from the map even if `showLoreEvents`
    // is on. When true, ghost entries render alongside extant ones with the
    // dashed-outline pin treatment.
    var showForgottenCity = false

    // Map building filter — construction era. All-on means no filtering.
    var activeEras: Set<Era> = Set(Era.allCases)

    /// True when every era is selected (the no-op fast path).
    var allErasActive: Bool { activeEras.count == Era.allCases.count }

    /// Filter `buildings` by `activeEras`. Buildings whose year is missing or
    /// unparseable always pass — we never hide a building just because its
    /// construction date is unknown. When all eras are active, returns the
    /// input untouched.
    func filteredByEra(_ buildings: [Building]) -> [Building] {
        guard !allErasActive else { return buildings }
        return buildings.filter { b in
            guard let yStr = b.yearBuilt,
                  let year = Int(yStr.prefix(while: { $0.isNumber })),
                  year > 0 else { return true }
            return activeEras.contains { $0.contains(year: year) }
        }
    }

    var grokLiveText: String = ""
    var grokLiveStreaming: Bool = false
    var loreSearchResults: [LoreItem] = []
    // POI-only results when MapKit found venues but none matched a DB building
    var poiOnlyItems: [MKMapItem] = []
    // Semantic venue results (FSQ + building provenance) from the backend — the
    // "original midcentury bar" moat. Leads the carousel for POI/venue queries.
    var venueHits: [VenueHit] = []

    var filteredLoreEvents: [LoreEvent] {
        loreEvents.filter {
            activeLoreCategories.contains($0.category)
                && (showForgottenCity || !$0.status.isGhost)
        }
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
        searchResults = []
        Task { await SearchQueryInterpreter.warmUp() }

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
                "radius_km": .double(2.5),
                "max_results": .integer(400)
            ]
            
            struct BuildingRow: Decodable {
                let bin: String?
                let bbl: String?
                let building_name: String?
                let address: String?
                let style: String?
                let storytelling: String?
                let primary_aesthetic: String?
                let secondary_aesthetic: String?
                let geocoded_lat: String?
                let geocoded_lng: String?
                let architect: String?
                let year_built: String?
                let mat_prim: String?
                let building_type: String?
                let landmark: String?
                let historic_district: String?
                let borough: String?
                let hero_image_url: String?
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
                    primaryAesthetic: row.primary_aesthetic, secondaryAesthetic: row.secondary_aesthetic,
                    storytelling: row.storytelling, style: row.style, yearBuilt: row.year_built,
                    architect: row.architect, materials: row.mat_prim,
                    use: row.building_type, landmark: row.landmark,
                    historicDistrict: row.historic_district, borough: row.borough,
                    heroImageUrl: row.hero_image_url,
                    aestheticProfile: buildAestheticProfile(from: row.normalized_profile)
                )
            }
            
            // Collapse junk-named duplicate BIN rows into their real-named sibling (same BBL ≤150m, or
            // cross-BBL same address ≤150m corroborated by architect/year).
            let dedup = Building.dedupTwoPass(nearby)
            let uniqueBuildings = dedup.result
            for line in dedup.merges { print(line) }

            print("[ExploreViewModel]  fetched \(uniqueBuildings.count) unique buildings via RPC (from \(nearby.count) raw, \(dedup.merges.count) merges)")
            buildings = uniqueBuildings
            GPSGridCacheService.shared.mergeBuildings(uniqueBuildings)
            for b in uniqueBuildings { BuildingCacheService.shared.prime(b) }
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

    // MARK: - Hint index (loaded once on first focus for instant suggestions)

    func loadHintIndex() async {
        guard !hintIndexLoaded else { return }
        hintIndexLoaded = true
        struct HintRow: Decodable {
            let bin: String?
            let building_name: String?
            let style_family: String?
            let geocoded_lat: String?
            let geocoded_lng: String?
        }
        guard let rows: [HintRow] = try? await SupabaseService.shared.buildingsClient
            .from("buildings_full_merge_scanning")
            .select("bin, building_name, style_family, geocoded_lat, geocoded_lng")
            .not("geocoded_lat", operator: .is, value: AnyJSON.null)
            .not("building_name", operator: .is, value: AnyJSON.null)
            .neq("building_name", value: "0")
            .neq("building_name", value: "")
            .limit(2000)
            .execute()
            .value else { return }
        hintIndex = rows.compactMap { row in
            guard let bin = row.bin, let name = row.building_name, !name.isEmpty else { return nil }
            return BuildingHint(
                id: bin,
                name: name,
                style: row.style_family,
                lat: row.geocoded_lat.flatMap(Double.init),
                lng: row.geocoded_lng.flatMap(Double.init)
            )
        }
        print("[ExploreViewModel] hint index loaded: \(hintIndex.count) entries")
    }

    // MARK: - Quick Search (instant client-side filter over hint index)

    func quickSearch(query: String) {
        currentSuggestionTask?.cancel()
        guard query.count >= 2 else { searchSuggestions = []; return }

        let q = query.lowercased()
        currentSuggestionTask = Task {
            guard !Task.isCancelled else { return }

            // If the index isn't loaded yet, fall back to a single lightweight DB call
            if hintIndex.isEmpty {
                guard let results: [Building] = try? await SupabaseService.shared.buildingsClient
                    .from("buildings_full_merge_scanning")
                    .select("bin, building_name, address, geocoded_lat, geocoded_lng, primary_aesthetic, style")
                    .ilike("building_name", value: "%\(query)%")
                    .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                    .limit(6)
                    .execute()
                    .value else { return }
                guard !Task.isCancelled else { return }
                searchSuggestions = results.dedupedByLot()
                return
            }

            // Client-side filter — no network, sub-frame latency
            var seen = Set<String>()
            var matches: [Building] = []
            for hint in hintIndex {
                guard hint.name.localizedCaseInsensitiveContains(q) else { continue }
                let key = hint.id.replacingOccurrences(of: ".0", with: "")
                guard seen.insert(key).inserted else { continue }
                guard let lat = hint.lat, let lng = hint.lng else { continue }
                matches.append(Building.placeholder(
                    bin: hint.id, bbl: nil, name: hint.name, address: "",
                    latitude: lat, longitude: lng,
                    primaryAesthetic: nil, secondaryAesthetic: nil,
                    storytelling: nil, style: hint.style, yearBuilt: nil,
                    architect: nil, materials: nil, use: nil,
                    landmark: nil, historicDistrict: nil, borough: nil,
                    heroImageUrl: nil, aestheticProfile: nil
                ))
                if matches.count == 6 { break }
            }
            guard !Task.isCancelled else { return }
            searchSuggestions = matches
        }
    }

    // MARK: - Batch photo fetch for search result carousel

    func batchFetchPhotos(bins: [String], userId: String) async -> [String: String] {
        guard !bins.isEmpty else { return [:] }
        let cleanBins = bins.map { $0.replacingOccurrences(of: ".0", with: "") }
        struct ScanRow: Decodable {
            let confirmedBin: String?
            let userPhotoUrl: String?
            enum CodingKeys: String, CodingKey {
                case confirmedBin = "confirmed_bin"
                case userPhotoUrl = "user_photo_url"
            }
        }
        guard let rows: [ScanRow] = try? await SupabaseService.shared.buildingsClient
            .from("scans")
            .select("confirmed_bin, user_photo_url")
            .eq("user_id", value: userId)
            .in("confirmed_bin", values: cleanBins)
            .not("user_photo_url", operator: .is, value: "null")
            .order("created_at", ascending: false)
            .limit(bins.count * 2)
            .execute()
            .value else { return [:] }
        var result: [String: String] = [:]
        for row in rows {
            guard let bin = row.confirmedBin, let url = row.userPhotoUrl, !url.isEmpty else { continue }
            if result[bin] == nil { result[bin] = url }
        }
        return result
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
            return ["architect.ilike.\(p)", "style.ilike.\(p)", "building_name.ilike.\(p)", "colloquial_names_text.ilike.\(p)"]
        }.joined(separator: ",")
        return (try? await SupabaseService.shared.buildingsClient
            .from(table).select(fields)
            .or(orClauses)
            .not("geocoded_lat", operator: .is, value: AnyJSON.null)
            .limit(40).execute().value) ?? []
    }

    func search(query: String, center: CLLocationCoordinate2D? = nil) async {
        guard !query.isEmpty else { return }

        // Cancel any in-flight search — prevents stale results overwriting fresh ones
        currentSearchTask?.cancel()
        let token = UUID()
        currentToken = token

        isLoading = true
        defer { if currentToken == token { isLoading = false } }
        poiOnlyItems = []
        venueHits = []

        let searchCenter = center ?? loadCenter ?? CLLocationCoordinate2D(latitude: 40.7128, longitude: -74.0060)
        let cleanQuery = query.trimmingCharacters(in: .whitespaces)
        let queryLower = cleanQuery.lowercased()

        let fields = "bin, bbl, building_name, address, architect, year_built, style, storytelling, landmark, mat_prim, building_type, geocoded_lat, geocoded_lng, primary_aesthetic, secondary_aesthetic, normalized_profile, colloquial_names"
        let table = "buildings_full_merge_scanning"

        // Fast path — plain-name lookups ("morgan library", "chrysler building",
        // "grand central terminal") should snap, not wait on the semantic
        // interpreter. Tries an indexed ILIKE against building_name first; if
        // it returns ≥3 hits, render those immediately. The slower semantic
        // tracks below still run and replace if they produce a better answer
        // within their own time. Heuristic for "plain name": ≤5 tokens, no
        // sentence punctuation, no obvious style/material keyword.
        let looksLikePlainName: Bool = {
            let tokens = cleanQuery.split(whereSeparator: { $0.isWhitespace })
            guard tokens.count <= 5, !cleanQuery.contains("?"), !cleanQuery.contains(",") else { return false }
            let semanticKeywords = ["near", "with", "in ", "art deco", "modern", "gothic", "best", "rooftop", "where"]
            let l = cleanQuery.lowercased()
            return !semanticKeywords.contains(where: { l.contains($0) })
        }()
        if looksLikePlainName {
            let pName = "%\(cleanQuery)%"
            let fast: [Building] = (try? await SupabaseService.shared.buildingsClient
                .from(table).select(fields)
                .or("building_name.ilike.\(pName),address.ilike.\(pName),colloquial_names_text.ilike.\(pName)")
                .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                .limit(20).execute().value) ?? []
            if fast.count >= 3, currentToken == token {
                let deduped = fast.dedupedByLot()
                buildings = deduped
                searchResults = Array(deduped.prefix(20))
                for b in deduped { BuildingCacheService.shared.prime(b) }
                print("[ExploreViewModel] fast-path name search returned \(deduped.count) — slower tracks may refine")
                // Don't return — fall through so the semantic interpreter can
                // enrich (e.g. POI matching for "morgan library cafe").
            }
        }

        // 1. Grok interpretation + raw ilike + semantic search fire simultaneously
        let p = "%\(cleanQuery)%"
        async let interpretFetch = SearchQueryInterpreter.interpret(cleanQuery)
        // Track S: semantic search (pgvector cosine over bge-small, server-side).
        // Ranks by MEANING, not substring luck. nil = backend down → tracks below
        // carry the search unchanged; [] = backend up, no hits → also harmless.
        async let trackS: [Building]? = SearchService.shared.search(
            query: cleanQuery, center: searchCenter, limit: 40
        )
        async let trackD: [Building] = (try? await SupabaseService.shared.buildingsClient
            .from(table).select(fields)
            .or("building_name.ilike.\(p),address.ilike.\(p),architect.ilike.\(p),style.ilike.\(p),mat_prim.ilike.\(p),colloquial_names_text.ilike.\(p)")
            .not("geocoded_lat", operator: .is, value: AnyJSON.null)
            .limit(40).execute().value) ?? []

        let interpretation = await interpretFetch
        let aestheticVec = interpretation.aestheticVector

        // Fire Grok live card in parallel for venue/POI queries — does not block DB tracks
        if SearchQueryInterpreter.needsGrokLiveCard(cleanQuery) {
            let liveQuery = cleanQuery
            let liveCenter = searchCenter
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.grokLiveText = ""
                self.grokLiveStreaming = true
                // Reverse geocode to neighborhood name so Grok answers about the right area
                let neighborhood = await resolveNeighborhood(liveCenter)
                await GrokService.streamResponse(
                    messages: [["role": "user", "content": "What are the best \(liveQuery) near \(neighborhood)? Name specific venues, their address, and the building they're in. Be concise."]],
                    maxTokens: 200,
                    onChunk: { @MainActor [weak self] chunk in self?.grokLiveText += chunk },
                    onComplete: { @MainActor [weak self] in self?.grokLiveStreaming = false },
                    onError: { @MainActor [weak self] _ in self?.grokLiveStreaming = false }
                )
            }
        } else {
            grokLiveText = ""
            grokLiveStreaming = false
        }

        // Track A: architectural/style ilike on Grok-expanded terms
        async let trackA: [Building] = {
            guard let archQuery = interpretation.architecturalQuery, !archQuery.isEmpty else { return [] }
            return await self.fetchByArchitecturalQuery(archQuery, fields: fields, table: table)
        }()

        // Track B: style_family exact match — fast indexed column
        async let trackB: [Building] = {
            guard let sf = interpretation.styleFamily else { return [] }
            return (try? await SupabaseService.shared.buildingsClient
                .from(table).select(fields)
                .eq("style_family", value: sf)
                .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                .limit(60).execute().value) ?? []
        }()

        // Await all tracks and merge — arch results rank first
        let (a, b, d) = await (trackA, trackB, trackD)
            print("[ExploreViewModel] tracks: A=\(a.count) B=\(b.count) D=\(d.count)")
            // Dedup within each track first so the A-track winner locks its lot slot before B/D add siblings.
            // Semantic hits lead — they're ranked by meaning, so they're the
            // strongest signal when the backend is up. ILIKE tracks (A/B/D)
            // follow as refinement + fallback. sDedup is [] if backend down.
            let sDedup = (await trackS ?? []).dedupedByLot()
            let aDedup = a.dedupedByLot()
            let bDedup = b.dedupedByLot()
            let dDedup = d.dedupedByLot()
            print("[ExploreViewModel] semantic track S=\(sDedup.count)")
            var results: [Building] = []
            var seenKeys = Set<String>()
            for building in sDedup + aDedup + bDedup + dDedup {
                if seenKeys.insert(building.dedupeKey).inserted { results.append(building) }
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
                    .or("building_name.ilike.\(p),architect.ilike.\(p),style.ilike.\(p),colloquial_names_text.ilike.\(p)")
                    .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                    .limit(40).execute().value) ?? []
                let (cwa, cwi) = await (cwArch, cwIlike)
                results = (cwa + cwi).dedupedByLot()
                print("[ExploreViewModel] Citywide ilike fallback: \(results.count) buildings")
            }

            // 3c. Colloquial-name Grok fallback. Fires when every ilike track
            // has come up empty — likely a famous building the user knows
            // by nickname (NYT Tower, Jenga, Lipstick, Vessel) that isn't
            // covered by the curated colloquial_names column yet. Ask Grok
            // to translate the nickname into canonical architect + address
            // + name, then re-run the ilike against those terms. Best-
            // effort: if Grok returns nothing usable, results stay empty
            // and the regular zero-state UI shows.
            if results.isEmpty, let expansion = await expandColloquialName(query: cleanQuery) {
                print("[ExploreViewModel] Grok colloquial expansion → name=\(expansion.canonicalName ?? "-") arch=\(expansion.architect ?? "-") addr=\(expansion.address ?? "-")")
                // Match ONLY on name/address — never architect alone. Architect
                // match is far too weak (a firm has dozens of buildings) and was
                // the path that let "David Chipperfield Architects" pull an
                // unrelated 57th-St building when Grok mis-expanded the address.
                var orParts: [String] = []
                if let n = expansion.canonicalName, !n.isEmpty {
                    let p = "%\(n)%"
                    orParts.append("building_name.ilike.\(p)")
                    orParts.append("colloquial_names_text.ilike.\(p)")
                }
                if let a = expansion.address, !a.isEmpty {
                    let p = "%\(a)%"
                    orParts.append("address.ilike.\(p)")
                }
                if !orParts.isEmpty {
                    let expanded: [Building] = (try? await SupabaseService.shared.buildingsClient
                        .from(table).select(fields)
                        .or(orParts.joined(separator: ","))
                        .not("geocoded_lat", operator: .is, value: AnyJSON.null)
                        .limit(20).execute().value) ?? []
                    // Distance-gate to the searched area. Grok's expansion is a
                    // guess; if it resolves to a building far from where the user
                    // is looking, it's almost certainly the wrong building. 2km
                    // covers a generous neighbourhood without crossing the city.
                    let mapCenter = CLLocation(latitude: searchCenter.latitude, longitude: searchCenter.longitude)
                    let gated = expanded.filter { b in
                        guard let lat = b.latitude, let lng = b.longitude else { return false }
                        return mapCenter.distance(from: CLLocation(latitude: lat, longitude: lng)) <= 2000
                    }
                    results = gated.dedupedByLot()
                    print("[ExploreViewModel] Grok fallback: \(expanded.count) raw → \(results.count) after distance-gate (≤2km of search center)")
                }
            }

            // 4. POI filter — one area-wide MapKit search, match each POI to its nearest building.
            // Building geocoords are centroids; POI coords are entrances — typical offset 50–200m in NYC.
            if let poiCategory = interpretation.poiCategory {
                // Semantic venue search leads — real FSQ venues ranked by vibe,
                // each carrying its host building's era. yearFrom/yearTo come from
                // the query interpretation ("midcentury"/"pre-war") → the moat: a
                // venue HARD-filtered to a building of that era.
                if let vh = await SearchService.shared.searchVenues(
                    query: cleanQuery, center: searchCenter, radiusMeters: 1500,
                    yearFrom: interpretation.yearFrom, yearTo: interpretation.yearTo, limit: 20
                ), currentToken == token {
                    venueHits = vh
                    print("[ExploreViewModel] semantic venues: \(vh.count) (era \(interpretation.yearFrom?.description ?? "-")–\(interpretation.yearTo?.description ?? "-"))")
                }

                let poiNLQuery: String = {
                    switch poiCategory {
                    case .nightlife:    return "bar"
                    case .cafe:         return "cafe"
                    case .restaurant:   return "restaurant"
                    case .museum:       return "museum"
                    case .library:      return "library"
                    case .hotel:        return "hotel"
                    case .movieTheater: return "theater"
                    default:            return interpretation.poiQuery ?? "place"
                    }
                }()

                let req = MKLocalSearch.Request()
                req.naturalLanguageQuery = poiNLQuery
                req.pointOfInterestFilter = MKPointOfInterestFilter(including: [poiCategory])
                req.region = MKCoordinateRegion(center: searchCenter, latitudinalMeters: 1500, longitudinalMeters: 1500)
                req.resultTypes = .pointOfInterest

                let poiItems = (try? await MKLocalSearch(request: req).start().mapItems) ?? []
                print("[ExploreViewModel] POI area search '\(poiNLQuery)' returned \(poiItems.count) venues")

                // Always store all POI items for fallback carousel
                poiOnlyItems = Array(poiItems.prefix(10))

                // Pre-filter to buildings within 1.5km — style DB may have returned citywide matches
                let localResults = results.filter { b in
                    guard let lat = b.latitude, let lng = b.longitude else { return false }
                    return CLLocation(latitude: lat, longitude: lng)
                        .distance(from: CLLocation(latitude: searchCenter.latitude, longitude: searchCenter.longitude)) <= 1500
                }

                // Match each building to its nearest POI within 200m (entrance offset tolerance)
                var matched: [(Building, String?)] = []
                for building in localResults {
                    guard let lat = building.latitude, let lng = building.longitude else { continue }
                    let bLoc = CLLocation(latitude: lat, longitude: lng)
                    if let nearest = poiItems.min(by: {
                        bLoc.distance(from: CLLocation(latitude: $0.placemark.coordinate.latitude, longitude: $0.placemark.coordinate.longitude)) <
                        bLoc.distance(from: CLLocation(latitude: $1.placemark.coordinate.latitude, longitude: $1.placemark.coordinate.longitude))
                    }) {
                        let dist = bLoc.distance(from: CLLocation(latitude: nearest.placemark.coordinate.latitude, longitude: nearest.placemark.coordinate.longitude))
                        if dist <= 200 {
                            print("[ExploreViewModel] ✓ '\(building.name ?? building.bin)' ↔ '\(nearest.name ?? "?")' at \(String(format: "%.0f", dist))m")
                            matched.append((building, nearest.name))
                        }
                    }
                }

                print("[ExploreViewModel] POI filter: \(matched.count)/\(localResults.count) local buildings matched '\(poiNLQuery)'")
                if !matched.isEmpty {
                    // Tag matched buildings; keep full results on map for context
                    let matchedBins = Set(matched.map { $0.0.bin })
                    results = results.map { bld in
                        guard matchedBins.contains(bld.bin),
                              let venue = matched.first(where: { $0.0.bin == bld.bin })?.1 else { return bld }
                        var tagged = bld; tagged.poiName = venue; return tagged
                    }
                }
            }

            // 4. Ranking
            let mapCenter = CLLocation(latitude: searchCenter.latitude, longitude: searchCenter.longitude)
            let vectorToMatch = aestheticVec.isEmpty ? userAestheticVector : aestheticVec
            let hasPOI = interpretation.poiQuery != nil

            // Semantic relevance rank (lower = more relevant). When the backend
            // ranked a building, that order beats local aesthetic/distance
            // heuristics — but POI-distance and exact-name intent still win first.
            var semanticRank: [String: Int] = [:]
            for (i, bld) in sDedup.enumerated() {
                let clean = bld.bin.replacingOccurrences(of: ".0", with: "")
                if !clean.isEmpty, semanticRank[clean] == nil { semanticRank[clean] = i }
            }
            func sRank(_ b: Building) -> Int {
                semanticRank[b.bin.replacingOccurrences(of: ".0", with: "")] ?? Int.max
            }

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
                // Semantic rank leads local heuristics when present.
                let s1 = sRank(b1), s2 = sRank(b2)
                if s1 != s2 { return s1 < s2 }
                let match1 = calculateScore(for: b1, against: vectorToMatch)
                let match2 = calculateScore(for: b2, against: vectorToMatch)
                if abs(match1 - match2) > 0.05 { return match1 > match2 }
                let d1 = b1.latitude.map { mapCenter.distance(from: CLLocation(latitude: $0, longitude: b1.longitude ?? 0)) } ?? Double.infinity
                let d2 = b2.latitude.map { mapCenter.distance(from: CLLocation(latitude: $0, longitude: b2.longitude ?? 0)) } ?? Double.infinity
                return d1 < d2
            }

        // Discard results if a newer search has already started
        guard currentToken == token else { return }

        buildings = results
        for b in results { BuildingCacheService.shared.prime(b) }
        if interpretation.poiCategory != nil {
            // Carousel shows only POI-matched buildings (those with poiName set), or empty → poiOnlyItems shown
            searchResults = results.filter { $0.poiName != nil }
        } else {
            searchResults = Array(results.prefix(20))
        }
        loreSearchResults = searchLore(query: cleanQuery)
    }

    func searchLore(query: String) -> [LoreItem] {
        let q = query.lowercased()
        return loreItems.filter { $0.title.lowercased().contains(q) || $0.summary.lowercased().contains(q) }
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

    // Reverse geocode to a human-readable neighborhood string for Grok prompts
    nonisolated private func resolveNeighborhood(_ coord: CLLocationCoordinate2D) async -> String {
        let location = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let placemarks = try? await CLGeocoder().reverseGeocodeLocation(location)
        guard let p = placemarks?.first else {
            return "NYC (\(String(format: "%.4f", coord.latitude)), \(String(format: "%.4f", coord.longitude)))"
        }
        let parts = [p.subLocality, p.locality, p.administrativeArea]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? "New York City" : parts.joined(separator: ", ")
    }

    // MARK: - Colloquial-name expansion (Grok fallback)

    /// Parsed expansion of a colloquial NYC-building query. Any subset of
    /// the three fields may be nil; the caller composes an OR-clause from
    /// whatever is present.
    private struct ColloquialExpansion {
        let canonicalName: String?
        let architect: String?
        let address: String?
    }

    /// Best-effort: ask Grok to translate a colloquial NYC-building name
    /// ("NYT Tower", "Jenga Building", "Vessel") into the building's
    /// canonical name + architect + address. Returns nil if Grok answers
    /// "NONE" or fails to produce parseable JSON.
    ///
    /// Kept cheap: a single non-streaming call, web search ON, ~150
    /// tokens. Only fires when every ilike track has come up empty, so
    /// it never adds latency to successful searches.
    private func expandColloquialName(query: String) async -> ColloquialExpansion? {
        let prompt = """
        The user searched for a NYC building: "\(query)". They may have used \
        a colloquial nickname, abbreviation, or tenant name rather than the \
        building's official name. Use web search to identify the building.

        Return ONLY a single JSON object on one line, no markdown, no \
        commentary, with these keys:
          { "name": "<canonical building name>", "architect": "<primary \
        architect or firm>", "address": "<street address with number>" }

        Rules:
        - If you can't confidently identify a single NYC building, return \
          exactly {"name":"NONE"}.
        - "name" must be the canonical building name, not the user's query.
        - "address" should be the street address only (no city, no state).
        - "architect" should be the lead architect or firm — one name, not \
          a list.
        - Any field you can't verify, omit (don't guess).
        """
        guard let raw = await GrokService.colloquialExpansionSearch(prompt: prompt) else { return nil }

        // Strip code fences / surrounding noise, then parse the first {…}.
        guard let openIdx = raw.firstIndex(of: "{"),
              let closeIdx = raw.lastIndex(of: "}"),
              openIdx < closeIdx else { return nil }
        let jsonStr = String(raw[openIdx...closeIdx])
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        func clean(_ v: Any?) -> String? {
            guard let s = v as? String else { return nil }
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty || trimmed.uppercased() == "NONE" ? nil : trimmed
        }
        let name = clean(obj["name"])
        let architect = clean(obj["architect"])
        let address = clean(obj["address"])
        if name == nil && architect == nil && address == nil { return nil }
        return ColloquialExpansion(canonicalName: name, architect: architect, address: address)
    }
}

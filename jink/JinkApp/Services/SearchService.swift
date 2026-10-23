//
//  SearchService.swift
//  Unified building/venue/lore search client.
//
//  Calls the Render-hosted backend `GET /api/search/unified`, a single endpoint
//  that fuses name/address/architect/style/POI/lore/event matching server-side
//  and returns one ranked, interleaved hit list plus a deterministic header
//  string and removable facet chips. Building CONTENT is never on the backend
//  for `type == "building"` hits — we hydrate full `Building` rows from
//  Supabase by BIN (the source of truth), preserving the backend's rank order.
//  Non-building hits (venue/lore/plaque/contribution) render directly from the
//  `UnifiedHit` payload.
//
//  `nil` on transport/decoding failure so the caller can fall back to the
//  legacy client-side ILIKE path; `[]` hits is a genuine "no matches".
//

import Foundation
import CoreLocation
import Supabase

/// One ranked hit from the unified backend. All fields except type/id/score/
/// name may be null per the pinned contract.
struct UnifiedHit: Decodable, Identifiable {
    let type: String   // "building" | "venue" | "lore" | "plaque" | "contribution"
    let id: String
    let score: Double
    let name: String
    let why: String?
    let year: Int?
    let style: String?
    let category: String?
    let lat: Double?
    let lng: Double?
    let distM: Double?
    let photoUrl: String?
    let bin: String?
    let bbl: String?
    let loreStatus: String?
    let snippet: String?
    /// True similarity/match percentage (0–100), when the backend computes one.
    /// Absent from today's contract — decoded defensively (Optional decodes as
    /// nil when the key is missing) so the client picks it up for free the
    /// moment the backend adds it, without a schema bump.
    let matchPct: Int?
    /// Apple's stable place identifier, when it gave one. iOS 18+, and nil for
    /// a good share of items, so it can never be the primary key — but when it
    /// IS present it is what lets the server look the same place up and get its
    /// opening hours.
    var appleId: String? = nil
    /// Kit named this place as an answer (the rewrite's picks, matched to our
    /// own rows). Its `why` is Kit's one-line reason.
    var pick: Bool? = nil
    /// Wikipedia hits only (type "wiki"): the article link and its intro
    /// extract, so a tap can open the same sheet as the Wikipedia map layer.
    var url: String? = nil
    var summary: String? = nil
    /// Venues only: how many public lists hold this place ("On N lists").
    var listCount: Int? = nil

    enum CodingKeys: String, CodingKey {
        case type, id, score, name, why, year, style, category, lat, lng
        case distM = "dist_m", photoUrl = "photo_url", bin, bbl
        case loreStatus = "lore_status", snippet
        case matchPct = "match_pct"
        case appleId = "apple_id"
        case url, summary, pick
        case listCount = "list_count"
    }

    /// A Wikipedia hit as the LoreItem the Wikipedia layer's sheet expects.
    var wikiLoreItem: LoreItem? {
        guard type == "wiki", let coordinate, let url, let pageURL = URL(string: url) else { return nil }
        return LoreItem(
            id: id, source: .wikipedia, title: name,
            summary: summary ?? snippet ?? "",
            thumbnailURL: nil, imageURLs: [],
            coordinate: coordinate, pageURL: pageURL
        )
    }

    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    /// A park, cemetery or landmark hit (type "place") as the map's Place.
    /// The backend id is "place:<id>"; the places table uses the bare id.
    /// Carries no Wikipedia slug, so a tap fetches the full row first
    /// (PlacesService.place(id:)) and uses this only if that fails.
    var standInPlace: Place? {
        guard type == "place", let lat, let lng else { return nil }
        let bare = id.hasPrefix("place:") ? String(id.dropFirst("place:".count)) : id
        return Place(id: bare, name: name,
                     kind: Place.Kind(rawValue: (category ?? "").lowercased()) ?? .landmark,
                     borough: nil, acres: nil, latitude: lat, longitude: lng,
                     wikipedia: nil, distanceMeters: distM)
    }

    /// Clean BIN (no ".0" suffix) for building hydration lookups.
    var cleanBin: String? {
        bin?.replacingOccurrences(of: ".0", with: "")
    }

    /// A minimal Building built from the hit alone, for when the full row
    /// cannot be fetched. Everything shown comes from the hit's own fields.
    var standInBuilding: Building? {
        guard type == "building", let bin = cleanBin, !bin.isEmpty else { return nil }
        return Building.placeholder(
            bin: bin, bbl: bbl, name: name, address: "",
            latitude: lat, longitude: lng,
            style: style, yearBuilt: year.map(String.init),
            heroImageUrl: photoUrl
        )
    }

    /// Client-constructed hit. `UnifiedHit` is `Decodable`-only, so there was
    /// no way to build one locally — needed for Apple/MapKit results, which
    /// merge into the same list rather than living in a parallel array (the
    /// results list and the map already disagreed about which array to read,
    /// and a second source would have made that worse).
    init(
        type: String,
        id: String,
        score: Double,
        name: String,
        why: String? = nil,
        year: Int? = nil,
        style: String? = nil,
        category: String? = nil,
        lat: Double? = nil,
        lng: Double? = nil,
        distM: Double? = nil,
        photoUrl: String? = nil,
        bin: String? = nil,
        bbl: String? = nil,
        loreStatus: String? = nil,
        snippet: String? = nil,
        matchPct: Int? = nil,
        appleId: String? = nil
    ) {
        self.type = type
        self.id = id
        self.score = score
        self.name = name
        self.why = why
        self.year = year
        self.style = style
        self.category = category
        self.lat = lat
        self.lng = lng
        self.distM = distM
        self.photoUrl = photoUrl
        self.bin = bin
        self.bbl = bbl
        self.loreStatus = loreStatus
        self.snippet = snippet
        self.matchPct = matchPct
        self.appleId = appleId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        id = try c.decode(String.self, forKey: .id)
        // The live backend omits this key on venue hits entirely (not `null`);
        // decoding it as required threw on the first hit and silently killed
        // every venue/vibe search (unifiedSearch's catch swallows the error and
        // returns nil). Unused for ranking — the backend's hit order is already
        // the rank — so defaulting a missing value to 0 is safe.
        score = try c.decodeIfPresent(Double.self, forKey: .score) ?? 0
        name = try c.decode(String.self, forKey: .name)
        why = try c.decodeIfPresent(String.self, forKey: .why)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        style = try c.decodeIfPresent(String.self, forKey: .style)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        lat = try c.decodeIfPresent(Double.self, forKey: .lat)
        lng = try c.decodeIfPresent(Double.self, forKey: .lng)
        distM = try c.decodeIfPresent(Double.self, forKey: .distM)
        photoUrl = try c.decodeIfPresent(String.self, forKey: .photoUrl)
        bin = try c.decodeIfPresent(String.self, forKey: .bin)
        bbl = try c.decodeIfPresent(String.self, forKey: .bbl)
        loreStatus = try c.decodeIfPresent(String.self, forKey: .loreStatus)
        snippet = try c.decodeIfPresent(String.self, forKey: .snippet)
        matchPct = try c.decodeIfPresent(Int.self, forKey: .matchPct)
        appleId = try c.decodeIfPresent(String.self, forKey: .appleId)
        pick = try c.decodeIfPresent(Bool.self, forKey: .pick)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        listCount = try c.decodeIfPresent(Int.self, forKey: .listCount)
    }

    /// Hit type for an Apple Maps result. Kept as a `type` string rather than a
    /// separate `source` field because `type` is already a free string switched
    /// on in the row/tap/pin dispatchers — one new case, no schema change.
    static let appleType = "apple"
    var isApple: Bool { type == Self.appleType }
}

/// A removable facet chip surfaced by the backend's query parse. `param` is the
/// server query-param name to drop when the chip is removed (e.g. "style_family").
struct SearchFacet: Decodable, Identifiable {
    let kind: String
    let label: String
    let param: String
    let value: String

    var id: String { "\(param):\(value)" }
}

struct UnifiedSearchResponse: Decodable {
    let intent: String
    let header: String?
    let facets: [SearchFacet]
    let hits: [UnifiedHit]
    /// Present when the query asks what is on (tonight, a party, a genre).
    let events: SearchEventsAsk?
    /// Places Kit named as the answer that the backend holds no row for. The
    /// app confirms each in Apple Maps (`AppleSearchService.resolve`).
    let leads: [SearchLead]?
    /// The words alone found nothing direct and the backend used the model's
    /// reading of the query. Kit writes its take on these.
    let semantic: Bool?
}

/// A place Kit named: from the search rewrite's picks, or from `/research`
/// (web results) when a search found nothing. A name, not yet a location.
struct SearchLead: Decodable, Hashable {
    let name: String
    let hood: String?
    let note: String?
}

struct SearchEventsAsk: Decodable {
    let genres: [String]
    /// cultural_events kinds asked about ("music", "art_opening",
    /// "exhibition", "film"); empty means all. Absent on older backends.
    let kinds: [String]?
    /// "tonight" | "today" | "weekend" | "week", or nil.
    let when: String?
}

/// Legacy scored building hit, kept only for the ILIKE-fallback path.
struct SearchHit: Decodable {
    let bin: String
    let snippet: String?
    let score: Double?
}

/// Venue-shaped view over a `UnifiedHit` (type == "venue"), kept so
/// `VenueDetailSheet` and the venue row/card views keep working unchanged.
/// The unified contract carries no fsq id / instagram / website / tel — those
/// stay nil until (if ever) the backend adds them; the UI already treats them
/// as optional link-outs.
struct VenueHit: Identifiable {
    let fsqId: String
    let name: String
    let category: String?
    let snippet: String?
    let score: Double?
    let lat: Double?
    let lng: Double?
    let bin: String?
    let bbl: String?
    let buildingYear: Int?
    let photoUrl: String?
    let instagram: String?
    let website: String?
    let tel: String?
    /// What the place is like, written from web sources by the backend's
    /// venue cards. Nil where no card exists yet.
    let about: String?
    /// How many public lists hold it. Nil when none do or it is unknown.
    let listCount: Int?

    var id: String { fsqId }
    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    init(hit: UnifiedHit) {
        fsqId = hit.id
        name = hit.name
        category = hit.category
        snippet = hit.snippet ?? hit.why
        score = hit.score
        lat = hit.lat
        lng = hit.lng
        bin = hit.cleanBin
        bbl = hit.bbl
        buildingYear = hit.year
        photoUrl = hit.photoUrl
        instagram = nil
        website = nil
        tel = nil
        about = hit.summary
        listCount = hit.listCount
    }

    /// A venue reopened from Liked. Only what the like stored is known.
    init(saved ref: SavedRef) {
        fsqId = ref.refId
        name = ref.title
        category = nil
        snippet = nil
        score = nil
        lat = ref.lat
        lng = ref.lng
        bin = nil
        bbl = nil
        buildingYear = nil
        photoUrl = ref.imageURL
        instagram = nil
        website = nil
        tel = nil
        about = nil
        listCount = nil
    }

    /// A venue reopened from a list. Only what the list stored is known, so
    /// the page shows less than it does from search until searched again.
    init(stored: StoredVenue) {
        fsqId = stored.venueId
        name = stored.name
        category = stored.category
        snippet = nil
        score = nil
        lat = stored.latitude
        lng = stored.longitude
        bin = nil
        bbl = nil
        buildingYear = nil
        photoUrl = stored.photoURL
        instagram = nil
        website = nil
        tel = nil
        about = nil
        listCount = nil
    }
}

/// DB-derived filter options from `GET /api/search/facets`. All lists come
/// straight from DISTINCT queries server-side — never hardcoded here.
/// `borough`/`material`/`landmark` aren't populated by the backend today
/// (see routers/search.py::search_facets), but are decoded defensively so the
/// client picks them up for free the moment the backend adds them.
struct FacetOptions: Decodable {
    let styleFamily: [String]
    let loreStatus: [String]
    let yearMin: Int?
    let yearMax: Int?
    let landmark: [Bool]
    let borough: [String]
    let material: [String]

    enum CodingKeys: String, CodingKey {
        case styleFamily = "style_family"
        case loreStatus = "lore_status"
        case yearMin = "year_min"
        case yearMax = "year_max"
        case landmark
        case borough
        case material
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        styleFamily = try c.decodeIfPresent([String].self, forKey: .styleFamily) ?? []
        loreStatus = try c.decodeIfPresent([String].self, forKey: .loreStatus) ?? []
        yearMin = try c.decodeIfPresent(Int.self, forKey: .yearMin)
        yearMax = try c.decodeIfPresent(Int.self, forKey: .yearMax)
        landmark = try c.decodeIfPresent([Bool].self, forKey: .landmark) ?? []
        borough = try c.decodeIfPresent([String].self, forKey: .borough) ?? []
        material = try c.decodeIfPresent([String].self, forKey: .material) ?? []
    }
}

final class SearchService {
    static let shared = SearchService()
    private init() {}

    /// Backend base URL. Driven by `SCAN_API_URL` in Secrets.xcconfig so the
    /// Render↔Railway cutover is a one-line config change (no rebuild of
    /// hardcoded strings). Falls back to Railway if the key is absent.
    private static var baseURLString: String {
        (Bundle.main.object(forInfoDictionaryKey: "SCAN_API_URL") as? String)
            ?? "https://nycscanning-production.up.railway.app"
    }

    private var apiURL: URL {
        URL(string: Self.baseURLString)!
    }

    /// In-memory session cache — facet options change only at re-ingest
    /// (backend caches 1h server-side too), so one fetch per app session is
    /// plenty.
    private var cachedFacetOptions: FacetOptions?

    /// Fetch DB-derived filter options for the "add filter" sheet. Cached
    /// in-memory for the session after the first successful fetch. `nil` on
    /// transport/decode failure.
    func fetchFacetOptions() async -> FacetOptions? {
        if let cachedFacetOptions { return cachedFacetOptions }
        let base = apiURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/api/search/facets") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                print("[SearchService] facets non-2xx")
                return nil
            }
            let options = try JSONDecoder().decode(FacetOptions.self, from: data)
            cachedFacetOptions = options
            return options
        } catch {
            print("[SearchService] facets request failed: \(error)")
            return nil
        }
    }

    /// Optional structured filters layered onto the free-text query. Nil/empty
    /// values are omitted from the request.
    struct Filters: Equatable {
        var yearFrom: Int? = nil
        var yearTo: Int? = nil
        var borough: String? = nil
        var styleFamily: String? = nil
        var material: String? = nil
        var loreStatus: String? = nil
        var landmark: String? = nil

        static let empty = Filters()

        var isEmpty: Bool {
            self == .empty
        }
    }

    // In-memory result cache: repeating a search in the same area within the
    // TTL skips the network entirely. Location quantized to ~500m cells so
    // GPS drift / small map pans still hit. Mirrors the backend's own cache —
    // this one saves the whole round-trip, not just retrieval.
    private struct CachedResult {
        let timestamp: Date
        let response: UnifiedSearchResponse
    }
    private var resultCache: [String: CachedResult] = [:]
    private let resultCacheTTL: TimeInterval = 300
    private let resultCacheMax = 32

    private func cacheKey(query: String, center: CLLocationCoordinate2D?, radiusMeters: Double?, filters: Filters, limit: Int, areaOnly: Bool = false, fast: Bool = false) -> String {
        let qlat = center.map { Int(($0.latitude / 0.005).rounded()) }
        let qlng = center.map { Int(($0.longitude / 0.005).rounded()) }
        return [
            areaOnly ? "area:\(Int(radiusMeters ?? 0))" : "free",
            fast ? "fast" : "full",
            query.lowercased(), "\(qlat ?? 0)", "\(qlng ?? 0)",
            "\(radiusMeters ?? 0)", "\(limit)",
            "\(filters.yearFrom ?? 0)-\(filters.yearTo ?? 0)",
            filters.borough ?? "", filters.styleFamily ?? "",
            filters.material ?? "", filters.loreStatus ?? "", filters.landmark ?? "",
        ].joined(separator: "|")
    }

    /// The ONE unified search call. Returns `nil` on transport/decode failure
    /// so the caller falls back to the local/ILIKE path.
    func unifiedSearch(
        query: String,
        center: CLLocationCoordinate2D? = nil,
        radiusMeters: Double? = nil,
        filters: Filters = .empty,
        userVector: [Double]? = nil,
        scannedBins: [String]? = nil,
        limit: Int = 40,
        areaOnly: Bool = false,
        /// First pass only: the backend skips its wait for the AI rewrite.
        /// Sent alongside the full request so results show at once. Ignored
        /// by backends without the flag (they answer in full).
        fast: Bool = false
    ) async -> UnifiedSearchResponse? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let key = cacheKey(query: trimmed, center: center, radiusMeters: radiusMeters, filters: filters, limit: limit, areaOnly: areaOnly, fast: fast)
        if let cached = resultCache[key], Date().timeIntervalSince(cached.timestamp) < resultCacheTTL {
            return cached.response
        }

        let base = apiURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var comps = URLComponents(string: "\(base)/api/search/unified")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let center {
            items.append(URLQueryItem(name: "lat", value: String(center.latitude)))
            items.append(URLQueryItem(name: "lng", value: String(center.longitude)))
        }
        if let radiusMeters { items.append(URLQueryItem(name: "radius_m", value: String(radiusMeters))) }
        // "Search this area": the backend treats radius as a soft signal for
        // most queries, so without this the button re-ran the query and
        // returned results from anywhere in the city.
        if areaOnly { items.append(URLQueryItem(name: "area", value: "true")) }
        if fast { items.append(URLQueryItem(name: "fast", value: "true")) }
        if let yf = filters.yearFrom { items.append(URLQueryItem(name: "year_from", value: String(yf))) }
        if let yt = filters.yearTo { items.append(URLQueryItem(name: "year_to", value: String(yt))) }
        if let b = filters.borough { items.append(URLQueryItem(name: "borough", value: b)) }
        if let sf = filters.styleFamily { items.append(URLQueryItem(name: "style_family", value: sf)) }
        if let m = filters.material { items.append(URLQueryItem(name: "material", value: m)) }
        if let ls = filters.loreStatus { items.append(URLQueryItem(name: "lore_status", value: ls)) }
        if let lm = filters.landmark { items.append(URLQueryItem(name: "landmark", value: lm)) }
        if let userVector, userVector.count == 9 {
            items.append(URLQueryItem(name: "user_vector", value: userVector.map { String($0) }.joined(separator: ",")))
        }
        if let scannedBins, !scannedBins.isEmpty {
            items.append(URLQueryItem(name: "scanned_bins", value: scannedBins.joined(separator: ",")))
        }
        comps?.queryItems = items

        guard let url = comps?.url else { return nil }
        var request = URLRequest(url: url)
        // 10, not 8: the first time anyone searches a vague query ("spooky
        // spots") the backend waits up to 4.5s for an LLM rewrite before
        // retrieving with it. Cut off at 8, that one request fell back to
        // plain ILIKE, the worst possible answer for exactly those queries.
        // Every repeat is cached server-side and returns in ~1-2s.
        // The full answer can wait longer now that the fast pass is already
        // on screen; the fast pass itself should never hold anyone up.
        request.timeoutInterval = fast ? 8 : 15

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                print("[SearchService] unified non-2xx for \"\(trimmed)\"")
                return nil
            }
            let decoded = try JSONDecoder().decode(UnifiedSearchResponse.self, from: data)
            print("[SearchService] unified \"\(trimmed)\" -> \(decoded.hits.count) hits, intent=\(decoded.intent), url=\(url.absoluteString)")
            // An empty answer is treated like a failure: the caller falls back
            // to the direct buildings search, and the empty result is not
            // cached, so a cold or unindexed backend cannot pin a query to
            // "no results" for the cache lifetime.
            if decoded.hits.isEmpty && (decoded.leads ?? []).isEmpty { return nil }
            if resultCache.count >= resultCacheMax {
                // Evict the oldest entry — the cache is small, a linear scan is fine.
                if let oldest = resultCache.min(by: { $0.value.timestamp < $1.value.timestamp })?.key {
                    resultCache.removeValue(forKey: oldest)
                }
            }
            resultCache[key] = CachedResult(timestamp: Date(), response: decoded)
            return decoded
        } catch {
            print("[SearchService] unified request failed: \(error)")
            return nil
        }
    }

    /// The last resort for a search that found nothing named for it: the
    /// backend runs two fixed web searches and Kit names up to three places
    /// from the results only (names not in the results are dropped there).
    /// Empty on any failure. Cached a day server-side.
    func research(query: String) async -> [SearchLead] {
        struct Response: Decodable { let leads: [SearchLead] }
        let base = apiURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var comps = URLComponents(string: "\(base)/api/search/research")
        comps?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps?.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return decoded.leads
    }

    /// Fire-and-forget warm-up ping. Call on search-field focus so the backend
    /// (Render free tier) isn't cold when the user actually submits a query.
    func warm() async {
        let base = apiURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/api/warm") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        _ = try? await URLSession.shared.data(for: request)
    }

    private var prefetched = Set<String>()

    /// Starts the backend's query rewrite while the user is still typing, so
    /// the submitted search skips the model wait. Once per distinct query.
    func prefetch(query: String) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard q.count >= 4, prefetched.insert(q).inserted else { return }
        if prefetched.count > 100 { prefetched.removeAll() }
        let base = apiURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var comps = URLComponents(string: "\(base)/api/search/prefetch")
        comps?.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let url = comps?.url else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        _ = try? await URLSession.shared.data(for: request)
    }

    /// Hydrate full `Building` rows from Supabase by BIN, preserving the order
    /// of the input BINs (backend relevance rank). Matches both raw and
    /// ".0"-suffixed BINs in one round-trip (DB stores both forms).
    func hydrateBuildings(bins: [String]) async -> [String: Building] {
        guard !bins.isEmpty else { return [:] }
        let cleanBins = bins.map { $0.replacingOccurrences(of: ".0", with: "") }
        let allBins = cleanBins + cleanBins.map { "\($0).0" }

        let fields = "bin, bbl, building_name, address, architect, year_built, style, " +
                     "storytelling, landmark, mat_prim, building_type, geocoded_lat, " +
                     "geocoded_lng, primary_aesthetic, secondary_aesthetic, normalized_profile, " +
                     "hero_image_url, borough, historic_district, colloquial_names"

        guard let rows: [Building] = try? await SupabaseService.shared.buildingsClient
            .rpc("buildings_by_bins", params: ["p_bins": AnyJSON.array(allBins.map { .string($0.replacingOccurrences(of: ".0", with: "")) })])
            .execute()
            .value
        else { return [:] }

        var byBin: [String: Building] = [:]
        for b in rows {
            let clean = b.bin.replacingOccurrences(of: ".0", with: "")
            if !clean.isEmpty { byBin[clean] = b }
        }
        return byBin
    }

    // MARK: - Legacy fallback (ILIKE only)
    //
    // Used ONLY when `unifiedSearch` returns nil (backend down/unreachable).
    // Deliberately minimal — no semantic ranking, no venues/layers fan-out.

    /// Plain ILIKE name/address/architect/style match against the buildings
    /// table. `nil` on transport failure, `[]` for a genuine zero-match.
    func fallbackSearch(
        query: String,
        limit: Int = 30
    ) async -> [Building]? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        // The RPC ORs the same five columns server-side and wraps the wildcards
        // itself, so the caller passes the bare term.
        let rows: [Building]? = try? await SupabaseService.shared.buildingsClient
            .rpc("buildings_text_search", params: [
                "p_query": AnyJSON.string(trimmed),
                "p_limit": AnyJSON.integer(limit),
                "p_require_geo": AnyJSON.bool(true),
            ])
            .execute()
            .value
        return rows
    }
}

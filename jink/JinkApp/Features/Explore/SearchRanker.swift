import Foundation
import CoreLocation

/// The one place search results get their order.
///
/// It used to take nine passes: intent tiering, house-number rerank,
/// nearby-first, Apple merge, named-place promotion, a venue filter, an
/// architect float, and the results view regrouping venues on top of that.
/// Each pass could undo the one before it (nearby-first ran last and pushed
/// an exact name match down the list), and the venue filter dropped results
/// outright: "chess" got 7 venues back from the backend and showed none.
///
/// Now every rule is one tier of a single sort key, compared in this order.
/// The backend's own order breaks every tie, so where no rule speaks the
/// backend's ranking by meaning stands.
///
///   1. Name. Kit's picks (its named answers, ours or found in Apple Maps)
///      count as name matches. If a result's name answers the query, the query names a thing
///      and the closest name wins, whoever holds it: exact name, then every
///      content word starting a word of the name, then everything else. A
///      building by an architect the query names counts as a name match
///      ("philip johnson" returned Lever House and Seagram, never 550
///      Madison, until the architect column was searched directly).
///   2. House number. "469 broome" puts 469-475 Broome above famous 570
///      Broome, which the backend's fame weighting ranks first.
///   3. Source. Ours before Apple's. Our rows carry the lore, photos and
///      provenance; an Apple POI only outranks them on a better name match.
///   4. Nearby, for browse queries ("irish bars", "spooky spots"): within
///      1.5 km first, since the backend treats radius as a soft signal. Not
///      for a name or address (you asked for that place wherever it is), not
///      for "search this area", and only when some but not all are near.
///   5. Kind. Buildings before lore and plaques ("st bartholomew" put the
///      Wikipedia item above the building that opens the page). Venues trail
///      unless the query asks for a place. Questions and topic searches keep
///      stories level with buildings ("who lived at the dakota", "mob history
///      in little italy" would otherwise bury Lennon and Murder Inc.).
enum SearchRanker {
    static let nearMeters: Double = 1_500

    struct Result {
        let hits: [UnifiedHit]
        /// The top result is a name match: Kit writes its grounded take on it.
        let namedLead: Bool
    }

    /// Main actor: it reads ExploreViewModel's Apple/place helpers, and every
    /// caller is the view model. `nameScore` below stays nonisolated because
    /// AppleSearchService (an actor) uses it.
    @MainActor
    static func rank(
        backend: [UnifiedHit],
        apple: [UnifiedHit] = [],
        architectBuildings: [Building] = [],
        /// Apple places Kit named (leads resolved in Apple Maps). Admitted
        /// without the word-overlap test: Kit's answer to "the old chess shop
        /// by washington square" need not share a word with it.
        leads: [UnifiedHit] = [],
        query: String,
        intent: String?,
        center: CLLocationCoordinate2D,
        isAreaSearch: Bool
    ) -> Result {
        // Admission: one copy of each result (the backend can send a venue
        // twice), Apple only where it adds something, and architect matches
        // the backend missed added as rows.
        var seen = Set<String>()
        var pool: [UnifiedHit] = backend.filter { seen.insert(key($0)).inserted }
        let architectBins = Set(architectBuildings.map { $0.bin.replacingOccurrences(of: ".0", with: "") })
        for b in architectBuildings {
            let bin = b.bin.replacingOccurrences(of: ".0", with: "")
            let hit = UnifiedHit(type: "building", id: bin, score: 0, name: b.name ?? b.address ?? "Building",
                                 year: b.yearBuilt.flatMap { Int($0.prefix(4)) }, style: b.style,
                                 lat: b.latitude, lng: b.longitude, photoUrl: b.heroImageUrl, bin: bin, bbl: b.bbl)
            if seen.insert(key(hit)).inserted { pool.append(hit) }
        }
        let ours = pool
        for l in leads where !ExploreViewModel.isDuplicate(l, of: ours) {
            if seen.insert(key(l)).inserted { pool.append(l) }
        }
        for a in ExploreViewModel.relevantAppleHits(apple, query: query, intent: intent)
        where !ExploreViewModel.isDuplicate(a, of: ours) {
            if seen.insert(key(a)).inserted { pool.append(a) }
        }

        // Apple is right about where a named business is. "brooklyn diner"
        // got two of our venue rows called Brooklyn Diner pinned to the
        // wrong buildings (a 1972 office, a 1950 apartment) above the real
        // one at 212 W 57th. When Apple holds an exact-name match, our
        // same-named venues must sit near one of its pins, and only one
        // per spot is kept.
        let appleExact = pool.filter { $0.type == UnifiedHit.appleType && nameScore($0.name, query: query) == 2 }
            .compactMap(\.coordinate).map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
        if !appleExact.isEmpty {
            var keptSpots: [CLLocation] = []
            pool = pool.filter { h in
                guard h.type == "venue", nameScore(h.name, query: query) == 2 else { return true }
                guard let c = h.coordinate else { return false }
                let loc = CLLocation(latitude: c.latitude, longitude: c.longitude)
                guard appleExact.contains(where: { $0.distance(from: loc) <= 150 }),
                      !keptSpots.contains(where: { $0.distance(from: loc) <= 150 }) else { return false }
                keptSpots.append(loc)
                return true
            }
        }

        let houseNumber = leadingNumber(in: query)
        let placeQuery = ExploreViewModel.isPlaceQuery(query, intent: intent)
        let questionWords: Set<String> = ["who", "whose", "what", "when", "where", "which", "why", "how"]
        let isQuestion = query.lowercased().split(separator: " ").first.map { questionWords.contains(String($0)) } ?? false
        let storiesLead = isQuestion || ["lore", "prose", "event", "architect", "style"].contains(intent ?? "")

        let here = CLLocation(latitude: center.latitude, longitude: center.longitude)
        func isNear(_ h: UnifiedHit) -> Bool {
            guard let c = h.coordinate else { return false }
            return here.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)) <= nearMeters
        }
        let nearCount = pool.filter(isNear).count
        let useNearby = !isAreaSearch && intent != "name" && intent != "address"
            && nearCount > 0 && nearCount < pool.count

        func nameTier(_ h: UnifiedHit) -> Int {
            // Kit's named answers (backend picks, resolved leads) count as a
            // name match: they ARE what the query named, in other words.
            if h.pick == true { return min(1, 2 - nameScore(h.name, query: query)) }
            if h.type == "building", let bin = h.cleanBin, architectBins.contains(bin) { return min(1, 2 - nameScore(h.name, query: query)) }
            return 2 - nameScore(h.name, query: query)
        }
        func houseTier(_ h: UnifiedHit) -> Int {
            guard let n = houseNumber, h.type == "building", let (lo, hi) = addressNumberRange(h.name) else { return 1 }
            return (n >= lo && n <= hi) ? 0 : 1
        }
        func kindTier(_ h: UnifiedHit) -> Int {
            switch h.type {
            case "venue", UnifiedHit.appleType: return placeQuery ? 0 : 2
            case "building": return 0
            default: return storiesLead ? 0 : 1
            }
        }

        let keyed = pool.enumerated().map { i, h in
            (hit: h, k: [nameTier(h), houseTier(h), h.type == UnifiedHit.appleType ? 1 : 0,
                         useNearby ? (isNear(h) ? 0 : 1) : 0, kindTier(h), i])
        }
        let sorted = keyed.sorted { $0.k.lexicographicallyPrecedes($1.k) }
        let lead = sorted.first.map { $0.k[0] < 2 } ?? false
        return Result(hits: sorted.map(\.hit), namedLead: lead)
    }

    private static func key(_ h: UnifiedHit) -> String { "\(h.type):\(h.cleanBin ?? h.id)" }

    // MARK: - Name match

    /// How well a result's name answers a query that names a thing.
    /// 2: the name is the query ("moonstruck diner" -> Moonstruck Diner).
    /// 1: every content word of the query starts a word of the name
    ///    ("chess" -> Chess Forum, "empire" -> Empire State Building).
    /// 0: no match. Question words and filler don't count as content.
    static func nameScore(_ name: String, query: String) -> Int {
        let filler: Set<String> = ["the", "where", "was", "what", "who", "which", "near", "best",
                                   "old", "famous", "that", "with", "and", "for", "place", "spot",
                                   "nyc", "new", "york", "manhattan"]
        func words(_ s: String) -> [String] {
            s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
                .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 3 }
        }
        let terms = words(query).filter { !filler.contains($0) }
        guard !terms.isEmpty else { return 0 }
        let nameWords = words(name).filter { !filler.contains($0) }
        if Set(nameWords) == Set(terms) { return 2 }
        return terms.allSatisfy { t in nameWords.contains { $0.hasPrefix(t) } } ? 1 : 0
    }

    // MARK: - House numbers

    /// First run of digits anywhere in `s`, e.g. "469 broome" / "broome 469" -> 469.
    static func leadingNumber(in s: String) -> Int? {
        let digits = s.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber })
        return digits.isEmpty ? nil : Int(digits)
    }

    /// Leading house-number range of a building display name.
    /// "469-475 Broome Street (Aka 55 Greene Street)" -> (469, 475);
    /// "570 Broome Street" -> (570, 570); "Gunther Building" -> nil.
    static func addressNumberRange(_ name: String) -> (Int, Int)? {
        let chars = Array(name)
        var i = 0
        func readInt() -> Int? {
            var d = ""
            while i < chars.count, chars[i].isNumber { d.append(chars[i]); i += 1 }
            return d.isEmpty ? nil : Int(d)
        }
        while i < chars.count, !chars[i].isNumber { i += 1 }
        guard let lo = readInt() else { return nil }
        if i < chars.count, chars[i] == "-" {
            i += 1
            if let hi = readInt() { return (min(lo, hi), max(lo, hi)) }
        }
        return (lo, lo)
    }
}

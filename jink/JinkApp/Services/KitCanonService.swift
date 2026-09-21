import Foundation
import Supabase

// MARK: - KitCanonService
// Calls the `kit_canon_near` Postgres function on the buildings Supabase
// project. Returns landmarks scored by the Jink-flavored composite (merit +
// surprise − search-interest), tagged with whether they're a Kit pick or a
// tourist-fame ghost. The MapView uses these tags to apply the three-tier
// visual treatment (picks, ghosts, default).
//
// At city zoom we pull a wide radius (~4km) so a Manhattan-scale view has
// enough buildings for both picks and ghosts to render coherently.

// An `actor` (not `@MainActor`): the RPC decode + the up-to-500-row build loop
// are heavy and used to run on the main thread, stalling pill resolution. As an
// actor, fetchCanon's body runs on a background executor; the only caller hops
// back to @MainActor at assignment. The actor also serialises the result cache.
actor KitCanonService {
    static let shared = KitCanonService()
    private init() {}

    // MARK: - Result cache
    // Panning past the 800m debounce used to refetch from scratch every time,
    // including returning to a just-viewed area. Cache the last few results
    // keyed by a quantised tile + radius bucket + user-vector identity, so a
    // pan-back is instant. Eviction is simple LRU by insertion order.
    private struct CacheKey: Hashable {
        let latCell: Int
        let lngCell: Int
        let radiusBucket: Int
        let vectorHash: Int
        let mood: String
    }
    private var cache: [CacheKey: CanonResult] = [:]
    private var cacheOrder: [CacheKey] = []  // oldest first
    private let cacheCapacity = 16

    /// ~400m grid (half the 800m debounce) so adjacent settles share a cell.
    private static let cacheCellDeg = 0.004

    private func makeCacheKey(lat: Double, lng: Double, radiusMeters: Int, userVector: [Double]?, mood: String?) -> CacheKey {
        CacheKey(
            latCell: Int((lat / Self.cacheCellDeg).rounded()),
            lngCell: Int((lng / Self.cacheCellDeg).rounded()),
            radiusBucket: Self.radiusBucket(radiusMeters),
            vectorHash: userVector?.map { ($0 * 1000).rounded() }.hashValue ?? 0,
            mood: mood ?? ""
        )
    }

    /// Radius is derived from the viewport span, so it moves continuously. A
    /// linear `radiusMeters / 500` bucket meant a few hundred metres of span
    /// jitter — including the layout-induced settles the map used to act on —
    /// flipped the bucket, missed the cache, refetched, and replaced the entire
    /// pick constellation through a crossfade. That read as the map re-picking
    /// itself while standing still.
    ///
    /// A geometric ladder is stable where it matters: buckets are wide at the
    /// zoom levels where a small delta is meaningless, and the clamp range
    /// [800, 4000] spans only a handful of them.
    private static func radiusBucket(_ radiusMeters: Int) -> Int {
        guard radiusMeters > 0 else { return 0 }
        return Int(log2(Double(quantizedRadius(radiusMeters)) / 250.0).rounded())
    }

    /// Snap a radius UP to the next rung of the ladder. Rounding up (never
    /// down) guarantees the fetch covers at least what was asked for, so
    /// sharing one cached result across a bucket can only ever over-fetch.
    static func quantizedRadius(_ radiusMeters: Int) -> Int {
        guard radiusMeters > 0 else { return 250 }
        let rung = (log2(Double(radiusMeters) / 250.0)).rounded(.up)
        return Int(250.0 * pow(2.0, rung))
    }

    private func cachedResult(for key: CacheKey) -> CanonResult? { cache[key] }

    private func store(_ result: CanonResult, for key: CacheKey) {
        if cache[key] == nil { cacheOrder.append(key) }
        cache[key] = result
        while cacheOrder.count > cacheCapacity {
            let evict = cacheOrder.removeFirst()
            cache.removeValue(forKey: evict)
        }
    }

    /// Drop all cached results. Call when the ranking inputs change (active
    /// mood or aesthetic profile), since those re-rank picks and would
    /// otherwise be served stale from cache.
    func invalidateCache() {
        cache.removeAll()
        cacheOrder.removeAll()
    }

    /// Result row from the kit_canon_near RPC.
    /// Per-pick component breakdown returned by `kit_canon_near`. Used to
    /// derive Kit's "why this" line in the detail sheet without an LLM call.
    /// Values are 0..100 norms from the buildings DB. Optional because the
    /// underlying columns can be null when the building hasn't been scored.
    struct ScoreComponents: Equatable, Sendable {
        /// Coarse band, not a number. The RPC used to return the raw 0-100
        /// merit / surprise / fame norms — the components of its own ranking,
        /// which is enough to solve the ranking out. `kitReadLine` only ever
        /// compared them against fixed thresholds (>= 70, < 25), so bands lose
        /// nothing the client actually used.
        enum Band: String, Equatable, Sendable {
            case low, mid, high

            init(_ raw: String?) {
                switch raw?.lowercased() {
                case "high": self = .high
                case "low":  self = .low
                default:     self = .mid
                }
            }
        }

        let merit: Band        // merit_band
        let surprise: Band     // surprise_band
        let fame: Band         // fame_band

        /// A lore event close enough to this building to be worth naming.
        ///
        /// Deliberately a plain value rather than a `LoreEvent`: mentioning
        /// lore is not the same as ranking it, and keeping the type minimal is
        /// what stops the mention from quietly growing into a score. See
        /// `kitReadLine(for:nearbyLore:)`.
        struct NearbyLore: Equatable, Sendable {
            let title: String
            let meters: Double
            /// "DEMOLISHED" / "UNBUILT" / "TRANSFORMED", when the thing is a
            /// ghost. nil for something still standing.
            let badge: String?

            init(title: String, meters: Double, badge: String? = nil) {
                self.title = title
                self.meters = meters
                self.badge = badge
            }
        }

        /// Deterministic one-line read in Kit's voice. No LLM. Every line
        /// names at least one concrete fact (style, era, architect, landmark
        /// status, or use) drawn from the building itself — never pure vibe.
        /// Returns nil when there isn't enough grounding to say anything
        /// non-hollow; callers should hide the row in that case.
        var kitReadLine: String? { kitReadLine(for: nil) }

        /// Building-aware variant. Composes a concrete sentence from the
        /// fields we actually have. The BIN seeds a deterministic variant
        /// inside each bucket so the same building always lands on the same
        /// line.
        ///
        /// `nearbyLore`, when supplied, appends a second sentence naming a lore
        /// event close by. This is the cheap half of unifying the map, and the
        /// restraint is the point: a lore event has no architectural merit and
        /// no block to be anomalous against, so there is no honest way to score
        /// one against a building today. **Mentioning costs nothing; ranking
        /// would cost a hand-set cross-type coefficient** — and that number is
        /// precisely what determines whether the feature feels right, so
        /// guessing it now means re-setting it later from data already
        /// contaminated by the guess.
        ///
        /// So this never reorders anything and never gates a pick. It only
        /// says, after the read is already complete on the building's own
        /// terms, that something else happened nearby.
        func kitReadLine(for building: Building?, nearbyLore: NearbyLore? = nil) -> String? {
            let base = baseReadLine(for: building)
            guard let lore = nearbyLore, let clause = Self.loreClause(lore, seed: building?.bin) else {
                return base
            }
            // A lore mention is concrete on its own, so it can stand alone for
            // a building whose file is too thin for a read of its own — the
            // one case where adding lore rescues a row that would otherwise
            // hide.
            guard let base else { return clause }
            return "\(base) \(clause)"
        }

        /// Distance-honest phrasing. Anything past ~300m is not "nearby" in a
        /// way a person walking would recognise, so it returns nil rather than
        /// stretching.
        private static func loreClause(_ lore: NearbyLore, seed: String?) -> String? {
            let title = lore.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, lore.meters <= 300 else { return nil }

            // 60m, not 40m, for "right here". Lore coordinates are address
            // centroids rather than building footprints, so the distance from a
            // building to its OWN story is nonzero and varies with geocoding.
            // Measured over 8 buildings with known lore, the worst case is the
            // Chrysler Building at 33.8m; 60m clears all of them with headroom
            // and is still comfortably inside one block face. Matches the
            // `p_at_m` default on `lore_context_at`, which is calibrated from
            // the same measurement — these two must not drift apart.
            let proximity: String
            switch lore.meters {
            case ..<LoreProximity.atMeters:    proximity = "right here"
            case LoreProximity.atMeters..<120: proximity = "steps away"
            default:                           proximity = "a block off"
            }

            let s: Int = (seed ?? title).unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
            var options: [String]
            if let badge = lore.badge {
                // The badge is load-bearing: "Something happened at the Astor
                // Hotel" reads as directions unless you say it isn't there.
                options = [
                    "Also \(proximity): \(title) — \(badge.lowercased()).",
                    "\(title) was \(proximity) too, now \(badge.lowercased()).",
                    "There's \(title) \(proximity) as well, \(badge.lowercased())."
                ]
            } else {
                options = [
                    "Also \(proximity): \(title).",
                    "\(title) is \(proximity) too.",
                    "Something else happened \(proximity): \(title)."
                ]
            }
            return options[abs(s) % options.count]
        }

        private func baseReadLine(for building: Building?) -> String? {
            guard let b = building else { return nil }

            let architect = KitReadFormat.architect(b.architect)
            let style = KitReadFormat.style(b.style)
            let era = KitReadFormat.era(b.yearBuilt)
            let isLandmark = (b.landmark?.uppercased().contains("LANDMARK") == true)
            let use = KitReadFormat.use(b.use)
            let borough = KitReadFormat.borough(b.borough)
            let lowFame = (fame == .low)
            let highFame = (fame == .high)
            let highSurprise = (surprise == .high)
            let highMerit = (merit == .high)

            let seed: Int = b.bin.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
            func pick(_ options: [String]) -> String? {
                let filtered = options.filter { !$0.isEmpty }
                guard !filtered.isEmpty else { return nil }
                return filtered[abs(seed) % filtered.count]
            }

            // 1. Strongest hook: named architect + at least one other fact.
            if let a = architect {
                var lines: [String] = []
                if let s = style, let e = era { lines.append("\(a)'s \(s), \(e).") }
                if let s = style { lines.append("\(s), by \(a).") }
                if let e = era { lines.append("\(a), \(e).") }
                if isLandmark { lines.append("\(a), and the LPC agrees.") }
                if isLandmark, let bo = borough {
                    lines.append("\(KitReadFormat.article(before: a, capitalized: true)) \(a) landmark, right in \(bo).")
                }
                if highMerit && lowFame { lines.append("\(a). Under-photographed.") }
                if highSurprise { lines.append("\(a), and it doesn't match the block around it.") }
                if let bo = borough, let e = era { lines.append("\(a), \(bo), \(e).") }
                if let bo = borough { lines.append("\(a) built this one, tucked into \(bo).") }
                lines.append("\(a). Worth the look-up.")
                lines.append("\(a) is the name behind this, easy to miss.")
                if let line = pick(lines) { return line }
            }

            // 2. Landmark + style/era — a documented, specific anchor.
            if isLandmark {
                if let s = style, let e = era {
                    var lines = [
                        "LPC-designated \(s), \(e).",
                        "\(s), \(e), and on the landmark list.",
                        "A protected \(s) from \(e).",
                        "\(e) \(s), the city made it official.",
                        "Landmarked: \(s), \(e)."
                    ]
                    if let bo = borough { lines.append("\(s) from \(e), a protected piece of \(bo).") }
                    return pick(lines)
                }
                if let s = style {
                    var lines = [
                        "Designated \(s). Protected for a reason.",
                        "\(s), and the city agrees.",
                        "A landmarked \(s), no less."
                    ]
                    if let bo = borough { lines.append("\(s), landmarked, one of \(bo)'s official few.") }
                    return pick(lines)
                }
                if let e = era {
                    var lines = [
                        "A landmarked \(e) build.",
                        "\(e), and on the LPC list.",
                        "Landmarked since it mattered enough to protect, \(e)."
                    ]
                    if let bo = borough { lines.append("\(e), landmarked, standing in \(bo).") }
                    return pick(lines)
                }
                var lines = [
                    "On the landmark list, earned.",
                    "Protected. Not for nothing.",
                    "The LPC signed off on this one."
                ]
                if let bo = borough { lines.append("Landmarked, and \(bo) is better for it.") }
                return pick(lines)
            }

            // 3. Style + era (no architect, no landmark).
            if let s = style, let e = era {
                if highSurprise {
                    var lines = [
                        "\(s) from \(e), out of place here, in a good way.",
                        "A \(s) outlier from \(e).",
                        "\(e). \(s). Doesn't belong on this block.",
                        "\(s), \(e), and nothing nearby explains it."
                    ]
                    if let bo = borough { lines.append("\(s), \(e), an outlier even for \(bo).") }
                    return pick(lines)
                }
                var lines = [
                    "\(s), \(e).",
                    "\(e) \(s), easy to walk past.",
                    "\(s) from \(e).",
                    "\(e). Reads as \(s), if you look."
                ]
                if let bo = borough { lines.append("\(s), \(e), one of \(bo)'s quieter examples.") }
                if highMerit { lines.append("\(s), \(e), and it holds up.") }
                return pick(lines)
            }

            // 4. Style alone or era alone.
            if let s = style {
                var lines = [
                    "\(s). Look up.",
                    "A \(s) one. Worth a beat.",
                    highMerit ? "\(s), and they meant it." : "\(s). Quietly.",
                    "\(s), no other frills needed.",
                    "Reads \(s) at a glance."
                ]
                if let bo = borough { lines.append("\(s), a fixture of \(bo).") }
                if highSurprise { lines.append("\(s), and it stands out here.") }
                return pick(lines)
            }
            if let e = era {
                var lines = [
                    "\(e). Quietly worth a look.",
                    "\(e), and it shows.",
                    highSurprise ? "\(e), and out of step with the block." : "\(e). Easy to miss.",
                    "Built \(e), still standing its ground."
                ]
                if let bo = borough { lines.append("\(e), holding its ground in \(bo).") }
                if highMerit { lines.append("\(e), and it's aged well.") }
                return pick(lines)
            }

            // 5. Use as a last anchor (e.g. "free-standing house" is real
            // information even when style/era/architect are blank).
            if let u = use {
                var lines = [
                    "A \(u). Look closer.",
                    "\(u.capitalized). More than the address suggests.",
                    "A \(u), plain as that, and still worth the glance.",
                    "\(u.capitalized), doing its job without fanfare."
                ]
                if let bo = borough { lines.append("A \(u) in \(bo), part of the everyday grain.") }
                if highSurprise { lines.append("A \(u), and it reads oddly against its block.") }
                if highMerit { lines.append("A \(u), better built than most.") }
                return pick(lines)
            }

            // 6. No structured facts at all, but borough + score signal still
            // says something concrete and non-hollow — keeps the sparse-field
            // fallback from collapsing purely to "nothing to say" so often.
            if let bo = borough {
                if highMerit && highSurprise {
                    return pick([
                        "Thin file, but the numbers flag it, worth a look in \(bo).",
                        "Nothing documented yet, but it scores high on both merit and surprise for \(bo).",
                        "Sparse record. \(bo) still marks this one as worth a beat."
                    ])
                }
                if highSurprise {
                    return pick([
                        "Little on paper, but it doesn't match its \(bo) surroundings.",
                        "Thin file, out of step with the rest of \(bo)."
                    ])
                }
                if highMerit {
                    return pick([
                        "Not much documented, but the merit score says otherwise.",
                        "Sparse record, solid bones, by \(bo)'s numbers."
                    ])
                }
                if highFame {
                    return pick([
                        "Well-known enough to matter in \(bo), even without a documented style.",
                        "\(bo) locals would recognize this one, even undocumented."
                    ])
                }
                return pick([
                    "Not much on file for this one, still part of \(bo)'s everyday texture.",
                    "Thin record, but it's here, in \(bo), same as everything else worth noticing."
                ])
            }

            // 7. Absolute last resort with no borough either, but the scores
            // alone still say something non-hollow.
            if highMerit || highSurprise {
                return pick([
                    "Sparse record, but the numbers say take a second look.",
                    "Little documented here, yet it scores well against its neighbors."
                ])
            }

            // 8. Nothing concrete to say — return nil so the row hides.
            return nil
        }
    }

    /// Normalisers for the raw building fields used in Kit's read. Strips
    /// noise tokens ("Unknown", "0"), suppresses awkward grammar (e.g.
    /// possessive on multi-firm architect names), and produces a short
    /// human-readable era band from a raw year.
    enum KitReadFormat {
        /// Returns a clean architect string, or nil when the field is noise.
        ///
        /// The DB field is messy. Real examples:
        ///   "Buchman & Fox (architect), George A. Fuller Co. (builder)"
        ///   "McKim, Mead & White"
        ///   "Skidmore, Owings & Merrill"
        ///   "Bowden & Russell with Emery Roth"
        ///   "Unknown"
        ///
        /// Strategy:
        ///   1. Strip "(architect)" / "(builder)" / etc. role tags.
        ///   2. If a "<firm> (architect), <other> (builder)" pattern was
        ///      present, keep only the architect half (the tags survive long
        ///      enough to drive the split).
        ///   3. On "<X> with <Y>", take only X — these really are two
        ///      separate commissions and X is the lead.
        ///   4. Never split on "&" or "," — those appear inside single firm
        ///      names ("Buchman & Fox", "McKim, Mead & White").
        ///   5. Return the result trimmed; caller decides casing.
        static func architect(_ raw: String?) -> String? {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { return nil }
            let lower = raw.lowercased()
            if lower == "unknown" || lower == "n/a" || raw == "0" { return nil }
            if raw.count > 100 { return nil }

            // Step 1+2: detect role tags and split on the architect/builder
            // pivot before stripping. If we see "(architect)" early, keep
            // everything up to the next role tag pivot.
            var working = raw
            if let archTag = working.range(of: "(architect)", options: .caseInsensitive) {
                // Slice the lead architect group ending at the tag, plus drop
                // anything after the tag's comma.
                let head = String(working[..<archTag.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !head.isEmpty { working = head }
            } else if working.range(of: "(architect)", options: .caseInsensitive) == nil,
                      working.range(of: "(builder)", options: .caseInsensitive) != nil {
                // Field labels only a builder, no architect — useless as an
                // architect anchor for Kit's read.
                return nil
            }

            // Step 1 cleanup: strip any remaining "(...)" parenthetical tags.
            // Iterative scan rather than regex; the field is short.
            while let open = working.firstIndex(of: "("),
                  let close = working[open...].firstIndex(of: ")") {
                let next = working.index(after: close)
                working.removeSubrange(open...close)
                // Eat trailing whitespace introduced by the removal.
                while next < working.endIndex, working[next].isWhitespace {
                    working.remove(at: next)
                }
            }
            working = working.trimmingCharacters(in: .whitespacesAndNewlines)

            // Step 3: "with" splits two distinct commissions; keep the lead.
            if let r = working.range(of: " with ", options: .caseInsensitive) {
                working = String(working[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            }

            // Strip trailing punctuation left over from earlier slices.
            while let last = working.last, ",;:".contains(last) || last.isWhitespace {
                working.removeLast()
            }

            if working.isEmpty { return nil }
            let cleanedLower = working.lowercased()
            if cleanedLower == "unknown" || cleanedLower == "n/a" { return nil }

            // Step 5: re-case ONLY when the value carries no casing information.
            //
            // The column is inconsistent: most rows are properly cased
            // ("McKim, Mead & White", "Skidmore, Owings & Merrill"), some arrive
            // entirely lowercase ("sugarman & hess"), which shipped straight
            // into the most prominent line of the building sheet.
            //
            // Running a title-caser over everything is the obvious fix and the
            // wrong one: `titleCasedFact()` lowercases before capitalising, so
            // "McKim" becomes "Mckim" — a regression on the majority of rows to
            // fix the minority. An all-lowercase string is the only case where
            // the source demonstrably has nothing to preserve.
            if working == working.lowercased() {
                working = working.titleCasedFact()
            }
            return working
        }

        /// "A" or "An" for the word that follows.
        ///
        /// Kit's read used to hardcode "An", producing "An sugarman & hess
        /// landmark". Decided on the initial letter rather than a word list —
        /// this codebase's rule is to prefer structural rules over curated
        /// string tables.
        ///
        /// Initial-letter is a heuristic, not a phonetic model: it is right for
        /// architect names, which is the only place it is used. It would be
        /// wrong for a leading acronym read letter-by-letter ("an RCA
        /// building"), so don't extend it to arbitrary nouns without revisiting.
        static func article(before word: String, capitalized: Bool = false) -> String {
            let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
            let isVowel = word.first.map { vowels.contains(Character($0.lowercased())) } ?? false
            let article = isVowel ? "an" : "a"
            return capitalized ? article.prefix(1).uppercased() + article.dropFirst() : article
        }

        /// Capitalised style label. "art deco" → "Art Deco", "italianate" →
        /// "Italianate". Drops noise values.
        static func style(_ raw: String?) -> String? {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else { return nil }
            let lower = trimmed.lowercased()
            if lower == "unknown" || lower == "other" || lower == "n/a" || trimmed == "0" { return nil }
            return trimmed.capitalized
        }

        /// Short era band derived from year-built. Returns nil for missing
        /// or implausible years.
        static func era(_ rawYear: String?) -> String? {
            guard let raw = rawYear,
                  let y = Int(raw.replacingOccurrences(of: ".0", with: "")),
                  y > 1700, y < 2100 else { return nil }
            switch y {
            case ..<1860:      return "Pre-Civil War"
            case 1860..<1900:  return "Late 1800s"
            case 1900..<1930:  return "Pre-war"
            case 1930..<1945:  return "1930s"
            case 1945..<1970:  return "Postwar"
            case 1970..<1990:  return "Late 20th c."
            default:           return "Recent build"
            }
        }

        /// Use string when distinctive. Common defaults ("residential",
        /// "commercial") are filtered out; anything more specific passes.
        static func use(_ raw: String?) -> String? {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else { return nil }
            let lower = trimmed.lowercased()
            let boring: Set<String> = ["unknown", "0", "n/a", "residential", "commercial", "mixed-use", "mixed use"]
            if boring.contains(lower) { return nil }
            return trimmed
        }

        /// Human-readable borough name, or nil for noise/missing values.
        /// Expands borough codes (MN/BK/BX/QN/SI) via the same
        /// `titleCasedFact` normalizer the ledger uses, so "MN" and
        /// "manhattan" both read as "Manhattan" in Kit's read.
        static func borough(_ raw: String?) -> String? {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else { return nil }
            let lower = trimmed.lowercased()
            if lower == "unknown" || lower == "n/a" || trimmed == "0" { return nil }
            return trimmed.titleCasedFact()
        }
    }

    struct CanonRow: Decodable, Identifiable {
        let bin: String
        let bbl: String?
        let buildingName: String?
        let address: String?
        let architect: String?
        let style: String?
        let yearBuilt: String?
        let primaryAesthetic: String?
        let secondaryAesthetic: String?
        let geocodedLat: String?
        let geocodedLng: String?
        let heroImageUrl: String?
        let normalizedProfile: AestheticProfile?
        let landmark: String?
        let borough: String?
        let jinkScore: Double?
        let meritBand: String?
        let surpriseBand: String?
        let fameBand: String?
        let isPick: Bool
        let isGhost: Bool

        var id: String { bin }
        var latitude: Double? { geocodedLat.flatMap(Double.init) }
        var longitude: Double? { geocodedLng.flatMap(Double.init) }

        enum CodingKeys: String, CodingKey {
            case bin, bbl
            case buildingName = "building_name"
            case address, architect, style
            case yearBuilt = "year_built"
            case primaryAesthetic = "primary_aesthetic"
            case secondaryAesthetic = "secondary_aesthetic"
            case geocodedLat = "geocoded_lat"
            case geocodedLng = "geocoded_lng"
            case heroImageUrl = "hero_image_url"
            case normalizedProfile = "normalized_profile"
            case landmark, borough
            case jinkScore = "jink_score"
            case meritBand = "merit_band"
            case surpriseBand = "surprise_band"
            case fameBand = "fame_band"
            case isPick = "is_pick"
            case isGhost = "is_ghost"
        }

        /// Convert to the app's `Building` model. Lossy in one direction:
        /// `isPick` / `isGhost` are carried separately on the result struct.
        func toBuilding() -> Building? {
            guard let lat = latitude, let lng = longitude else { return nil }
            return Building(
                bin: bin,
                bbl: bbl,
                name: buildingName,
                address: address,
                architect: architect,
                yearBuilt: yearBuilt,
                style: style,
                description: nil,
                aestheticProfile: normalizedProfile,
                latitude: lat,
                longitude: lng,
                materials: nil,
                use: nil,
                landmark: landmark,
                historicDistrict: nil,
                borough: borough,
                primaryAesthetic: primaryAesthetic,
                secondaryAesthetic: secondaryAesthetic,
                heroImageUrl: heroImageUrl
            )
        }
    }

    struct CanonResult: Sendable {
        let buildings: [Building]
        let picks: Set<String>   // BINs flagged is_pick
        let ghosts: Set<String>  // BINs flagged is_ghost
        /// Per-BIN component scores so callers (e.g. detail sheet) can
        /// render Kit's "why this" line without re-querying.
        let components: [String: ScoreComponents]
    }

    /// Fetch the Kit canon near a coordinate. Returns picks + ghosts + the
    /// rest mixed together; callers consult the picks/ghosts sets for
    /// visual treatment.
    func fetchCanon(
        near coord: (lat: Double, lng: Double),
        radiusMeters: Int = 4000,
        limit: Int = 200,
        userVector: [Double]? = nil,
        mood: String? = nil
    ) async -> CanonResult? {
        // Snap the requested radius UP onto the same ladder the cache keys on.
        // Quantising the radius itself rather than only the key is what keeps
        // this correct: a cached result must never under-cover the viewport it
        // is reused for, which is exactly what bucketing the key alone would
        // cause (an 800m fetch served to a 1400m viewport, edges empty).
        let radiusMeters = Self.quantizedRadius(radiusMeters)
        var params: [String: AnyJSON] = [
            "in_lat": .double(coord.lat),
            "in_lng": .double(coord.lng),
            "in_radius_meters": .integer(radiusMeters),
            "in_limit": .integer(limit)
        ]

        // Mood re-ranking happens server-side. It used to be MoodReranker.swift,
        // which meant a full second ranking model — its weights, its archetype
        // and use boosts — shipped inside the binary and needed the raw score
        // components to run. The coefficients now live in `kit_mood_weights` on
        // BUILDINGS, readable only by the SECURITY DEFINER RPC. An unknown mood
        // degrades to pure-aesthetic picks rather than erroring.
        if let mood, !mood.isEmpty {
            params["in_mood"] = .string(mood)
        }

        // Pass the user's aesthetic vector if available so the RPC biases
        // picks by archetype cosine similarity.
        //
        // How MUCH it biases is not ours to say. `in_archetype_weight` used to
        // be sent from here (always 0.6, never anything else) and it is now a
        // server-side constant — a caller who can move that coefficient while
        // holding the vector fixed can watch the ordering shift and solve out
        // each building's hidden base score from the crossover points. See
        // 20260803_kit_canon_drop_weight_param_BUILDINGS_DB.sql. Do not add it
        // back; retune in SQL.
        if let v = userVector, v.count == 9 {
            // Postgres `vector` literal: '[v1,v2,...]'
            let literal = "[" + v.map { String(format: "%.6f", $0) }.joined(separator: ",") + "]"
            params["in_user_vector"] = .string(literal)
        }

        // Cache lookup — a pan-back to a recently-viewed tile is instant and
        // skips the RPC entirely. Keyed by quantised tile + radius + vector.
        let cacheKey = makeCacheKey(lat: coord.lat, lng: coord.lng, radiusMeters: radiusMeters, userVector: userVector, mood: mood)
        if let hit = cachedResult(for: cacheKey) {
            print("[KitCanonService] cache hit (\(hit.buildings.count) buildings) — skipping RPC")
            return hit
        }

        do {
            // Fetch raw bytes first so we can log the response shape on
            // decode failure. PostgREST's typed decode swallows a lot of
            // useful context (missing columns, type mismatches) inside a
            // generic DecodingError.
            let response = try await SupabaseService.shared.buildingsClient
                .rpc("kit_canon_near", params: params)
                .execute()
            #if DEBUG
            if let raw = String(data: response.data, encoding: .utf8) {
                let head = raw.prefix(400)
                print("[KitCanonService] raw response (first 400 chars): \(head)")
            }
            #endif
            let decoder = JSONDecoder()
            let rows: [CanonRow]
            do {
                rows = try decoder.decode([CanonRow].self, from: response.data)
            } catch {
                print("[KitCanonService] ❌ decode failure: \(error)")
                return nil
            }

            var picks = Set<String>()
            var ghosts = Set<String>()
            var buildings: [Building] = []
            var components: [String: ScoreComponents] = [:]
            buildings.reserveCapacity(rows.count)
            var rejectedNoCoord = 0
            var rawIsPickCount = 0
            var rawIsGhostCount = 0

            for row in rows {
                if row.isPick { rawIsPickCount += 1 }
                if row.isGhost { rawIsGhostCount += 1 }
                if let b = row.toBuilding() {
                    buildings.append(b)
                    if row.isPick { picks.insert(b.bin) }
                    if row.isGhost { ghosts.insert(b.bin) }
                    if row.meritBand != nil || row.surpriseBand != nil || row.fameBand != nil {
                        components[b.bin] = ScoreComponents(
                            merit: .init(row.meritBand),
                            surprise: .init(row.surpriseBand),
                            fame: .init(row.fameBand)
                        )
                    }
                } else {
                    rejectedNoCoord += 1
                }
            }
            print("[KitCanonService] raw rows=\(rows.count) isPick=\(rawIsPickCount) isGhost=\(rawIsGhostCount) rejectedNoCoord=\(rejectedNoCoord)")

            // Defensive fallback: the RPC returned rows but no is_pick flags.
            // Most likely cause is a partial schema update (DB has the function
            // but the is_pick / is_ghost columns aren't being set as expected,
            // e.g. limit < 30 so the ROW_NUMBER cutoff never fires). Promote
            // the first 10 (already sorted DESC by final_jink_score) so the
            // map doesn't regress to "all defaults" when the RPC half-works.
            if picks.isEmpty && !buildings.isEmpty {
                let promoted = buildings.prefix(10).map(\.bin)
                picks = Set(promoted)
                print("[KitCanonService] WARN: RPC returned \(buildings.count) rows but 0 picks — promoting top 10 by jink_score as fallback")
            }

            print("[KitCanonService] fetched \(buildings.count) buildings: \(picks.count) picks, \(ghosts.count) ghosts, \(components.count) scored")
            let result = CanonResult(buildings: buildings, picks: picks, ghosts: ghosts, components: components)
            // Never cache an empty/pickless result. A transitional fetch (mid-pan,
            // off-center) that returned nothing would otherwise PIN that empty
            // answer to this ~400m cell and replay it on every later pan into the
            // cell — the reproducible "zero picks for this area" flicker. Only a
            // result that actually has picks is worth caching.
            if !picks.isEmpty {
                store(result, for: cacheKey)
            }
            return result
        } catch is CancellationError {
            return nil
        } catch let urlError as URLError where urlError.code == .cancelled {
            // NSURLErrorCancelled (-999) is the NORMAL path, not a fault: panning
            // cancels the in-flight fetch for the viewport you just left. Logging
            // it as a failure that needs a missing SQL file run sent a real
            // debugging session chasing a schema problem that did not exist.
            return nil
        } catch {
            print("[KitCanonService] ❌ kit_canon_near RPC failed — map will render with no picks. Run supabase/buildings_kit_canon.sql. Error: \(error)")
            return nil
        }
    }
}

import Foundation
import CoreLocation

/// Two-pass building deduplication.
///
/// Validated against the buildings DB (see /Users/lucienmount/.claude/plans/image-4-image-5-zippy-abelson.md):
/// applied to 35,229 rows it drops ~137 within-BBL junk rows and ~3 cross-BBL same-address rows.
///
/// Pass 1 — within BBL: a "junk" row (name null/"0", or name == address) is absorbed into a real-named
/// sibling on the same BBL when the two are within 150m. Handles Empire State Building's null-named BIN
/// rows and the broad class of address-named ghost rows on landmark lots.
///
/// Pass 2 — cross BBL, same address: a junk row is absorbed into a real-named sibling at the same normalized
/// address (different BBL) when within 150m AND corroborated by either matching architect (substring, both
/// sides non-trivial — "not determined" / "unknown" excluded) or year_built within 5 years. Handles the
/// Empire State / 350 Fifth Avenue pair, Ernest Flagg's Stone Court, AT&T HQ / 550 Madison.
///
/// Never merges two real-named rows.
/// When a row is absorbed, the surviving row picks up any fields the absorbed row had filled but the
/// survivor did not (never overwrites existing values).
extension Array where Element == Building {
    func dedupedByLot() -> [Building] {
        Building.dedupTwoPass(self).result
    }
}

extension Building {
    /// Coord-distance threshold (meters) for both passes. Set per DB audit: legitimate junk siblings
    /// geocode within ~150m of their real-named counterpart; bad-data joins (e.g. Low Memorial Library
    /// row incorrectly sharing a BBL with 470 Kent Ave) are >1km apart and get filtered.
    static let dedupCoordThresholdMeters: Double = 150.0

    /// Year tolerance (in years) for Pass 2 corroboration.
    static let dedupYearTolerance: Int = 5

    /// Architect strings that count as "no information" and must not corroborate a Pass 2 merge.
    static let dedupArchitectJunkValues: Set<String> = ["not determined", "unknown", "n/a", "none", ""]

    /// "junk" name: empty, "0", or just a restatement of the address.
    var isJunkNamed: Bool { !hasRealName }

    fileprivate var normalizedAddressKey: String? {
        guard let a = address?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !a.isEmpty else { return nil }
        if Building.dedupArchitectJunkValues.contains(a) { return nil }
        return a
    }

    fileprivate var matchableArchitect: String? {
        guard let a = architect?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !a.isEmpty else { return nil }
        if Building.dedupArchitectJunkValues.contains(a) { return nil }
        return a
    }

    fileprivate var yearInt: Int? {
        guard let y = yearBuilt else { return nil }
        let digits = y.prefix { $0.isNumber }
        guard digits.count >= 4 else {
            if let first4 = y.range(of: #"\d{4}"#, options: .regularExpression) {
                return Int(y[first4])
            }
            return nil
        }
        return Int(String(digits.prefix(4)))
    }

    fileprivate var bblKey: String? {
        guard let b = bbl?.replacingOccurrences(of: ".0", with: ""), !b.isEmpty, b != "0" else { return nil }
        return b
    }

    fileprivate static func metersBetween(_ a: Building, _ b: Building) -> Double? {
        guard let aLat = a.latitude, let aLng = a.longitude,
              let bLat = b.latitude, let bLng = b.longitude else { return nil }
        let dLat = aLat - bLat
        let dLng = (aLng - bLng) * cos(((aLat + bLat) / 2) * .pi / 180)
        return 111_000 * sqrt(dLat * dLat + dLng * dLng)
    }

    /// Runs the two-pass dedup. Returns the surviving buildings and a log of every merge applied.
    static func dedupTwoPass(_ input: [Building]) -> (result: [Building], merges: [String]) {
        guard input.count > 1 else { return (input, []) }

        // Working set keyed by BIN. We mutate the survivor's fields via field merge as junk rows are absorbed.
        var byBin: [String: Building] = [:]
        var order: [String] = []
        for b in input {
            if byBin[b.bin] == nil {
                byBin[b.bin] = b
                order.append(b.bin)
            }
        }
        var dropped: Set<String> = []
        var merges: [String] = []

        // --- Pass 1: within-BBL, junk absorbs into real-named sibling, ≤150m ---
        // Group surviving rows by BBL.
        var byBbl: [String: [String]] = [:]
        for bin in order where !dropped.contains(bin) {
            if let key = byBin[bin]?.bblKey { byBbl[key, default: []].append(bin) }
        }
        for (_, bins) in byBbl where bins.count > 1 {
            let group = bins.compactMap { byBin[$0] }
            let realNamed = group.filter { $0.hasRealName }
            let junk = group.filter { !$0.hasRealName }
            guard !realNamed.isEmpty, !junk.isEmpty else { continue }
            for j in junk {
                // Find the closest real-named sibling within threshold
                var bestSibling: Building?
                var bestDist: Double = .infinity
                for r in realNamed {
                    guard let d = metersBetween(j, r), d <= dedupCoordThresholdMeters else { continue }
                    if d < bestDist { bestDist = d; bestSibling = r }
                }
                guard let sibling = bestSibling else { continue }
                let (merged, filled) = sibling.mergingMissingFields(from: j)
                byBin[sibling.bin] = merged
                dropped.insert(j.bin)
                merges.append("[Dedup pass1] dropped BIN \(j.bin) (\(j.name ?? "nil")) into BIN \(sibling.bin) (\(sibling.displayName)) dist=\(Int(bestDist))m filled=\(filled)")
            }
        }

        // --- Pass 2: cross-BBL same normalized address, junk into real, ≤150m, corroborated by arch or year ---
        var byAddr: [String: [String]] = [:]
        for bin in order where !dropped.contains(bin) {
            if let key = byBin[bin]?.normalizedAddressKey { byAddr[key, default: []].append(bin) }
        }
        for (_, bins) in byAddr where bins.count > 1 {
            let group = bins.compactMap { byBin[$0] }
            let realNamed = group.filter { $0.hasRealName }
            let junk = group.filter { !$0.hasRealName }
            guard !realNamed.isEmpty, !junk.isEmpty else { continue }
            for j in junk {
                var bestSibling: Building?
                var bestDist: Double = .infinity
                var bestReason = ""
                for r in realNamed {
                    // Different BBL required (Pass 1 already covers same-BBL).
                    if let jb = j.bblKey, let rb = r.bblKey, jb == rb { continue }
                    guard let d = metersBetween(j, r), d <= dedupCoordThresholdMeters else { continue }
                    let archMatch: Bool = {
                        guard let ja = j.matchableArchitect, let ra = r.matchableArchitect else { return false }
                        return ja.contains(ra) || ra.contains(ja)
                    }()
                    let yearMatch: Bool = {
                        guard let jy = j.yearInt, let ry = r.yearInt else { return false }
                        return abs(jy - ry) <= dedupYearTolerance
                    }()
                    guard archMatch || yearMatch else { continue }
                    if d < bestDist {
                        bestDist = d; bestSibling = r
                        bestReason = [archMatch ? "arch" : nil, yearMatch ? "year" : nil].compactMap { $0 }.joined(separator: "+")
                    }
                }
                guard let sibling = bestSibling else { continue }
                let (merged, filled) = sibling.mergingMissingFields(from: j)
                byBin[sibling.bin] = merged
                dropped.insert(j.bin)
                merges.append("[Dedup pass2 \(bestReason)] dropped BIN \(j.bin) (\(j.name ?? "nil")) into BIN \(sibling.bin) (\(sibling.displayName)) dist=\(Int(bestDist))m filled=\(filled)")
            }
        }

        let result = order.compactMap { dropped.contains($0) ? nil : byBin[$0] }
        return (result, merges)
    }
}

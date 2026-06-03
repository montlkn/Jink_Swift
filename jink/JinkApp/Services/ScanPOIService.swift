import Foundation
import CoreLocation
import MapKit

/// Resolves OCR multi-word phrases against MapKit's POI graph.
///
/// In NYC, tenant signage (a 4ft "Pret A Manger" sign) is the most
/// readable thing in a building photo — far more legible than the small
/// brass address plaque next to the revolving door. Apple's POI graph
/// knows where Pret A Manger is, so a successful match resolves to a
/// real lat/lng we can pass to the backend, which then finds the
/// building whose footprint contains that point.
///
/// Distinct from `ScanViewModel.nearbyPOIName` (pre-scan, 30m, "what
/// are you standing in?") — this is shutter-time, OCR-driven, and
/// answers "what tenant did the camera capture?"
enum ScanPOIService {

    struct OCRPOIMatch {
        let name: String
        let coordinate: CLLocationCoordinate2D
        let distanceFromUserM: Double
    }

    /// Build candidate phrases from OCR tokens, run a small number of
    /// MKLocalSearch queries within `searchRadiusM` of the user, and
    /// return a single unambiguous tenant match within `matchRadiusM`.
    ///
    /// Returns `nil` when:
    /// - No multi-word phrases can be built from the hints
    /// - No MapKit results within `matchRadiusM` of the user
    /// - Phrase resolved to ≥2 distinct coordinates within `matchRadiusM`
    ///   (chain-store ambiguity — Pret/Starbucks/Chase)
    static func matchOCRTenants(
        ocrHints: [String],
        near userLocation: CLLocation,
        searchRadiusM: Double = 300,
        matchRadiusM: Double = 40,
        deadline: TimeInterval = 1.0
    ) async -> OCRPOIMatch? {
        let phrases = candidatePhrases(from: ocrHints)
        guard !phrases.isEmpty else { return nil }

        // Race a deadline against the actual work so a slow MapKit
        // round-trip can never block the scan submit.
        return await withTaskGroup(of: OCRPOIMatch?.self) { group in
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(deadline * 1_000_000_000))
                return nil
            }
            group.addTask {
                await resolveFirstMatch(
                    phrases: phrases,
                    near: userLocation,
                    searchRadiusM: searchRadiusM,
                    matchRadiusM: matchRadiusM
                )
            }
            // First non-nil wins; cancel the rest.
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            group.cancelAll()
            return nil
        }
    }

    /// Group OCR tokens into multi-word phrases worth querying. Rules:
    /// - 2–4 adjacent alpha-only tokens, each ≥3 chars
    /// - Skip phrases that are entirely stopwords (THE BANK, OPEN ENTER)
    /// - Dedupe and cap at 3 (MKLocalSearch is ~150ms × 3 = 450ms budget)
    static func candidatePhrases(from hints: [String]) -> [String] {
        let stopwords: Set<String> = [
            "THE", "AVE", "STREET", "ROAD", "BLVD", "BANK", "HOTEL",
            "OPEN", "ENTER", "EXIT", "CLOSED", "PARK", "WEST", "EAST",
            "NORTH", "SOUTH", "FLOOR", "SUITE", "ROOM", "BUILDING"
        ]

        // Split each hint into alpha-only words. MapKit handles "&", "'"
        // etc. fine inside a query, but our token boundaries are simpler
        // if we ignore them when building phrases.
        let allTokens: [String] = hints.flatMap { hint -> [String] in
            hint.split(whereSeparator: { !$0.isLetter })
                .map { String($0).uppercased() }
                .filter { $0.count >= 3 }
        }

        guard allTokens.count >= 2 else { return [] }

        // Sliding window: every contiguous run of 2–4 tokens within the
        // original sequence. Use a Set to dedupe.
        var seen = Set<String>()
        var phrases: [String] = []
        for length in 2...4 {
            guard allTokens.count >= length else { break }
            for start in 0...(allTokens.count - length) {
                let slice = Array(allTokens[start..<(start + length)])
                // Reject if every token is a stopword.
                let allStop = slice.allSatisfy { stopwords.contains($0) }
                if allStop { continue }
                let phrase = slice.joined(separator: " ")
                if seen.insert(phrase).inserted {
                    phrases.append(phrase)
                }
            }
        }

        // Cap. Longer phrases first — they're more specific.
        return Array(phrases.sorted { $0.count > $1.count }.prefix(3))
    }

    /// Run each phrase through MKLocalSearch in order. Returns the first
    /// phrase that resolves to exactly one POI coordinate within
    /// `matchRadiusM` of the user. Suppresses ambiguous chain-store
    /// matches (≥2 distinct locations within radius).
    private static func resolveFirstMatch(
        phrases: [String],
        near userLocation: CLLocation,
        searchRadiusM: Double,
        matchRadiusM: Double
    ) async -> OCRPOIMatch? {
        let region = MKCoordinateRegion(
            center: userLocation.coordinate,
            latitudinalMeters: searchRadiusM * 2,
            longitudinalMeters: searchRadiusM * 2
        )

        for phrase in phrases {
            if Task.isCancelled { return nil }
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = phrase
            req.region = region
            req.resultTypes = .pointOfInterest

            guard let response = try? await MKLocalSearch(request: req).start() else {
                continue
            }

            // Filter to results within matchRadiusM, then dedupe nearby
            // pins (MapKit sometimes returns the same store twice with
            // slightly different coords). Two coords are "the same" if
            // they're within 15m of each other.
            let close: [(MKMapItem, Double)] = response.mapItems.compactMap { item in
                let coord = item.placemark.coordinate
                let itemLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                let d = userLocation.distance(from: itemLoc)
                return d <= matchRadiusM ? (item, d) : nil
            }

            if close.isEmpty { continue }

            // Cluster by proximity. Distinct clusters = chain ambiguity.
            var clusters: [(MKMapItem, Double)] = []
            for (item, dist) in close {
                let coord = item.placemark.coordinate
                let itemLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                let isDuplicate = clusters.contains { existing in
                    let existingCoord = existing.0.placemark.coordinate
                    let existingLoc = CLLocation(latitude: existingCoord.latitude, longitude: existingCoord.longitude)
                    return itemLoc.distance(from: existingLoc) < 15
                }
                if !isDuplicate {
                    clusters.append((item, dist))
                }
            }

            if clusters.count != 1 { continue }
            let (winner, dist) = clusters[0]
            let coord = winner.placemark.coordinate
            return OCRPOIMatch(
                name: winner.name ?? phrase,
                coordinate: coord,
                distanceFromUserM: dist
            )
        }

        return nil
    }
}

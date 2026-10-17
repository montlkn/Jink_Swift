import Foundation
import MapKit

/// MKLocalSearch as a search corpus.
///
/// The app is already on Apple Maps, so every NYC address and POI is available
/// for free — but nothing on the Explore search path ever asked for it. A query
/// for a real address the buildings DB happens not to carry ("1 south first")
/// returned only fuzzy neighbours from kilometres away, because our corpora
/// were the only corpora.
///
/// This runs ALONGSIDE the unified backend (see `ExploreViewModel.search`'s
/// `async let`), never after it, so it costs no added latency: MKLocalSearch
/// typically answers in a few hundred ms against the backend's 8s ceiling.
///
/// Results are mapped to `UnifiedHit` here so the view model, the results list,
/// the tap dispatcher and the map pins all stay on one type.
actor AppleSearchService {
    static let shared = AppleSearchService()

    /// Small LRU-ish cache. `SearchService` caches backend responses; without a
    /// matching cache here a cached backend hit would still re-fire MapKit.
    private var cache: [String: [UnifiedHit]] = [:]
    private var cacheOrder: [String] = []
    private let cacheLimit = 40

    /// The real `MKMapItem` behind each hit, kept alongside the decoded value.
    ///
    /// `UnifiedHit` is a Codable value type, so the moment a search result is
    /// converted the actual map item is thrown away — and a map item rebuilt
    /// later from bare coordinates is a generic dropped pin with no business
    /// attached, which is exactly what "open in Maps" looked like. Holding the
    /// originals lets a caller open the POI Apple actually returned.
    private var mapItems: [String: MKMapItem] = [:]
    private let mapItemLimit = 400

    /// The map item for a hit id, if this session produced it.
    func mapItem(for hitId: String) -> MKMapItem? { mapItems[hitId] }

    /// Resolve a name and coordinate to Apple's own place, for venues that did
    /// not come from Apple in the first place.
    ///
    /// The route's venues are ours now — Foursquare rows keyed by `fsq_id` —
    /// so nothing Apple returned is sitting in the cache above, and opening
    /// Maps fell back to a dropped pin with a label on it. Apple still knows
    /// these places; it just has to be asked. A tap can afford one search.
    ///
    /// Matching is deliberately strict. A loose match here reopens the exact
    /// bug this replaces: a business on a different block, opened confidently.
    /// The candidate must be within `toleranceMeters` AND share a normalised
    /// name prefix, or we admit we could not find it and return nil.
    func resolve(name: String, near coord: CLLocationCoordinate2D,
                 toleranceMeters: CLLocationDistance = 120) async -> MKMapItem? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = name
        request.resultTypes = [.pointOfInterest]
        request.region = MKCoordinateRegion(
            center: coord, latitudinalMeters: 400, longitudinalMeters: 400
        )
        guard let response = try? await MKLocalSearch(request: request).start() else { return nil }

        let target = Self.normalise(name)
        let origin = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        return response.mapItems.first { item in
            guard let itemName = item.name else { return false }
            let c = item.placemark.coordinate
            guard CLLocationCoordinate2DIsValid(c) else { return false }
            let metres = CLLocation(latitude: c.latitude, longitude: c.longitude)
                .distance(from: origin)
            guard metres <= toleranceMeters else { return false }
            let candidate = Self.normalise(itemName)
            return candidate.hasPrefix(target) || target.hasPrefix(candidate)
        }
    }

    /// Lowercased, punctuation-stripped, for comparing "Friedman's" with
    /// "Friedmans" without treating them as different businesses.
    private static func normalise(_ s: String) -> String {
        s.lowercased()
            .folding(options: .diacriticInsensitive, locale: nil)
            .filter { $0.isLetter || $0.isNumber || $0 == " " }
            .trimmingCharacters(in: .whitespaces)
    }

    /// Matches the backend's `radiusMeters: 4000` so both corpora answer the
    /// same question about "near here".
    private let searchRadius: CLLocationDistance = 4_000

    func search(
        query: String,
        center: CLLocationCoordinate2D?,
        limit: Int = 8
    ) async -> [UnifiedHit] {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 2 else { return [] }

        let key = cacheKey(clean, center)
        if let hit = cache[key] { return hit }

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = clean
        request.resultTypes = [.address, .pointOfInterest]
        if let center {
            request.region = MKCoordinateRegion(
                center: center,
                latitudinalMeters: searchRadius * 2,
                longitudinalMeters: searchRadius * 2
            )
        }

        let response: MKLocalSearch.Response?
        do {
            response = try await MKLocalSearch(request: request).start()
        } catch {
            // A no-results MKLocalSearch THROWS rather than returning empty, so
            // this is the ordinary "nothing found" path, not an error worth
            // surfacing. Search must degrade to backend-only, never fail.
            response = nil
        }

        var result: [UnifiedHit] = []
        for item in (response?.mapItems ?? []).prefix(limit) {
            guard let hit = Self.makeHit(from: item, center: center) else { continue }
            if mapItems.count > mapItemLimit { mapItems.removeAll() }
            mapItems[hit.id] = item
            result.append(hit)
        }
        store(result, for: key)
        return result
    }

    /// Find the place Kit named in Apple Maps. Searches "name hood" near
    /// `center` and keeps the first result whose name carries every word of
    /// the lead's name, so a lead never resolves to a lookalike next door.
    /// The hit's line is Kit's note, and it is marked as a pick.
    func resolve(_ lead: SearchLead, center: CLLocationCoordinate2D?) async -> UnifiedHit? {
        let q = [lead.name, lead.hood ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        let hits = await search(query: q, center: center, limit: 5)
        guard let match = hits.first(where: { SearchRanker.nameScore($0.name, query: lead.name) >= 1 }) else {
            return nil
        }
        let note = (lead.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var hit = UnifiedHit(
            type: match.type, id: match.id, score: 0, name: match.name,
            why: note.isEmpty ? match.why : note, category: match.category,
            lat: match.lat, lng: match.lng, distM: match.distM,
            snippet: match.snippet, appleId: match.appleId
        )
        hit.pick = true
        return hit
    }

    private func cacheKey(_ query: String, _ center: CLLocationCoordinate2D?) -> String {
        // Coarse coordinate bucket (~1km) so panning slightly still hits cache.
        guard let center else { return query.lowercased() }
        return String(format: "%@|%.2f,%.2f", query.lowercased(), center.latitude, center.longitude)
    }

    private func store(_ hits: [UnifiedHit], for key: String) {
        cache[key] = hits
        cacheOrder.append(key)
        while cacheOrder.count > cacheLimit {
            let oldest = cacheOrder.removeFirst()
            cache[oldest] = nil
        }
    }

    // MARK: - Mapping

    private static func makeHit(
        from item: MKMapItem,
        center: CLLocationCoordinate2D?
    ) -> UnifiedHit? {
        let placemark = item.placemark
        let coord = placemark.coordinate
        guard CLLocationCoordinate2DIsValid(coord) else { return nil }

        let name = item.name ?? formattedAddress(placemark)
        guard let name, !name.isEmpty else { return nil }

        var distM: Double? = nil
        if let center {
            distM = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                .distance(from: CLLocation(latitude: center.latitude, longitude: center.longitude))
        }

        // MKMapItem.identifier is iOS 18+ and nil for many items, so it can't
        // be the id. Coordinate + name is stable across repeat searches and
        // unique enough that ForEach won't see duplicates.
        let id = String(format: "apple:%.6f,%.6f:%@", coord.latitude, coord.longitude, name)

        return UnifiedHit(
            type: UnifiedHit.appleType,
            id: id,
            // Apple returns no score, and its scale would be meaningless next
            // to RRF anyway. Zero is honest: the merge policy in
            // ExploreViewModel decides placement explicitly rather than
            // pretending these are comparable.
            score: 0,
            name: name,
            why: whyLine(item, placemark),
            category: displayCategory(item),
            lat: coord.latitude,
            lng: coord.longitude,
            distM: distM,
            snippet: formattedAddress(placemark),
            appleId: {
                if #available(iOS 18.0, *) { return item.identifier?.rawValue }
                return nil
            }()
        )
    }

    /// "123 Main Street" from placemark components — MKPlacemark's `title`
    /// includes city/state noise the row doesn't need.
    private static func formattedAddress(_ p: MKPlacemark) -> String? {
        let parts = [p.subThoroughfare, p.thoroughfare].compactMap { $0 }
        guard !parts.isEmpty else { return p.title }
        return parts.joined(separator: " ")
    }

    private static func whyLine(_ item: MKMapItem, _ p: MKPlacemark) -> String {
        var bits: [String] = []
        if let cat = displayCategory(item) { bits.append(cat) }
        if let addr = formattedAddress(p), item.name != nil { bits.append(addr) }
        bits.append("Apple Maps")
        return bits.joined(separator: " · ")
    }

    /// `MKPointOfInterestCategory` raw values look like "MKPOICategoryRestaurant".
    /// Strip the prefix and space out the camel case so the string is both
    /// human-readable AND matchable by `VenueCategory.color/glyph`, which do
    /// lowercased substring checks.
    private static func displayCategory(_ item: MKMapItem) -> String? {
        guard let raw = item.pointOfInterestCategory?.rawValue else { return nil }
        let stripped = raw.replacingOccurrences(of: "MKPOICategory", with: "")
        guard !stripped.isEmpty else { return nil }
        var out = ""
        for (i, ch) in stripped.enumerated() {
            if i > 0, ch.isUppercase { out.append(" ") }
            out.append(ch)
        }
        return out
    }
}

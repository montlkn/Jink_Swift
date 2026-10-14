import Foundation
import CoreLocation

// MARK: - GoogleMapsPlace

/// What a shared Google Maps link says about one place. Built only from the
/// link itself, so nothing here has been matched to Jink data yet.
struct GoogleMapsPlace: Equatable, Sendable {
    let name: String
    let latitude: Double
    let longitude: Double
    /// False when only the map viewport was in the link. The viewport centre
    /// is offset from the place, so callers should treat it as a rough hint.
    let isExactCoordinate: Bool
    /// Stable key for re-import dedupe: `ftid:0x..:0x..`, `kg:/g/..` or `cid:..`.
    let googleId: String?

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

// MARK: - GoogleMapsLinkResolver

/// Turns a shared Google Maps link into a `GoogleMapsPlace`.
///
/// `maps.app.goo.gl/<id>` answers with a redirect to a long
/// `google.com/maps/place/<Name>/@<viewport>/data=...!3d<lat>!4d<lng>...` URL.
/// One request gives the name and the exact place coordinates, so a share
/// needs no fuzzy name search. Google has changed these shapes before, so
/// every parser here returns nil rather than guessing.
enum GoogleMapsLinkResolver {

    // MARK: Public

    /// The first Google Maps link found in shared text (a share often carries
    /// a name and a short link together), or nil.
    static func link(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        for match in detector?.matches(in: text, range: range) ?? [] {
            if let url = match.url, isGoogleMapsLink(url) { return url }
        }
        return nil
    }

    static func isGoogleMapsLink(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if host == "maps.app.goo.gl" { return true }
        if host == "goo.gl" { return url.path.lowercased().hasPrefix("/maps") }
        let isGoogle = host == "google.com" || host.hasSuffix(".google.com")
            || host.range(of: #"(^|\.)google\.[a-z.]+$"#, options: .regularExpression) != nil
        return isGoogle && url.path.lowercased().hasPrefix("/maps")
    }

    /// Follows a short link to its final URL, then parses it. Nil when the
    /// network fails, the link is not Google Maps, or no place can be read.
    static func resolve(_ url: URL, session: URLSession = .shared) async -> GoogleMapsPlace? {
        guard isGoogleMapsLink(url) else { return nil }
        if let direct = parse(url) { return direct }

        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10
        guard let (_, response) = try? await session.data(for: request),
              let final = response.url, final != url else { return nil }
        return parse(final)
    }

    // MARK: Parsing (pure, no network)

    /// Reads a long-form Google Maps URL. Exact coordinates come from the
    /// `!3d<lat>!4d<lng>` pair in `data=`; the `@lat,lng` viewport is only a
    /// fallback, and a dropped pin's `?q=lat,lng` is exact.
    static func parse(_ url: URL) -> GoogleMapsPlace? {
        let full = url.absoluteString
        let name = placeName(from: url)
        let googleId = self.googleId(in: full)

        if let (lat, lng) = captures(#"!3d(-?\d+(?:\.\d+)?)!4d(-?\d+(?:\.\d+)?)"#, in: full) {
            return place(name, lat, lng, exact: true, googleId)
        }
        if let (lat, lng) = queryCoordinate(url) {
            return place(name, lat, lng, exact: true, googleId)
        }
        if let (lat, lng) = captures(#"@(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)"#, in: full) {
            return place(name, lat, lng, exact: false, googleId)
        }
        return nil
    }

    // MARK: Helpers

    private static func place(_ name: String?, _ lat: Double, _ lng: Double,
                              exact: Bool, _ googleId: String?) -> GoogleMapsPlace? {
        guard CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: lat, longitude: lng)),
              abs(lat) <= 90, abs(lng) <= 180 else { return nil }
        // A dropped pin has no name. Keep it, labelled by its coordinates, so
        // the caller can still match it to a building by location.
        let label = (name?.isEmpty == false) ? name! : String(format: "%.5f, %.5f", lat, lng)
        return GoogleMapsPlace(name: label, latitude: lat, longitude: lng,
                               isExactCoordinate: exact, googleId: googleId)
    }

    /// `/maps/place/Name+With+Plus/@...` → "Name With Plus".
    private static func placeName(from url: URL) -> String? {
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard let i = parts.firstIndex(of: "place"), i + 1 < parts.count else { return nil }
        let raw = String(parts[i + 1])
        // A coordinate in the name slot is a dropped pin, not a name.
        if raw.range(of: #"^-?\d+(\.\d+)?,\s*-?\d+(\.\d+)?$"#, options: .regularExpression) != nil { return nil }
        let spaced = raw.replacingOccurrences(of: "+", with: " ")
        let decoded = spaced.removingPercentEncoding ?? spaced
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Prefers the feature id (`!1s0x..:0x..`), then the Knowledge Graph id
    /// (`/g/..`), then a numeric `cid`.
    private static func googleId(in full: String) -> String? {
        if let m = firstMatch(#"!1s(0x[0-9a-fA-F]+:0x[0-9a-fA-F]+)"#, in: full) { return "ftid:\(m.lowercased())" }
        if let m = firstMatch(#"!16s(?:%2F|/)g(?:%2F|/)([A-Za-z0-9_]+)"#, in: full) { return "kg:/g/\(m)" }
        if let m = firstMatch(#"[?&]cid=(\d+)"#, in: full) { return "cid:\(m)" }
        return nil
    }

    private static func queryCoordinate(_ url: URL) -> (Double, Double)? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for key in ["q", "query", "ll", "destination"] {
            guard let v = items.first(where: { $0.name == key })?.value else { continue }
            if let pair = captures(#"^\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)\s*$"#, in: v) { return pair }
        }
        return nil
    }

    private static func firstMatch(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    private static func captures(_ pattern: String, in s: String) -> (Double, Double)? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              m.numberOfRanges > 2,
              let r1 = Range(m.range(at: 1), in: s), let r2 = Range(m.range(at: 2), in: s),
              let a = Double(s[r1]), let b = Double(s[r2]) else { return nil }
        return (a, b)
    }
}

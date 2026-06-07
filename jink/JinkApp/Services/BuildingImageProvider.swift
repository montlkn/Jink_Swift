import Foundation
import UIKit
import MapKit

// Façade image source for buildings. Resolves once per BIN per session.
//
// Quality-first chain (all free):
//   1. Wikimedia Commons / Wikipedia — clean, photographer-framed front-on
//      façades. Covers the high-value head (landmarks, named buildings).
//   2. Look Around with an across-the-street request point — Apple's pano car
//      drove the street, not through the building, so requesting from a point
//      offset toward the street (away from the building centroid) is more
//      likely to surface a pano that faces the façade than the centroid is.
//      NOTE: MKLookAroundScene is opaque — we cannot aim the camera heading or
//      pitch in code, so the request *coordinate* is the only lever.
//   3. R2 0deg_40pitch.jpg / 0deg_0pitch.jpg — top-down aerial, last resort.
//   4. .unavailable
//
// NYC Archives (1940s tax photos) deliberately excluded here — they're low-res
// and often B&W, wrong for a primary thumbnail. They remain in their own
// dedicated surface (`ArchivalPhotoSection`).
// No Google Street View — paid, and the same GPS-snap imagery family that
// produced the bad CLIP reference set. Documented future option only.

enum BuildingImage {
    case lookAround(MKLookAroundScene)
    case bytes(UIImage)
    case unavailable
}

actor BuildingImageProvider {
    static let shared = BuildingImageProvider()

    private var cache: [String: BuildingImage] = [:]
    private var inflight: [String: Task<BuildingImage, Never>] = [:]

    // Diagnostic counters (read via `stats()` from any context for verification).
    // Per-source counters let us measure whether the free chain covers enough
    // buildings or whether paid Street View ever becomes worth revisiting.
    private var resolveCount = 0
    private var cacheHitCount = 0
    private var wikimediaHits = 0
    private var lookAroundHits = 0
    private var aerialHits = 0
    private var unavailableCount = 0

    private init() {}

    func stats() -> (resolves: Int, hits: Int, entries: Int,
                     wikimedia: Int, lookAround: Int,
                     aerial: Int, unavailable: Int) {
        (resolveCount, cacheHitCount, cache.count,
         wikimediaHits, lookAroundHits, aerialHits, unavailableCount)
    }

    func image(for bin: String, name: String? = nil, address: String?, borough: String? = nil, lat: Double?, lng: Double?) async -> BuildingImage {
        let key = Self.normalize(bin)
        guard !key.isEmpty else { return .unavailable }

        if let hit = cache[key] {
            cacheHitCount += 1
            return hit
        }
        if let task = inflight[key] {
            return await task.value
        }

        resolveCount += 1
        let task = Task<(BuildingImage, ImageSource), Never> { [key, name, address, borough, lat, lng] in
            await Self.resolve(bin: key, name: name, address: address, borough: borough, lat: lat, lng: lng)
        }
        inflight[key] = Task { await task.value.0 }
        let (resolved, source) = await task.value
        inflight[key] = nil
        cache[key] = resolved
        switch source {
        case .wikimedia: wikimediaHits += 1
        case .lookAround: lookAroundHits += 1
        case .aerial: aerialHits += 1
        case .none: unavailableCount += 1
        }
        return resolved
    }

    nonisolated func prime(bin: String, name: String? = nil, address: String?, borough: String? = nil, lat: Double, lng: Double) {
        Task.detached(priority: .utility) {
            _ = await BuildingImageProvider.shared.image(for: bin, name: name, address: address, borough: borough, lat: lat, lng: lng)
        }
    }

    private enum ImageSource { case wikimedia, lookAround, aerial, none }

    // MARK: - Resolution

    private static func resolve(bin: String, name: String?, address: String?, borough: String?, lat: Double?, lng: Double?) async -> (BuildingImage, ImageSource) {
        let cleanName = name.flatMap { let t = $0.trimmingCharacters(in: .whitespaces); return (t.isEmpty || t == "0") ? nil : t }

        // 1. Wikimedia — clean front-on façades. Try name-titled article image
        //    first (best framing for landmarks), then geosearch by coordinate.
        if let img = await wikimediaImage(name: cleanName, lat: lat, lng: lng) {
            return (.bytes(img), .wikimedia)
        }

        // 2. Look Around. MKLookAroundScene can't be aimed, so the only lever is
        //    the request coordinate. Try the address-snapped mapItem (Apple's own
        //    street snap), then an across-the-street offset point, then centroid.
        if let address, !address.trimmingCharacters(in: .whitespaces).isEmpty,
           let lat, let lng,
           let mapItem = await searchMapItem(address: address, borough: borough, lat: lat, lng: lng) {
            let req = MKLookAroundSceneRequest(mapItem: mapItem)
            if let scene = try? await req.scene {
                return (.lookAround(scene), .lookAround)
            }
            if let snapped = mapItem.placemark.location?.coordinate {
                let coordReq = MKLookAroundSceneRequest(coordinate: snapped)
                if let scene = try? await coordReq.scene {
                    return (.lookAround(scene), .lookAround)
                }
            }
        }
        if let lat, let lng {
            // Across-the-street: nudge the request point ~25m toward the nearest
            // road so Apple's pano (which lives on the street) is reachable and
            // its default pose looks back across at the building.
            for coord in acrossStreetCandidates(lat: lat, lng: lng) {
                let req = MKLookAroundSceneRequest(coordinate: coord)
                if let scene = try? await req.scene {
                    return (.lookAround(scene), .lookAround)
                }
            }
        }

        // 3. R2 aerial top-down — last resort before placeholder.
        let candidates = [
            "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(bin)/0deg_40pitch.jpg",
            "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(bin)/0deg_0pitch.jpg"
        ]
        for str in candidates {
            guard let url = URL(string: str) else { continue }
            if let img = await RemoteImageCache.loadImage(from: url) {
                return (.bytes(img), .aerial)
            }
        }
        return (.unavailable, .none)
    }

    // MARK: - Wikimedia

    /// Resolve a building façade photo from Wikimedia. Two strategies:
    ///   1. If we have a name, query the Wikipedia page image (`pageimages`) for
    ///      that title — these are editorially-chosen lead photos, usually a
    ///      clean front-on façade.
    ///   2. Geosearch Wikimedia Commons within ~120m of the coordinate and take
    ///      the nearest file with an image MIME type.
    /// Returns nil on any miss; the caller falls through to the next source.
    private static func wikimediaImage(name: String?, lat: Double?, lng: Double?) async -> UIImage? {
        if let name, let url = await wikipediaPageImageURL(title: name) {
            if let img = await RemoteImageCache.loadImage(from: url) { return img }
        }
        if let lat, let lng, let url = await commonsGeosearchImageURL(lat: lat, lng: lng) {
            if let img = await RemoteImageCache.loadImage(from: url) { return img }
        }
        return nil
    }

    /// Wikipedia REST: thumbnail for the page titled `title`, if it has one.
    private static func wikipediaPageImageURL(title: String) async -> URL? {
        guard let enc = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let api = URL(string: "https://en.wikipedia.org/w/api.php?action=query&format=json&prop=pageimages&piprop=thumbnail&pithumbsize=800&redirects=1&titles=\(enc)")
        else { return nil }
        guard let data = await jsonData(from: api),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = json["query"] as? [String: Any],
              let pages = query["pages"] as? [String: Any]
        else { return nil }
        for (_, page) in pages {
            if let p = page as? [String: Any],
               let thumb = p["thumbnail"] as? [String: Any],
               let src = thumb["source"] as? String,
               let url = URL(string: src) {
                return url
            }
        }
        return nil
    }

    /// Wikimedia Commons geosearch → first image file within radius.
    private static func commonsGeosearchImageURL(lat: Double, lng: Double) async -> URL? {
        guard let api = URL(string: "https://commons.wikimedia.org/w/api.php?action=query&format=json&generator=geosearch&ggscoord=\(lat)%7C\(lng)&ggsradius=120&ggslimit=8&ggsnamespace=6&prop=imageinfo&iiprop=url&iiurlwidth=800")
        else { return nil }
        guard let data = await jsonData(from: api),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = json["query"] as? [String: Any],
              let pages = query["pages"] as? [String: Any]
        else { return nil }
        // Pages are unordered; pick the first with a usable thumb URL.
        for (_, page) in pages {
            if let p = page as? [String: Any],
               let infos = p["imageinfo"] as? [[String: Any]],
               let info = infos.first {
                let src = (info["thumburl"] as? String) ?? (info["url"] as? String)
                if let src, let url = URL(string: src) {
                    let lower = src.lowercased()
                    let isImage = [".jpg", ".jpeg", ".png", ".webp"].contains { lower.contains($0) }
                    if isImage { return url }
                }
            }
        }
        return nil
    }

    // MARK: - Across-street Look Around helpers

    /// Candidate request points ~25m from the centroid in the four cardinal
    /// directions. Apple snaps each to the nearest road; whichever returns a
    /// pano first wins. Cheap and order-stable.
    private static func acrossStreetCandidates(lat: Double, lng: Double) -> [CLLocationCoordinate2D] {
        let meters = 25.0
        let dLat = meters / 111_111.0
        let dLng = meters / (111_111.0 * cos(lat * .pi / 180))
        return [
            CLLocationCoordinate2D(latitude: lat, longitude: lng),               // centroid (baseline)
            CLLocationCoordinate2D(latitude: lat + dLat, longitude: lng),
            CLLocationCoordinate2D(latitude: lat - dLat, longitude: lng),
            CLLocationCoordinate2D(latitude: lat, longitude: lng + dLng),
            CLLocationCoordinate2D(latitude: lat, longitude: lng - dLng)
        ]
    }

    // MARK: - JSON fetch

    private static func jsonData(from url: URL) async -> Data? {
        var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 8)
        // Wikimedia asks for a descriptive User-Agent; be a good citizen.
        req.setValue("Jink/1.0 (building façade lookup)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { return nil }
        return data
    }

    /// Forward-geocode `address` via MKLocalSearch, region-clamped to ~500m
    /// around the building's coord. The query is qualified with borough + ", NY"
    /// because the buildings DB stores bare street addresses ("25-10 Court Square")
    /// and the bare form is ambiguous enough that MKLocalSearch returns nothing
    /// or matches a same-named street in another borough.
    private static func searchMapItem(address: String, borough: String?, lat: Double, lng: Double) async -> MKMapItem? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = qualifiedQuery(address: address, borough: borough)
        request.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: lat, longitude: lng),
            span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)  // ≈ 500m
        )
        let search = MKLocalSearch(request: request)
        let response = try? await search.start()
        return response?.mapItems.first
    }

    /// Expand borough codes / names and append ", NY" so MKLocalSearch has a
    /// fully-qualified query. Tolerates either short codes ("QN") or full names
    /// ("Queens") from the buildings DB. Nil borough still gets ", NY".
    private static func qualifiedQuery(address: String, borough: String?) -> String {
        let trimmedAddr = address.trimmingCharacters(in: .whitespaces)
        let boroughName: String? = {
            guard let b = borough?.trimmingCharacters(in: .whitespaces), !b.isEmpty else { return nil }
            switch b.uppercased() {
            case "MN", "MANHATTAN": return "Manhattan"
            case "BK", "BROOKLYN": return "Brooklyn"
            case "BX", "BRONX": return "Bronx"
            case "QN", "QUEENS": return "Queens"
            case "SI", "STATEN ISLAND": return "Staten Island"
            default: return b
            }
        }()
        if let boroughName {
            return "\(trimmedAddr), \(boroughName), NY"
        }
        return "\(trimmedAddr), New York, NY"
    }

    private static func normalize(_ bin: String) -> String {
        bin.replacingOccurrences(of: ".0", with: "").trimmingCharacters(in: .whitespaces)
    }
}

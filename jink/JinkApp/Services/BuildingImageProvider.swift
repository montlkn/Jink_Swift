import Foundation
import UIKit
import MapKit

// Façade image source for buildings. Resolves once per BIN per session.
//
// Quality-first chain (all free):
//   0. The row's own `hero_image_url`, when set. Filled offline by matching
//      each BIN to its Wikidata item (exact BIN via P6082, else an item
//      geotagged on the building's footprint with a matching name) and taking
//      its Commons photo. Deterministic and verified, so it beats every live
//      guess below and overrides whatever an earlier resolve cached.
//   1. Architect's own project page (via /facade Worker) when an architect is
//      known — the only building-SPECIFIC, verified source. Runs first because
//      every coordinate-based source below grabs whatever is photogenic nearby,
//      not the actual building.
//   2. Wikipedia page-image for the building's exact title — editorially-chosen
//      lead photo. EXACT TITLE ONLY (no coordinate geosearch: "nearest file"
//      returns neighbours/portraits, not the subject).
//   3. Look Around with an across-the-street request point — Apple's pano car
//      drove the street, not through the building, so requesting from a point
//      offset toward the street (away from the building centroid) is more
//      likely to surface a pano that faces the façade than the centroid is.
//      NOTE: MKLookAroundScene is opaque — we cannot aim the camera heading or
//      pitch in code, so the request *coordinate* is the only lever.
//   4. R2 0deg_40pitch.jpg / 0deg_0pitch.jpg — top-down aerial, last resort.
//   5. .unavailable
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

    // Cache stores the winning source too, so a thin first resolve (architect
    // was nil → Look Around) can be UPGRADED once the building is hydrated and
    // an architect becomes available. Without this, the first architect-less
    // resolve permanently pins the wrong neighbour photo for the session.
    //
    // Also stores the architect/name that were ACTUALLY IN EFFECT for that
    // resolve. The upgrade check below only compares "do we have metadata now"
    // against "did we have it then" — it never recorded what "then" was, so
    // once a building landed on Look Around/aerial with a name already known,
    // EVERY subsequent call (every sheet open) still saw `haveName == true`
    // and re-ran the entire chain, and Look Around's own candidate search
    // isn't perfectly repeatable run-to-run (network timing on
    // `panoShowsBuilding`'s gate snapshot). That's what made the hero reshuffle
    // on every reopen, not just across cold launches. Comparing against the
    // metadata actually used last time makes the upgrade fire once, not forever.
    private var cache: [String: (image: BuildingImage, source: ImageSource, resolvedArchitect: String?, resolvedName: String?)] = [:]
    private var inflight: [String: Task<BuildingImage, Never>] = [:]
    /// Which `hero_image_url` a `.curated` cache entry was loaded from, so an
    /// edited URL replaces the old photo instead of being served stale.
    private var curatedURLByKey: [String: String] = [:]

    // Cross-session persistence. The in-memory `cache` above is "once per app
    // process" only — every cold launch re-ran the whole quality-first chain,
    // and since several tiers depend on live network calls (facade Worker,
    // Wikipedia, Look Around availability) whose success can vary transiently
    // between sessions, a different tier could win on a different day and the
    // hero visibly "shifted." This disk cache pins the winning choice per bin
    // so a repeat visit reloads the SAME image/pano directly instead of
    // re-running the resolution chain. Not written for `.userPhoto` (meant to
    // improve as more photos land) or `.aerial`/`.none` (already deterministic
    // or not worth pinning).
    private var diskCache: [String: DiskEntry]

    private struct DiskEntry: Codable {
        let source: ImageSource
        let payload: PersistPayload
        let resolvedArchitect: String?
        let resolvedName: String?
    }

    private enum PersistPayload: Codable {
        case url(String)
        case lookAround(lat: Double, lng: Double)
    }

    private static let diskCacheURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BuildingImageCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("hero_image_choices.json")
    }()

    private static func loadDiskCache() -> [String: DiskEntry] {
        guard let data = try? Data(contentsOf: diskCacheURL),
              let decoded = try? JSONDecoder().decode([String: DiskEntry].self, from: data)
        else { return [:] }
        // Look Around picks are never persisted going forward (see the write
        // site below) — drop any that were written by an earlier build before
        // that guard existed. Its own quality gate is deliberately permissive
        // (a mediocre façade beats the grey aerial), so a wrong or mediocre
        // pano pinned here would otherwise survive forever instead of getting
        // another shot at Wikipedia/architect next launch.
        return decoded.filter { $0.value.source != .lookAround }
    }

    private func persistDiskCache() {
        let snapshot = diskCache
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: BuildingImageProvider.diskCacheURL, options: .atomic)
        }
    }

    /// Reconstruct the image directly from a pinned choice — skips the whole
    /// candidate/gate search, so a repeat visit is fast AND stable. Returns
    /// nil when the pinned choice no longer resolves (dead link, pano gone),
    /// in which case the caller drops the entry and re-runs the full chain.
    private static func hydrate(_ entry: DiskEntry) async -> BuildingImage? {
        switch entry.payload {
        case .url(let urlString):
            guard let url = URL(string: urlString), let img = await RemoteImageCache.loadImage(from: url) else { return nil }
            return .bytes(img)
        case .lookAround(let lat, let lng):
            let req = MKLookAroundSceneRequest(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng))
            guard let scene = try? await req.scene else { return nil }
            return .lookAround(scene)
        }
    }

    // Diagnostic counters (read via `stats()` from any context for verification).
    // Per-source counters let us measure whether the free chain covers enough
    // buildings or whether paid Street View ever becomes worth revisiting.
    private var resolveCount = 0
    private var cacheHitCount = 0
    private var curatedHits = 0
    private var wikimediaHits = 0
    private var geosearchHits = 0
    private var architectSiteHits = 0
    private var userPhotoHits = 0
    private var lookAroundHits = 0
    /// Scan photo URL -> the BIN it was first shown for. A wrong pick files
    /// one photo under two buildings, and both AR cards then showed it. A
    /// photo can only stand for one building per session. Static, because
    /// `resolve` is: it is shared state, so it lives behind its own lock.
    private final class PhotoOwners: @unchecked Sendable {
        private let lock = NSLock()
        private var owner: [String: String] = [:]

        /// False when another BIN already holds this photo.
        func isFree(_ url: String, for bin: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return owner[url].map { $0 == bin } ?? true
        }

        /// Claim the photo for `bin`. Check and set in one step, so two
        /// buildings resolving at once can't both take it.
        func claim(_ url: String, for bin: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if let o = owner[url], o != bin { return false }
            owner[url] = bin
            return true
        }
    }
    private static let photoOwners = PhotoOwners()
    private var aerialHits = 0
    private var unavailableCount = 0

    private init() {
        diskCache = Self.loadDiskCache()
    }

    func stats() -> (resolves: Int, hits: Int, entries: Int,
                     wikimedia: Int, geosearch: Int, architectSite: Int, userPhoto: Int,
                     lookAround: Int, aerial: Int, unavailable: Int) {
        (resolveCount, cacheHitCount, cache.count,
         wikimediaHits, geosearchHits, architectSiteHits, userPhotoHits,
         lookAroundHits, aerialHits, unavailableCount)
    }

    func image(for bin: String, name: String? = nil, address: String?, borough: String? = nil, lat: Double?, lng: Double?, architect: String? = nil, heroURL: String? = nil) async -> BuildingImage {
        // BIN is the cache key, but it must NOT be the eligibility guard. Venue
        // and POI rows legitimately have no BIN (`bin: hit.bin ?? ""`), and
        // bailing here meant every one of them fell straight to a grey glyph
        // tile even though the resolve chain below has a pure-coordinate Look
        // Around path that would have worked. Coordinates are a valid identity
        // for a place; synthesize a key from them so those rows resolve and
        // still cache deterministically.
        var key = Self.normalize(bin)
        if key.isEmpty {
            guard let lat, let lng else { return .unavailable }
            key = String(format: "geo:%.5f,%.5f", lat, lng)  // ~1m precision
        }

        if let curated = heroURL.flatMap(Self.curatedURL) {
            if let hit = cache[key], hit.source == .curated, curatedURLByKey[key] == curated.absoluteString {
                cacheHitCount += 1
                return hit.image
            }
            if let img = await RemoteImageCache.loadImage(from: curated) {
                cache[key] = (.bytes(img), .curated, nil, nil)
                curatedURLByKey[key] = curated.absoluteString
                diskCache[key] = DiskEntry(source: .curated, payload: .url(curated.absoluteString), resolvedArchitect: nil, resolvedName: nil)
                persistDiskCache()
                curatedHits += 1
                print("[JINKDIAG] resolve bin=\(key) CURATED \(curated.absoluteString)")
                return .bytes(img)
            }
            print("[JINKDIAG] resolve bin=\(key) curated load FAILED, falling through")
        }

        let haveArchitect = (architect?.trimmingCharacters(in: .whitespaces)).map { !$0.isEmpty && $0 != "0" } ?? false
        let haveName = (name?.trimmingCharacters(in: .whitespaces)).map { !$0.isEmpty && $0 != "0" && $0 != "Building" } ?? false
        let architectKey = haveArchitect ? architect?.trimmingCharacters(in: .whitespaces) : nil
        let nameKey = haveName ? name?.trimmingCharacters(in: .whitespaces) : nil

        // Cold-launch hydrate: pin the choice a prior session already resolved
        // instead of re-running the whole chain (which can pick a different
        // tier this time and make the hero visibly shift). Falls through to a
        // full resolve if the pinned choice no longer loads.
        if cache[key] == nil, let stored = diskCache[key] {
            if let hydrated = await Self.hydrate(stored) {
                cache[key] = (hydrated, stored.source, stored.resolvedArchitect, stored.resolvedName)
                if stored.source == .curated, case .url(let u) = stored.payload { curatedURLByKey[key] = u }
                print("[JINKDIAG] resolve DISK-HIT bin=\(key) source=\(stored.source)")
            } else {
                diskCache.removeValue(forKey: key)
                persistDiskCache()
            }
        }
        if let hit = cache[key] {
            // Serve the cache UNLESS we can now do better. Two upgrade triggers,
            // both fired post-hydration when the thin first resolve fell to a
            // coordinate fallback (Look Around / aerial):
            //   - an architect just became available → the firm photo can win;
            //   - a real building name just became available → the Wikipedia
            //     exact-title / geosearch tier can win. Without this a thin
            //     first resolve (name nil) permanently pins the wrong neighbour
            //     Look Around even after "Vessel"/"Little Island" arrives.
            // Gated on the metadata VALUE changing since the last resolve, not
            // just "is metadata present now" — otherwise a building whose name
            // is already known on every call re-runs the whole chain (and
            // re-rolls Look Around's candidate search) on every single sheet
            // open, which is what made the hero shuffle on every reopen.
            let canUpgrade = hit.source != .curated && ((architectKey != nil && architectKey != hit.resolvedArchitect && hit.source != .architectSite)
                || (nameKey != nil && nameKey != hit.resolvedName
                    && hit.source != .wikimedia && hit.source != .geosearch
                    && hit.source != .architectSite && hit.source != .userPhoto))
            if !canUpgrade {
                cacheHitCount += 1
                print("[JINKDIAG] resolve CACHE-HIT bin=\(key) source=\(hit.source)")
                return hit.image
            }
            print("[JINKDIAG] resolve CACHE-UPGRADE bin=\(key) was=\(hit.source) (architect=\(architectKey ?? "nil") name=\(nameKey ?? "nil") changed)")
        }
        if let task = inflight[key] {
            return await task.value
        }

        resolveCount += 1
        print("[JINKDIAG] resolve START bin=\(key) name=\(name ?? "nil") architect=\(architect ?? "nil")")
        let task = Task<(BuildingImage, ImageSource, PersistPayload?), Never> { [key, name, address, borough, lat, lng, architect] in
            await Self.resolve(bin: key, name: name, address: address, borough: borough, lat: lat, lng: lng, architect: architect)
        }
        inflight[key] = Task { await task.value.0 }
        let (resolved, source, payload) = await task.value
        inflight[key] = nil
        // A curated photo can land while this live resolve was in flight (a
        // thumb without `heroURL` started it, the detail sheet with one
        // finished first). The live guess must not overwrite it, in memory or
        // on disk, or the next open shows a different photo.
        if let current = cache[key], current.source == .curated {
            return current.image
        }
        cache[key] = (resolved, source, architectKey, nameKey)
        // Look Around is deliberately excluded from disk persistence: its gate
        // is permissive by design (a mediocre façade beats the grey aerial),
        // so a wrong/mediocre pick pinned here would survive forever instead
        // of getting another shot at Wikipedia/architect on the next launch.
        // It still lives in the in-memory `cache` above, so it stays stable
        // for the rest of THIS session.
        if let payload, source != .lookAround {
            diskCache[key] = DiskEntry(source: source, payload: payload, resolvedArchitect: architectKey, resolvedName: nameKey)
            persistDiskCache()
        }
        print("[JINKDIAG] resolve DONE bin=\(key) WON=\(source)")
        switch source {
        case .curated: curatedHits += 1
        case .wikimedia: wikimediaHits += 1
        case .geosearch: geosearchHits += 1
        case .architectSite: architectSiteHits += 1
        case .userPhoto: userPhotoHits += 1
        case .lookAround: lookAroundHits += 1
        case .aerial: aerialHits += 1
        case .none: unavailableCount += 1
        }
        return resolved
    }

    nonisolated func prime(bin: String, name: String? = nil, address: String?, borough: String? = nil, lat: Double, lng: Double, architect: String? = nil, heroURL: String? = nil) {
        Task.detached(priority: .utility) {
            _ = await BuildingImageProvider.shared.image(for: bin, name: name, address: address, borough: borough, lat: lat, lng: lng, architect: architect, heroURL: heroURL)
        }
    }

    /// `hero_image_url` as a loadable URL, or nil when the column is blank.
    private static func curatedURL(_ raw: String) -> URL? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("http") else { return nil }
        return URL(string: t)
    }

    private enum ImageSource: String, Equatable, Codable { case curated, wikimedia, geosearch, architectSite, userPhoto, lookAround, aerial, none }

    // MARK: - Resolution

    private static func resolve(bin: String, name: String?, address: String?, borough: String?, lat: Double?, lng: Double?, architect: String?) async -> (BuildingImage, ImageSource, PersistPayload?) {
        let cleanName = name.flatMap { let t = $0.trimmingCharacters(in: .whitespaces); return (t.isEmpty || t == "0") ? nil : t }
        // Bracketed annotations ride along in this column — "Shreve, Lamb &
        // Harmon [william Lamb]" — and querying a firm's site with the brackets
        // attached matches nothing useful. Strip them before searching.
        let cleanArchitect = architect.flatMap { raw -> String? in
            let stripped = raw.replacingOccurrences(
                of: "\\[[^\\]]*\\]", with: "", options: .regularExpression
            ).trimmingCharacters(in: .whitespaces)
            return (stripped.isEmpty || stripped == "0") ? nil : stripped
        }

        // 1. Architect's own project page — FIRST when an architect is known.
        //    It is the only building-SPECIFIC, verified source.
        //    It is the only building-SPECIFIC, verified source: the /facade
        //    Worker returns a page it actually scraped an og:image from. Every
        //    coordinate-based source (geosearch, Look Around) suffers the
        //    proximity≠subject failure — e.g. 16 W 40th (Chipperfield's Bryant
        //    Tower) resolves to the neighbouring American Radiator Building.
        //    Putting the firm photo first is what fixes wrong-neighbour heroes.
        //    Most rows (no architect) skip this and fall straight through.
        if let cleanArchitect, let subject = cleanName ?? address.flatMap({ $0.isEmpty ? nil : $0 }) {
            print("[JINKDIAG] architect-branch ENTERED architect=\(cleanArchitect) subject=\(subject)")
            if let (img, url) = await architectSiteImage(architect: cleanArchitect, subject: subject) {
                return (.bytes(img), .architectSite, .url(url.absoluteString))
            }
        } else {
            print("[JINKDIAG] architect-branch SKIPPED cleanArchitect=\(cleanArchitect ?? "nil") cleanName=\(cleanName ?? "nil") address=\(address ?? "nil")")
        }

        // 2. Wikipedia page-image — the editorially-chosen lead photo for a
        //    named article. EXACT-TITLE ONLY: the coordinate geosearch path was
        //    removed because "nearest geotagged Commons file" returns portraits,
        //    neighbours, and unrelated street scenes (proven for 16 W 40th).
        //    GEO-GATED when we have building coords: a bare building name is
        //    often a common word that collides with an unrelated article (the
        //    building literally named "Albea" matched the Fiat Albea car). The
        //    gate accepts the article ONLY if it is geotagged within ~300m of
        //    the building — a real named building has an on-site geotag; a car /
        //    person / far-away place does not, and we fall through to a real
        //    street photo instead of pinning a confident wrong hero.
        if let (img, url) = await wikimediaImage(name: cleanName, lat: lat, lng: lng) {
            return (.bytes(img), .wikimedia, .url(url.absoluteString))
        }

        // 2.5. Wikipedia geosearch — coordinate-GATED. The exact-title path
        //    misses whenever the stored name isn't the precise article title
        //    (detail titled by address, slightly-off name). Geosearch finds
        //    geotagged articles near the centroid; the gate below accepts a
        //    candidate ONLY when its OWN geotag sits within ~60m of the building
        //    AND its page-image isn't a logo. That distance gate is what makes
        //    this safe — the prior ungated geosearch returned neighbours and
        //    portraits. A landmark (Vessel/Little Island) has an article
        //    geotagged on its footprint and passes; a generic lot (a U-Haul
        //    garage) has no on-site geotagged article and falls through.
        if let lat, let lng, let (img, url) = await geosearchImage(lat: lat, lng: lng) {
            return (.bytes(img), .geosearch, .url(url.absoluteString))
        }

        // 3. A photo a user took of this building.
        //
        // Ranked above every coordinate-derived source and below the two
        // verified editorial ones. The distinction that matters: Look Around
        // and the aerial are guesses ABOUT a location, while a confirmed scan
        // photo is definitionally of THIS building — someone stood in front of
        // it and pointed a camera. It is also the only source here that gets
        // better as the app is used rather than costing more per building.
        //
        // Cross-user on purpose (`scan_photos_for_bin_public`): the best shot
        // of a building should surface regardless of who took it. Candidates
        // rather than one URL because many rows still point at R2's `scans/`
        // prefix, which carries a 3-day expiry — those objects are long gone,
        // and an older surviving photo beats a dead link rendering as a stuck
        // spinner. Same probe-then-load shape `BuildingInfoViewModel` uses.
        if bin.allSatisfy(\.isNumber), !bin.isEmpty {
            let candidates = await ScanQueryService.shared.photoCandidates(bin: bin, limit: 5)
            for candidate in candidates {
                guard let url = URL(string: candidate) else { continue }
                guard photoOwners.isFree(candidate, for: bin) else { continue }
                if let img = await RemoteImageCache.loadImage(from: url) {
                    guard photoOwners.claim(candidate, for: bin) else { continue }
                    print("[JINKDIAG] resolve bin=\(bin) userPhoto HIT")
                    return (.bytes(img), .userPhoto, nil)
                }
            }
        }

        // 4. Look Around. MKLookAroundScene can't be aimed, so the only lever is
        //    the request coordinate. Try the address-snapped mapItem (Apple's own
        //    street snap), then an across-the-street offset point, then centroid.
        if let address, !address.trimmingCharacters(in: .whitespaces).isEmpty,
           let lat, let lng,
           let mapItem = await searchMapItem(address: address, borough: borough, lat: lat, lng: lng) {
            let req = MKLookAroundSceneRequest(mapItem: mapItem)
            if let scene = try? await req.scene, await panoShowsBuilding(scene, label: "mapItem") {
                let coord = mapItem.placemark.location?.coordinate
                return (.lookAround(scene), .lookAround, coord.map { .lookAround(lat: $0.latitude, lng: $0.longitude) })
            }
            if let snapped = mapItem.placemark.location?.coordinate {
                let coordReq = MKLookAroundSceneRequest(coordinate: snapped)
                if let scene = try? await coordReq.scene, await panoShowsBuilding(scene, label: "snapped") {
                    return (.lookAround(scene), .lookAround, .lookAround(lat: snapped.latitude, lng: snapped.longitude))
                }
            }
        }
        if let lat, let lng {
            // Across-the-street: nudge the request point ~25m toward the nearest
            // road so Apple's pano (which lives on the street) is reachable and
            // its default pose looks back across at the building.
            for coord in acrossStreetCandidates(lat: lat, lng: lng) {
                let req = MKLookAroundSceneRequest(coordinate: coord)
                if let scene = try? await req.scene, await panoShowsBuilding(scene, label: "across-street") {
                    return (.lookAround(scene), .lookAround, .lookAround(lat: coord.latitude, lng: coord.longitude))
                }
            }
        }

        // 5. R2 aerial top-down — last resort before placeholder. Keyed by real
        // BIN only: coordinate-keyed callers (venues/POIs with no BIN) carry a
        // synthetic "geo:lat,lng" key that would build a guaranteed-404 URL and
        // burn two round-trips before falling through.
        guard bin.allSatisfy(\.isNumber), !bin.isEmpty else { return (.unavailable, .none, nil) }
        let candidates = [
            "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(bin)/0deg_40pitch.jpg",
            "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(bin)/0deg_0pitch.jpg"
        ]
        for str in candidates {
            guard let url = URL(string: str) else { continue }
            if let img = await RemoteImageCache.loadImage(from: url) {
                return (.bytes(img), .aerial, nil)
            }
        }
        return (.unavailable, .none, nil)
    }

    // MARK: - Architect site (Cloudflare Worker)

    /// Percent-encoding for a query VALUE, which is not the same set as a
    /// query string. `.urlQueryAllowed` permits `&`, `=` and `+`, because they
    /// are legal in a query — they are its syntax. Encoding a value with it
    /// silently truncates that value at the first `&`: the architect
    /// "Skidmore, Owings & Merrill" went out as `architect=Skidmore, Owings`
    /// with ` Merrill` parsed as a separate parameter, so the Worker searched
    /// for half a firm name. That hits most historical NYC practices —
    /// McKim, Mead & White; Shreve, Lamb & Harmon; Carrère & Hastings — and
    /// the failure is invisible, because a truncated name simply returns no
    /// result rather than erroring.
    private static let queryValueAllowed: CharacterSet = {
        CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+?#"))
    }()

    /// Ask the nyc-archive-proxy Worker's `/facade` route for the façade photo
    /// from the architect's own project page. The Worker runs a keyless web
    /// search, finds the firm-domain result, scrapes its og:image, and caches
    /// the answer at the edge — so this is one cheap request, no LLM. Returns
    /// nil on any miss; the caller falls through to Look Around.
    private static func architectSiteImage(architect: String, subject: String) async -> (UIImage, URL)? {
        // Always production: /facade is a public read-only route and there's no
        // reason to require a locally-running Worker just to see hero images in
        // the simulator (unlike the archive routes, which devs run locally).
        let base = "https://nyc-archive-proxy.archivalimages.workers.dev"
        guard let a = architect.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed),
              let s = subject.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed),
              let url = URL(string: "\(base)/facade?architect=\(a)&name=\(s)")
        else { print("[JINKDIAG] facade URL build FAILED"); return nil }

        print("[JINKDIAG] facade GET \(url.absoluteString)")
        struct FacadeResponse: Decodable { let image_url: String? }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let pair = try? await URLSession.shared.data(for: req)
        guard let (data, resp) = pair else {
            print("[JINKDIAG] facade REQUEST THREW (no data/connection failed)")
            return nil
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        let bodyPreview = String(data: data, encoding: .utf8)?.prefix(200) ?? "<non-utf8>"
        print("[JINKDIAG] facade HTTP \(code) body=\(bodyPreview)")
        guard code == 200,
              let parsed = try? JSONDecoder().decode(FacadeResponse.self, from: data),
              let imgStr = parsed.image_url, let imgUrl = URL(string: imgStr)
        else { print("[JINKDIAG] facade no usable image_url"); return nil }
        // Belt-and-suspenders: the Worker already filters logo/wordmark og:images,
        // but reject here too in case of a stale cached Worker response — a wrong
        // confident logo (e.g. a developer's company branding) is worse than
        // falling through to Wikipedia/Look Around.
        if isNonPhotoPageImage(imgStr) {
            print("[JINKDIAG] facade REJECT non-photo image_url=\(imgStr)")
            return nil
        }
        guard let img = await RemoteImageCache.loadImage(from: imgUrl) else {
            print("[JINKDIAG] facade image_url=\(imgStr) loadImage=FAILED")
            return nil
        }
        // Decoded-image logo guard — same as the Wikipedia path. The Worker's
        // og:image for a firm page is frequently the header wordmark/logo (e.g.
        // big.dk → BIG monogram) which the filename filter can't catch. A wrong
        // confident logo hero is worse than falling through to Look Around.
        if isLikelyLogo(img) {
            print("[JINKDIAG] facade REJECT logo-heuristic image_url=\(imgStr)")
            return nil
        }
        print("[JINKDIAG] facade image_url=\(imgStr) loadImage=OK")
        return (img, imgUrl)
    }


    // MARK: - Look Around quality gate

    /// Reject a Look Around pano that plainly isn't showing a building.
    ///
    /// `MKLookAroundScene` is opaque: heading and pitch cannot be set in code,
    /// so there is no way to aim the camera at the façade. The request
    /// coordinate is the only lever and it is not enough — the Puck Building
    /// resolved to a frame filled by a bright green junk-removal dumpster.
    /// Since we cannot steer the shot, we judge it and move on.
    ///
    /// Two cheap signals, both computed on a 32x32 downsample:
    ///   (a) Saturation. Façades are overwhelmingly low-chroma — brick, stone,
    ///       concrete, glass. A frame where a single strong hue owns a large
    ///       share of pixels is a vehicle, a dumpster, an awning or foliage.
    ///   (b) Edge structure. Buildings carry strong vertical and horizontal
    ///       lines (window heads, sills, piers). A frame with very little edge
    ///       energy is sky, a blank wall, or an out-of-focus obstruction.
    ///
    /// Deliberately permissive: a mediocre façade shot beats the grey aerial
    /// we fall through to, so this only fires on frames that are clearly not
    /// architecture. It runs during resolve, which `prime()` already drives off
    /// the critical path, so the snapshot cost lands on prefetch rather than on
    /// the tap.
    private static func panoShowsBuilding(_ scene: MKLookAroundScene, label: String) async -> Bool {
        let opts = MKLookAroundSnapshotter.Options()
        // Small: this frame is judged, never shown. `LookAroundThumb` takes its
        // own full-size snapshot for display.
        opts.size = CGSize(width: 256, height: 192)
        opts.pointOfInterestFilter = .excludingAll
        let snapshotter = MKLookAroundSnapshotter(scene: scene, options: opts)
        guard let snap = try? await snapshotter.snapshot else {
            // Can't judge it — don't discard a scene over a snapshot failure.
            return true
        }
        guard let verdict = frameLooksArchitectural(snap.image) else { return true }
        if !verdict.pass {
            print("[JINKDIAG] lookAround REJECT (\(label)) flat-or-hue hueShare=\(String(format: "%.2f", verdict.dominantHueShare)) edge=\(String(format: "%.3f", verdict.edgeEnergy))")
        }
        return verdict.pass
    }

    /// Measure the two gate signals. Returns nil when the bitmap can't be read,
    /// which the caller treats as "don't judge".
    private static func frameLooksArchitectural(
        _ img: UIImage
    ) -> (pass: Bool, dominantHueShare: Double, edgeEnergy: Double)? {
        let side = 32
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        let thumb = renderer.image { _ in
            img.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        guard let cg = thumb.cgImage,
              let provider = cg.dataProvider,
              let raw = provider.data,
              let ptr = CFDataGetBytePtr(raw) else { return nil }
        let bpp = max(cg.bitsPerPixel / 8, 3)

        var luma = [Double](repeating: 0, count: side * side)
        // 12 hue bins, counted only for pixels with real chroma.
        var hueBins = [Int](repeating: 0, count: 12)
        let total = side * side

        for i in 0..<total {
            let o = i * bpp
            let r = Double(ptr[o]) / 255.0
            let g = Double(ptr[o + 1]) / 255.0
            let b = Double(ptr[o + 2]) / 255.0
            luma[i] = 0.2126 * r + 0.7152 * g + 0.0722 * b

            let maxC = max(r, g, b), minC = min(r, g, b)
            let delta = maxC - minC
            let sat = maxC <= 0.001 ? 0 : delta / maxC
            // Only strongly-coloured, non-shadow pixels vote on hue.
            guard sat > 0.45, maxC > 0.15, delta > 0.001 else { continue }
            var hue: Double
            if maxC == r { hue = 60 * (((g - b) / delta).truncatingRemainder(dividingBy: 6)) }
            else if maxC == g { hue = 60 * (((b - r) / delta) + 2) }
            else { hue = 60 * (((r - g) / delta) + 4) }
            if hue < 0 { hue += 360 }
            hueBins[min(Int(hue / 30), 11)] += 1
        }

        let dominantHueShare = Double(hueBins.max() ?? 0) / Double(total)

        // Mean absolute gradient, horizontal + vertical. Architecture has
        // sustained edge energy; sky and blurred foreground do not.
        var edgeSum = 0.0
        var edgeCount = 0
        for y in 0..<side {
            for x in 0..<side {
                let i = y * side + x
                if x + 1 < side { edgeSum += abs(luma[i] - luma[i + 1]); edgeCount += 1 }
                if y + 1 < side { edgeSum += abs(luma[i] - luma[i + side]); edgeCount += 1 }
            }
        }
        let edgeEnergy = edgeCount == 0 ? 0 : edgeSum / Double(edgeCount)

        // Coarse contrast: luma spread across 8x8 blocks. Fine edges alone
        // passed a close-up of a granite wall (the stone's speckle is all
        // edge). A real facade shot has large light and dark areas, windows
        // against piers, sky against roofline; a wall filling the lens has
        // none, so its blocks all average to the same grey.
        let block = side / 8
        var blocks: [Double] = []
        for by in 0..<8 {
            for bx in 0..<8 {
                var sum = 0.0
                for y in (by * block)..<((by + 1) * block) {
                    for x in (bx * block)..<((bx + 1) * block) { sum += luma[y * side + x] }
                }
                blocks.append(sum / Double(block * block))
            }
        }
        let mean = blocks.reduce(0, +) / Double(blocks.count)
        let coarseContrast = (blocks.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(blocks.count)).squareRoot()

        // Thresholds set to fire only on clear failures: a third of the frame
        // in one saturated hue, a nearly featureless frame, or one flat surface.
        let pass = dominantHueShare < 0.33 && edgeEnergy > 0.012 && coarseContrast > 0.045
        return (pass, dominantHueShare, edgeEnergy)
    }

    // MARK: - Wikimedia

    /// Resolve a building façade photo from Wikipedia's page image for the
    /// building's exact title — an editorially-chosen lead photo, usually a
    /// clean front-on façade. EXACT TITLE ONLY: the former coordinate-geosearch
    /// fallback was removed because "nearest geotagged Commons file" is not a
    /// photo OF the building (it returned portraits, the neighbouring American
    /// Radiator Building, and unrelated street scenes for 16 W 40th). A wrong
    /// confident photo is worse than falling through to Look Around.
    /// Returns nil on any miss; the caller falls through to the next source.
    private static func wikimediaImage(name: String?, lat: Double?, lng: Double?) async -> (UIImage, URL)? {
        guard let name, let (url, articleCoord) = await wikipediaPageImageURL(title: name) else { return nil }
        // Subject-verification gate: when we know where the building is, the
        // matched article must be geotagged near it. Rejects name-collision
        // false positives ("Albea" → Fiat Albea car, which has no on-site
        // geotag) while landmarks geotagged on their footprint pass. Skipped
        // only when we have no building coords to check against.
        if let lat, let lng {
            let maxDistance = 300.0 // metres — generous for centroid-vs-article geotag
            guard let articleCoord else {
                print("[JINKDIAG] wikimedia REJECT title=\(name) — article has no geotag (name collision guard)")
                return nil
            }
            let dist = CLLocation(latitude: articleCoord.latitude, longitude: articleCoord.longitude)
                .distance(from: CLLocation(latitude: lat, longitude: lng))
            if dist > maxDistance {
                print("[JINKDIAG] wikimedia REJECT title=\(name) — article geotag \(Int(dist))m away (> \(Int(maxDistance))m)")
                return nil
            }
        }
        guard let img = await RemoteImageCache.loadImage(from: url) else { return nil }
        if isLikelyLogo(img) {
            print("[JINKDIAG] wikimedia REJECT logo-heuristic url=\(url.absoluteString)")
            return nil
        }
        return (img, url)
    }

    /// Substrings that mark a Wikipedia page-image as a logo / crest / icon
    /// rather than a photo of the building. Matched case-insensitively against
    /// the `pageimage` source filename. `.svg` page-images are almost always
    /// logos, wordmarks, or diagrams — never a façade photo — so they're
    /// rejected by extension too. Proven case: "Woolworth Building" returns
    /// `Woolworth_Building_logo.svg` (a "W" monogram) as its page-image.
    private static let nonPhotoPageImageMarkers = [
        "logo", "icon", "seal", "crest", "coat_of_arms",
        "wordmark", "brandmark", "monogram", "emblem", "symbol",
        "favicon", "sprite"
    ]

    /// True when a Wikipedia `pageimage` filename looks like a logo/crest/icon
    /// (or is an SVG), i.e. NOT a photo of the building.
    private static func isNonPhotoPageImage(_ filename: String) -> Bool {
        let lower = filename.lowercased()
        if lower.hasSuffix(".svg") { return true }
        return nonPhotoPageImageMarkers.contains { lower.contains($0) }
    }

    /// Heuristic: does this decoded UIImage look like a logo/wordmark rather than
    /// a building photograph? Applied to BOTH architect-site AND Wikipedia bytes
    /// after download — a wrong confident logo is worse than falling through.
    ///
    /// Three rejection criteria:
    ///   (a) Extreme aspect ratio (w/h > 3 or h/w > 3) — wordmark banners.
    ///   (b) Very small intrinsic size (< 200px on the short side) — icons.
    ///   (c) Near-flat / low-color — downscale to 16x16, quantize to 6-bit RGB;
    ///       if <= 6 distinct color buckets OR one bucket covers > 85% of pixels,
    ///       it's a flat logo/wordmark.
    private static func isLikelyLogo(_ img: UIImage) -> Bool {
        let w = img.size.width * img.scale
        let h = img.size.height * img.scale
        guard w > 0, h > 0 else { return true }
        // (a) Extreme aspect ratio
        if w / h > 3.0 || h / w > 3.0 { return true }
        // (b) Too small — icon or favicon
        if min(w, h) < 200 { return true }
        // (c) Color flatness — render to 16x16 bitmap and count distinct
        //     quantized colors. Flat logos are near-monochrome.
        let thumbSize = CGSize(width: 16, height: 16)
        let renderer = UIGraphicsImageRenderer(size: thumbSize)
        let thumb = renderer.image { _ in img.draw(in: CGRect(origin: .zero, size: thumbSize)) }
        guard let cgImg = thumb.cgImage else { return false }
        guard let dataProvider = cgImg.dataProvider,
              let rawData = dataProvider.data,
              let ptr = CFDataGetBytePtr(rawData) else { return false }
        let bpp = max(cgImg.bitsPerPixel / 8, 3)
        let pixelCount = 16 * 16
        var buckets = [UInt32: Int]()
        for i in 0..<pixelCount {
            let offset = i * bpp
            let r = UInt32(ptr[offset]) >> 2       // 6-bit
            let g = UInt32(ptr[offset + 1]) >> 2
            let b = UInt32(ptr[offset + 2]) >> 2
            let key = (r << 12) | (g << 6) | b
            buckets[key, default: 0] += 1
        }
        if buckets.count <= 6 { return true }
        let maxBucket = buckets.values.max() ?? 0
        if Double(maxBucket) / Double(pixelCount) > 0.85 { return true }
        return false
    }

    /// Wikipedia REST: thumbnail for the page titled `title`, if it has one.
    /// Rejects page-images whose source filename is a logo/crest/icon/SVG so the
    /// caller falls through to a real photo (Look Around / aerial) instead of
    /// pinning a monogram as the hero. `piprop=...|name` carries the source
    /// filename needed for that check.
    /// Public entry: resolve a hero image URL for a place (park / cemetery)
    /// from its Wikipedia article title. Reuses the non-photo-gated page-image
    /// lookup so it inherits the logo/crest/SVG rejection. Returns nil on miss;
    /// the caller renders without a hero, exactly like the lore sheet does.
    static func placeHeroImageURL(wikipediaTitle: String) async -> URL? {
        await wikipediaPageImageURL(title: wikipediaTitle)?.url
    }

    private static func wikipediaPageImageURL(title: String) async -> (url: URL, coord: CLLocationCoordinate2D?)? {
        guard let enc = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let api = URL(string: "https://en.wikipedia.org/w/api.php?action=query&format=json&prop=pageimages%7Ccoordinates&piprop=thumbnail%7Cname&pithumbsize=800&redirects=1&titles=\(enc)")
        else { return nil }
        guard let data = await jsonData(from: api),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = json["query"] as? [String: Any],
              let pages = query["pages"] as? [String: Any]
        else { return nil }
        for (_, page) in pages {
            guard let p = page as? [String: Any] else { continue }
            // Reject logos / crests / icons / SVGs — they're not the building.
            if let name = p["pageimage"] as? String, isNonPhotoPageImage(name) {
                print("[JINKDIAG] wikimedia REJECT non-photo pageimage=\(name)")
                continue
            }
            // Article's own geotag (first `coordinates` entry), if any — the
            // caller uses it to reject name-collision false matches.
            var coord: CLLocationCoordinate2D?
            if let coords = p["coordinates"] as? [[String: Any]],
               let first = coords.first,
               let clat = first["lat"] as? Double, let clng = first["lon"] as? Double {
                coord = CLLocationCoordinate2D(latitude: clat, longitude: clng)
            }
            if let thumb = p["thumbnail"] as? [String: Any],
               let src = thumb["source"] as? String,
               let url = URL(string: src) {
                return (url, coord)
            }
        }
        return nil
    }

    // MARK: - Wikipedia geosearch (coordinate-gated)

    /// Find a Wikipedia article geotagged essentially AT the building and return
    /// its non-logo page image. Unlike the exact-title path this needs no name —
    /// it queries `list=geosearch` around the centroid, then `prop=pageimages`
    /// for the candidates. The DISTANCE GATE (candidate's own geotag within
    /// `maxDistance` of the centroid) is the safety net: it rejects the
    /// neighbour/portrait false-matches that got the ungated geosearch removed.
    /// Returns nil on any miss; the caller falls through to Look Around.
    private static func geosearchImage(lat: Double, lng: Double) async -> (UIImage, URL)? {
        // On-footprint only. A NYC lot is ~7.5m wide × ~30m deep, so a building's
        // OWN Wikipedia article geotags within ~15m of its centroid (geocode
        // error). At 60m this gate spanned ~8 lots and every neighbour inherited
        // the block's one famous article's photo — proven in SoHo, where the
        // Gunther Building (the only WP-articled building on the Broome/Greene/
        // Wooster block) became the hero for 477-479, 464-468, 476-478 etc.,
        // all 36-52m away. 25m keeps the true subject (≤15m) and rejects the
        // nearest wrong neighbour (≥36m); non-landmark rows fall through to a
        // real Look Around pano of the actual building instead.
        let maxDistance = 25.0   // metres — candidate must be ~on the footprint
        let searchRadius = 120   // metres — geosearch lookup radius
        let coord = "\(lat)%7C\(lng)"
        guard let listURL = URL(string: "https://en.wikipedia.org/w/api.php?action=query&format=json&list=geosearch&gscoord=\(coord)&gsradius=\(searchRadius)&gslimit=10") else { return nil }
        guard let data = await jsonData(from: listURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = json["query"] as? [String: Any],
              let geo = query["geosearch"] as? [[String: Any]] else { return nil }

        // Nearest-first; keep only those within the distance gate.
        let centroid = CLLocation(latitude: lat, longitude: lng)
        let candidates: [(title: String, dist: Double)] = geo.compactMap { row in
            guard let title = row["title"] as? String,
                  let clat = row["lat"] as? Double,
                  let clng = row["lon"] as? Double else { return nil }
            let dist = CLLocation(latitude: clat, longitude: clng).distance(from: centroid)
            return dist <= maxDistance ? (title, dist) : nil
        }.sorted { $0.dist < $1.dist }

        for cand in candidates {
            print("[JINKDIAG] geosearch candidate=\(cand.title) dist=\(Int(cand.dist))m")
            guard let (url, _) = await wikipediaPageImageURL(title: cand.title) else { continue }
            guard let img = await RemoteImageCache.loadImage(from: url) else { continue }
            if isLikelyLogo(img) {
                print("[JINKDIAG] geosearch REJECT logo-heuristic title=\(cand.title)")
                continue
            }
            print("[JINKDIAG] geosearch WON title=\(cand.title) dist=\(Int(cand.dist))m")
            return (img, url)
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

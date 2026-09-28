import SwiftUI
import Supabase

// Single source of truth for building data across the entire app.
// Owns:
//   - A BIN-keyed cache of full Building objects (serves BuildingInfoView, explore, lists)
//   - The user's scanned buildings list (serves PassportViewModel and ScannedBuildingsSheet)
//
// One service load, zero redundant DB round-trips across surfaces.
// Injected into the SwiftUI environment alongside AppState and LocationService.

@Observable
final class BuildingCacheService {

    // MARK: - Singleton

    static let shared = BuildingCacheService()

    // MARK: - Public state (observed by views)

    /// The current user's scanned buildings, deduplicated and enriched. Set once per session.
    private(set) var scannedBuildings: [ScannedBuilding] = []
    private(set) var scannedBuildingsLoaded = false

    // MARK: - Private cache

    private var buildingCache: [String: Building] = [:]
    private var scannedUserID: String? = nil
    private let lock = NSLock()

    // MARK: - Building fetch (used by BuildingInfoViewModel, detail sheets)

    /// Returns a cached Building immediately if available, otherwise fetches from DB.
    /// Applies name-preservation: if the DB record has null name but caller supplied one, it's kept.
    func fetch(
        bin: String?,
        name: String?,
        latitude: Double?,
        longitude: Double?,
        userId: String? = nil
    ) async -> Building? {
        let cleanBIN = normalizedBIN(bin ?? "")

        if !cleanBIN.isEmpty, let cached = lock.withLock({ buildingCache[cleanBIN] }) {
            return cached
        }

        var fetched: Building?

        // One call instead of two racing ones: the RPC matches `.0`-suffixed
        // and bare BINs on both sides.
        if !cleanBIN.isEmpty && cleanBIN != "unknown" {
            fetched = try? await withTimeout(seconds: 3) {
                await BuildingQueryService.shared.building(bin: cleanBIN)
            }
        }

        if fetched == nil, let name, !name.isEmpty {
            fetched = try? await withTimeout(seconds: 3) {
                try await BuildingQueryService.shared
                    .buildings(facet: "building_name", value: name, exact: true, limit: 1).first
            }
        }

        // This coordinate fallback never returned a row before. geocoded_lat
        // and geocoded_lng are TEXT, so `.gte`/`.lte` compared them as strings,
        // and NYC's negative longitudes make that range predicate
        // unsatisfiable. The RPC casts to double precision.
        if fetched == nil, let lat = latitude, let lng = longitude {
            fetched = try? await withTimeout(seconds: 4) {
                await BuildingQueryService.shared.buildings(
                    minLat: lat - 0.0005, maxLat: lat + 0.0005,
                    minLng: lng - 0.0005, maxLng: lng + 0.0005,
                    limit: 1
                ).first
            }
        }

        guard var result = fetched else { return nil }

        let dbNameIsEmpty = result.name.map { $0.isEmpty || $0 == "0" } ?? true
        if dbNameIsEmpty, let callerName = name, !callerName.isEmpty, callerName != "0" {
            result = result.withName(callerName)
        }

        let cacheKey = normalizedBIN(result.bin)
        if !cacheKey.isEmpty {
            lock.withLock { buildingCache[cacheKey] = result }
        }

        let binForR2 = cacheKey.isEmpty ? cleanBIN : cacheKey
        let heroUrl = result.heroImageUrl
        if !binForR2.isEmpty {
            if let lat = result.latitude, let lng = result.longitude {
                BuildingImageProvider.shared.prime(bin: binForR2, name: result.name, address: result.address, borough: result.borough, lat: lat, lng: lng, architect: result.architect, heroURL: result.heroImageUrl)
            }
            Task(priority: .utility) {
                if let heroStr = heroUrl, let heroURL = URL(string: heroStr) {
                    await RemoteImageCache.prefetch(url: heroURL)
                }
            }
        }

        return result
    }

    /// Force a fresh DB fetch of the COMPLETE row for `bin`, bypassing the cache
    /// read. The plain `fetch(...)` short-circuits on any cached entry — and the
    /// map primes THIN buildings (architect/year nil) into that cache, so the
    /// detail sheet calling `fetch` would get the thin row back and never learn
    /// the architect. This always hits the DB, then upgrades the cache with the
    /// full row so subsequent reads are complete too. Returns nil if no row.
    func fetchFull(bin: String) async -> Building? {
        let cleanBIN = normalizedBIN(bin)
        guard !cleanBIN.isEmpty, cleanBIN != "unknown" else { return nil }
        let fetched = try? await withTimeout(seconds: 4) {
            await BuildingQueryService.shared.building(bin: cleanBIN)
        }
        guard let result = fetched else { return nil }
        let cacheKey = normalizedBIN(result.bin)
        if !cacheKey.isEmpty {
            lock.withLock { buildingCache[cacheKey] = result }
        }
        return result
    }

    /// Returns a cached Building for the given BIN, or nil if not yet fetched.
    func cachedBuilding(for bin: String) -> Building? {
        lock.withLock { buildingCache[normalizedBIN(bin)] }
    }

    /// Seed the cache from an already-fetched Building (e.g. from Explore map load).
    func prime(_ building: Building) {
        let key = normalizedBIN(building.bin)
        guard !key.isEmpty else { return }
        lock.withLock {
            if let existing = buildingCache[key] {
                buildingCache[key] = richer(preferred: building, fallback: existing)
            } else {
                buildingCache[key] = building
            }
        }
    }

    // MARK: - Scanned buildings (owned here, read by Passport + any other consumer)

    /// Load the user's scan history and enrich all BINs in one batch query.
    /// Safe to call multiple times — no-ops if already loaded for this user.
    /// Pass `force: true` to bypass the once-per-session guard (e.g. on pull-to-refresh).
    @MainActor
    func loadScannedBuildings(userId: String, force: Bool = false) async {
        guard force || scannedUserID != userId || !scannedBuildingsLoaded else { return }
        scannedUserID = userId

        // Restore from disk immediately so UI has something to show
        if !force, let cached = loadScannedFromDisk(userId: userId) {
            scannedBuildings = cached
        }

        do {
            let rawScans = try await fetchRawScans(userId: userId)
            // Phase 1: show immediately with whatever we have
            scannedBuildings = buildScannedList(from: rawScans, infoMap: [:], dropUnmatched: false)
            scannedBuildingsLoaded = true

            // Phase 2: batch-enrich all BINs in one query
            let bins = rawScans.map(\.bin)
            if !bins.isEmpty {
                let infoMap = await enrichBuildings(bins: bins)
                scannedBuildings = buildScannedList(from: rawScans, infoMap: infoMap, dropUnmatched: true)

                // Prime the full building cache with enriched full Building objects
                for (bin, building) in infoMap {
                    lock.withLock {
                        if buildingCache[bin] == nil { buildingCache[bin] = building }
                    }
                }

                // Warm façade image cache (Wikimedia → Archives → Look Around → R2)
                for bin in bins {
                    if let b = infoMap[bin], let lat = b.latitude, let lng = b.longitude {
                        BuildingImageProvider.shared.prime(bin: bin, name: b.name, address: b.address, borough: b.borough, lat: lat, lng: lng, architect: b.architect, heroURL: b.heroImageUrl)
                    }
                }
            }

            saveScannedToDisk(userId: userId)
        } catch {
            print("[BuildingCacheService] loadScannedBuildings error: \(error)")
        }
    }

    /// Another user's scanned buildings, enriched, without touching the
    /// signed-in user's `scannedBuildings`.
    func fetchScannedBuildings(forUser userId: String) async -> [ScannedBuilding] {
        guard let raw = try? await fetchRawScans(userId: userId), !raw.isEmpty else { return [] }
        let infoMap = await enrichBuildings(bins: raw.map(\.bin))
        return buildScannedList(from: raw, infoMap: infoMap, dropUnmatched: true)
    }

    // MARK: - Private: scanned buildings helpers

    private func fetchRawScans(userId: String) async throws -> [(bin: String, photoUrl: String?, address: String?, date: Date?)] {
        // `scans` lives on the BUILDINGS Supabase project — same project
        // that holds buildings_full_merge_scanning. Schema there: confirmed_bin,
        // user_contributed_address, etc. The main project has an empty scans
        // table with a different schema (confirmed_bbl) — do not touch it.
        // Phase 3.2.1 wrongly moved this read to `client`, blanking out the
        // passport. Restored here.
        //
        // Reads go through ScanQueryService now: the table is no longer
        // anon-selectable. The RPC applies the same null/empty/'0' BIN filters
        // and the same newest-first ordering.
        let rows = try await ScanQueryService.shared.history(userId: userId)

        // Sort newest-first by the row's own timestamp before dedup, rather
        // than trusting the RPC's row order. `seen` below keeps the FIRST
        // occurrence of a BIN — if the server ever returned rows out of order
        // (or the RPC's ordering assumption drifted), that used to silently
        // keep a STALE scan of a re-scanned building instead of the newest
        // one, with no client-side signal that anything was wrong.
        let sortedRows = rows.sorted { lhs, rhs in
            guard let l = lhs.createdAt, let r = rhs.createdAt else { return lhs.createdAt != nil }
            return l > r
        }

        var seen = Set<String>()
        var result: [(bin: String, photoUrl: String?, address: String?, date: Date?)] = []
        for row in sortedRows {
            guard let rawBin = row.confirmedBin, !rawBin.isEmpty, rawBin != "0", rawBin != "null" else { continue }
            let bin = rawBin.replacingOccurrences(of: ".0", with: "").trimmingCharacters(in: .whitespaces)
            guard !bin.isEmpty, !seen.contains(bin) else { continue }
            seen.insert(bin)
            result.append((bin: bin, photoUrl: row.userPhotoUrl, address: row.userContributedAddress, date: row.createdAt))
        }
        return result
    }

    private func enrichBuildings(bins: [String]) async -> [String: Building] {
        // The RPC normalizes `.0` on both sides, so the old trick of sending
        // every BIN twice (raw and `.0`-suffixed) to cover the mixed storage
        // format is no longer needed.
        let rows = await BuildingQueryService.shared.buildings(bins: bins)

        var result: [String: Building] = [:]
        for building in rows {
            let cleanBin = normalizedBIN(building.bin)
            guard !cleanBin.isEmpty else { continue }
            result[cleanBin] = building
        }

#if DEBUG
        let missedBins = Set(bins).subtracting(Set(result.keys))
        if !missedBins.isEmpty { print("[BCS] Enrichment misses: \(missedBins.prefix(5))") }
#endif

        return result
    }

    /// `dropUnmatched` must be FALSE before enrichment has run.
    ///
    /// Phase 1 calls this with an empty `infoMap` to "show immediately with
    /// whatever we have" — but the unmatched guard below then dropped every
    /// single scan, so phase 1 rendered an EMPTY list and set
    /// `scannedBuildingsLoaded = true`. The passport showed nothing until phase
    /// 2 landed, which is the opposite of the intent, and it logged a "not found
    /// in buildings DB" line per scan on every load (~76 in a field run) — noise
    /// that hid the genuine misses completely.
    ///
    /// A missing entry means "not enriched yet" in phase 1 and "really not in
    /// the buildings DB" only in phase 2. The scan row already carries bin,
    /// address, photo and date, so phase 1 has plenty to render.
    private func buildScannedList(
        from scans: [(bin: String, photoUrl: String?, address: String?, date: Date?)],
        infoMap: [String: Building],
        dropUnmatched: Bool
    ) -> [ScannedBuilding] {
        scans.compactMap { scan in
            let info = infoMap[scan.bin]
            let building = ScannedBuilding(
                bin:          scan.bin,
                name:         info?.name,
                address:      scan.address ?? info?.address,
                photoUrl:     scan.photoUrl,
                scannedAt:    scan.date,
                style:        info?.style,
                primaryAesthetic: info?.primaryAesthetic,
                yearBuilt:    info?.yearBuilt,
                architect:    info?.architect,
                heroImageUrl: info?.heroImageUrl,
                latitude:     info?.latitude,
                longitude:    info?.longitude
            )
            // Drop if BIN has no match in buildings DB (bad/noisy scan) — but
            // only once enrichment has actually run, or "no match" just means
            // "not looked up yet" and this discards the whole list.
            guard let info else {
                if dropUnmatched {
                    #if DEBUG
                    print("[BCS] Dropping scan — BIN \(scan.bin) not found in buildings DB")
                    #endif
                    return nil
                }
                return building
            }
            // Drop if enrichment found a row but it has zero displayable fields
            let noName    = building.name?.trimmingCharacters(in: .whitespaces).isEmpty ?? true
            let noAddress = building.address?.trimmingCharacters(in: .whitespaces).isEmpty ?? true
            if noName && noAddress && info.style == nil && info.yearBuilt == nil { return nil }
            return building
        }
    }

    // MARK: - Disk persistence (scanned buildings only)

    private func diskKey(_ userId: String) -> String { "bcs_scanned_\(userId)" }

    private func loadScannedFromDisk(userId: String) -> [ScannedBuilding]? {
        guard let data = UserDefaults.standard.data(forKey: diskKey(userId)),
              let all = try? JSONDecoder().decode([ScannedBuilding].self, from: data) else { return nil }
        // Filter out stale entries with no displayable data (from old enrichment scheme)
        let filtered = all.filter {
            let hasName    = !($0.name?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
            let hasAddress = !($0.address?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
            let hasStyle   = $0.style != nil
            let hasYear    = $0.yearBuilt != nil
            return hasName || hasAddress || hasStyle || hasYear
        }
        return filtered.isEmpty ? nil : filtered
    }

    private func saveScannedToDisk(userId: String) {
        if let data = try? JSONEncoder().encode(scannedBuildings) {
            UserDefaults.standard.set(data, forKey: diskKey(userId))
        }
    }

    // MARK: - Helpers

    private func normalizedBIN(_ bin: String) -> String {
        bin.replacingOccurrences(of: ".0", with: "").trimmingCharacters(in: .whitespaces)
    }

    private func richer(preferred: Building, fallback: Building) -> Building {
        let prefNameEmpty = preferred.name.map { $0.isEmpty || $0 == "0" } ?? true
        if prefNameEmpty, let fallbackName = fallback.name, !fallbackName.isEmpty, fallbackName != "0" {
            return preferred.withName(fallbackName)
        }
        return preferred
    }

    private func withTimeout<T>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw URLError(.timedOut)
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }
}

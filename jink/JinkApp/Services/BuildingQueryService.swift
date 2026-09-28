import Foundation
import Supabase

/// Every read of `buildings_full_merge_scanning` goes through here.
///
/// Direct `.from("buildings_full_merge_scanning").select(...)` is gone on
/// purpose. The table is anon-readable with `qual = true` — 35,382 rows × 169
/// columns, paginable with the key that ships in the app binary.
///
/// BE HONEST ABOUT WHAT THIS ACHIEVES. Bounded RPCs do not stop extraction:
/// 200 rows a call means the whole table is 177 scripted requests. What it
/// actually buys is that casual scraping stops being trivial, 29 ad-hoc queries
/// collapse into one reviewable surface, and the column list is no longer the
/// caller's choice. The dataset is derived from PLUTO/LPC/Wikipedia/Atlas
/// Obscura and is re-derivable — it was never the moat. The ranking is, and
/// that never leaves the server.
///
/// Every RPC returns the same `building_row` shape, so `Building` decodes from
/// all of them unchanged. See 20260803_buildings_rpcs_BUILDINGS_DB.sql.
final class BuildingQueryService {
    static let shared = BuildingQueryService()
    private init() {}

    private var client: SupabaseClient { SupabaseService.shared.buildingsClient }

    private func call(_ fn: String, _ params: [String: AnyJSON]) async -> [Building] {
        do {
            return try await client.rpc(fn, params: params).execute().value
        } catch {
            print("[BuildingQueryService] \(fn) failed: \(error)")
            return []
        }
    }

    /// Throwing variant, for the few call sites that surface an error to the UI
    /// rather than degrading to an empty list.
    private func callThrowing(_ fn: String, _ params: [String: AnyJSON]) async throws -> [Building] {
        try await client.rpc(fn, params: params).execute().value
    }

    // MARK: - By BIN

    /// Replaces the nine direct BIN lookups (six `.in`, three `.eq`). The RPC
    /// normalizes `.0` suffixes on both sides, so callers no longer have to
    /// pass both forms of every BIN to work around the mixed storage format.
    func buildings(bins: [String]) async -> [Building] {
        let cleaned = Array(Set(bins.map { $0.replacingOccurrences(of: ".0", with: "") }
            .filter { !$0.isEmpty })).prefix(500)
        guard !cleaned.isEmpty else { return [] }
        return await call("buildings_by_bins", ["p_bins": .array(cleaned.map { .string($0) })])
    }

    func building(bin: String) async -> Building? {
        await buildings(bins: [bin]).first
    }

    /// By tax lot. Building likes are keyed by BBL, and one lot can hold
    /// several buildings; the RPC returns them all and callers pick one.
    func buildings(bbls: [String]) async -> [Building] {
        let cleaned = Array(Set(bbls.map { $0.replacingOccurrences(of: ".0", with: "") }
            .filter { !$0.isEmpty })).prefix(500)
        guard !cleaned.isEmpty else { return [] }
        return await call("buildings_by_bbls", ["p_bbls": .array(cleaned.map { .string($0) })])
    }

    // MARK: - Geo

    /// Fixed-bbox lookup.
    ///
    /// The direct query this replaces was silently broken: `geocoded_lat` and
    /// `geocoded_lng` are TEXT columns, so `.gte`/`.lte` compared them as
    /// strings. NYC longitudes are negative, where lexical order is inverted
    /// ('-73.98' >= '-73.99' is false as text, true as a number), making the
    /// range predicate unsatisfiable — it returned zero rows every time. The
    /// RPC casts to double precision first.
    func buildings(
        minLat: Double, maxLat: Double,
        minLng: Double, maxLng: Double,
        limit: Int = 200
    ) async -> [Building] {
        await call("buildings_in_bbox", [
            "p_min_lat": .double(minLat),
            "p_max_lat": .double(maxLat),
            "p_min_lng": .double(minLng),
            "p_max_lng": .double(maxLng),
            "p_limit": .integer(limit),
        ])
    }

    // MARK: - Text

    /// Shallow name/address/architect/style/colloquial match — the same fields
    /// the call sites used to OR together by hand. Semantic search stays on the
    /// Railway backend; this is the local fallback and the picker's lookup.
    func search(_ query: String, limit: Int = 20, requireGeo: Bool = false) async -> [Building] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return [] }
        return await call("buildings_text_search", [
            "p_query": .string(q),
            "p_limit": .integer(limit),
            "p_require_geo": .bool(requireGeo),
        ])
    }

    // MARK: - Browse

    /// Facet browse. `facet` is a DB column name and is whitelisted server-side
    /// — `FilteredBuildingsView` picks it at runtime and falls through to
    /// `field.lowercased()`, so an arbitrary caller-supplied identifier could
    /// otherwise reach SQL.
    func buildings(facet: String, value: String, exact: Bool, limit: Int = 100) async throws -> [Building] {
        try await callThrowing("buildings_by_facet", [
            "p_facet": .string(facet),
            "p_value": .string(value),
            "p_exact": .bool(exact),
            "p_limit": .integer(limit),
        ])
    }

    func buildings(archetypes: [String], limit: Int = 60) async -> [Building] {
        guard !archetypes.isEmpty else { return [] }
        return await call("buildings_by_archetypes", [
            "p_aesthetics": .array(archetypes.prefix(20).map { .string($0) }),
            "p_limit": .integer(limit),
        ])
    }

    func landmarks(limit: Int = 30) async -> [Building] {
        await call("buildings_landmarks", ["p_limit": .integer(limit)])
    }

    /// The named-building constellation the map paints on cold start.
    func mapPrefill(limit: Int = 3000) async -> [Building] {
        await call("buildings_map_prefill", ["p_limit": .integer(limit)])
    }

    func withStorytelling(limit: Int = 50) async -> [Building] {
        await call("buildings_with_storytelling", ["p_limit": .integer(limit)])
    }
}

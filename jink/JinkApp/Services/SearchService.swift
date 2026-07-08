//
//  SearchService.swift
//  Semantic building search.
//
//  Calls the Render-hosted backend `/api/search` (pgvector cosine over the
//  bge-small index), which returns ranked BINs + scores. Building CONTENT is
//  never on the backend — we hydrate full `Building` rows from Supabase by BIN
//  (the source of truth), preserving the backend's rank order.
//
//  This is vector SEARCH (ranking), not lore RAG. On any backend failure the
//  caller falls back to its existing client hint-index / Supabase ILIKE path.
//

import Foundation
import CoreLocation
import Supabase

/// One ranked hit from the semantic backend, before hydration.
struct SearchHit: Decodable {
    let bin: String
    let snippet: String?
    let score: Double?
}

/// A venue result from `/api/search/venues` — a real place (FSQ) plus its
/// host-building provenance (bin/year) when the geo-join matched. This is the
/// moat: "original midcentury bar" returns venues carrying their building's era.
struct VenueHit: Decodable, Identifiable {
    let fsqId: String
    let name: String
    let category: String?
    let snippet: String?
    let score: Double?
    let lat: Double?
    let lng: Double?
    let bin: String?
    let bbl: String?
    let buildingYear: Int?
    /// Foursquare place photo URL. Populated once the `/api/search/venues`
    /// backend joins FSQ's photos endpoint; nil today (decodes harmlessly).
    /// When present the row shows the real venue photo instead of borrowing the
    /// host building's façade or the category SF-Symbol.
    let photoUrl: String?
    /// Free FSQ Open Source Places fields (in the parquet, ingested into `venues`).
    /// `instagram` is a bare handle; `website`/`tel` are link-outs on the detail.
    let instagram: String?
    let website: String?
    let tel: String?

    var id: String { fsqId }
    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    enum CodingKeys: String, CodingKey {
        case fsqId = "fsq_id", name, category, snippet, score, lat, lng
        case bin, bbl, buildingYear = "building_year", photoUrl = "photo_url"
        case instagram, website, tel
    }
}

/// One semantic hit from a NON-building map layer (lore event / plaque /
/// community contribution) via `/api/search/layers`. `id` carries the layer
/// prefix ("lore:<uuid>"); `rawId` strips it to match the source row's id so the
/// app can light up + filter that layer's existing pins.
struct LayerHit: Decodable, Identifiable {
    let id: String          // "lore:<uuid>" | "plaque:<uuid>" | "contribution:<uuid>"
    let layer: String       // "lore" | "plaque" | "contribution"
    let title: String?
    let snippet: String?
    let score: Double?
    let lat: Double?
    let lng: Double?
    let year: Int?
    let category: String?

    /// The source-row id with the layer prefix stripped (matches lore_events.id etc).
    var rawId: String {
        guard let range = id.range(of: ":") else { return id }
        return String(id[range.upperBound...])
    }
    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }
}

final class SearchService {
    static let shared = SearchService()
    private init() {}

    private var apiURL: URL {
        // Same Render backend as ScanAPIService. If /api/search starts 404ing,
        // check the Render dashboard for a service rename before assuming dead.
        return URL(string: "https://nyc-scanning.onrender.com")!
    }

    /// Semantic search → full `Building` rows in relevance order.
    /// Returns `nil` (not `[]`) on backend failure so the caller can distinguish
    /// "backend down, use fallback" from "backend up, genuinely no matches".
    func search(
        query: String,
        center: CLLocationCoordinate2D? = nil,
        radiusMeters: Double? = nil,
        yearFrom: Int? = nil,
        yearTo: Int? = nil,
        limit: Int = 30
    ) async -> [Building]? {
        guard let hits = await fetchHits(
            query: query, center: center, radiusMeters: radiusMeters,
            yearFrom: yearFrom, yearTo: yearTo, limit: limit
        ) else { return nil }

        if hits.isEmpty { return [] }
        return await hydrate(hits: hits).map { $0.building }
    }

    /// Like `search`, but pairs each hydrated `Building` with its backend cosine
    /// score (clean-BIN keyed). The caller uses the score to GATE weak semantic
    /// hits — below ~0.58 the embedding is guessing, so those shouldn't lead
    /// over an exact name/ILIKE match. `nil` on backend failure (same contract).
    func searchScored(
        query: String,
        center: CLLocationCoordinate2D? = nil,
        radiusMeters: Double? = nil,
        yearFrom: Int? = nil,
        yearTo: Int? = nil,
        limit: Int = 30
    ) async -> [(building: Building, score: Double)]? {
        guard let hits = await fetchHits(
            query: query, center: center, radiusMeters: radiusMeters,
            yearFrom: yearFrom, yearTo: yearTo, limit: limit
        ) else { return nil }
        if hits.isEmpty { return [] }
        return await hydrate(hits: hits)
    }

    /// Raw ranked BINs from the backend. `nil` on transport/parse failure.
    func fetchHits(
        query: String,
        center: CLLocationCoordinate2D? = nil,
        radiusMeters: Double? = nil,
        yearFrom: Int? = nil,
        yearTo: Int? = nil,
        limit: Int = 30
    ) async -> [SearchHit]? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let base = apiURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var comps = URLComponents(string: "\(base)/api/search")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let center {
            items.append(URLQueryItem(name: "lat", value: String(center.latitude)))
            items.append(URLQueryItem(name: "lng", value: String(center.longitude)))
        }
        if let radiusMeters { items.append(URLQueryItem(name: "radius_m", value: String(radiusMeters))) }
        if let yearFrom { items.append(URLQueryItem(name: "year_from", value: String(yearFrom))) }
        if let yearTo { items.append(URLQueryItem(name: "year_to", value: String(yearTo))) }
        comps?.queryItems = items

        guard let url = comps?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8  // backend may cold-start; caller falls back

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                print("[SearchService] non-2xx for \"\(trimmed)\"")
                return nil
            }
            return try JSONDecoder().decode([SearchHit].self, from: data)
        } catch {
            print("[SearchService] request failed: \(error)")
            return nil
        }
    }

    /// Semantic VENUE search → real places (FSQ) with host-building provenance.
    /// `nil` on backend failure so the caller falls back to live MKLocalSearch.
    /// `yearFrom`/`yearTo` filter on the HOST BUILDING's year — this is the
    /// "original midcentury bar" moat: a venue constrained to a pre-war building.
    func searchVenues(
        query: String,
        center: CLLocationCoordinate2D? = nil,
        radiusMeters: Double? = nil,
        yearFrom: Int? = nil,
        yearTo: Int? = nil,
        limit: Int = 20
    ) async -> [VenueHit]? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let base = apiURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var comps = URLComponents(string: "\(base)/api/search/venues")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let center {
            items.append(URLQueryItem(name: "lat", value: String(center.latitude)))
            items.append(URLQueryItem(name: "lng", value: String(center.longitude)))
        }
        if let radiusMeters { items.append(URLQueryItem(name: "radius_m", value: String(radiusMeters))) }
        if let yearFrom { items.append(URLQueryItem(name: "year_from", value: String(yearFrom))) }
        if let yearTo { items.append(URLQueryItem(name: "year_to", value: String(yearTo))) }
        comps?.queryItems = items

        guard let url = comps?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                print("[SearchService] venues non-2xx for \"\(trimmed)\"")
                return nil
            }
            return try JSONDecoder().decode([VenueHit].self, from: data)
        } catch {
            print("[SearchService] venues request failed: \(error)")
            return nil
        }
    }

    /// Semantic search over the OTHER map layers (lore events, plaques, community
    /// contributions). Returns hits the caller uses to light up + filter the
    /// matching map layer. `nil` on backend failure (those layers just don't
    /// surface — no fallback path, they're additive). `layer` optionally restricts
    /// to one of "lore" | "plaque" | "contribution".
    func searchLayers(
        query: String,
        center: CLLocationCoordinate2D? = nil,
        radiusMeters: Double? = nil,
        layer: String? = nil,
        limit: Int = 30
    ) async -> [LayerHit]? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let base = apiURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var comps = URLComponents(string: "\(base)/api/search/layers")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let center {
            items.append(URLQueryItem(name: "lat", value: String(center.latitude)))
            items.append(URLQueryItem(name: "lng", value: String(center.longitude)))
        }
        if let radiusMeters { items.append(URLQueryItem(name: "radius_m", value: String(radiusMeters))) }
        if let layer { items.append(URLQueryItem(name: "layer", value: layer)) }
        comps?.queryItems = items

        guard let url = comps?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                print("[SearchService] layers non-2xx for \"\(trimmed)\"")
                return nil
            }
            return try JSONDecoder().decode([LayerHit].self, from: data)
        } catch {
            print("[SearchService] layers request failed: \(error)")
            return nil
        }
    }

    /// Hydrate full `Building` rows from Supabase by BIN, preserving rank order.
    /// Each row is paired with its hit's cosine score so callers can gate weak
    /// hits without a second lookup.
    private func hydrate(hits: [SearchHit]) async -> [(building: Building, score: Double)] {
        let bins = hits.map { $0.bin }
        // Match both raw and .0-suffixed BINs in one round-trip (DB stores both).
        let allBins = bins + bins.map { "\($0).0" }

        let fields = "bin, bbl, building_name, address, architect, year_built, style, " +
                     "storytelling, landmark, mat_prim, building_type, geocoded_lat, " +
                     "geocoded_lng, primary_aesthetic, secondary_aesthetic, normalized_profile, " +
                     "hero_image_url, borough, historic_district, colloquial_names"

        guard let rows: [Building] = try? await SupabaseService.shared.buildingsClient
            .from("buildings_full_merge_scanning")
            .select(fields)
            .in("bin", values: allBins)
            .execute()
            .value
        else { return [] }

        // Index by clean BIN, then reorder to match the backend's relevance rank.
        var byBin: [String: Building] = [:]
        for b in rows {
            let clean = b.bin.replacingOccurrences(of: ".0", with: "")
            if !clean.isEmpty { byBin[clean] = b }
        }
        return hits.compactMap { hit in
            guard let b = byBin[hit.bin] else { return nil }
            return (b, hit.score ?? 0)
        }
    }
}

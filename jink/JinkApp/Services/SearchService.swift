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

    var id: String { fsqId }
    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    enum CodingKeys: String, CodingKey {
        case fsqId = "fsq_id", name, category, snippet, score, lat, lng
        case bin, bbl, buildingYear = "building_year"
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

    /// Hydrate full `Building` rows from Supabase by BIN, preserving rank order.
    private func hydrate(hits: [SearchHit]) async -> [Building] {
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
        return hits.compactMap { byBin[$0.bin] }
    }
}

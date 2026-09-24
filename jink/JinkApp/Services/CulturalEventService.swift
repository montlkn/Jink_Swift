import Foundation
import Supabase

/// Reads MAIN.cultural_events for the Events & Music layer.
///
/// The whole upcoming set is a few hundred rows citywide, so it is fetched
/// once and filtered to the viewport on device, the same way the archive
/// layers hold plaques. A viewport query per pan would cost a round trip to
/// save a few kilobytes.
@MainActor
final class CulturalEventService {
    static let shared = CulturalEventService()
    private init() {}

    private var cached: [CulturalEvent]?
    private var cachedAt: Date?
    private var inFlight: Task<[CulturalEvent], Never>?

    /// The ingest runs every 3h; half an hour keeps "tonight" fresh without
    /// refetching on every layer toggle.
    private static let ttl: TimeInterval = 30 * 60
    /// Longest lookahead any kind uses. Rows beyond it can't show yet.
    private static var horizon: TimeInterval {
        CulturalEvent.Kind.allCases.map(\.lookahead).max() ?? 7 * 86_400
    }

    func fetchUpcoming() async -> [CulturalEvent] {
        if let cached, let cachedAt, Date().timeIntervalSince(cachedAt) < Self.ttl {
            return cached
        }
        if let inFlight { return await inFlight.value }
        let task = Task { () -> [CulturalEvent] in
            let now = Date()
            let iso = ISO8601DateFormatter()
            do {
                let rows: [CulturalEvent] = try await SupabaseService.shared.client
                    .from("cultural_events")
                    .select("id,kind,title,subtitle,description,venue_slug,venue_name,starts_at,starts_at_has_time,ends_at,url,image_url,lat,lng,bin")
                    .gte("ends_at", value: iso.string(from: now))
                    .lte("starts_at", value: iso.string(from: now.addingTimeInterval(Self.horizon)))
                    .order("starts_at")
                    .limit(5000)
                    .execute()
                    .value
                return rows
            } catch {
                print("[CulturalEventService] fetch failed: \(error)")
                return []
            }
        }
        inFlight = task
        let result = await task.value
        inFlight = nil
        // Never cache an empty answer: it is as likely a failed fetch as a
        // quiet night, and caching it would blank the layer for half an hour.
        if !result.isEmpty {
            cached = result
            cachedAt = Date()
        }
        return result
    }
}

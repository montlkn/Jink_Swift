import Foundation
import Auth
import Supabase

/// Whether a venue is actually open, from Apple's own place data.
///
/// MapKit gives no hours. Verified against the iOS 26 SDK: no `hours`,
/// `isOpen`, `openNow` or `businessHours` anywhere in MapKit.framework, so
/// `MKLocalSearch` simply cannot answer the question. The Apple Maps Server API
/// can, but it needs a private key signed server-side, which is why this goes
/// through the existing Worker rather than talking to Apple directly. Shipping
/// a MapKit private key inside the app would be the `service_role` mistake in a
/// new costume.
///
/// **Fails open, always.** An unknown answer is `nil`, never `false`. The whole
/// reason this exists is that a clock-and-category proxy wrongly excluded 24h
/// diners; replacing it with a network call that silently excludes on timeout
/// would be the same bug with worse latency. Callers must treat `nil` as "keep
/// it, say nothing", and only `false` as grounds to drop a stop.
actor VenueHoursService {
    static let shared = VenueHoursService()

    struct Hours: Codable {
        /// Apple's own verdict for the requested instant. Nil when Apple has no
        /// hours for the place, which is common for small bars.
        let openNow: Bool?
        /// "closes 2am", "opens 5pm". Display only, never parsed.
        let phrase: String?

        enum CodingKeys: String, CodingKey {
            case openNow = "open_now"
            case phrase
        }
    }

    /// id → (answer, when we asked). Hours change on the hour boundary at
    /// worst, so a short TTL is plenty and keeps the Worker cheap.
    private var cache: [String: (Hours, Date)] = [:]
    private let ttl: TimeInterval = 30 * 60

    /// Look up several places at once. One request for a route, not one per
    /// stop: five round trips on a screen the user is already reading is how a
    /// summary starts feeling slow.
    ///
    /// Returns only what it knows. A missing key means "no answer", which is
    /// materially different from "closed".
    func hours(forAppleIds ids: [String]) async -> [String: Hours] {
        let wanted = Set(ids.filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return [:] }

        var out: [String: Hours] = [:]
        var missing: [String] = []
        let now = Date()
        for id in wanted {
            if let (h, at) = cache[id], now.timeIntervalSince(at) < ttl { out[id] = h }
            else { missing.append(id) }
        }
        guard !missing.isEmpty else { return out }

        guard let fetched = await fetch(missing) else { return out }
        for (id, h) in fetched {
            cache[id] = (h, now)
            out[id] = h
        }
        return out
    }

    // MARK: - Worker

    /// POST /v1/place-hours  { "ids": [...] }
    ///   -> { "hours": { "<appleId>": { "open_now": true, "phrase": "closes 2am" } } }
    ///
    /// Contract lives in docs/TIME_LOGIC_PLAN.md. Until the route exists this
    /// returns nil on every call, which is exactly the "no answer" path, so the
    /// app behaves today as it did before this file was added.
    private func fetch(_ ids: [String]) async -> [String: Hours]? {
        // The Worker rejects anything without a real user token; the anon key
        // carries no `sub` and is refused by design. Guests go through the same
        // throwaway anonymous session Kit uses, so the wheel reads the same for
        // them as for an account. If even that cannot be minted we simply get
        // no hours, which is the same "nobody knows" path as everything else here.
        guard let token = await SupabaseService.shared.proxyAccessToken()
        else { return nil }

        let url = KitAIService.proxyURL("/v1/place-hours")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 6      // short: nobody waits for this
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["ids": ids])

        struct Envelope: Codable { let hours: [String: Hours] }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            return try JSONDecoder().decode(Envelope.self, from: data).hours
        } catch {
            // Silent on purpose. Hours are an enhancement; a Worker that is
            // down must cost the user nothing but a badge they never saw.
            return nil
        }
    }
}

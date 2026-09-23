import Foundation
import Supabase

/// Where a stop rating was given. Stored as-is in `route_stop_ratings.context`.
enum RouteRatingContext: String, Codable, Identifiable {
    /// Right after checking in at the stop, mid-walk.
    case inRoute = "in_route"
    /// At the end of a walked route, for the stops skipped along the way.
    case postRoute = "post_route"
    /// The route was shown but never walked (or was quit), rated later from the map tab.
    case abandoned

    var id: String { rawValue }
}

/// The last wheel result, kept until it is rated or the wheel is spun again.
///
/// Persisted whole so the map's "rate it" tab survives a relaunch. Holds what
/// the user was actually shown for each stop (Kit's line and the factual
/// line), because a rating of "accurate to what it said" is meaningless
/// without the thing it said.
struct WheelRatingSession: Codable, Equatable {
    enum Phase: String, Codable {
        /// Summary on screen. A session still in this phase at launch was
        /// abandoned by the app being killed.
        case previewing
        case walking
        /// Closed without walking, or quit mid-walk.
        case abandoned
        /// Walk completed.
        case finished
    }

    struct Stop: Codable, Equatable, Identifiable {
        let id: String            // RouteStop.id, e.g. "b:1234567"
        let index: Int
        let kind: String          // RouteStopSource raw value
        let name: String
        var pitch: String?        // Kit's why-this-fits line, if it landed
        let writeup: String?      // the factual line under it

        /// The id without its "b:" / "l:" / "w:" / "v:" source prefix.
        var entityId: String {
            guard let colon = id.firstIndex(of: ":") else { return id }
            return String(id[id.index(after: colon)...])
        }
    }

    let sessionId: UUID
    var routeId: String
    let intent: String
    let intentLabel: String
    let resolvedNoun: String?
    let spunAt: Date
    var stops: [Stop]
    var phase: Phase
    var rerollCount: Int
    /// stop id -> 1...5
    var ratings: [String: Int]
    /// stop id -> note
    var notes: [String: String]
    /// Stops whose in-route prompt was already shown (rated or waved off).
    var prompted: Set<String>
    var context: [String: String]

    var unratedStops: [Stop] { stops.filter { ratings[$0.id] == nil } }
}

/// Owns the wheel rating loop: remembers the last wheel route, decides when
/// to ask, and logs ratings to MAIN `route_stop_ratings` plus the analytics
/// mirror (`route_stop_rated`).
///
/// Guests: an anonymous Supabase session is minted if needed (the same one Kit
/// uses), so a guest's rating lands under that throwaway uid with
/// `is_anonymous = true` and the install id. It never touches
/// `AppState.currentUser`.
@Observable
@MainActor
final class RouteRatingService {
    static let shared = RouteRatingService()

    private let sessionKey = "wheel_rating_session_v1"
    private let outboxKey = "wheel_rating_outbox_v1"

    private(set) var session: WheelRatingSession?

    /// Rows that failed to upload, retried on the next rating and at launch.
    private var outbox: [Row] = []

    private init() {
        load()
        Task { await flushOutbox() }
    }

    // MARK: - Lifecycle

    /// A fresh spin. Replaces whatever was pending: the spec is "until they
    /// spin again", and an old route nobody rated is not worth nagging about
    /// once a new one exists.
    func begin(route: DiscoveryRoute, intent: JinkIntent) {
        let clock = TimeContext()
        session = WheelRatingSession(
            sessionId: UUID(),
            routeId: route.id,
            intent: intent.rawValue,
            intentLabel: intent.label,
            resolvedNoun: clock.resolvedNoun(for: intent),
            spunAt: Date(),
            stops: Self.stops(from: route, pitches: [:]),
            phase: .previewing,
            rerollCount: 0,
            ratings: [:],
            notes: [:],
            prompted: [],
            context: Self.context(for: route, clock: clock)
        )
        save()
    }

    /// The summary's current route and Kit's lines for it. Called after the
    /// lines land and after every reroll, so the log holds what was on screen.
    func updateShown(route: DiscoveryRoute, pitches: [String: String]) {
        guard var s = session, s.phase == .previewing else { return }
        if s.routeId != route.id {
            s.routeId = route.id
            s.rerollCount += 1
            s.stops = Self.stops(from: route, pitches: pitches)
            s.context = Self.context(for: route, clock: TimeContext())
        } else {
            for i in s.stops.indices where s.stops[i].pitch == nil {
                s.stops[i].pitch = pitches[s.stops[i].id]
            }
        }
        s.context["reroll_count"] = String(s.rerollCount)
        session = s
        save()
    }

    func markWalking(route: DiscoveryRoute) {
        guard var s = session else { return }
        if s.routeId != route.id {
            s.routeId = route.id
            s.stops = Self.stops(from: route, pitches: [:])
        }
        s.phase = .walking
        session = s
        save()
    }

    /// Summary closed without walking, or the walk was quit.
    func markAbandoned() {
        guard var s = session, s.phase == .previewing || s.phase == .walking else { return }
        s.phase = .abandoned
        session = s
        save()
        PostHogService.shared.capture("route_rating_pending", properties: [
            "route_session_id": s.sessionId.uuidString,
            "intent": s.intent,
            "rated_count": s.ratings.count,
            "stop_count": s.stops.count,
        ])
    }

    func markFinished() {
        guard var s = session, s.phase == .walking else { return }
        s.phase = .finished
        session = s
        save()
    }

    func clear() {
        session = nil
        save()
    }

    /// Sign-out and account deletion. The pending route and any unsent rows
    /// belong to the account that is leaving.
    func resetForSignOut() {
        session = nil
        save()
        outbox = []
        saveOutbox()
    }

    // MARK: - Queries

    /// The session for a walk over exactly these stops, if it came from the wheel.
    func walkingSession(stopIds: [String]) -> WheelRatingSession? {
        guard let s = session, s.phase == .walking,
              s.stops.map(\.id) == stopIds else { return nil }
        return s
    }

    /// The map tab shows while a rating is owed and no walk is in progress.
    var showsRateTab: Bool {
        guard let s = session else { return false }
        return (s.phase == .abandoned || s.phase == .finished) && !s.unratedStops.isEmpty
    }

    /// Which context the tab's sheet logs under.
    var tabContext: RouteRatingContext {
        session?.phase == .finished ? .postRoute : .abandoned
    }

    func markPrompted(stopId: String) {
        guard var s = session else { return }
        s.prompted.insert(stopId)
        session = s
        save()
    }

    // MARK: - Rating

    /// Record one stop. Local first, then MAIN (upsert on user+session+stop).
    func rate(stopId: String, rating: Int, note: String?, context: RouteRatingContext) {
        guard var s = session,
              let stop = s.stops.first(where: { $0.id == stopId }),
              (1...5).contains(rating) else { return }
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = (trimmed?.isEmpty ?? true) ? nil : String(trimmed!.prefix(500))

        s.ratings[stopId] = rating
        if let cleanNote { s.notes[stopId] = cleanNote } else { s.notes.removeValue(forKey: stopId) }
        s.prompted.insert(stopId)
        session = s
        save()

        PostHogService.shared.capture("route_stop_rated", properties: [
            "route_session_id": s.sessionId.uuidString,
            "route_id": s.routeId,
            "stop_id": stop.id,
            "stop_kind": stop.kind,
            "stop_index": stop.index,
            "intent": s.intent,
            "rating": rating,
            "has_note": cleanNote != nil,
            "context": context.rawValue,
        ])

        var wheelContext = s.context
        wheelContext["intent_label"] = s.intentLabel
        if let noun = s.resolvedNoun { wheelContext["resolved_noun"] = noun }
        wheelContext["spun_at"] = ISO8601DateFormatter().string(from: s.spunAt)

        let row = Row(
            user_id: nil,
            install_id: AnalyticsMirror.shared.currentInstallId,
            route_session_id: s.sessionId.uuidString,
            route_id: s.routeId,
            stop_index: stop.index,
            stop_id: stop.id,
            stop_kind: stop.kind,
            stop_entity_id: stop.entityId,
            stop_name: stop.name,
            pitch_text: stop.pitch,
            writeup_text: stop.writeup.map { String($0.prefix(1_000)) },
            intent: s.intent,
            wheel_context: wheelContext,
            rating: rating,
            note: cleanNote,
            context: context.rawValue,
            updated_at: ISO8601DateFormatter().string(from: Date())
        )
        Task {
            // Stamp the rater now, not at upload: an outbox row that waits out
            // a sign-out must never upload under whoever signs in next. A
            // guest with no session yet stays nil and gets the anonymous uid
            // minted at flush.
            var stamped = row
            stamped.user_id = try? await SupabaseService.shared.client.auth.session.user.id.uuidString
            outbox.removeAll { $0.route_session_id == stamped.route_session_id && $0.stop_id == stamped.stop_id }
            outbox.append(stamped)
            saveOutbox()
            await flushOutbox()
        }
    }

    /// Done with this route: every stop the user chose to rate is in.
    func finishRating() {
        guard let s = session else { return }
        PostHogService.shared.capture("route_rating_completed", properties: [
            "route_session_id": s.sessionId.uuidString,
            "intent": s.intent,
            "rated_count": s.ratings.count,
            "stop_count": s.stops.count,
        ])
        clear()
    }

    // MARK: - Upload

    private nonisolated struct Row: Codable, Equatable, Sendable {
        var user_id: String?
        let install_id: String
        let route_session_id: String
        let route_id: String
        let stop_index: Int
        let stop_id: String
        let stop_kind: String
        let stop_entity_id: String
        let stop_name: String
        let pitch_text: String?
        let writeup_text: String?
        let intent: String
        let wheel_context: [String: String]
        let rating: Int
        let note: String?
        let context: String
        let updated_at: String
    }

    private var isFlushing = false

    private func flushOutbox() async {
        guard !isFlushing, !outbox.isEmpty else { return }
        isFlushing = true
        defer { isFlushing = false }

        // A guest has no account session; mint the anonymous one Kit already
        // uses rather than dropping the rating. The uid is only ever written
        // here, never into AppState.currentUser.
        _ = await SupabaseService.shared.proxyAccessToken()
        guard let uid = try? await SupabaseService.shared.client.auth.session.user.id.uuidString else {
            return
        }
        // Unstamped rows are this session's guest ratings. Rows stamped with
        // another uid can never be sent (RLS scopes inserts to auth.uid()),
        // so they are dropped rather than retried forever.
        outbox = outbox.compactMap { row -> Row? in
            guard let owner = row.user_id else {
                var r = row
                r.user_id = uid
                return r
            }
            return owner == uid ? row : nil
        }
        saveOutbox()
        let batch = outbox
        guard !batch.isEmpty else { return }
        do {
            try await SupabaseService.shared.client
                .from("route_stop_ratings")
                .upsert(batch, onConflict: "user_id,route_session_id,stop_id")
                .execute()
            let sent = Set(batch.map { "\($0.route_session_id)|\($0.stop_id)|\($0.updated_at)" })
            outbox.removeAll { sent.contains("\($0.route_session_id)|\($0.stop_id)|\($0.updated_at)") }
            saveOutbox()
        } catch {
            print("[RouteRatingService] upload failed (\(batch.count) rows): \(error)")
        }
    }

    // MARK: - Persistence

    private func load() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: sessionKey),
           var s = try? JSONDecoder().decode(WheelRatingSession.self, from: data) {
            // Killed with the summary up, or mid-walk with no walk surviving
            // the relaunch: both are an abandoned route.
            if s.phase == .previewing || s.phase == .walking { s.phase = .abandoned }
            session = s
        }
        if let data = d.data(forKey: outboxKey),
           let rows = try? JSONDecoder().decode([Row].self, from: data) {
            outbox = rows
        }
    }

    private func save() {
        let d = UserDefaults.standard
        if let session, let data = try? JSONEncoder().encode(session) {
            d.set(data, forKey: sessionKey)
        } else {
            d.removeObject(forKey: sessionKey)
        }
    }

    private func saveOutbox() {
        let d = UserDefaults.standard
        let capped = Array(outbox.suffix(200))
        if let data = try? JSONEncoder().encode(capped) { d.set(data, forKey: outboxKey) }
    }

    // MARK: - Builders

    private static func stops(from route: DiscoveryRoute, pitches: [String: String]) -> [WheelRatingSession.Stop] {
        route.stops.enumerated().map { i, stop in
            WheelRatingSession.Stop(
                id: stop.id,
                index: i,
                kind: stop.source.rawValue,
                name: stop.title,
                pitch: pitches[stop.id],
                writeup: stop.writeup
            )
        }
    }

    private static func context(for route: DiscoveryRoute, clock: TimeContext) -> [String: String] {
        var c: [String: String] = [
            "stop_count": String(route.stops.count),
            "is_local": String(route.isLocal),
            "tour_minutes": String(route.tourMinutes),
            "tour_meters": String(Int(route.tourMeters.rounded())),
            "walk_minutes_from_user": String(route.walkMinutesFromUser),
            "center_lat": String(format: "%.5f", route.centerLatitude),
            "center_lng": String(format: "%.5f", route.centerLongitude),
            "city_clock": clock.cityClock,
        ]
        c["stop_kinds"] = route.stops.map(\.source.rawValue).joined(separator: ",")
        return c
    }
}

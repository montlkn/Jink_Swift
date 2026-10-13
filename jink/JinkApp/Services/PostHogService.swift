import Foundation
import PostHog

/// PostHog analytics wrapper.
///
/// This was a stub until 2026-08-03: the SPM package was never added and the
/// SDK init was a comment, so `capture` printed to the console and sent
/// nothing. Every event logged since the call sites were written was lost. If
/// this file ever stops importing `PostHog`, that regression is back.
///
/// Calls are no-ops when configuration fails, but failure is always loud —
/// silent no-op analytics is the exact failure mode that cost the first batch
/// of data.
final class PostHogService {
    static let shared = PostHogService()

    /// Read by `IntegrationHealth`. Not just "a key exists" — true only
    /// once `PostHogSDK.setup` has actually run.
    private(set) var isConfigured = false
    /// Mirrors `SupabaseService.configurationError` so a misconfigured build is
    /// inspectable rather than merely quiet.
    private(set) var configurationError: String?

    private init() {}

    func configure() {
        guard let key = Bundle.main.infoDictionary?["POSTHOG_API_KEY"] as? String, !key.isEmpty else {
            configurationError = "No POSTHOG_API_KEY"
            print("[PostHogService] No POSTHOG_API_KEY — analytics disabled")
            return
        }
        // Ingestion takes the *project token*, which is public by design and
        // starts with `phc_`. `phx_` is a personal API key and `phs_` a project
        // secret: both are account-wide credentials that must never ship in a
        // binary, and neither is accepted for capture. Refuse them outright —
        // configuring with the wrong key type would drop every event while
        // looking healthy.
        guard key.hasPrefix("phc_") else {
            let prefix = key.prefix(4)
            configurationError = "POSTHOG_API_KEY is a '\(prefix)' key; capture requires a 'phc_' project token"
            print("""
                [PostHogService] REFUSING TO CONFIGURE — POSTHOG_API_KEY starts with '\(prefix)'.
                Capture requires the phc_ project token (Project Settings → Project API Key).
                A phx_ (personal) or phs_ (project secret) key is an account-wide
                credential: it must be revoked, not shipped. Analytics disabled.
                """)
            return
        }

        let host = (Bundle.main.infoDictionary?["POSTHOG_HOST"] as? String).flatMap {
            $0.isEmpty ? nil : $0
        } ?? "https://us.i.posthog.com"

        // `projectToken:`, not the deprecated `apiKey:` alias — same value, and
        // the name matches what the guard above actually checks for.
        let config = PostHogConfig(projectToken: key, host: host)
        // Lifecycle events give install/open/background for free and are the
        // denominator for the funnel.
        config.captureApplicationLifecycleEvents = true
        // Screen views are autocaptured off: navigation is custom (RootView tab
        // bar + state-driven sheets), so autocapture produces noise, not funnels.
        // The events that matter are captured explicitly below.
        config.captureScreenViews = false
        // Both default ON and both swizzle. Under SwiftUI, `UIApplication.shared.delegate`
        // is SwiftUI's internal delegate, which only FORWARDS push callbacks to
        // JinkAppDelegate. PostHog class_addMethod's its own
        // didRegisterForRemoteNotificationsWithDeviceToken onto that class, whose
        // call-through is a no-op, so the token never reached JinkAppDelegate,
        // didFail never fired either, and device_push_tokens stayed empty on every
        // phone. Push goes through our own push-notify, not PostHog.
        config.capturePushNotificationSubscriptions = false
        config.capturePushNotificationOpened = false
        PostHogSDK.shared.setup(config)

        isConfigured = true
        configurationError = nil
        print("[PostHogService] Configured — host \(host)")
    }

    /// Link the anonymous device profile to a real account.
    ///
    /// This is load-bearing for guest mode: scans made before signup are held
    /// in `GuestActivityStore` and replayed, and the events fired alongside
    /// them carry the anonymous distinct_id. `identify` aliases that id to the
    /// user, so the pre-signup funnel stays attached to the account instead of
    /// looking like a separate user who churned.
    func identify(userId: String) {
        mirrorUserId = userId
        guard isConfigured else { return }
        PostHogSDK.shared.identify(userId)
    }

    func capture(_ event: String, properties: [String: Any] = [:]) {
        // The Postgres mirror is written first and unconditionally. It is the
        // record of truth for the beta funnel, and it must not inherit
        // PostHog's failure modes — a missing or wrong project token disables
        // analytics here, and that is exactly when losing the numbers hurts.
        AnalyticsMirror.shared.record(event, properties: properties, userId: mirrorUserId)
        guard isConfigured else { return }
        PostHogSDK.shared.capture(event, properties: properties)
    }

    /// The account id, set by `AppState` on auth transitions. Anonymous guest
    /// sessions are deliberately absent here, matching `AppState.currentUser`;
    /// `AnalyticsMirror` fills one in from the live session at send time.
    var mirrorUserId: String?

    // MARK: - Core loop

    /// The success event for the core loop.
    ///
    /// Typed rather than a bare `capture("scan_confirmed", ...)` because this
    /// is the one event every retention number is computed against — D30/D90
    /// on *scan*, not on app-open, which is a vanity metric. A typo in a
    /// property name here silently breaks the funnel months later.
    ///
    /// `chosenRank` is the free ranking label: the position of the confirmed
    /// building in the nearest-first candidate ordering. Rank 0 means the app's
    /// implicit guess agreed with the human; anything else is a correction, and
    /// corrections are the training signal.
    func scanConfirmed(
        bin: String,
        method: String,
        numCandidates: Int,
        durationMs: Int?,
        hasPhoto: Bool,
        trust: String? = nil,
        chosenRank: Int? = nil,
        extra: [String: Any] = [:]
    ) {
        var properties: [String: Any] = [
            "bin": bin.replacingOccurrences(of: ".0", with: ""),
            "method": method,
            "num_candidates": numCandidates,
            "has_photo": hasPhoto,
        ]
        if let durationMs { properties["duration_ms"] = durationMs }
        if let trust { properties["trust"] = trust }
        if let chosenRank {
            properties["chosen_rank"] = chosenRank
            properties["top_match_agreed"] = chosenRank == 0
        }
        properties.merge(extra) { current, _ in current }
        capture("scan_confirmed", properties: properties)
    }

    func reset() {
        mirrorUserId = nil
        guard isConfigured else { return }
        PostHogSDK.shared.reset()
    }

    func flush() {
        guard isConfigured else { return }
        PostHogSDK.shared.flush()
    }
}

// MARK: - Typed events
//
// Free-form strings drift (`building_liked` vs `buildingLiked` vs `like`), and
// a typo stays invisible until you go looking for a funnel that was never
// recording. Every new event goes through one of these.
//
// The choice-set events (`mapPinsRendered`, `searchPerformed`, `similarShown`)
// are the reason this file exists. A like is ~1 bit. A choice from a known set
// of 20 is ~4.3 bits AND it is counterfactual: you learn what was rejected, not
// only what was picked. Almost nobody logs the rejected set, and it cannot be
// backfilled — once a map view is gone, the 19 pins that were not tapped are
// gone with it. `scans.num_candidates` / `was_correct` already do this for
// scanning; these extend the same idea to the map, search, and similarity.
//
// PostHog is for reading dashboards. These same events must also be mirrored
// into Postgres before they are useful as training data — see
// docs/ROADMAP_2026_08.md item 1.
extension PostHogService {

    // MARK: Core loop

    // `scanConfirmed` lives in the main class body above, not here. Two
    // overloads differing only in a defaulted `confidence:` made every call site
    // ambiguous. The surviving one also carries `chosenRank`, which is the more
    // useful signal: rank 0 means the app's implicit guess matched the human,
    // and anything else is a correction.
    //
    // No numeric `confidence` parameter, because the on-device AR path has no
    // match score to report — identification is geometric. What it does have is
    // the registration state, so `trust` carries that as a slug and
    // `ScanRecordService` writes the matching ordinal to `top_confidence`
    // (it previously wrote a hardcoded 1.0, which was a constant dressed as a
    // measurement). `numCandidates`, `trust`, and `chosenRank` are the honest
    // signals.

    /// Top of the scan funnel: the scan screen is open. `scanSessionId` ties
    /// this to the session's `scan_confirmed` or `scan_abandoned`, so
    /// started minus (confirmed + abandoned) counts exits that logged nothing.
    func scanStarted(scanSessionId: String) {
        capture("scan_started", properties: ["scan_session_id": scanSessionId])
    }

    /// Where the scan funnel dies. `stage` should be a stable slug, e.g.
    /// "camera_permission", "no_candidates", "user_dismissed".
    func scanAbandoned(
        stage: String,
        numCandidates: Int? = nil,
        trust: String? = nil,
        durationMs: Int? = nil,
        extra: [String: Any] = [:]
    ) {
        var props: [String: Any] = ["stage": stage]
        props.merge(extra) { current, _ in current }
        if let numCandidates { props["num_candidates"] = numCandidates }
        // Pairs with the same properties on `scan_confirmed`, so abandon and
        // confirm are directly comparable — "they gave up after 40s with 12
        // candidates in view" only means something next to how long a success
        // takes.
        if let trust { props["trust"] = trust }
        if let durationMs { props["duration_ms"] = durationMs }
        capture("scan_abandoned", properties: props)
    }

    // MARK: Engagement

    /// Denominator for every like/save rate. Without it, "12 saves" is a number
    /// with no meaning.
    func buildingViewed(bin: String, source: String) {
        capture("building_viewed", properties: ["bin": bin, "source": source])
    }

    func buildingSaved(bin: String, source: String) {
        capture("building_saved", properties: ["bin": bin, "source": source])
    }

    func wishlistAdded(kind: String, id: String) {
        capture("wishlist_added", properties: ["kind": kind, "id": id])
    }

    /// Lists were invisible to analytics: the beta had list rows in Postgres
    /// and no event saying anyone made one.
    func listCreated(listId: String) {
        capture("list_created", properties: ["list_id": listId])
    }

    func venueSaved(venueId: String, source: String) {
        capture("venue_saved", properties: ["venue_id": venueId, "source": source])
    }

    /// `isOwn` separates checking your own Passport from looking at someone
    /// else's, which is the social signal.
    func profileViewed(profileId: String, isOwn: Bool) {
        capture("profile_viewed", properties: ["profile_id": profileId, "is_own": isOwn])
    }

    /// Tonight had a daily feed and no tap tracking, so whether anyone used
    /// it was unknowable. `source` is the feed (ra, cultural, community).
    func eventOpened(id: String, source: String) {
        capture("event_opened", properties: ["id": id, "source": source])
    }

    func loreViewed(id: String, category: String? = nil) {
        var props: [String: Any] = ["id": id]
        if let category { props["category"] = category }
        capture("lore_viewed", properties: props)
    }

    func loreSaved(id: String, category: String? = nil) {
        var props: [String: Any] = ["id": id]
        if let category { props["category"] = category }
        capture("lore_saved", properties: props)
    }

    // MARK: Choice sets — the data nobody else collects

    /// Log the whole candidate set, not just the winner. A render with no
    /// following `mapPinTapped` is itself a label: every pin in `bins` was shown
    /// and rejected.
    func mapPinsRendered(
        bins: [String],
        centerLat: Double? = nil,
        centerLng: Double? = nil,
        spanMeters: Double? = nil
    ) {
        var props: [String: Any] = ["bins": bins, "count": bins.count]
        if let centerLat { props["center_lat"] = centerLat }
        if let centerLng { props["center_lng"] = centerLng }
        if let spanMeters { props["span_m"] = spanMeters }
        capture("map_pins_rendered", properties: props)
    }

    func mapPinTapped(bin: String, rank: Int? = nil, outOf: Int) {
        var props: [String: Any] = ["bin": bin, "out_of": outOf]
        if let rank { props["rank"] = rank }
        capture("map_pin_tapped", properties: props)
    }

    /// Free text is the highest-bandwidth taste signal in the app: one query
    /// tells you more than fifty likes.
    func searchPerformed(query: String, resultCount: Int, resultIds: [String]) {
        capture("search_performed", properties: [
            "query": query,
            "result_count": resultCount,
            "result_ids": resultIds,
        ])
    }

    /// `rank` is a free ranking label — the results above the tapped one were
    /// shown and passed over. It is optional because a tap can arrive against a
    /// set that has already been replaced; recording the tap without a rank
    /// beats dropping it or inventing a position.
    func searchResultTapped(query: String, id: String, rank: Int? = nil, outOf: Int) {
        var props: [String: Any] = ["query": query, "id": id, "out_of": outOf]
        if let rank { props["rank"] = rank }
        capture("search_result_tapped", properties: props)
    }

    /// Similar-buildings is a ranked list, so an open is a ranking label too.
    func similarShown(sourceBin: String, resultBins: [String]) {
        capture("similar_shown", properties: [
            "source_bin": sourceBin, "result_bins": resultBins, "count": resultBins.count,
        ])
    }

    func similarOpened(sourceBin: String, bin: String, rank: Int? = nil, outOf: Int) {
        var props: [String: Any] = ["source_bin": sourceBin, "bin": bin, "out_of": outOf]
        if let rank { props["rank"] = rank }
        capture("similar_opened", properties: props)
    }

    // MARK: Funnel

    func signupStarted(method: String) {
        capture("signup_started", properties: ["method": method])
    }

    /// `isNewUser` is nil for email/password, where signup and sign-in are
    /// separate flows and the distinction is already in the method. For OAuth
    /// there is only one button for both, so the caller derives it from account
    /// age — without it, "signup_completed" would count every returning Google
    /// user as a new one and the acquisition funnel would read as pure growth.
    func signupCompleted(method: String, isNewUser: Bool? = nil) {
        var props: [String: Any] = ["method": method]
        if let isNewUser { props["is_new_user"] = isNewUser }
        capture("signup_completed", properties: props)
    }
}

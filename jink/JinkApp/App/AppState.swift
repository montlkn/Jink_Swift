import Auth
import CoreLocation
import Foundation
import UIKit
import Supabase
import GoogleSignIn
import SwiftUI

@Observable
final class AppState {
    var isLoggedIn: Bool = false
    var currentUser: User? = nil
    var isReady: Bool = false

    /// Set to raise the sign-in sheet over whatever the user is doing, carrying
    /// the reason they hit it. RootView owns the presentation so any surface can
    /// ask without needing its own sheet.
    var authPromptReason: String? = nil

    /// Ask for an account because `action` cannot mean anything without one.
    /// Returns true when the caller may proceed (already signed in), false when
    /// the sheet went up instead — so call sites read as a guard.
    @discardableResult
    func requireAccount(toDo action: String) -> Bool {
        if isLoggedIn { return true }
        // The ask converts on work the user already did, so it has to name all
        // of it. Counting scans alone under-sold a guest who had been building
        // lists and never scanned — they were shown a bare "create an account"
        // while holding the most convertible thing in the app. Both migrate on
        // sign-in (GuestActivityStore replays scans, ListStorageService pushes
        // local-only lists up), so this promises nothing it can't keep.
        let found = GuestActivityStore.shared.distinctBuildingCount
        let saved = ListStorageService.shared.getAllLists()
            .reduce(0) { $0 + ListStorageService.shared.getBuildings(for: $1.id).count
                            + ListStorageService.shared.getLore(for: $1.id).count }
        var kept: [String] = []
        if found > 0 { kept.append("\(found) building\(found == 1 ? "" : "s") you've found") }
        if saved > 0 { kept.append("\(saved) thing\(saved == 1 ? "" : "s") you've saved") }
        authPromptReason = kept.isEmpty
            ? "Create an account to \(action)."
            : "Create an account to \(action). The \(kept.joined(separator: " and ")) will come with you."
        presentAuth()
        return false
    }

    private weak var authController: UIViewController?

    /// Raised from the topmost view controller, not from a SwiftUI `.sheet` on
    /// RootView: that sheet cannot rise while a full-screen cover or another
    /// sheet is up, which left sign-in buttons dead under them.
    private func presentAuth() {
        guard authController == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var top = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let host = UIHostingController(rootView: AuthView(reason: authPromptReason ?? "").environment(self))
        authController = host
        top.present(host, animated: true)
    }

    func dismissAuth() {
        authPromptReason = nil
        authController?.dismiss(animated: true)
        authController = nil
    }
    var aestheticProfile: AestheticProfile? = nil

    /// The vector used for SIMILARITY, as opposed to `aestheticProfile`, which
    /// is what the passport and orb display.
    ///
    /// They are not the same question. `aestheticProfile` is lift-corrected --
    /// it expresses how much you over-index versus the corpus, which is what
    /// makes "you are a Modernist" meaningful when 82% of NYC is romantic or
    /// classicist. But pgvector ranking compares against buildings' RAW
    /// aesthetic_vector, so feeding it a lift-corrected vector silently biases
    /// every map, wheel and search result toward rare archetypes. This one
    /// lives in the same space as the building vectors.
    var retrievalProfile: AestheticProfile? = nil
    var loreTaste: LoreTaste? = nil
    /// How this user actually splits attention across buildings, lore and
    /// places, fitted from their own events.
    ///
    /// Read it through `TasteAffinity.isFitted`. Until there is enough
    /// behaviour it is deliberately `false`, and the correct response to that
    /// is a neutral default — not a guess. Guessing is how a hand-set
    /// coefficient sneaks back in through the front door.
    var tasteAffinity: TasteAffinity? = nil
    var passportRefreshTrigger: Int = 0
    var requestedTab: String? = nil  // "scan" | "map" | "spots" | "passport" | nil
    /// Passport is no longer a tab. The map orb (and "passport" deep links)
    /// raise it as a full-screen page.
    var showPassport = false
    /// Set by the Spots tab's "+ ADD": the map opens its spot composer.
    var requestComposeSpot = false

    /// Kit's pending discovery route for the current area, offered on a
    /// qualifying app-open. Lives here so the greeting survives tab switches.
    /// Serving a new area's route replaces it — the old one is gone forever.
    var discoveryRoute: DiscoveryRoute? = nil
    /// Set by "Route this list". The map opens its route preview on it and
    /// shows the note ("6 of 14 stops...") as Kit's line.
    var listRouteRequest: ListRouteRequest? = nil

    /// Closes whatever page the list was on and hands the route to the map.
    func startListRoute(_ result: ListRouteService.Result) {
        discoveryRoute = result.route
        presentedProfile = nil
        listRouteRequest = ListRouteRequest(note: result.note)
        requestedTab = "map"
    }

    /// A saved route the Passport asked the map to walk. The walk engine lives
    /// on the map tab, so the Passport hands the route over and switches tabs
    /// rather than growing a second way to start a walk.
    var pendingWalkRoute: DiscoveryRoute? = nil
    /// A post tapped in the Posts feed sheet, handed to the map so it can fly
    /// to that pin and open its detail sheet — same handoff shape as
    /// `pendingWalkRoute`. MapView clears it once consumed.
    var focusPostId: String? = nil
    /// A profile to open over whatever is on screen. RootView presents it, so
    /// a post author, commenter or Activity row can open one from anywhere.
    var presentedProfile: ProfileRoute? = nil
    /// A building or story opened from a shared jink.quest link.
    var presentedSavedPage: SavedRefPage? = nil

    /// Opens a shared jink.quest link on the screen it points at.
    func open(_ link: DeepLink) async {
        PostHogService.shared.capture("deep_link_opened")
        switch link {
        case .building(let bin):
            presentedSavedPage = .building(SavedRef(kind: .building, refId: bin, title: ""))
        case .lore(let id):
            presentedSavedPage = await SavedRefResolver.page(for: SavedRef(kind: .lore, refId: id, title: "Story"))
        case .profile(let username):
            struct Row: Decodable { let id: String }
            let rows: [Row] = (try? await SupabaseService.shared.client
                // Case-insensitive (usernames are unique by lower()), with _
                // escaped: in ILIKE it is a wildcard, and "a_b" must not
                // open "axb". A caption's "@Lucien" is the same person.
                .from("profiles").select("id")
                .ilike("username", pattern: username.replacingOccurrences(of: "_", with: "\\_"))
                .limit(1)
                .execute().value) ?? []
            if let id = rows.first?.id { presentedProfile = ProfileRoute(id: id) }
        case .cutout(let userId, let bin):
            presentedProfile = ProfileRoute(id: userId, focusBin: bin)
        case .list(let ownerId, let listId):
            presentedProfile = ProfileRoute(id: ownerId, focusListId: listId)
        }
    }
    var passportVM = PassportViewModel()
    var stampsVM = StampsViewModel()

    init() {
        PostHogService.shared.capture("app_opened")
        // A cold launch is not the only return. Week-one retention counts
        // distinct days with an `app_opened`, and iOS keeps the process alive
        // for days — without this, a user who comes back every morning without
        // the app being killed reads as a single-day user who churned.
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            PostHogService.shared.capture("app_opened", properties: ["cold": false])
        }
        // Safety fallback: mark ready after 3s even if auth stream stalls
        Task {
            try? await Task.sleep(for: .seconds(3))
            await MainActor.run {
                if !self.isReady { self.isReady = true }
            }
        }
        // A deleted app loses its UserDefaults but NOT its keychain, where the
        // Supabase session lives, so a reinstall used to come back already
        // signed in (or holding the old guest token) and never showed the
        // sign-in screen. A fresh install signs out locally before the auth
        // listener reads the restored session. "Fresh" = none of the keys an
        // earlier install of any version writes, so an app UPDATE (defaults
        // intact) never signs a tester out.
        let defaults = UserDefaults.standard
        let freshInstall = defaults.object(forKey: AppState.installMarkerKey) == nil
            && defaults.object(forKey: "onboarding_version_seen") == nil
            && defaults.object(forKey: "onboarding_seen") == nil
            && defaults.object(forKey: "reveal_staged_enrolled") == nil
            && defaults.object(forKey: "has_entered_as_guest") == nil
        defaults.set(true, forKey: AppState.installMarkerKey)
        Task {
            if freshInstall {
                try? await SupabaseService.shared.client.auth.signOut(scope: .local)
                GIDSignIn.sharedInstance.signOut()
            }
            await listenForAuthChanges()
        }
    }
    private static let installMarkerKey = "install_marker_v1"

    /// The session's user, but only when it is a real account. Anonymous users
    /// are guests holding a proxy token and are treated here as nobody.
    private func account(in session: Session?) -> User? {
        guard let user = session?.user, !user.isAnonymous else { return nil }
        return user
    }

    private func listenForAuthChanges() async {
        for await (event, session) in SupabaseService.shared.client.auth.authStateChanges {
            await MainActor.run {
                switch event {
                case .initialSession:
                    // A relaunching guest carries a persisted anonymous session
                    // (see `SupabaseService.proxyAccessToken`). It is a token
                    // for the proxy, not an account, so it must not satisfy
                    // `session != nil` here.
                    let signedInUser = self.account(in: session)
                    self.currentUser = signedInUser
                    self.isLoggedIn = signedInUser != nil
                    self.isReady = true
                    ChoiceEventService.shared.currentUserId = signedInUser?.id.uuidString
                    // `.initialSession` is how a returning user arrives — the
                    // common case, and the one retention is measured on. Only
                    // `.signedIn` identified before, so every event from every
                    // already-logged-in launch was attributed to the anonymous
                    // device id instead of the account.
                    if let signedInUser {
                        PostHogService.shared.identify(userId: signedInUser.id.uuidString)
                    }
                    let flagUserId = signedInUser?.id.uuidString
                    Task { await FeatureFlags.shared.refresh(userId: flagUserId) }
                case .signedIn, .tokenRefreshed, .userUpdated:
                    // Minting a guest's anonymous session fires `.signedIn`.
                    // Letting it through would unlock every surface the staged
                    // reveal exists to hold back, and hand a throwaway uid to the
                    // call sites that read `currentUser?.id` as permission to
                    // write real content.
                    guard let signedInUser = self.account(in: session) else { break }
                    self.currentUser = signedInUser
                    self.isLoggedIn = true
                    ChoiceEventService.shared.currentUserId = signedInUser.id.uuidString
                    PostHogService.shared.identify(userId: signedInUser.id.uuidString)
                    let flagUserId = signedInUser.id.uuidString
                    Task { await FeatureFlags.shared.refresh(userId: flagUserId) }
                case .signedOut:
                    self.currentUser = nil
                    self.isLoggedIn = false
                    self.aestheticProfile = nil
                    self.retrievalProfile = nil
                    self.loreTaste = nil
                    self.tasteAffinity = nil
                    ChoiceEventService.shared.currentUserId = nil
                    PostHogService.shared.reset()
                    Task { await FeatureFlags.shared.refresh(userId: nil) }
                default:
                    break
                }
            }
            // Whenever the auth state changes to a logged-in user, refresh
            // the aesthetic profile so downstream UI (Kit orb gating, archetype
            // ranking) has accurate state on app launch and not just after
            // a scan or quiz event.
            if isLoggedIn && currentUser != nil {
                await refreshAestheticProfile()
                await refreshLoreTaste()
                if let userId = currentUser?.id.uuidString {
                    // Replay anything done before the account existed, first, so
                    // the passport is already populated by the time the rest of
                    // this refresh reads it.
                    await GuestActivityStore.shared.migrate(userId: userId)
                    // A deck played as a guest is scored here, and only once it
                    // lands does Passport appear. That keeps the funnel's last
                    // step honest: the tab shows up carrying a real result, not
                    // an empty shell the user has to refresh into existence.
                    if await GuestActivityStore.shared.migrateQuiz(userId: userId) {
                        RevealStore.shared.recordQuizPlayed()
                    }
                    // Pull cloud-synced lists and push any local-only ones up,
                    // then fold legacy saved-lore bookmarks into the default list.
                    await ListStorageService.shared.attachUser(userId)
                    await ListStorageService.shared.migrateSavedLore(userId: userId)
                    // Saved wheel routes, same merge contract: cloud copy down,
                    // anything saved on this device while signed out up.
                    await SavedRouteService.shared.attachUser(userId)
                    Task.detached(priority: .background) {
                        await SavedConversationBackfillService.run(userId: userId)
                        await SavedConversationBinBackfillService.run(userId: userId)
                    }
                    await refreshWishlistProximity(userId: userId)
                }
            }
        }
    }

    /// Account-level: has this user finished the onboarding quiz? Nil until
    /// known. Drives the Passport's "take the quiz" prompt on the orb.
    var hasTakenQuiz: Bool? = nil

    func refreshAestheticProfile() async {
        guard let userId = currentUser?.id.uuidString else { return }
        let quizDone = await AestheticService.shared.fetchQuizComplete(userId: userId)
        await MainActor.run { if let quizDone { self.hasTakenQuiz = quizDone } }
        // Try processing unprocessed events first; fall back to fetch
        let processed = await AestheticService.shared.processProfile(userId: userId)
        let fetched = await AestheticService.shared.fetchProfile(userId: userId)
        let updated = processed ?? fetched
        // Affinity is recomputed by the same RPC that drains the events, so it
        // is only meaningful after the process call above.
        let retrieval = await AestheticService.shared.fetchRetrievalProfile(userId: userId)
        let affinity = await AestheticService.shared.fetchTasteAffinity()
        await MainActor.run {
            self.aestheticProfile = updated
            self.retrievalProfile = retrieval ?? updated
            self.tasteAffinity = affinity
        }
    }

    func refreshLoreTaste() async {
        guard let userId = currentUser?.id.uuidString else { return }
        let fetched = await LoreTasteService.shared.fetch(userId: userId)
        await MainActor.run { self.loreTaste = fetched }
    }

    func signOut() async throws {
        WishlistProximityService.shared.stop()
        WishlistService.shared.clear()
        LikesService.shared.clear()
        RouteRatingService.shared.resetForSignOut()
        ListStorageService.shared.signOutReset()
        SavedRouteService.shared.signOutReset()
        QuizMissStore.shared.clear()
        try await SupabaseService.shared.client.auth.signOut()
    }

    /// Permanently delete the signed-in account. Apple requires in-app deletion
    /// for any app that offers signup, so this is not optional.
    ///
    /// The RPC takes no user id — it reads `auth.uid()` from the session, which
    /// makes deleting someone else's account structurally impossible rather
    /// than merely policed. 25 tables cascade off `auth.users`; six SET NULL so
    /// contributed lore and community content survive without an author.
    ///
    /// `scans` lives on the BUILDINGS project and cannot cascade across
    /// projects, so the RPC queues that purge server-side. Deleting it from
    /// here would mean an anon-callable "delete scans for this user id",
    /// which is a delete-anyone hole.
    func deleteAccount() async throws {
        try await SupabaseService.shared.client
            .rpc("delete_own_account")
            .execute()

        // The session's user no longer exists; drop local state exactly as a
        // sign-out would, so nothing keeps querying with a dead uid.
        WishlistProximityService.shared.stop()
        WishlistService.shared.clear()
        LikesService.shared.clear()
        RouteRatingService.shared.resetForSignOut()
        ListStorageService.shared.signOutReset()
        SavedRouteService.shared.signOutReset()
        QuizMissStore.shared.clear()
        try? await SupabaseService.shared.client.auth.signOut()
    }

    func refreshWishlistProximity(userId: String) async {
        // Likes load alongside so LIKE on every sheet opens in the right state.
        async let likes = LikesService.shared.loadAll(userId: userId)
        await WishlistService.shared.loadAll(userId: userId)
        _ = await likes
        // Build lore coordinate list from saved lore events
        let loreItems = await fetchSavedLoreCoordinates(userId: userId)
        WishlistProximityService.shared.updateLoreCoordinates(loreItems)
        WishlistProximityService.shared.start()
    }

    private func fetchSavedLoreCoordinates(userId: String) async -> [(id: String, title: String, coord: CLLocationCoordinate2D)] {
        struct LoreSavedRow: Decodable {
            let lore_event_id: String
        }
        struct LoreCoordRow: Decodable {
            let id: String
            let title: String
            let lat: Double
            let lng: Double
        }
        do {
            let saved: [LoreSavedRow] = try await SupabaseService.shared.client
                .from("user_saved_lore")
                .select("lore_event_id")
                .eq("user_id", value: userId)
                .execute()
                .value
            let ids = saved.map(\.lore_event_id)
            guard !ids.isEmpty else { return [] }
            let events: [LoreCoordRow] = try await SupabaseService.shared.client
                .from("lore_events")
                .select("id,title,lat,lng")
                .in("id", values: ids)
                .execute()
                .value
            return events.map { (id: $0.id, title: $0.title, coord: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng)) }
        } catch {
            print("[AppState] fetchSavedLoreCoordinates failed: \(error)")
            return []
        }
    }
}

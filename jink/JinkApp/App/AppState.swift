import Auth
import Foundation
import Supabase

@Observable
final class AppState {
    var isLoggedIn: Bool = false
    var currentUser: User? = nil
    var isReady: Bool = false
    var aestheticProfile: AestheticProfile? = nil
    var loreTaste: LoreTaste? = nil
    // The mood Kit is currently filtering the canon through, if any. Set by
    // the JinkMoodSheet and scoped to a SINGLE walk. Drives a vector blend in
    // MapView.loadKitCanon (map ranking only — it no longer touches lore prose,
    // which is now a stable cached function of the durable aesthetic profile).
    // Cleared via `clearMood()` on every walk-exit path and the mood pill.
    var activeMood: JinkMood? = nil

    /// Single, centralised mood reset. A mood is meant to scope one walk; every
    /// walk-exit path (finish, cancel, abandon) and the manual pill route
    /// through here so a mood can never silently linger and keep biasing the
    /// map after the walk that set it is over. No-op when already nil.
    func clearMood() {
        if activeMood != nil { activeMood = nil }
    }
    var passportRefreshTrigger: Int = 0
    var requestedTab: String? = nil  // "scan" | "walk" | nil
    var passportVM = PassportViewModel()
    var stampsVM = StampsViewModel()
    var achievementsVM = AchievementsViewModel()

    init() {
        PostHogService.shared.capture("app_opened")
        // Safety fallback: mark ready after 3s even if auth stream stalls
        Task {
            try? await Task.sleep(for: .seconds(3))
            await MainActor.run {
                if !self.isReady { self.isReady = true }
            }
        }
        Task {
            await listenForAuthChanges()
        }
    }

    private func listenForAuthChanges() async {
        for await (event, session) in SupabaseService.shared.client.auth.authStateChanges {
            await MainActor.run {
                switch event {
                case .initialSession:
                    self.currentUser = session?.user
                    self.isLoggedIn = session != nil
                    self.isReady = true
                case .signedIn, .tokenRefreshed, .userUpdated:
                    self.currentUser = session?.user
                    self.isLoggedIn = true
                    if let userId = session?.user.id.uuidString {
                        PostHogService.shared.identify(userId: userId)
                    }
                case .signedOut:
                    self.currentUser = nil
                    self.isLoggedIn = false
                    self.aestheticProfile = nil
                    self.loreTaste = nil
                    PostHogService.shared.reset()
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
                    // Pull cloud-synced lists and push any local-only ones up.
                    await ListStorageService.shared.attachUser(userId)
                    Task.detached(priority: .background) {
                        await SavedConversationBackfillService.run(userId: userId)
                        await SavedConversationBinBackfillService.run(userId: userId)
                    }
                }
            }
        }
    }

    func refreshAestheticProfile() async {
        guard let userId = currentUser?.id.uuidString else { return }
        // Try processing unprocessed events first; fall back to fetch
        let processed = await AestheticService.shared.processProfile(userId: userId)
        let fetched = await AestheticService.shared.fetchProfile(userId: userId)
        let updated = processed ?? fetched
        await MainActor.run { self.aestheticProfile = updated }
    }

    func refreshLoreTaste() async {
        guard let userId = currentUser?.id.uuidString else { return }
        let fetched = await LoreTasteService.shared.fetch(userId: userId)
        await MainActor.run { self.loreTaste = fetched }
    }

    func signOut() async throws {
        try await SupabaseService.shared.client.auth.signOut()
    }
}

import SwiftUI
import Supabase

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @State private var locationService = LocationService()
    @State private var selectedTab: Tab = .map
    @State private var showOnboarding = false
    @State private var showManifesto = false
    @State private var showFeedback = false

    // DEBUG: set true to force onboarding overlay without signing out.
    // .none = respect stored version; .fullOnboarding / .manifesto force that path.
    private let debugForceOnboarding: OnboardingVersion.Presentation? = nil

    enum Tab { case scan, map, passport }

    var body: some View {
        ZStack {
            TabView(selection: $selectedTab) {
                // The scan tab is the AR label overlay (passive labeling +
                // tap-to-confirm). Walk verify rides the same surface via its
                // onVerified hook; the old shutter pipeline is gone.
                ARScanOverlayView(showDismissButton: false)
                    .tabItem { Label("Scan", systemImage: "camera.viewfinder") }
                    .tag(Tab.scan)

                MapView()
                    .tabItem { Label("Map", systemImage: "map") }
                    .tag(Tab.map)

                PassportView()
                    .tabItem { Label("Passport", systemImage: "book.closed") }
                    .tag(Tab.passport)
            }
            .tint(AppColors.accent)
            .environment(locationService)

            // Coach marks overlay — sits on top of the real app
            if showOnboarding {
                OnboardingCarouselView(isPresented: $showOnboarding)
                    .transition(.opacity)
            }

            // Returning-user manifesto — shown once when the app has changed
            // under a user who already onboarded on an older version.
            if showManifesto {
                KitManifestoView(isPresented: $showManifesto)
                    .transition(.opacity)
            }
        }
        .sheet(isPresented: $showFeedback) {
            BetaFeedbackView()
        }
        // The guest's route to an account. Any surface can raise this by calling
        // appState.requireAccount(toDo:), so no screen needs its own sign-in
        // sheet and the reason travels with the prompt. Dismisses itself once
        // the account exists — AppState migrates the guest's work at that point.
        .sheet(isPresented: Binding(
            get: { appState.authPromptReason != nil && !appState.isLoggedIn },
            set: { if !$0 { appState.authPromptReason = nil } }
        )) {
            AuthView(purpose: .required(reason: appState.authPromptReason ?? ""))
                .environment(appState)
        }
        .onChange(of: appState.isLoggedIn) { _, loggedIn in
            if loggedIn { appState.authPromptReason = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: .deviceDidShake)) { _ in
            showFeedback = true
        }
        .onChange(of: appState.requestedTab) { _, tab in
            if let tab {
                switch tab {
                case "scan": selectedTab = .scan
                case "map", "walk": selectedTab = .map
                case "passport": selectedTab = .passport
                default: break
                }
                appState.requestedTab = nil
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .background,
                  let walkId = UserDefaults.standard.string(forKey: "active_walk_id") else { return }
            UserDefaults.standard.removeObject(forKey: "active_walk_id")
            UserDefaults.standard.removeObject(forKey: "active_walk_user_id")
            Task.detached {
                try? await SupabaseService.shared.client
                    .from("walks")
                    .update(["ended_at": AnyJSON.string(ISO8601DateFormatter().string(from: Date()))])
                    .eq("id", value: walkId)
                    .execute()
            }
        }
        // No permission prompts here. Cold launch used to fire the location and
        // notification dialogs on the same frame, before the user had seen a
        // single building — two system alerts standing between a stranger and
        // the one thing the app is for. Each is now asked at the moment it is
        // actually needed: location when the map or scanner first wants to
        // place you, notifications when something exists that would notify.
        .task {
            if let forced = debugForceOnboarding {
                present(forced)
                return
            }
            await checkOnboarding()
        }
    }

    /// Decide what (if anything) to present on launch based on the stored
    /// onboarding version. The client-side version is the source of truth —
    /// the legacy `user_needs_onboarding` RPC can't express "the app changed
    /// under an already-onboarded user", so it's no longer consulted.
    private func checkOnboarding() async {
        present(OnboardingVersion.presentation)
    }

    private func present(_ presentation: OnboardingVersion.Presentation) {
        switch presentation {
        case .none: break
        case .fullOnboarding: showOnboarding = true
        case .manifesto: showManifesto = true
        }
    }

}

#Preview {
    RootView()
        .environment(AppState())
}

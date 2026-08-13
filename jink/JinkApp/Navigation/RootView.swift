import SwiftUI
import Supabase

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @State private var locationService = LocationService()
    @State private var selectedTab: Tab = .map
    @State private var showManifesto = false
    @State private var showFeedback = false
    @State private var showQuiz = false
    @State private var reveal = RevealStore.shared

    // DEBUG: set true to force the returning-user manifesto without signing out.
    // .none = respect stored version.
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

                // Passport is not in the tab bar until the quiz has been played
                // (RevealStage.full). On day one it is a profile screen for a
                // stranger with no record to show, and its absence is what makes
                // its arrival mean something.
                if reveal.stage == .full {
                    PassportView()
                        .tabItem { Label("Passport", systemImage: "book.closed") }
                        .tag(Tab.passport)
                }
            }
            .tint(AppColors.accent)
            .environment(locationService)

            // Kit narrating a stage the user just earned. Queued rather than
            // fired inline, so a stage reached inside a dossier sheet still gets
            // its line once the user is back on the map.
            if let pending = reveal.pendingNarration {
                KitRevealCard(
                    stage: pending,
                    onAccept: {
                        reveal.narrationShown()
                        // The quiz needs an account to score against, so this is
                        // also the first moment signing up visibly buys
                        // something. `.guess` is the only stage that shows a
                        // card — see RevealStore.refresh.
                        if appState.requireAccount(toDo: "play") { showQuiz = true }
                    },
                    onDismiss: { reveal.narrationShown() }
                )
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
        .fullScreenCover(isPresented: $showQuiz) {
            OnboardingQuizView(isPresented: $showQuiz)
                .environment(appState)
        }
        // Playing the quiz is what puts Passport in the tab bar, so land the
        // user in it. This is the whole stage-2 reveal: no card, no "a new tab
        // appeared" announcement — the tab is simply the screen they are on.
        .onChange(of: showQuiz) { wasShowing, isShowing in
            if wasShowing, !isShowing, reveal.stage == .full { selectedTab = .passport }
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
                // Never select a tab that isn't in the bar — a deep link into a
                // hidden Passport would leave the TabView on an empty page.
                case "passport": if reveal.stage == .full { selectedTab = .passport }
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

    /// Decide what (if anything) to present on launch.
    ///
    /// `OnboardingVersion` is kept only for the thing it is actually good at —
    /// "the app changed under a returning user" — which is the manifesto. It was
    /// the wrong tool for first run: a new user is now shown nothing at all and
    /// gets the app in stages via `RevealStore` instead.
    private func checkOnboarding() async {
        present(OnboardingVersion.presentation)
    }

    private func present(_ presentation: OnboardingVersion.Presentation) {
        switch presentation {
        case .none, .fullOnboarding: break
        case .manifesto: showManifesto = true
        }
    }

}

#Preview {
    RootView()
        .environment(AppState())
}

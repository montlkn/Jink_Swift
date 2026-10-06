import SwiftUI
import Supabase

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @State private var locationService = LocationService()
    @State private var selectedTab: Tab = .map
    @State private var showManifesto = false
    @State private var manifestoIsFirstRun = false
    @State private var showFeedback = false
    @State private var showQuiz = false
    @State private var reveal = RevealStore.shared

    // DEBUG: set true to force the returning-user manifesto without signing out.
    // .none = respect stored version.
    private let debugForceOnboarding: OnboardingVersion.Presentation? = nil

    /// Scan · Map · Spots. Passport is the orb on the map (a full-screen
    /// page), not a tab.
    enum Tab { case scan, map, spots }

    var body: some View {
        ZStack {
            TabView(selection: $selectedTab) {
                // The scan tab is the AR label overlay (passive labeling +
                // tap-to-confirm). Walk verify rides the same surface via its
                // onVerified hook; the old shutter pipeline is gone.
                ARScanOverlayView(showDismissButton: false)
                    .tabItem { Label("Scan", image: "scan_icon") }
                    .legacyOpaqueTabBar()
                    .tag(Tab.scan)

                // Full-height map. The posts feed that used to sit under it
                // is the Spots tab now.
                MapView()
                    .environment(appState)
                    .tabItem { Label("Map", image: "map_icon") }
                    .legacyOpaqueTabBar()
                    .tag(Tab.map)

                SpotsTabView()
                    .environment(appState)
                    .tabItem { Label("Spots", image: "spots_icon") }
                    .legacyOpaqueTabBar()
                    .tag(Tab.spots)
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
                        // The quiz is playable without an account. Asking for
                        // one here put the price before the payoff: a stranger
                        // was shown a sign-up wall for a thing they had not yet
                        // seen. The order is now offer -> play -> sign up to
                        // keep the result -> Passport, so the account is asked
                        // for at the moment it visibly buys something.
                        showQuiz = true
                    },
                    onDismiss: { reveal.narrationShown() }
                )
                .transition(.opacity)
            }

            // Returning-user manifesto — shown once when the app has changed
            // under a user who already onboarded on an older version.
            if showManifesto {
                KitManifestoView(isPresented: $showManifesto, isFirstRun: manifestoIsFirstRun)
                    .transition(.opacity)
            }
        }
        // Your Passport, raised by the map orb. Guests get the sign-in gate.
        .fullScreenCover(isPresented: Binding(
            get: { appState.showPassport },
            set: { appState.showPassport = $0 }
        )) {
            Group {
                if appState.isLoggedIn {
                    PassportView(onClose: { appState.showPassport = false })
                } else {
                    GuestPassportGate(onClose: { appState.showPassport = false })
                }
            }
            .environment(appState)
            .environment(BuildingCacheService.shared)
            .environment(locationService)
        }
        .sheet(isPresented: $showFeedback) {
            BetaFeedbackView()
        }
        .fullScreenCover(isPresented: $showQuiz) {
            OnboardingQuizView(isPresented: $showQuiz)
                .environment(appState)
        }
        // The guest's route to an account. Any surface can raise this by calling
        // appState.requireAccount(toDo:), so no screen needs its own sign-in
        // sheet and the reason travels with the prompt. Dismisses itself once
        // the account exists — AppState migrates the guest's work at that point.
        .sheet(isPresented: Binding(
            get: { appState.authPromptReason != nil && !appState.isLoggedIn },
            set: { if !$0 { appState.authPromptReason = nil } }
        )) {
            AuthView(reason: appState.authPromptReason ?? "")
                .environment(appState)
        }
        .onChange(of: appState.isLoggedIn) { _, loggedIn in
            if loggedIn { appState.authPromptReason = nil }
        }
        // Someone's Passport, opened from a post author, a commenter, an
        // Activity row or a follow push. A full page, not a sheet, so the
        // pages it pushes (Buildings, Stamps...) get the whole screen.
        .fullScreenCover(item: Binding(
            get: { appState.presentedProfile },
            set: { appState.presentedProfile = $0 }
        )) { route in
            NavigationStack {
                UserProfileView(profileId: route.id)
            }
            .environment(appState)
            .environment(BuildingCacheService.shared)
            .environment(locationService)
        }
        .onReceive(NotificationCenter.default.publisher(for: .deviceDidShake)) { _ in
            showFeedback = true
        }
        .onChange(of: scenePhase) { _, phase in
            // A tapped push's post id lands on the UIKit delegate, which has
            // no route to AppState directly — pick it up whenever the app
            // becomes active (cold launch from a tap, or foregrounding after
            // one arrived while backgrounded).
            if phase == .active, let postId = PushNotificationService.shared.pendingFocusPostId {
                PushNotificationService.shared.pendingFocusPostId = nil
                appState.showPassport = false
                selectedTab = .map
                appState.focusPostId = postId
            }
            if phase == .active, let profileId = PushNotificationService.shared.pendingProfileId {
                PushNotificationService.shared.pendingProfileId = nil
                appState.presentedProfile = ProfileRoute(id: profileId)
            }
        }
        // A push tapped while the app is already open never changes
        // scenePhase, so route it as soon as the delegate records it.
        .onChange(of: PushNotificationService.shared.pendingFocusPostId) { _, postId in
            guard scenePhase == .active, let postId else { return }
            PushNotificationService.shared.pendingFocusPostId = nil
            appState.showPassport = false
            selectedTab = .map
            appState.focusPostId = postId
        }
        .onChange(of: PushNotificationService.shared.pendingProfileId) { _, profileId in
            guard scenePhase == .active, let profileId else { return }
            PushNotificationService.shared.pendingProfileId = nil
            appState.presentedProfile = ProfileRoute(id: profileId)
        }
        .onChange(of: appState.requestedTab) { _, tab in
            if let tab {
                // Leaving the Passport page for a tab (a saved route, "scan
                // this") closes it first.
                if tab != "passport" { appState.showPassport = false }
                switch tab {
                case "scan": selectedTab = .scan
                case "map", "walk": selectedTab = .map
                case "spots": selectedTab = .spots
                // Deferred a beat: the request often comes from a sheet or
                // cover that is still dismissing, and a cover can't present
                // over one.
                case "passport":
                    Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        appState.showPassport = true
                    }
                default: break
                }
                appState.requestedTab = nil
            }
        }
        // No walk teardown on backgrounding. Locking the phone mid-walk is the
        // normal case (the walk has a Live Activity for exactly that), and
        // ending the row here made the real finish fail as "already
        // completed", so the walk's XP was shown but never awarded. A walk
        // whose app is actually killed is closed on next launch by
        // `WalkViewModel.cleanUpOrphanedWalk`.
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
            // A quiz left half-done (app closed or killed mid-deck) picks up
            // where it stopped, instead of waiting to be found again.
            if QuizViewModel.hasSavedProgress { showQuiz = true }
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
        case .none: break
        case .fullOnboarding:
            manifestoIsFirstRun = true
            showManifesto = true
        case .manifesto:
            manifestoIsFirstRun = false
            showManifesto = true
        }
    }

}

private extension View {
    /// Before iOS 26 the system tab bar goes fully transparent over edge-to-edge
    /// content. Over the camera feed the unselected tabs disappeared, leaving
    /// iOS 18 users stuck on Scan with no visible way back to the map. iOS 26's
    /// glass bar carries its own backing and is left alone.
    @ViewBuilder
    func legacyOpaqueTabBar() -> some View {
        if #available(iOS 26, *) {
            self
        } else {
            self
                .toolbarBackground(.visible, for: .tabBar)
                .toolbarBackground(AppColors.paper.background, for: .tabBar)
        }
    }
}

#Preview {
    RootView()
        .environment(AppState())
}


/// What a guest sees when the map orb opens the Passport: the reason to have an account, and
/// the way in. Signing in migrates everything done as a guest (scans, saves,
/// a played quiz), so the copy counts what they would keep.
private struct GuestPassportGate: View {
    @Environment(AppState.self) private var appState
    var onClose: (() -> Void)? = nil

    private var foundCount: Int { GuestActivityStore.shared.distinctBuildingCount }

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(title: "PASSPORT", status: "SIGNED OUT", backAction: onClose, context: .screen)
            Spacer()
            VStack(spacing: 14) {
                Text("Your passport")
                    .font(.appHeadline)
                    .foregroundStyle(AppColors.ink.primary)
                Text("Sign in to keep what you find: the buildings you scan, the places you save, and your taste profile.")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                if foundCount > 0 {
                    Text("\(foundCount) BUILDING\(foundCount == 1 ? "" : "S") WAITING TO BE SAVED")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(AppColors.accent)
                }
                Button(action: { appState.requireAccount(toDo: "keep your passport") }) {
                    Text("SIGN IN OR CREATE ACCOUNT")
                        .font(.appSubheadlineSemi)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 13)
                        .background(AppColors.accent, in: Rectangle())
                }
                .padding(.top, 6)
            }
            Spacer()
        }
        .background(AppColors.paper.background.ignoresSafeArea())
    }
}

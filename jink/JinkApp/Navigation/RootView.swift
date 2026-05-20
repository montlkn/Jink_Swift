import SwiftUI
import Supabase

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @State private var locationService = LocationService()
    @State private var selectedTab: Tab = .map
    @State private var showOnboarding = false
    @State private var showFeedback = false

    // DEBUG: set true to force onboarding overlay without signing out
    private let debugForceOnboarding = false

    enum Tab { case scan, map, passport }

    var body: some View {
        ZStack {
            TabView(selection: $selectedTab) {
                ScanView()
                    .tabItem { Label("Scan", systemImage: "camera.viewfinder") }
                    .tag(Tab.scan)

                ExploreView()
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
        }
        .sheet(isPresented: $showFeedback) {
            BetaFeedbackView()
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
        .onAppear { locationService.requestPermission() }
        .task {
            if debugForceOnboarding {
                showOnboarding = true
                return
            }
            if let userId = appState.currentUser?.id.uuidString {
                await checkOnboarding(userId: userId)
            }
        }
    }

    private func checkOnboarding(userId: String) async {
        // Check local UserDefaults first — skip RPC if already seen
        if UserDefaults.standard.bool(forKey: "onboarding_seen") { return }

        do {
            let result: Bool = try await SupabaseService.shared.client
                .rpc("user_needs_onboarding", params: ["p_user_id": AnyJSON.string(userId)])
                .execute()
                .value
            if result { showOnboarding = true }
        } catch {
            print("[RootView] Onboarding check error: \(error)")
        }
    }
}

#Preview {
    RootView()
        .environment(AppState())
}

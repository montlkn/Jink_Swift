import SwiftUI
import Supabase
import GoogleSignIn

@main
struct JinkApp: App {
    @State private var appState: AppState
    @State private var buildingCache = BuildingCacheService.shared
    @State private var deepLinkError: String? = nil

    init() {
        SupabaseService.shared.configure()
        PostHogService.shared.configure()
        // Sentry init — add sentry-cocoa via SPM then uncomment:
        // if let dsn = Bundle.main.infoDictionary?["SENTRY_DSN"] as? String, !dsn.isEmpty {
        //     SentrySDK.start { options in
        //         options.dsn = dsn
        //         options.tracesSampleRate = 0.2
        //         options.enableSwiftAsyncStacktrace = true
        //     }
        // }
        WalkViewModel.cleanUpOrphanedWalk()
        // Hydrate the building cache from disk so the map paints the last-seen
        // constellation instantly on cold start, before any network fetch.
        GPSGridCacheService.shared.loadFromDisk()
        _appState = State(initialValue: AppState())
        // Warm up the buildings DB connection so first search isn't cold-started
        if SupabaseService.shared.configurationError == nil {
            Task.detached(priority: .background) {
                // Warms the same RPC path the map and scan surfaces use, not
                // the raw table — which is about to have SELECT revoked.
                _ = await BuildingQueryService.shared.landmarks(limit: 1)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let configError = SupabaseService.shared.configurationError {
                    VStack(spacing: 16) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 48))
                            .foregroundStyle(.secondary)
                        Text(configError)
                            .font(.appBody)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 40)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !appState.isReady {
                    Color.clear
                } else if appState.canUseApp {
                    RootView()
                } else {
                    // Only ever the FIRST launch. Once someone signs in or taps
                    // "look around first", they land in the app and AuthView
                    // becomes something presented at the moment an account
                    // starts to matter, not a wall in front of the product.
                    AuthView()
                }
            }
            .environment(appState)
            .environment(buildingCache)
            // The design system is a fixed light "paper" palette (AppColors.paper
            // is hardcoded light hex). Under dark mode the semantic colors
            // (.primary/.secondary/systemGray6) flip white and text vanishes on
            // paper. Pin the app to light so both ramps agree.
            .preferredColorScheme(.light)
            .onOpenURL { url in
                if GIDSignIn.sharedInstance.handle(url) {
                    return
                }
                Task {
                    do {
                        // A guest following a magic link is holding a throwaway
                        // anonymous session; drop it before the real one lands.
                        await SupabaseService.shared.discardAnonymousSession()
                        try await SupabaseService.shared.client.auth.session(from: url)
                    } catch {
                        deepLinkError = "Sign-in link expired or invalid. Please request a new one."
                        print("[JinkApp] Deep link auth error: \(error)")
                    }
                }
            }
            .alert("Sign In Failed", isPresented: Binding(get: { deepLinkError != nil }, set: { if !$0 { deepLinkError = nil } })) {
                Button("OK") { deepLinkError = nil }
            } message: {
                Text(deepLinkError ?? "")
            }
        }
    }
}

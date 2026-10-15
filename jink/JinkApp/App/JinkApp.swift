import SwiftUI
import Supabase
import GoogleSignIn
import Sentry
import UserNotifications

/// Bridges APNs's UIKit-only callbacks into `PushNotificationService`. The
/// rest of the app is pure SwiftUI/async — this is the one place it has to
/// touch the delegate pattern, because device token registration has no
/// SwiftUI-native hook.
final class JinkAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // Already-granted permission from a prior session doesn't imply an
        // active APNs registration for THIS install/token — re-register on
        // every cold launch rather than only the first-grant moment.
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            print("[Push] launch, status=\(settings.authorizationStatus.rawValue)")
            guard settings.authorizationStatus == .authorized else { return }
            DispatchQueue.main.async { application.registerForRemoteNotifications() }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in
            PushNotificationService.shared.registerDeviceToken(deviceToken)
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("[Push] APNs registration failed: \(error)")
    }

    // Foreground presentation: still show the banner even if the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge]
    }

    // Tap routing: a post id goes to AppState.focusPostId the same way the
    // Posts feed sheet does; a follow event opens the follower's Passport.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if let postId = info["post_id"] as? String {
            await MainActor.run {
                PushNotificationService.shared.pendingFocusPostId = postId
            }
        } else if let type = info["type"] as? String, type.hasPrefix("follow"),
                  let actorId = info["actor_id"] as? String {
            await MainActor.run {
                PushNotificationService.shared.pendingProfileId = actorId
            }
        }
    }
}

@main
struct JinkApp: App {
    @UIApplicationDelegateAdaptor(JinkAppDelegate.self) private var appDelegate
    @State private var appState: AppState
    @State private var buildingCache = BuildingCacheService.shared
    @State private var deepLinkError: String? = nil

    init() {
        SupabaseService.shared.configure()
        PostHogService.shared.configure()
        // Crash reporting. This sat commented out with the SDK never added,
        // so the app shipped with no crash reporting at all while looking
        // configured — SENTRY_DSN was in Secrets.xcconfig and documented in
        // CLAUDE.md. Same failure mode as the PostHog stub. If this stops
        // importing Sentry, that regression is back.
        if let dsn = Bundle.main.infoDictionary?["SENTRY_DSN"] as? String, !dsn.isEmpty {
            SentrySDK.start { options in
                options.dsn = dsn
                // Distinguishes a tester's crash from a desk build in the same
                // way `AnalyticsMirror` tags its events.
                #if DEBUG
                options.environment = "debug"
                #else
                options.environment = "beta"
                #endif
                options.releaseName = [
                    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                    Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
                ]
                .compactMap { $0 }
                .joined(separator: "+")
                // Performance traces are sampled; crashes never are.
                options.tracesSampleRate = 0.2
                options.swiftAsyncStacktraces = true
                // Auto performance tracing also runs the frames tracker, a
                // CADisplayLink that fires every frame the app is open. Off
                // for battery; crashes and manual traces are unaffected.
                options.enableAutoPerformanceTracing = false
                // Breadcrumbs from network calls would carry Supabase URLs with
                // query parameters into Sentry. The building ids are harmless;
                // an access token in a header is not, and the SDK cannot tell
                // them apart.
                options.enableNetworkBreadcrumbs = false
                options.enableCaptureFailedRequests = false
                // PII off: no IP addresses, no device names. A beta does not
                // need to identify people to read its own crashes.
                options.sendDefaultPii = false
            }
        } else {
            // Loud, like SupabaseService and PostHogService. A silent analytics
            // no-op is precisely what cost the first batch of data.
            print("[Sentry] No SENTRY_DSN — crash reporting disabled")
        }
        // After every configure(), before anything else can mask a dead
        // client. Reports through AnalyticsMirror, so "is Sentry actually
        // running on testers' phones" is a SQL query, not a guess.
        IntegrationHealth.report()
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
                } else {
                    // No sign-in wall, even on first launch: in the beta, 7 of 30
                    // people opened the app and did nothing else. Guests get the
                    // whole map; an account is asked for when an action needs one
                    // (appState.requireAccount), and the map orb (Passport) is the way in.
                    RootView()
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
                // A shared jink.quest link (universal link): open what it points at.
                if let link = DeepLink.route(url) {
                    Task { await appState.open(link) }
                    return
                }
                if url.host?.lowercased().hasSuffix(JinkLink.host) == true { return }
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

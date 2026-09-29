import UIKit
import UserNotifications
import Supabase

/// Requests notification permission, registers the APNs device token with
/// MAIN, and routes a tapped push to the post it's about.
///
/// Permission is asked lazily — the app's existing rule (see RootView) is
/// "ask when something exists that would notify you", not on cold launch.
/// The first ask here is when someone opens the notifications bell; the
/// second is implicitly whenever `AppDelegate` sees a token registration
/// succeed for a session that already has a signed-in user.
@MainActor
@Observable
final class PushNotificationService: NSObject {
    static let shared = PushNotificationService()
    private override init() { super.init() }

    /// Post id from a tapped notification, consumed the same way
    /// `AppState.focusPostId` is — RootView/MapView pick it up.
    var pendingFocusPostId: String? = nil
    /// Actor of a tapped follow push. RootView opens their Passport.
    var pendingProfileId: String? = nil

    func requestAuthorizationIfNeeded() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
                guard granted else { return }
                DispatchQueue.main.async {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            }
        }
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// The Settings row's action. iOS shows its prompt only once per install,
    /// so a post-submit ask that was dismissed or denied can never come back;
    /// this is the path that still works after that. Returns the new status.
    func enableFromSettings() async -> UNAuthorizationStatus {
        let before = await authorizationStatus()
        print("[Push] settings row tapped, status=\(before.rawValue) (0 notDetermined, 1 denied, 2 authorized)")
        switch before {
        case .notDetermined:
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .badge, .sound])) ?? false
            print("[Push] permission prompt answered, granted=\(granted)")
            if granted { UIApplication.shared.registerForRemoteNotifications() }
        case .denied:
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                await UIApplication.shared.open(url)
            }
        default:
            // Already on: re-register anyway, so a token that never reached
            // MAIN gets another chance without a relaunch.
            print("[Push] already allowed, asking APNs for a token again")
            UIApplication.shared.registerForRemoteNotifications()
        }
        return await authorizationStatus()
    }

    func registerDeviceToken(_ deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        print("[Push] APNs token received (\(token.prefix(8))…), uploading")
        Task {
            do {
                try await SupabaseService.shared.client
                    .rpc("register_push_token", params: ["p_token": AnyJSON.string(token), "p_platform": AnyJSON.string("ios")])
                    .execute()
                print("[Push] token registered with MAIN")
            } catch {
                // Was `try?`: a failed upload left device_push_tokens empty
                // with no trace anywhere, which is how push sat dead.
                print("[Push] register_push_token failed: \(error)")
            }
        }
    }
}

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
final class PushNotificationService: NSObject {
    static let shared = PushNotificationService()
    private override init() { super.init() }

    /// Post id from a tapped notification, consumed the same way
    /// `AppState.focusPostId` is — RootView/MapView pick it up.
    var pendingFocusPostId: String? = nil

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

    func registerDeviceToken(_ deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task {
            try? await SupabaseService.shared.client
                .rpc("register_push_token", params: ["p_token": AnyJSON.string(token), "p_platform": AnyJSON.string("ios")])
                .execute()
        }
    }
}

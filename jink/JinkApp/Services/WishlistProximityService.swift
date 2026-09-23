import Foundation
import CoreLocation
import UserNotifications

// Fires a local notification when the user is within `triggerRadiusMeters` of
// any wishlisted building or saved lore site.
//
// Uses startMonitoringSignificantLocationChanges — a cell-tower wake that fires
// ~every 500 m of movement. Battery cost is near-zero; this is NOT continuous
// GPS. We tell the user this in the permission prompt and in-app.
//
// Cooldown: at most one notification per item per 24 h, keyed in UserDefaults.

@Observable
final class WishlistProximityService: NSObject {
    static let shared = WishlistProximityService()

    // MARK: - Configuration
    private let triggerRadiusMeters: Double = 150
    private let cooldownSeconds: TimeInterval = 86_400

    // MARK: - State
    private(set) var isMonitoring = false
    private var locationManager = CLLocationManager()
    private var loreCoordinates: [(id: String, title: String, coord: CLLocationCoordinate2D)] = []

    private override init() {
        super.init()
        locationManager.delegate = self
    }

    // MARK: - Public API

    /// Called after sign-in once we know the user's wishlist is loaded.
    ///
    /// Does nothing when there is nothing to monitor. This used to run for every
    /// signed-in user, so a brand-new account with an empty wishlist was asked
    /// to grant background location to watch for zero places — a prompt with no
    /// visible cause, which is how you train someone to say no. There has to be
    /// at least one saved place before the escalation is worth asking for.
    /// The Settings opt-in. Off by default: the map's foreground bubble works
    /// without it, and this is what asks for Always location.
    static let enabledKey = "notify_nearby_enabled"

    func start() {
        guard UserDefaults.standard.bool(forKey: Self.enabledKey) else { return }
        guard !isMonitoring else { return }
        guard hasAnythingToMonitor else { return }
        // These alerts are the only notifications the app sends, so this is the
        // only honest place to ask. Cold launch used to ask before a single
        // notification could possibly exist.
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let status = locationManager.authorizationStatus
        if status == .authorizedAlways {
            beginMonitoring()
        } else if status == .authorizedWhenInUse {
            // Escalate — iOS will show the "upgrade to Always" prompt.
            locationManager.requestAlwaysAuthorization()
        }
    }

    /// Whether any wishlisted building, saved lore site, or unsettled quiz miss
    /// exists to fire on.
    private var hasAnythingToMonitor: Bool {
        !loreCoordinates.isEmpty
            || !WishlistService.shared.wishlisted.isEmpty
            || !QuizMissStore.shared.outstanding.isEmpty
    }

    func stop() {
        locationManager.stopMonitoringSignificantLocationChanges()
        isMonitoring = false
    }

    /// Update the lore coordinate cache whenever saved lore changes.
    func updateLoreCoordinates(_ items: [(id: String, title: String, coord: CLLocationCoordinate2D)]) {
        loreCoordinates = items
    }

    // MARK: - Permission escalation entry point (called from LocationService after Always granted)
    func handleAuthorizationChange(_ status: CLAuthorizationStatus) {
        if status == .authorizedAlways && !isMonitoring {
            beginMonitoring()
        } else if status != .authorizedAlways {
            stop()
        }
    }

    // MARK: - Private

    private func beginMonitoring() {
        locationManager.startMonitoringSignificantLocationChanges()
        isMonitoring = true
        print("[WishlistProximity] significant-change monitoring started")
    }

    private func checkProximity(from location: CLLocation) {
        let current = location.coordinate

        // One loop over every wanted place, all kinds (SavedRef).
        for ref in WishlistService.shared.wishlisted {
            guard let coord = ref.coordinate else { continue }
            let distM = current.distance(to: coord)
            guard distM <= triggerRadiusMeters else { continue }
            let key = "wishlist_\(ref.key)"
            guard !isOnCooldown(key: key) else { continue }
            let name = ref.title.isEmpty ? (ref.address ?? "a saved place") : ref.title
            let (title, body): (String, String) = ref.kind == .building
                ? ("You're right there", "\(name) is on your list — this is it.")
                : ("Lore site nearby", "\(name) — it's on your want list.")
            scheduleNotification(identifier: key, title: title, body: body)
            markCooldown(key: key)
        }

        // Saved-to-list lore proximity (distinct from WANT — the pinned Saved
        // Lore list, fed by updateLoreCoordinates).
        for item in loreCoordinates {
            let distM = current.distance(to: item.coord)
            guard distM <= triggerRadiusMeters else { continue }
            let key = "saved_lore_\(item.id)"
            guard !isOnCooldown(key: key) else { continue }
            scheduleNotification(
                identifier: key,
                title: "Lore site nearby",
                body: "\(item.title) — you saved this."
            )
            markCooldown(key: key)
        }

        // Quiz misses. This is the only self-triggering offer the app permits,
        // and it earns that by being a callback rather than a suggestion: the
        // user opened this loop themselves by guessing wrong about this exact
        // building. The answer is in the body, so standing there pays off
        // without opening the app — a ping that demands a tap to mean anything
        // is just an ad for the app.
        for miss in QuizMissStore.shared.outstanding {
            let distM = current.distance(to: miss.coordinate)
            guard distM <= triggerRadiusMeters else { continue }
            let key = "quiz_miss_\(miss.bin)"
            guard !isOnCooldown(key: key) else { continue }
            scheduleNotification(
                identifier: key,
                title: "You guessed this one wrong",
                body: "\(miss.name). \(miss.prompt) \(miss.answerText). Now you've seen it."
            )
            markCooldown(key: key)
            // Settled on delivery, not on tap. The debt was to stand in front
            // of the building, and they have.
            QuizMissStore.shared.settle(bin: miss.bin)
        }
    }

    // MARK: - Foreground redemption (map/AR open, no Always permission needed)

    /// What the map found nearby, for a Kit bubble rather than a system
    /// notification. Same cooldown keys as the background push, so whichever
    /// path fires first is the one that counts — no double redemption.
    struct NearbyRedemption {
        enum Kind { case quizMiss, wishlist }
        let kind: Kind
        let bin: String
        let title: String
    }

    /// Checked on every location update while the map is open. Deliberately
    /// silent about the answer — the bubble is a "you owe this one a look,"
    /// not a spoiler; the answer lives in the building sheet once tapped.
    func checkForegroundRedemption(from coordinate: CLLocationCoordinate2D) -> NearbyRedemption? {
        for miss in QuizMissStore.shared.outstanding {
            let distM = coordinate.distance(to: miss.coordinate)
            guard distM <= triggerRadiusMeters else { continue }
            let key = "quiz_miss_\(miss.bin)"
            guard !isOnCooldown(key: key) else { continue }
            markCooldown(key: key)
            // Settled on delivery, same rule as the background push: standing
            // in front of it pays the debt, whether or not the bubble is
            // tapped afterward.
            QuizMissStore.shared.settle(bin: miss.bin)
            return NearbyRedemption(kind: .quizMiss, bin: miss.bin, title: miss.name)
        }
        // Building-kind only here — the bin is what opens a building sheet on
        // tap, and lore/plaque/wiki wishlist items don't have one.
        for ref in WishlistService.shared.wishlisted where ref.kind == .building {
            guard let coord = ref.coordinate else { continue }
            let distM = coordinate.distance(to: coord)
            guard distM <= triggerRadiusMeters else { continue }
            let key = "wishlist_\(ref.key)"
            guard !isOnCooldown(key: key) else { continue }
            markCooldown(key: key)
            let name = ref.title.isEmpty ? (ref.address ?? "a saved place") : ref.title
            return NearbyRedemption(kind: .wishlist, bin: ref.refId, title: name)
        }
        return nil
    }

    private func scheduleNotification(identifier: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil  // deliver immediately
        )
        UNUserNotificationCenter.current().add(request) { err in
            if let err { print("[WishlistProximity] notification error: \(err)") }
        }
    }

    // MARK: - Cooldown helpers

    private func isOnCooldown(key: String) -> Bool {
        guard let last = UserDefaults.standard.object(forKey: key) as? Date else { return false }
        return Date().timeIntervalSince(last) < cooldownSeconds
    }

    private func markCooldown(key: String) {
        UserDefaults.standard.set(Date(), forKey: key)
    }
}

// MARK: - CLLocationManagerDelegate

extension WishlistProximityService: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        checkProximity(from: loc)
    }

    func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        handleAuthorizationChange(status)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("[WishlistProximity] location error: \(error.localizedDescription)")
    }
}

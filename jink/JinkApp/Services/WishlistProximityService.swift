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
    func start() {
        guard !isMonitoring else { return }
        let status = locationManager.authorizationStatus
        if status == .authorizedAlways {
            beginMonitoring()
        } else if status == .authorizedWhenInUse {
            // Escalate — iOS will show the "upgrade to Always" prompt.
            locationManager.requestAlwaysAuthorization()
        }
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
        let wishlist = WishlistService.shared.wishlistedBuildings
        let current = location.coordinate

        for row in wishlist {
            guard let lat = row.lat, let lng = row.lng else { continue }
            let coord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
            let distM = current.distance(to: coord)
            guard distM <= triggerRadiusMeters else { continue }
            let key = "wishlist_building_\(row.bin)"
            guard !isOnCooldown(key: key) else { continue }
            let name = row.building_name ?? row.address ?? "a saved building"
            scheduleNotification(
                identifier: key,
                title: "You're right there",
                body: "\(name) is on your list — this is it."
            )
            markCooldown(key: key)
        }

        for item in loreCoordinates {
            let distM = current.distance(to: item.coord)
            guard distM <= triggerRadiusMeters else { continue }
            let key = "wishlist_lore_\(item.id)"
            guard !isOnCooldown(key: key) else { continue }
            scheduleNotification(
                identifier: key,
                title: "Lore site nearby",
                body: "\(item.title) — you saved this."
            )
            markCooldown(key: key)
        }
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

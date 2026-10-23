import Foundation
import CoreLocation
import CoreMotion
import Combine
import UIKit

@Observable
final class LocationService: NSObject {
    var location: CLLocation? = nil
    var heading: CLHeading? = nil
    var authorizationStatus: CLAuthorizationStatus = .notDetermined
    
    /// Set by the AR scan while it runs. Stops iOS from showing its full-screen
    /// figure-8 compass HUD (see `locationManagerShouldDisplayHeadingCalibration`).
    var suppressHeadingCalibrationHUD = false

    var devicePitch: Double = 0
    var deviceRoll: Double = 0

    /// Smoothed compass bearing in degrees (0–360).
    /// Uses exponential moving average with circular interpolation to eliminate jitter.
    private(set) var smoothedHeading: Double = 0
    private var hasInitialHeading = false
    /// Smoothing factor: lower = smoother but laggier. 0.15 is responsive without jitter.
    private let headingSmoothingFactor: Double = 0.15

    private var locationBuffer: [CLLocation] = []
    /// 3 was the original median window; bumped to 10 in Phase 11 so the
    /// 5-point median used by `scanReadyLocation(...)` has enough history
    /// to discard a single drift spike.
    private let locationBufferSize = 10

    var smoothedLocation: CLLocation? {
        guard !locationBuffer.isEmpty else { return location }
        let lats = locationBuffer.map { $0.coordinate.latitude }.sorted()
        let lngs = locationBuffer.map { $0.coordinate.longitude }.sorted()
        let mid = locationBuffer.count / 2
        let medianCoord = CLLocationCoordinate2D(latitude: lats[mid], longitude: lngs[mid])
        // Return the REAL buffered fix nearest the component-wise median — not a
        // synthesized lat/lng pair. Independent-axis medians produce a phantom
        // coordinate that hops a few metres as the buffer evicts (several degrees
        // of bearing at label range → visible-set churn / spurious >8m re-anchor).
        // A single real sample keeps the median's outlier rejection while giving
        // a coherent coord+timestamp+accuracy that only moves on a real fix.
        return locationBuffer.min(by: {
            $0.coordinate.distance(to: medianCoord) < $1.coordinate.distance(to: medianCoord)
        })
    }

    // MARK: - Scan-time freshness gate (Phase 10)

    /// Source of the lat/lng we submit. Telemetry reads this so we can
    /// correlate drift outcomes to the smoothing path that produced them.
    enum GPSSource: String { case live, smoothed, smoothed5p, arkitGeo, stale }

    /// Snapshot of the pose we're about to submit, plus a label explaining
    /// which path produced it. Returned by `scanReadyLocation`.
    struct ScanPose {
        let location: CLLocation
        let source: GPSSource
        let headingAccuracy: Double
        /// Seconds since the underlying CLLocation was emitted.
        let ageSeconds: Double
    }

    /// Boost accuracy specifically for an in-flight scan. Restore via
    /// `restoreScanAccuracy()` once the request is in flight. Idempotent.
    func beginScanAccuracyBoost() {
        guard isUpdating, isHighPower else { return }
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = 1
        locationManager.requestLocation()
    }

    /// Step back from BestForNavigation so background battery doesn't
    /// suffer. Pair with `beginScanAccuracyBoost()`.
    func restoreScanAccuracy() {
        guard isUpdating else { return }
        if isHighPower {
            locationManager.desiredAccuracy = kCLLocationAccuracyBest
            locationManager.distanceFilter = 5
        } else {
            locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            locationManager.distanceFilter = 30
        }
    }

    /// Block up to `maxWait` seconds for a CLLocation whose accuracy is
    /// `<= maxAccuracy` and whose timestamp is within `maxAge` of now.
    /// Returns the best pose we have at the end either way (matcher cone
    /// widens honestly when accuracy is bad — never block the scan).
    func scanReadyLocation(
        maxAccuracy: Double = 20,
        maxAge: TimeInterval = 3,
        maxWait: TimeInterval = 2
    ) async -> ScanPose? {
        beginScanAccuracyBoost()
        defer { restoreScanAccuracy() }

        let deadline = Date().addingTimeInterval(maxWait)
        // Poll at ~10Hz; the location callback updates `self.location` so
        // we don't need a Combine sink for a 2-second wait.
        while Date() < deadline {
            if let cand = bestScanCandidate(maxAccuracy: maxAccuracy, maxAge: maxAge) {
                return cand
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return bestScanCandidate(maxAccuracy: .infinity, maxAge: .infinity)
    }

    /// Pull the best pose out of the buffer regardless of whether it passes
    /// the gate. Caller uses the returned `source`/`ageSeconds` to decide
    /// whether to warn the user.
    private func bestScanCandidate(
        maxAccuracy: Double, maxAge: TimeInterval
    ) -> ScanPose? {
        guard let live = location else { return nil }
        let now = Date()
        let liveAge = now.timeIntervalSince(live.timestamp)
        let liveOk = live.horizontalAccuracy <= maxAccuracy && liveAge <= maxAge

        if liveOk {
            return ScanPose(
                location: live, source: .live,
                headingAccuracy: headingAccuracy, ageSeconds: liveAge
            )
        }

        // Phase 11: walk-points / median smoothing fallback.
        if let smoothed = smoothedLocation {
            let age = now.timeIntervalSince(smoothed.timestamp)
            let drift = smoothed.distance(from: live)
            // If smoothed disagrees with live by >40m, the live point is
            // probably a canyon-bounce — prefer the median.
            let source: GPSSource = drift > 40 ? .smoothed5p : .smoothed
            return ScanPose(
                location: smoothed, source: source,
                headingAccuracy: headingAccuracy, ageSeconds: age
            )
        }

        // No better option than the stale live point.
        return ScanPose(
            location: live, source: .stale,
            headingAccuracy: headingAccuracy, ageSeconds: liveAge
        )
    }

    /// True when the compass is reporting accuracy worse than ~15° or is
    /// invalid (-1). Surface a "calibrate compass" toast when this fires.
    /// We use 15° (tighter than Apple's 20° "reliable" line) because the LIC
    /// courthouse scan reported headingAccuracy=13.2° while the actual error
    /// was ~50° — Apple's value measures uncertainty around the *reported*
    /// heading, not bias, so steel-frame buildings can produce confident
    /// wrong readings just below the 20° line.
    var needsCompassCalibration: Bool {
        let acc = headingAccuracy
        return acc < 0 || acc > 15
    }

    /// True when ARKit has produced a heading that disagrees with the
    /// magnetic compass by more than 30°. This is the strongest available
    /// signal that the compass is unreliable — it survives the headingAccuracy
    /// lie because ARKit uses visual-inertial odometry, independent of the
    /// magnetometer. When true, the silent override has already kicked in;
    /// the UI should still tell the user so they can recalibrate before the
    /// override stops working (e.g. if ARKit loses tracking mid-scan).
    var compassDisagreesWithARKit: Bool {
        arKitHeadingOverride != nil
    }

    private let locationManager = CLLocationManager()
    private let motionManager = CMMotionManager()
    private var isUpdating = false
    private var isHighPower = false
    private var isBackgrounded = false
    /// Browse-mode GPS stopped because the app left the foreground.
    private var pausedForBackground = false
    private var observers: [AnyCancellable] = []

    override init() {
        super.init()
        locationManager.delegate = self
        setupBackgroundObservers()
    }

    private func setupBackgroundObservers() {
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.handleBackgrounding(true) }
            .store(in: &observers)
            
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in self?.handleBackgrounding(false) }
            .store(in: &observers)
    }

    private func handleBackgrounding(_ background: Bool) {
        isBackgrounded = background
        guard isUpdating else { return }

        if background {
            // Browse mode has nothing to feed while backgrounded (the wishlist
            // proximity service runs its own manager), so stop GPS outright.
            // A scan or active walk is high power and keeps running.
            if !isHighPower {
                locationManager.stopUpdatingLocation()
                pausedForBackground = true
            }
            // Pause high-drain sensors in background
            locationManager.stopUpdatingHeading()
            motionManager.stopAccelerometerUpdates()
            // Don't *raise* accuracy going to background — BestForNavigation is
            // the single most drain-heavy GPS mode and there's no map to feed.
            // An active walk keeps Best for the track; browse drops to coarse.
            if !isHighPower {
                locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            }
        } else {
            if pausedForBackground {
                pausedForBackground = false
                locationManager.startUpdatingLocation()
            }
            // Resume sensors at the appropriate power level
            if isHighPower {
                locationManager.desiredAccuracy = kCLLocationAccuracyBest
                locationManager.startUpdatingHeading()
                startAccelerometerIfNeeded()
            } else {
                locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
                startBrowseHeading()
            }
        }
    }

    func requestPermission() {
        locationManager.requestWhenInUseAuthorization()
    }

    /// Escalate to Always so the proximity service can fire background notifications.
    /// Only call after WhenInUse is already granted.
    func requestAlwaysPermission() {
        locationManager.requestAlwaysAuthorization()
    }

    /// Ask for WhenInUse the first time location is genuinely wanted, rather
    /// than on cold launch. Both start methods route through this, so the
    /// dialog lands when the map or the scanner is already on screen and the
    /// reason for it is self-evident. A no-op once the user has answered.
    private func requestPermissionIfNeeded() {
        guard locationManager.authorizationStatus == .notDetermined else { return }
        locationManager.requestWhenInUseAuthorization()
    }

    /// Full-power mode: best-accuracy GPS + compass + accelerometer. Use during scan and active walk.
    func startUpdating() {
        requestPermissionIfNeeded()
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.distanceFilter = 5
        isUpdating = true
        isHighPower = true
        locationManager.startUpdatingLocation()

        guard !isBackgrounded else { return }
        locationManager.headingFilter = 1
        locationManager.startUpdatingHeading()
        startAccelerometerIfNeeded()
    }

    /// Low-power mode: coarse GPS only, no compass, no accelerometer. Use during browse/explore.
    func startLowPowerUpdating() {
        requestPermissionIfNeeded()
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        locationManager.distanceFilter = 30
        isUpdating = true
        isHighPower = false
        locationManager.startUpdatingLocation()
        motionManager.stopAccelerometerUpdates()
        guard !isBackgrounded else { return }
        startBrowseHeading()
    }

    /// The map's location arrow points where you face, so browse keeps the
    /// compass on. Coarse on purpose: a 5° filter wakes it only when you
    /// turn, which costs little next to GPS. Scan mode sets it back to 1°.
    private func startBrowseHeading() {
        locationManager.headingFilter = 5
        locationManager.startUpdatingHeading()
    }

    private func startAccelerometerIfNeeded() {
        guard motionManager.isAccelerometerAvailable, !motionManager.isAccelerometerActive else { return }
        motionManager.accelerometerUpdateInterval = 0.5
        motionManager.startAccelerometerUpdates(to: .main) { [weak self] data, error in
            guard let data = data else { return }
            let x = data.acceleration.x
            let y = data.acceleration.y
            let z = data.acceleration.z
            
            // Pitch = angle of camera optical axis (-z in device coords) above horizontal.
            // Phone upright pointing forward → 0°. Flat screen-up (camera down) → -90°. Screen-down → +90°.
            // Accelerometer reports gravity unit-vector; clamp asin domain to avoid NaN near ±1.
            self?.devicePitch = asin(max(-1.0, min(1.0, z))) * 180 / .pi
            self?.deviceRoll = atan2(x, sqrt(y * y + z * z)) * 180 / .pi
        }
    }

    func stopUpdating() {
        isUpdating = false
        pausedForBackground = false
        locationManager.stopUpdatingLocation()
        locationManager.stopUpdatingHeading()
        motionManager.stopAccelerometerUpdates()
    }

    /// Compass bearing in degrees (0–360) — returns smoothed value
    var compassBearing: Double { smoothedHeading }

    /// CLHeading.headingAccuracy in degrees (-1 if invalid).
    /// Passed to the scan API so the backend can widen the cone appropriately.
    var headingAccuracy: Double { heading?.headingAccuracy ?? -1 }

    /// ARKit-provided heading override, set by the AR overlay per frame when
    /// world tracking is .normal AND it diverges from the compass by >30°.
    /// Apple's `headingAccuracy` measures uncertainty around the *reported*
    /// heading, not bias — in urban Queens (rebar, subway grates) the compass
    /// can be confidently wrong, and ARKit's visual-inertial heading is the
    /// only signal that catches it.
    private(set) var arKitHeadingOverride: Double? = nil

    /// True when ARKit is currently overriding the compass. Source label for
    /// telemetry; doesn't change UI.
    var effectiveHeadingSource: String {
        arKitHeadingOverride != nil ? "arkit_override" : "compass"
    }

    /// The bearing we should actually use for cone retrieval — ARKit's value
    /// when it diverges from compass and is trustworthy, otherwise smoothed
    /// compass. Wired into ScanAPIService as `compass_bearing` so the backend
    /// sees the corrected value transparently.
    var effectiveHeading: Double {
        arKitHeadingOverride ?? smoothedHeading
    }

    /// Called by the AR overlay on every frame where it has trustworthy AR
    /// heading. Sets or clears the override based on circular delta vs compass.
    /// Threshold 30° is a deliberate trade-off: low enough to catch the LIC
    /// 50°-off case, high enough not to flicker on normal 10-15° magnetic jitter.
    private var lastHeadingLogTime: Date = .distantPast

    func updateARKitHeading(_ arHeading: Double?) {
        guard let arHeading else {
            if arKitHeadingOverride != nil {
                print("[heading] arkit lost — clearing override (compass=\(String(format: "%.1f", smoothedHeading))°)")
            }
            arKitHeadingOverride = nil
            return
        }
        let compass = smoothedHeading
        var delta = abs(arHeading - compass)
        if delta > 180 { delta = 360 - delta }
        let shouldOverride = delta > 30
        let wasOverriding = arKitHeadingOverride != nil

        // Log on every state transition, plus throttled steady-state pulse so
        // we can see what was sent at scan time. Throttle to 1 Hz.
        let now = Date()
        if shouldOverride != wasOverriding || now.timeIntervalSince(lastHeadingLogTime) >= 1.0 {
            print(String(
                format: "[heading] compass=%.1f° arkit=%.1f° delta=%.1f° override=%@",
                compass, arHeading, delta, shouldOverride ? "on" : "off"
            ))
            lastHeadingLogTime = now
        }

        arKitHeadingOverride = shouldOverride ? arHeading : nil
    }

    /// Apply exponential moving average with angular interpolation
    private func updateSmoothedHeading(raw: Double) {
        guard hasInitialHeading else {
            smoothedHeading = raw
            hasInitialHeading = true
            return
        }
        // Shortest angular difference (-180…180)
        var delta = raw - smoothedHeading
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        // EMA step
        var result = smoothedHeading + headingSmoothingFactor * delta
        // Normalize to 0…360
        if result < 0 { result += 360 }
        if result >= 360 { result -= 360 }
        smoothedHeading = result
    }
}

extension LocationService: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        location = latest
        locationBuffer.append(latest)
        if locationBuffer.count > locationBufferSize { locationBuffer.removeFirst() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        heading = newHeading
        let raw = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        updateSmoothedHeading(raw: raw)
    }

    func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        authorizationStatus = status
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            startLowPowerUpdating()
        }
        // Let the proximity service react to auth changes (e.g. user upgrades to Always).
        WishlistProximityService.shared.handleAuthorizationChange(status)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("[LocationService] Error: \(error.localizedDescription)")
    }

    /// Let iOS display its built-in compass calibration HUD when our
    /// heading accuracy is bad. Apple's HUD shows the spinning figure-8
    /// instruction and actually triggers magnetometer recalibration —
    /// strictly better than a text banner.
    ///
    /// Not while scanning: the AR scan places pins with Apple's VPS, which
    /// doesn't use the compass. The HUD covered the camera and told people to
    /// wave the phone around, when VPS needs them to hold it up at buildings.
    func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool {
        needsCompassCalibration && !suppressHeadingCalibrationHUD
    }
}

// MARK: - Geo Math Helpers

extension CLLocationCoordinate2D {
    func bearing(to other: CLLocationCoordinate2D) -> Double {
        let lat1 = latitude * .pi / 180
        let lat2 = other.latitude * .pi / 180
        let dLng = (other.longitude - longitude) * .pi / 180
        let y = sin(dLng) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLng)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    func distance(to other: CLLocationCoordinate2D) -> Double {
        let R = 6_371_000.0
        let lat1 = latitude * .pi / 180
        let lat2 = other.latitude * .pi / 180
        let dLat = (other.latitude - latitude) * .pi / 180
        let dLon = (other.longitude - longitude) * .pi / 180
        let sinDLat = sin(dLat / 2)
        let sinDLon = sin(dLon / 2)
        let x = sinDLat * sinDLat + cos(lat1) * cos(lat2) * sinDLon * sinDLon
        return R * 2 * atan2(sqrt(x), sqrt(1 - x))
    }
}

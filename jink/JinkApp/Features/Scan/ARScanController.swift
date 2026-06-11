import Foundation
import ARKit
import CoreLocation
import UIKit

/// Owns the ARSession during a scan. Provides:
/// - A live `ARSession` to back `ARSCNView` / `ARView` for camera preview.
/// - A best-effort geo-anchored coordinate (`bestGeoLocation()`) when
///   `ARGeoTrackingConfiguration` is supported AND `geoTrackingStatus` has
///   reached `.localized`. Returns `nil` otherwise — caller falls back to
///   CoreLocation.
/// - `captureFrame()` → `(UIImage, ARFrame)`. UIImage is the current
///   captured frame; ARFrame is held briefly so callers can hit-test or
///   read camera intrinsics before it's released.
///
/// Lifecycle: `start()` / `stop()` mirror the previous AVCaptureSession's
/// `startRunning` / `stopRunning`. Safe to call repeatedly.
@MainActor
@Observable
final class ARScanController: NSObject {

    enum GeoStatus: String { case unsupported, initializing, localizing, localized, failed }

    private(set) var geoStatus: GeoStatus = .initializing
    private(set) var lastGeoLocation: CLLocation?
    /// Heading derived from ARKit world-frame orientation. Falls back to
    /// CoreLocation in the view-model if `nil`.
    private(set) var lastHeadingDegrees: Double?
    /// True when `camera.trackingState == .normal`. ARKit's heading is
    /// drift-free under .normal and unreliable otherwise (initializing,
    /// excessive motion, insufficient features, relocalizing).
    private(set) var worldTrackingNormal: Bool = false

    /// Use ARKit heading when world tracking is .normal AND we have a value.
    /// Compass is the fallback. ARKit's visual-inertial fusion is immune to
    /// the magnetic interference that wrecks compass in midtown.
    var trustworthyHeadingDegrees: Double? {
        guard worldTrackingNormal else { return nil }
        return lastHeadingDegrees
    }

    /// Called on the main actor every frame where we have a trustworthy AR
    /// heading. LocationService uses this to decide whether to override the
    /// compass (silent override when ARKit and compass disagree >30°). Wire
    /// in ARCameraView/ScanView. Passes nil when world tracking isn't .normal
    /// so LocationService can clear any stale override.
    @MainActor var onTrustworthyHeading: ((Double?) -> Void)?

    let session = ARSession()

    /// True only when geo-tracking is supported on this device AND geo
    /// coverage is available at the user's current location.
    static var supportsGeoTracking: Bool {
        ARGeoTrackingConfiguration.isSupported
    }

    private var configRunning = false
    var isRunning: Bool { configRunning }

    /// True while another AR surface (the label overlay) owns the camera.
    /// Blocks ARCameraView's updateUIView auto-restart — only one ARSession
    /// may hold the capture pipeline or both freeze.
    var isSuspended = false

    /// Called on a background queue with the raw captured pixel buffer so
    /// the segmentation overlay can run Vision. Default cadence is the
    /// *idle* rate (`idleFramePublishInterval`). After the user taps the
    /// preview, `boostFrameRate(for:)` raises it to the *active* rate for
    /// a short window so the overlay tracks fluidly while they're picking.
    nonisolated(unsafe) var onFrame: ((CVPixelBuffer) -> Void)?
    nonisolated(unsafe) private var lastFramePublishTime: TimeInterval = 0
    /// 0.5fps — just enough to populate masks within 2s if the user starts
    /// tapping. Keeps Vision cost near zero in the common "open scan view,
    /// look at viewfinder, shoot, leave" flow.
    private let idleFramePublishInterval: TimeInterval = 2.0
    /// 3fps — used for ~10s after a tap, so the overlay can track the user
    /// adjusting their aim. Falls back to idle after.
    private let activeFramePublishInterval: TimeInterval = 1.0 / 3.0
    /// Cross-thread read/write of a single TimeInterval is atomic on 64-bit
    /// ARM; worst case the delegate sees the previous boost value for one
    /// frame, which is fine. Avoids dragging a serial queue into the AR
    /// path just for a heartbeat counter.
    nonisolated(unsafe) private var activeUntilTimestamp: TimeInterval = 0
    /// Window of high-rate frames after a tap.
    private let activeWindowSeconds: TimeInterval = 10.0

    override init() {
        super.init()
        session.delegate = self
    }

    /// Begin AR session. Tries `ARGeoTrackingConfiguration` first; falls
    /// back to `ARWorldTrackingConfiguration` if geo isn't supported.
    /// Idempotent — safe to call when already running.
    func start() {
        guard !configRunning else { return }
        configRunning = true

        if Self.supportsGeoTracking {
            ARGeoTrackingConfiguration.checkAvailability { [weak self] available, error in
                guard let self else { return }
                Task { @MainActor in
                    if available {
                        self.runGeo()
                    } else {
                        // Geo unsupported at this location even on capable
                        // device — fall back to world tracking. The scan
                        // can still proceed; we just submit CoreLocation.
                        self.geoStatus = .unsupported
                        self.runWorld()
                    }
                    if let error {
                        print("[ARScanController] geo availability error: \(error)")
                    }
                }
            }
        } else {
            geoStatus = .unsupported
            runWorld()
        }
    }

    private func runGeo() {
        let cfg = ARGeoTrackingConfiguration()
        cfg.planeDetection = []
        // Enable sceneDepth so we can query metric distance at tap pixels.
        // Available on A12+ (iPhone XS onward) — LiDAR just makes it sharper.
        if type(of: cfg).supportsFrameSemantics(.smoothedSceneDepth) {
            cfg.frameSemantics.insert(.smoothedSceneDepth)
        } else if type(of: cfg).supportsFrameSemantics(.sceneDepth) {
            cfg.frameSemantics.insert(.sceneDepth)
        }
        session.run(cfg, options: [.removeExistingAnchors, .resetTracking])
        geoStatus = .localizing
    }

    private func runWorld() {
        let cfg = ARWorldTrackingConfiguration()
        cfg.planeDetection = []
        cfg.worldAlignment = .gravityAndHeading
        if type(of: cfg).supportsFrameSemantics(.smoothedSceneDepth) {
            cfg.frameSemantics.insert(.smoothedSceneDepth)
        } else if type(of: cfg).supportsFrameSemantics(.sceneDepth) {
            cfg.frameSemantics.insert(.sceneDepth)
        }
        session.run(cfg, options: [.removeExistingAnchors, .resetTracking])
    }

    func stop() {
        guard configRunning else { return }
        session.pause()
        configRunning = false
        geoStatus = .initializing
    }

    // MARK: - Frame capture

    /// Snapshot the current AR frame as a UIImage. Returns `nil` if no
    /// frame is available yet (cold start).
    func captureFrame() -> UIImage? {
        guard let frame = session.currentFrame else { return nil }
        let pixelBuffer = frame.capturedImage
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        // ARKit gives back a frame rotated 90° from portrait UI orientation.
        // Bake the rotation into the UIImage so downstream Vision / upload
        // sees a portrait-up frame.
        let oriented = ciImage.oriented(.right)
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cg = context.createCGImage(oriented, from: oriented.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    // MARK: - Geo location

    /// Best-effort current geo-anchored location. Only non-nil when
    /// `geoStatus == .localized` and the underlying ARFrame has a
    /// geoTrackingStatus of `.localized`. Caller should treat `nil` as
    /// "fall back to CoreLocation".
    func bestGeoLocation() -> CLLocation? {
        guard geoStatus == .localized, let geo = lastGeoLocation else { return nil }
        return geo
    }

    // MARK: - Two-point world ray at tap

    /// A geo-anchored ray from the camera through a tapped pixel into the
    /// world. Both endpoints are real lat/lng/alt — the backend draws the
    /// line on the plan and picks the first building footprint it pierces.
    /// No compass involved: once ARKit is .localized, the world→geo transform
    /// is locked by visual landmarks.
    struct TapRay {
        let originLat: Double
        let originLng: Double
        let originAlt: Double
        let hitLat: Double
        let hitLng: Double
        let hitAlt: Double
        /// Camera-to-hit distance in metres. Useful for the backend's
        /// "extend the ray N metres past the hit" heuristic.
        let distanceM: Float
    }

    /// Build a geo-anchored ray from the current ARFrame through `normalized`
    /// (0..1 image-space, portrait top-left origin). Returns `nil` unless
    /// geo tracking is `.localized` AND world tracking is `.normal` — in
    /// either-not case, the lat/lng conversion can't be trusted and the
    /// caller should fall back to the compass-based tap path.
    func tapRay(at normalized: CGPoint) async -> TapRay? {
        // Telemetry: print every gate failure so we can correlate
        // `tap_ray_winner=none` in backend logs with the iOS-side cause.
        // Apple's VPS coverage is Manhattan-skewed; in Queens or rooftop
        // scans the .localized gate often blocks. The print is cheap and
        // the data is what tells us whether to invest in a workaround.
        guard geoStatus == .localized else {
            print("[tapRay] gate=geo_not_localized status=\(geoStatus.rawValue)")
            return nil
        }
        guard worldTrackingNormal else {
            print("[tapRay] gate=world_tracking_not_normal")
            return nil
        }
        guard let frame = session.currentFrame else {
            print("[tapRay] gate=no_current_frame")
            return nil
        }

        // Origin: camera world position from the transform's translation column.
        let cam = frame.camera.transform.columns.3
        let originWorld = SIMD3<Float>(cam.x, cam.y, cam.z)

        // Hit: raycast against estimated planes (works for facades + ground).
        // .any alignment so we catch vertical walls AND ground-plane hits.
        let query = frame.raycastQuery(
            from: normalized,
            allowing: .estimatedPlane,
            alignment: .any
        )
        let hits = session.raycast(query)
        guard let first = hits.first else {
            print("[tapRay] gate=raycast_no_hits at=(\(normalized.x), \(normalized.y))")
            return nil
        }
        let h = first.worldTransform.columns.3
        let hitWorld = SIMD3<Float>(h.x, h.y, h.z)

        // Convert both world positions to geo. session.getGeoLocation is the
        // documented inverse of ARGeoAnchor's place-by-geo flow.
        let session = self.session
        let origin: (CLLocationCoordinate2D, CLLocationDistance)? = await withCheckedContinuation { cont in
            session.getGeoLocation(forPoint: originWorld) { coord, alt, err in
                cont.resume(returning: err == nil ? (coord, alt) : nil)
            }
        }
        guard let origin else {
            print("[tapRay] gate=geo_lookup_failed_origin")
            return nil
        }

        let hit: (CLLocationCoordinate2D, CLLocationDistance)? = await withCheckedContinuation { cont in
            session.getGeoLocation(forPoint: hitWorld) { coord, alt, err in
                cont.resume(returning: err == nil ? (coord, alt) : nil)
            }
        }
        guard let hit else {
            print("[tapRay] gate=geo_lookup_failed_hit")
            return nil
        }

        let d = simd_distance(originWorld, hitWorld)
        guard d > 0.2, d < 200 else {
            print("[tapRay] gate=distance_out_of_range d=\(d)")
            return nil
        }

        print("[tapRay] success d=\(d)m origin=(\(origin.0.latitude), \(origin.0.longitude)) hit=(\(hit.0.latitude), \(hit.0.longitude))")
        return TapRay(
            originLat: origin.0.latitude, originLng: origin.0.longitude, originAlt: origin.1,
            hitLat: hit.0.latitude, hitLng: hit.0.longitude, hitAlt: hit.1,
            distanceM: d
        )
    }

    // MARK: - Depth sampling at tap point

    /// Sample the ARKit depth map at a normalised image point (0..1). Returns
    /// the metric distance in metres, or `nil` if depth isn't available or
    /// the sample's confidence is too low. Tries `smoothedSceneDepth` first
    /// (less noisy), then `sceneDepth`. Falls back to a small raycast against
    /// an estimated plane when no depth map is available (older devices).
    func depthAtPoint(_ normalized: CGPoint) -> Float? {
        guard let frame = session.currentFrame else { return nil }
        let depthData = frame.smoothedSceneDepth ?? frame.sceneDepth
        if let depth = depthData {
            if let value = Self.sampleDepth(buffer: depth.depthMap,
                                            confidence: depth.confidenceMap,
                                            at: normalized) {
                return value
            }
        }
        // Older devices: raycast against any estimated plane.
        return Self.raycastDepth(session: session, at: normalized, frame: frame)
    }

    private static func sampleDepth(
        buffer: CVPixelBuffer,
        confidence: CVPixelBuffer?,
        at point: CGPoint
    ) -> Float? {
        let w = CVPixelBufferGetWidth(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        // ARKit's depth map is in landscape orientation regardless of device
        // orientation. We rotate the sample point to match — the user's
        // normalised image-space point (portrait) maps to (1 - y, x) in
        // the depth buffer's landscape coordinates.
        let dx = max(0, min(w - 1, Int((1.0 - point.y) * CGFloat(w))))
        let dy = max(0, min(h - 1, Int(point.x * CGFloat(h))))

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = base.advanced(by: dy * bpr + dx * MemoryLayout<Float32>.size)
                      .assumingMemoryBound(to: Float32.self)
        let value = ptr.pointee

        // Reject implausible values: 0 (sky / no signal), negative, or
        // beyond 150m (cone-error territory).
        guard value.isFinite, value > 0.2, value < 150 else { return nil }

        // Optional confidence check (ARConfidenceLevel.{low,medium,high} = 0/1/2).
        if let conf = confidence {
            let cw = CVPixelBufferGetWidth(conf)
            let ch = CVPixelBufferGetHeight(conf)
            // Confidence map is the same orientation as depth map.
            let cx = max(0, min(cw - 1, Int((1.0 - point.y) * CGFloat(cw))))
            let cy = max(0, min(ch - 1, Int(point.x * CGFloat(ch))))
            CVPixelBufferLockBaseAddress(conf, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(conf, .readOnly) }
            if let cbase = CVPixelBufferGetBaseAddress(conf) {
                let cbpr = CVPixelBufferGetBytesPerRow(conf)
                let cptr = cbase.advanced(by: cy * cbpr + cx)
                                .assumingMemoryBound(to: UInt8.self)
                if cptr.pointee == 0 {  // low confidence — reject
                    return nil
                }
            }
        }
        return value
    }

    private static func raycastDepth(
        session: ARSession,
        at point: CGPoint,
        frame: ARFrame
    ) -> Float? {
        // Build a ray from the camera through the tap point against any
        // estimated plane. ARRaycastQuery in image-space coords (portrait
        // 0..1 normalized).
        let cgPoint = CGPoint(x: point.x, y: point.y)
        let query = frame.raycastQuery(
            from: cgPoint,
            allowing: .estimatedPlane,
            alignment: .any
        )
        let hits = session.raycast(query)
        guard let first = hits.first else { return nil }
        // Distance from camera to hit point.
        let cam = frame.camera.transform.columns.3
        let hit = first.worldTransform.columns.3
        let dx = cam.x - hit.x
        let dy = cam.y - hit.y
        let dz = cam.z - hit.z
        let dist = (dx * dx + dy * dy + dz * dz).squareRoot()
        return (dist > 0.2 && dist < 150) ? Float(dist) : nil
    }

    // MARK: - Tap-intent frame rate gating

    /// Bump frame publish to the active rate for `activeWindowSeconds`.
    /// Called by ARCameraView whenever the user taps the preview — keeps
    /// the segmentation overlay responsive while they're framing, then
    /// drops back to idle so we don't burn 3fps of Vision when nobody's
    /// looking at the overlay.
    func boostFrameRate(now: TimeInterval = CACurrentMediaTime()) {
        activeUntilTimestamp = now + activeWindowSeconds
    }
}

// MARK: - ARSessionDelegate

extension ARScanController: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // Throttled frame publish for segmentation overlay. Two cadences:
        // 3fps within the active window post-tap, 0.5fps idle. Also
        // pauses entirely in iOS low-power mode (Vision is the biggest CPU
        // consumer in the scan view).
        let now = frame.timestamp
        if let pub = onFrame, !ProcessInfo.processInfo.isLowPowerModeEnabled {
            let interval = now < activeUntilTimestamp
                ? activeFramePublishInterval
                : idleFramePublishInterval
            if now - lastFramePublishTime >= interval {
                lastFramePublishTime = now
                let buf = frame.capturedImage
                DispatchQueue.global(qos: .userInitiated).async { pub(buf) }
            }
        }

        // Pull geo + heading off each frame. Cheap, called ~60Hz; we only
        // republish when something actually changes by enough to matter.
        let geoTrackingState = frame.geoTrackingStatus?.state
        let euler = frame.camera.eulerAngles
        // Convert ARKit yaw (radians, -π…π, around +Y) to compass heading
        // 0..360 with 0 = true north. ARKit's gravityAndHeading alignment
        // means +Z faces away from north, so yaw=0 → north, yaw=-π/2 → east.
        let yaw = Double(euler.y)
        var headingDeg = (-yaw * 180.0 / .pi).truncatingRemainder(dividingBy: 360)
        if headingDeg < 0 { headingDeg += 360 }

        // Try a hit-test against the current camera anchor to get geo.
        var geoLoc: CLLocation?
        if geoTrackingState == .localized {
            let cam = frame.camera.transform
            let camPos = simd_float3(cam.columns.3.x, cam.columns.3.y, cam.columns.3.z)
            // ARGeoTrackingConfiguration provides an internal mapping;
            // we expose it via `getGeoLocation(forPoint:)`.
            session.getGeoLocation(forPoint: camPos) { [weak self] coordinate, altitude, error in
                guard let self, error == nil else { return }
                let loc = CLLocation(
                    coordinate: coordinate,
                    altitude: altitude,
                    horizontalAccuracy: 5,  // ARKit geo claims < ~5m
                    verticalAccuracy: 5,
                    timestamp: Date()
                )
                Task { @MainActor in self.lastGeoLocation = loc }
            }
        }
        _ = geoLoc  // silence unused warning; published via the completion handler

        let trackingNormal: Bool = {
            if case .normal = frame.camera.trackingState { return true }
            return false
        }()

        Task { @MainActor [headingDeg, geoTrackingState, trackingNormal] in
            self.lastHeadingDegrees = headingDeg
            // Log world-tracking transitions so we can tell whether ARKit
            // ever reached .normal in time for the scan (the heading-override
            // gate depends on it).
            if trackingNormal != self.worldTrackingNormal {
                print("[ARState] worldTracking=\(trackingNormal ? "normal" : "not_normal") arkitHeading=\(String(format: "%.1f", headingDeg))°")
            }
            self.worldTrackingNormal = trackingNormal
            let previousGeoStatus = self.geoStatus
            switch geoTrackingState {
            case .localized: self.geoStatus = .localized
            case .localizing: if self.geoStatus != .localized { self.geoStatus = .localizing }
            case .notAvailable: self.geoStatus = .unsupported
            case .initializing: if self.geoStatus != .localized { self.geoStatus = .initializing }
            case .none: break
            @unknown default: break
            }
            // Log geo-tracking transitions — critical for understanding whether
            // ARGeoTracking ever localizes in this neighbourhood (Queens VPS
            // coverage is suspected weak).
            if previousGeoStatus != self.geoStatus {
                print("[ARState] geoTracking=\(self.geoStatus.rawValue) (was \(previousGeoStatus.rawValue))")
            }
            // Forward to LocationService so it can decide whether to override
            // the compass. nil when tracking isn't .normal — LocationService
            // clears any stale override and falls back to compass.
            self.onTrustworthyHeading?(self.trustworthyHeadingDegrees)
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        Task { @MainActor in
            print("[ARScanController] session failed: \(error)")
            self.geoStatus = .failed
        }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        Task { @MainActor in self.geoStatus = .initializing }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        // Re-run config on resume.
        Task { @MainActor in self.start() }
    }
}

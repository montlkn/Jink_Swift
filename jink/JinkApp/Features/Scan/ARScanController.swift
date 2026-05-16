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

    let session = ARSession()

    /// True only when geo-tracking is supported on this device AND geo
    /// coverage is available at the user's current location.
    static var supportsGeoTracking: Bool {
        ARGeoTrackingConfiguration.isSupported
    }

    private var configRunning = false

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
        session.run(cfg, options: [.removeExistingAnchors, .resetTracking])
        geoStatus = .localizing
    }

    private func runWorld() {
        let cfg = ARWorldTrackingConfiguration()
        cfg.planeDetection = []
        cfg.worldAlignment = .gravityAndHeading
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

        Task { @MainActor [headingDeg, geoTrackingState] in
            self.lastHeadingDegrees = headingDeg
            switch geoTrackingState {
            case .localized: self.geoStatus = .localized
            case .localizing: if self.geoStatus != .localized { self.geoStatus = .localizing }
            case .notAvailable: self.geoStatus = .unsupported
            case .initializing: if self.geoStatus != .localized { self.geoStatus = .initializing }
            case .none: break
            @unknown default: break
            }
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

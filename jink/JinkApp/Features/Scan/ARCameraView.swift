import SwiftUI
import ARKit

/// SwiftUI wrapper for an `ARSCNView` driven by `ARScanController`.
/// Replaces the legacy `CameraPreviewView` (AVCaptureSession) when ARKit
/// is available on the device. Falls back to AVFoundation when
/// `ARWorldTrackingConfiguration.isSupported == false`.
///
/// Capture works via the same `Notification.Name.capturePhoto` that the
/// AVFoundation view uses, so `ScanView` doesn't care which backend is
/// active.
struct ARCameraView: UIViewRepresentable {
    let controller: ARScanController
    /// Called with the captured `UIImage` when the user taps shutter.
    var onCapture: (UIImage) -> Void
    /// Receives normalised tap point. When the segmentation overlay is live,
    /// the tap hits an instance region and also populates onTapMask. When the
    /// overlay hasn't detected anything, it falls back to a bare point.
    var onTap: ((CGPoint) -> Void)? = nil
    /// Receives the pre-computed ScanTapMask for the tapped instance.
    /// ScanViewModel reads this instead of running Vision again at shutter time.
    var onTapMask: ((CGPoint, ScanTapMask) -> Void)? = nil
    /// Receives the ARKit-derived metric depth at the tap pixel (metres).
    /// nil when no depth is available (older device + no plane to raycast).
    /// ScanViewModel forwards this as `tap_depth_m` so the backend can
    /// project the tap to the right distance regardless of what's underfoot.
    var onTapDepth: ((Float?) -> Void)? = nil

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = controller.session
        view.automaticallyUpdatesLighting = true
        view.scene = SCNScene()
        view.backgroundColor = .black

        // Segmentation overlay — sits above the AR scene.
        let overlay = ScanSegmentationOverlay(frame: view.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let coordinator = context.coordinator
        overlay.onInstanceTapped = { [weak controller, weak overlay] pt, mask in
            // Tap intent → boost frame rate to 3fps for ~10s so the overlay
            // tracks fluidly while the user adjusts framing. Drops to idle
            // (0.5fps) afterwards to save battery.
            controller?.boostFrameRate()
            // Immediately re-process the current frame so the contour outline
            // updates at tap time rather than waiting for the next idle tick.
            if let buf = controller?.session.currentFrame?.capturedImage {
                overlay?.process(pixelBuffer: buf)
            }
            coordinator.onTap?(pt)
            coordinator.onTapMask?(pt, mask)
            // Sample ARKit depth at the tap pixel. Real-world distance lets
            // the backend project the tap correctly regardless of the
            // building's distance from camera — no flat-ground assumption.
            let depth = controller?.depthAtPoint(pt)
            coordinator.onTapDepth?(depth)
        }
        view.addSubview(overlay)
        // Disable ARSCNView's built-in gesture recognizers so they don't
        // consume taps before the segmentation overlay's recognizer fires.
        view.gestureRecognizers?.forEach { $0.isEnabled = false }
        coordinator.segOverlay = overlay
        coordinator.onTap = onTap
        coordinator.onTapMask = onTapMask
        coordinator.onTapDepth = onTapDepth

        // Feed frames to overlay.
        controller.onFrame = { [weak overlay] buf in overlay?.process(pixelBuffer: buf) }

        // Capture notification — dispatch to main for the actor-isolated call.
        coordinator.captureObserver = NotificationCenter.default
            .addObserver(forName: .capturePhoto, object: nil, queue: .main) { [weak controller] _ in
                Task { @MainActor in
                    guard let img = controller?.captureFrame() else { return }
                    onCapture(img)
                }
            }

        controller.start()
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onTapMask = onTapMask
        context.coordinator.onTapDepth = onTapDepth
        // Restart if the session was paused (e.g. tab switch → onDisappear called stop()).
        // makeUIView is not called again on re-entry, so this is the only restart path.
        // Never restart while suspended — the AR overlay owns the camera then,
        // and two live ARSessions deadlock the capture pipeline.
        if !controller.isRunning && !controller.isSuspended {
            controller.start()
        }
    }

    static func dismantleUIView(_ uiView: ARSCNView, coordinator: Coordinator) {
        if let obs = coordinator.captureObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        var captureObserver: Any?
        var onTap: ((CGPoint) -> Void)?
        var onTapMask: ((CGPoint, ScanTapMask) -> Void)?
        var onTapDepth: ((Float?) -> Void)?
        weak var segOverlay: ScanSegmentationOverlay?
    }
}

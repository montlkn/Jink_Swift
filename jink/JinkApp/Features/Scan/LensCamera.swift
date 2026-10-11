import AVFoundation
import SwiftUI
import UIKit

/// Which lens the scan screen is using.
///
/// ARKit only tracks on the main (1x) camera, so AR pins exist at 1x alone.
/// 0.5x is a plain wide camera that keeps the GPS + heading building cards
/// (they never needed AR), handy on a narrow street. Anything above 1x is a
/// post camera: no pins, no cards, just a shutter, so zooming never turns
/// the screen into a mess of labels pointing at the wrong thing.
enum ScanLens: Equatable {
    case ultraWide
    case ar
    case zoom(Double)

    var usesAR: Bool { self == .ar }
    var isPostMode: Bool { if case .zoom = self { return true } else { return false } }

    /// What the iPhone camera app would print: "0.5", "1×", "2×".
    var label: String {
        switch self {
        case .ultraWide: return "0.5"
        case .ar: return "1×"
        case .zoom(let z):
            let rounded = (z * 10).rounded() / 10
            return rounded == rounded.rounded() ? "\(Int(rounded))×" : "\(rounded)×"
        }
    }
}

/// A plain AVFoundation camera for the non-AR lenses. Uses the phone's
/// virtual multi-camera device, so zoom moves between ultra wide, wide and
/// telephoto the same way the Camera app does.
@MainActor
@Observable
final class LensCamera {
    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var configured = false
    private var photoDelegate: PhotoDelegate?

    /// Display zoom where 1.0 is the main camera (so 0.5 is ultra wide).
    private(set) var hasUltraWide = false
    /// Display factors the phone has real lenses at, e.g. [0.5, 1, 2, 5].
    private(set) var lensStops: [Double] = [1]
    /// Highest display zoom we offer.
    private(set) var maxDisplayZoom: Double = 1

    /// videoZoomFactor that shows as "1x" on this device (2.0 on a
    /// device whose base camera is the ultra wide, else 1.0).
    private var baseFactor: CGFloat = 1

    /// Finds the camera and lens stops without starting it, so the picker
    /// can show the right lenses before the first switch.
    func configure() {
        guard !configured else { return }
        configured = true
        let types: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera,
                                                   .builtInDualCamera, .builtInWideAngleCamera]
        guard let device = AVCaptureDevice.DiscoverySession(
            deviceTypes: types, mediaType: .video, position: .back
        ).devices.first,
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        self.device = device

        session.beginConfiguration()
        session.sessionPreset = .photo
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        session.commitConfiguration()

        let constituents = device.constituentDevices.map(\.deviceType)
        hasUltraWide = constituents.contains(.builtInUltraWideCamera)
        let switches = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        baseFactor = hasUltraWide ? (switches.first ?? 2) : 1
        // Lens stops in display terms: 0.5 (if any), 1, then each telephoto.
        var stops: [Double] = hasUltraWide ? [0.5, 1] : [1]
        for f in switches.dropFirst(hasUltraWide ? 1 : 0) { stops.append(Double(f / baseFactor)) }
        // Phones without a telephoto still get a 2× digital step for posts.
        if stops.count == (hasUltraWide ? 2 : 1) { stops.append(2) }
        lensStops = stops
        // Past 3× the lens's own reach the picture falls apart; cap there.
        let deviceMax = Double(min(device.activeFormat.videoMaxZoomFactor, 30) / baseFactor)
        maxDisplayZoom = min(deviceMax, (stops.last ?? 2) * 3)
    }

    func start(displayZoom: Double) {
        configure()
        setZoom(displayZoom)
        guard !session.isRunning else { return }
        let session = session
        Task.detached { session.startRunning() }
    }

    func stop() {
        guard session.isRunning else { return }
        let session = session
        Task.detached { session.stopRunning() }
    }

    func setZoom(_ displayZoom: Double) {
        guard let device else { return }
        let minDisplay = hasUltraWide ? 0.5 : 1
        let clamped = min(max(displayZoom, minDisplay), maxDisplayZoom)
        let factor = max(device.minAvailableVideoZoomFactor,
                         min(CGFloat(clamped) * baseFactor, device.maxAvailableVideoZoomFactor))
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = factor
            device.unlockForConfiguration()
        } catch {}
    }

    /// One still, oriented for display.
    func capturePhoto() async -> UIImage? {
        guard session.isRunning else { return nil }
        return await withCheckedContinuation { cont in
            let delegate = PhotoDelegate { image in
                cont.resume(returning: image)
            }
            photoDelegate = delegate
            photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: delegate)
        }
    }

    // The project defaults to MainActor isolation; AVFoundation calls this
    // delegate on its own queue, so it opts out.
    private nonisolated final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate {
        let done: @Sendable (UIImage?) -> Void
        init(done: @escaping @Sendable (UIImage?) -> Void) { self.done = done }
        func photoOutput(_ output: AVCapturePhotoOutput,
                         didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
            done(photo.fileDataRepresentation().flatMap(UIImage.init(data:)))
        }
    }
}

/// Live preview for `LensCamera`.
struct LensCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}

/// The lens row: 0.5 · 1× · 2× ..., like the Camera app. 1× is AR.
struct LensPicker: View {
    let stops: [Double]
    let current: ScanLens
    let onPick: (ScanLens) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(stops, id: \.self) { stop in
                let lens = Self.lens(for: stop)
                let isOn = Self.matches(current, stop: stop, stops: stops)
                Button { onPick(lens) } label: {
                    Text(isOn ? current.label : lens.label)
                        .font(.appMonospacedCaption(size: isOn ? 12 : 11, weight: .bold))
                        .foregroundStyle(isOn ? AppColors.accent : .white)
                        .frame(width: isOn ? 40 : 32, height: isOn ? 40 : 32)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(stop == 1 ? "1x, AR scan" : "\(lens.label) lens")
            }
        }
        .padding(4)
        .background(.black.opacity(0.25), in: Capsule())
        .animation(.easeOut(duration: 0.15), value: current)
    }

    static func lens(for stop: Double) -> ScanLens {
        if stop < 1 { return .ultraWide }
        if stop == 1 { return .ar }
        return .zoom(stop)
    }

    /// The highlighted stop is the highest one at or below the live zoom.
    static func matches(_ lens: ScanLens, stop: Double, stops: [Double]) -> Bool {
        switch lens {
        case .ultraWide: return stop < 1
        case .ar: return stop == 1
        case .zoom(let z):
            let zoomStops = stops.filter { $0 > 1 }
            let active = zoomStops.last(where: { $0 <= z + 0.01 }) ?? zoomStops.first
            return stop == active
        }
    }
}

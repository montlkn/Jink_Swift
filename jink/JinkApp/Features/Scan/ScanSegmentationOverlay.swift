import UIKit
import Vision
import CoreImage
import QuartzCore

/// Transparent UIView that sits above the AR camera preview.
/// Receives pixel buffers from ARScanController (~3fps), runs
/// VNGenerateForegroundInstanceMaskRequest, draws each instance as a
/// coloured stroke contour, and supports tap-to-select.
///
/// On tap, the selected instance's mask is captured immediately as a
/// ScanTapMask, so the scan submit path can use it without another
/// Vision call at shutter time.
final class ScanSegmentationOverlay: UIView {

    // Called when the user taps an instance. Provides the normalised tap
    // point and the pre-computed mask for that instance.
    var onInstanceTapped: ((CGPoint, ScanTapMask) -> Void)?

    // MARK: - Private state

    private var instanceLayers: [CAShapeLayer] = []
    private var currentInstanceMasks: [IndexSet.Element: ScanTapMask] = [:]
    private var currentObservation: VNInstanceMaskObservation?
    private var lastRequestHandler: VNImageRequestHandler?
    // Gate: don't start another Vision pass until the previous finishes.
    // Accessed only on `visionQueue` (serial) to avoid the race the previous
    // `visionInFlight` Bool had on the AR delegate thread.
    private let visionQueue = DispatchQueue(label: "jink.scan.segmentation", qos: .userInitiated)
    private var visionInFlight = false  // protected by visionQueue

    private let instanceColors: [UIColor] = [
        UIColor(red: 0.2, green: 0.6, blue: 1.0, alpha: 0.7),
        UIColor(red: 1.0, green: 0.6, blue: 0.1, alpha: 0.7),
        UIColor(red: 0.2, green: 0.9, blue: 0.5, alpha: 0.7),
        UIColor(red: 1.0, green: 0.3, blue: 0.5, alpha: 0.7),
    ]

    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Public API

    /// Feed a new pixel buffer (called from background queue by ARScanController).
    /// Serializes through `visionQueue` so the in-flight gate is race-free.
    /// Skips when iOS reports low-power mode — Vision at 3fps is the biggest
    /// CPU consumer in the scan view, and low-power users care about minutes
    /// of camera time more than they care about the segmentation overlay.
    func process(pixelBuffer: CVPixelBuffer) {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return }
        visionQueue.async { [weak self] in
            guard let self else { return }
            if self.visionInFlight { return }
            self.visionInFlight = true

            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right, options: [:])
            self.lastRequestHandler = handler

            defer { self.visionInFlight = false }
            do { try handler.perform([request]) } catch { return }

            guard let obs = request.results?.first as? VNInstanceMaskObservation else {
                DispatchQueue.main.async { self.clearLayers() }
                return
            }
            self.handleObservation(obs, handler: handler, bufferSize: CGSize(
                width: CVPixelBufferGetWidth(pixelBuffer),
                height: CVPixelBufferGetHeight(pixelBuffer)
            ))
        }
    }

    // MARK: - Private

    private func handleObservation(
        _ obs: VNInstanceMaskObservation,
        handler: VNImageRequestHandler,
        bufferSize: CGSize
    ) {
        let instances = Array(obs.allInstances)
        var masks: [Int: ScanTapMask] = [:]

        for idx in instances {
            let single = IndexSet(integer: idx)
            guard let buf = try? obs.generateScaledMaskForImage(forInstances: single, from: handler) else { continue }
            guard let mask = buildScanTapMask(from: buf) else { continue }
            masks[idx] = mask
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.currentObservation = obs
            self.currentInstanceMasks = masks
            self.updateLayers(instances: instances, masks: masks)
        }
    }

    private func updateLayers(instances: [Int], masks: [Int: ScanTapMask]) {
        // Remove stale layers.
        instanceLayers.forEach { $0.removeFromSuperlayer() }
        instanceLayers.removeAll()

        let viewW = bounds.width
        let viewH = bounds.height
        guard viewW > 0, viewH > 0 else { return }

        for (i, idx) in instances.enumerated() {
            guard let mask = masks[idx] else { continue }
            let color = instanceColors[i % instanceColors.count]
            let layer = buildContourLayer(mask: mask, viewSize: bounds.size, color: color)
            layer.zPosition = CGFloat(i)
            self.layer.addSublayer(layer)
            instanceLayers.append(layer)
        }
    }

    private func clearLayers() {
        instanceLayers.forEach { $0.removeFromSuperlayer() }
        instanceLayers.removeAll()
        currentInstanceMasks.removeAll()
        currentObservation = nil
    }

    // MARK: - Tap handling

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let pt = gesture.location(in: self)
        let normX = pt.x / bounds.width
        let normY = pt.y / bounds.height

        // Find which instance mask contains this point.
        for (idx, mask) in currentInstanceMasks {
            if maskContains(mask: mask, normX: normX, normY: normY) {
                let normPt = CGPoint(x: normX, y: normY)
                onInstanceTapped?(normPt, mask)
                flashLayer(at: idx)
                return
            }
        }
        // No instance hit — clear tap selection (user tapped background).
        onInstanceTapped?(CGPoint(x: normX, y: normY), emptyMask(normX: normX, normY: normY))
    }

    private func maskContains(mask: ScanTapMask, normX: Double, normY: Double) -> Bool {
        let w = Int(mask.downscale.width)
        let h = Int(mask.downscale.height)
        guard w > 0, h > 0 else { return false }
        let mx = Int(normX * Double(w))
        let my = Int(normY * Double(h))
        guard mx >= 0, my >= 0, mx < w, my < h else { return false }
        let offset = my * w + mx
        guard offset < mask.maskBytes.count else { return false }
        return mask.maskBytes[offset] >= 128
    }

    private func flashLayer(at idx: Int) {
        guard let layer = instanceLayers.indices.contains(idx) ? instanceLayers[safe: idx] : nil else { return }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 1.0; anim.toValue = 0.3
        anim.duration = 0.12; anim.autoreverses = true
        layer.add(anim, forKey: "flash")
    }

    private func emptyMask(normX: Double, normY: Double) -> ScanTapMask {
        ScanTapMask(
            boundingBox: CGRect(x: normX - 0.05, y: normY - 0.05, width: 0.1, height: 0.1),
            maskBytes: Data(),
            downscale: .zero
        )
    }

    // MARK: - Mask → contour path

    private func buildContourLayer(mask: ScanTapMask, viewSize: CGSize, color: UIColor) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.frame = CGRect(origin: .zero, size: viewSize)
        layer.fillColor = color.withAlphaComponent(0.12).cgColor
        layer.strokeColor = color.cgColor
        layer.lineWidth = 2.0
        layer.lineJoin = .round
        layer.lineCap = .round

        layer.path = silhouettePath(mask: mask, viewSize: viewSize)?.cgPath
        return layer
    }

    /// Traces a closed polyline from the mask bytes by scanning left/right edges per row.
    /// O(maskW * maskH) — at the 64×64 cap that's 4096 ops, negligible at 3fps.
    private func silhouettePath(mask: ScanTapMask, viewSize: CGSize) -> UIBezierPath? {
        let mw = Int(mask.downscale.width)
        let mh = Int(mask.downscale.height)
        guard mw > 0, mh > 0, mask.maskBytes.count == mw * mh else {
            // Fallback to bbox when mask data is unavailable.
            let bb = mask.boundingBox
            return UIBezierPath(roundedRect: CGRect(
                x: bb.minX * viewSize.width, y: bb.minY * viewSize.height,
                width: bb.width * viewSize.width, height: bb.height * viewSize.height
            ), cornerRadius: 6)
        }

        let bytes = mask.maskBytes
        let sx = viewSize.width / CGFloat(mw)
        let sy = viewSize.height / CGFloat(mh)

        // Left-edge points top→bottom, right-edge points top→bottom (reversed later).
        var leftEdge: [CGPoint] = []
        var rightEdge: [CGPoint] = []

        for row in 0..<mh {
            var first = -1, last = -1
            for col in 0..<mw {
                if bytes[row * mw + col] >= 128 {
                    if first < 0 { first = col }
                    last = col
                }
            }
            guard first >= 0 else { continue }
            let y = CGFloat(row) * sy + sy * 0.5
            leftEdge.append(CGPoint(x: CGFloat(first) * sx, y: y))
            rightEdge.append(CGPoint(x: CGFloat(last) * sx + sx, y: y))
        }

        guard !leftEdge.isEmpty else { return nil }

        let path = UIBezierPath()
        path.move(to: leftEdge[0])
        leftEdge.dropFirst().forEach { path.addLine(to: $0) }
        rightEdge.reversed().forEach { path.addLine(to: $0) }
        path.close()
        return path
    }

    // MARK: - ScanTapMask construction

    private func buildScanTapMask(from pixelBuffer: CVPixelBuffer) -> ScanTapMask? {
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        guard w > 0, h > 0 else { return nil }

        let targetW = min(w, 64)
        let targetH = min(h, 64)
        let scaleX = Double(targetW) / Double(w)
        let scaleY = Double(targetH) / Double(h)

        let ci = CIImage(cvPixelBuffer: pixelBuffer)
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        // Own the byte buffer ourselves so CGContext writes into it directly —
        // avoids the previous round-trip (allocate, copyMemory from-self, then
        // re-read via UnsafeBufferPointer).
        var bytes = [UInt8](repeating: 0, count: targetW * targetH)
        guard let cg = ciContext.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: targetW, height: targetH)),
              let colorSpace = CGColorSpace(name: CGColorSpace.linearGray)
        else { return nil }

        let ctxOK: Bool = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                    data: base, width: targetW, height: targetH,
                    bitsPerComponent: 8, bytesPerRow: targetW,
                    space: colorSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            return true
        }
        guard ctxOK else { return nil }

        var minX = targetW, minY = targetH, maxX = -1, maxY = -1
        for y in 0..<targetH {
            for x in 0..<targetW {
                let v = bytes[y * targetW + x]
                if v >= 128 {
                    bytes[y * targetW + x] = 255
                    if x < minX { minX = x }; if x > maxX { maxX = x }
                    if y < minY { minY = y }; if y > maxY { maxY = y }
                } else {
                    bytes[y * targetW + x] = 0
                }
            }
        }
        guard maxX >= 0 else { return nil }

        let bbox = CGRect(
            x: Double(minX) / Double(targetW),
            y: Double(minY) / Double(targetH),
            width: Double(maxX - minX + 1) / Double(targetW),
            height: Double(maxY - minY + 1) / Double(targetH)
        )

        return ScanTapMask(
            boundingBox: bbox,
            maskBytes: Data(bytes),
            downscale: CGSize(width: targetW, height: targetH)
        )
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

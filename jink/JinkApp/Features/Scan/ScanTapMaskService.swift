import Foundation
import UIKit
import Vision
import CoreImage

struct ScanTapMask: Sendable {
    /// Normalised bounding box (0..1) in image coords, origin top-left.
    let boundingBox: CGRect
    /// Downscaled binary mask (1 byte per pixel, 0 or 255), row-major.
    let maskBytes: Data
    /// Downscale dimensions of `maskBytes`.
    let downscale: CGSize
}

enum ScanTapMaskService {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private static let maskTargetMaxDim: CGFloat = 64

    /// Run VNGenerateForegroundInstanceMaskRequest on `image`, keep the instance
    /// containing `tapPoint` (normalised 0..1, top-left origin), and return a
    /// downscaled mask + normalised bounding box. Returns nil on Vision failure
    /// or no instance hit.
    static func generateMask(image: UIImage, tapPoint: CGPoint) async -> ScanTapMask? {
        guard let cgImage = image.cgImage else { return nil }

        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])

        do {
            try await Task.detached(priority: .userInitiated) {
                try handler.perform([request])
            }.value
        } catch {
            print("[ScanTapMaskService] Vision request failed: \(error)")
            return nil
        }

        guard let observation = request.results?.first as? VNInstanceMaskObservation else {
            return nil
        }

        // Pick the instance under the tap point. Vision returns `allInstances`
        // as IndexSet; we generate a per-instance mask buffer and check the
        // pixel at the tap point. Falls back to all instances if no hit.
        let instances = observation.allInstances
        var chosen: IndexSet = instances

        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let pxX = Int(tapPoint.x * imgW)
        let pxY = Int(tapPoint.y * imgH)

        for idx in instances {
            let single = IndexSet(integer: idx)
            guard let buffer = try? observation.generateScaledMaskForImage(
                forInstances: single,
                from: handler
            ) else { continue }
            if pixelLit(in: buffer, x: pxX, y: pxY) {
                chosen = single
                break
            }
        }

        guard let maskPixelBuffer = try? observation.generateScaledMaskForImage(
            forInstances: chosen,
            from: handler
        ) else {
            return nil
        }

        let ciMask = CIImage(cvPixelBuffer: maskPixelBuffer)

        let maskW = CGFloat(CVPixelBufferGetWidth(maskPixelBuffer))
        let maskH = CGFloat(CVPixelBufferGetHeight(maskPixelBuffer))
        let maxDim = max(maskW, maskH)
        let scale = min(1.0, maskTargetMaxDim / maxDim)
        let targetW = Int((maskW * scale).rounded())
        let targetH = Int((maskH * scale).rounded())
        guard targetW > 0, targetH > 0 else { return nil }

        let scaled = ciMask.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let outCG = ciContext.createCGImage(
            scaled,
            from: CGRect(x: 0, y: 0, width: targetW, height: targetH)
        ) else {
            return nil
        }

        // Render to a single-channel byte buffer.
        var bytes = [UInt8](repeating: 0, count: targetW * targetH)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.linearGray),
              let ctx = CGContext(
                  data: &bytes, width: targetW, height: targetH,
                  bitsPerComponent: 8, bytesPerRow: targetW,
                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue
              )
        else { return nil }
        ctx.draw(outCG, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        // Binarise + compute bounding box in normalised image coords.
        var minX = targetW, minY = targetH, maxX = -1, maxY = -1
        for y in 0..<targetH {
            for x in 0..<targetW {
                let v = bytes[y * targetW + x]
                if v >= 128 {
                    bytes[y * targetW + x] = 255
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                } else {
                    bytes[y * targetW + x] = 0
                }
            }
        }
        if maxX < 0 { return nil }

        let bbox = CGRect(
            x: CGFloat(minX) / CGFloat(targetW),
            y: CGFloat(minY) / CGFloat(targetH),
            width: CGFloat(maxX - minX + 1) / CGFloat(targetW),
            height: CGFloat(maxY - minY + 1) / CGFloat(targetH)
        )

        return ScanTapMask(
            boundingBox: bbox,
            maskBytes: Data(bytes),
            downscale: CGSize(width: targetW, height: targetH)
        )
    }

    private static func pixelLit(in buffer: CVPixelBuffer, x: Int, y: Int) -> Bool {
        let w = CVPixelBufferGetWidth(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        guard x >= 0, y >= 0, x < w, y < h else { return false }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        let fmt = CVPixelBufferGetPixelFormatType(buffer)
        // Common formats Vision returns: kCVPixelFormatType_OneComponent8
        if fmt == kCVPixelFormatType_OneComponent8 {
            let p = base.advanced(by: y * bpr + x).assumingMemoryBound(to: UInt8.self)
            return p.pointee >= 128
        }
        // OneComponent32Float fallback.
        if fmt == kCVPixelFormatType_OneComponent32Float {
            let p = base.advanced(by: y * bpr + x * 4).assumingMemoryBound(to: Float.self)
            return p.pointee >= 0.5
        }
        return false
    }
}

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

/// Tap-to-building selection. The user taps a building in the AR
/// preview; this service returns the binary mask of the building shape
/// under the tap so the backend can match it against PLUTO footprints.
///
/// **Why not VNGenerateForegroundInstanceMaskRequest:** that API is
/// designed for *foreground subjects* (people, pets, the closest car).
/// It treats buildings as background. On the LIC courthouse / Bank of
/// the Metropolis / Century Building field tests, this meant the tap
/// either returned nothing or returned the person/car in front of the
/// target building — never the building itself.
///
/// **What this does instead:** runs DeepLabV3 semantic segmentation,
/// treats `person, car, bus, motorbike, bicycle, pottedPlant, chair,
/// diningTable, sofa` as foreground (to be excluded), then flood-fills
/// the connected region of non-foreground pixels around the tap as the
/// building blob. If the tap landed on foreground (user tapped a person
/// in front of the building), the seed pixel is snapped straight up
/// until it leaves foreground — picking the building behind.
///
/// **Bundle requirement:** `DeepLabV3.mlmodel` (or compatible) must be
/// in the app bundle. See ForegroundSegmenter.swift for setup notes.
/// Without the model, this service returns nil and the backend falls
/// back to point-in-polygon scoring.
enum ScanTapMaskService {
    private static let maskTargetMaxDim: Int = 64

    static func generateMask(image: UIImage, tapPoint: CGPoint) async -> ScanTapMask? {
        guard let segmentation = await ForegroundSegmenter.segment(image: image) else {
            // Model unavailable or inference failed. Return nil; backend
            // falls through to in-poly scoring with no mask. The new
            // tap-bearing fallback (backend 5ad3619) still uses tap_x/y.
            return nil
        }

        let mw = segmentation.width
        let mh = segmentation.height
        let buildingMask = segmentation.buildingMask

        let col0 = max(0, min(mw - 1, Int(tapPoint.x * CGFloat(mw))))
        let row0 = max(0, min(mh - 1, Int(tapPoint.y * CGFloat(mh))))

        // Snap upward if the tap landed on foreground. Walk the column
        // upward (toward sky/top of frame) until we find a building
        // pixel, capped at 30% of frame height so we don't snap off the
        // top edge into nowhere.
        var seedRow = row0
        let seedCol = col0
        if !isBuilding(buildingMask, col: seedCol, row: row0, width: mw) {
            let maxStep = mh * 30 / 100
            var found = false
            for row in stride(from: row0 - 1, through: max(0, row0 - maxStep), by: -1) {
                if isBuilding(buildingMask, col: seedCol, row: row, width: mw) {
                    seedRow = row
                    found = true
                    break
                }
            }
            if !found {
                // Entire column above the tap is foreground (user tapped
                // the middle of a wall of people / dense traffic). No
                // building visible along this ray.
                return nil
            }
        }

        // Flood-fill the connected region of building pixels around the
        // seed. BFS on a row-major byte buffer. The result is a binary
        // mask the same dimensions as the input (mw × mh).
        var blob = [UInt8](repeating: 0, count: mw * mh)
        var queue: [(Int, Int)] = [(seedCol, seedRow)]
        var head = 0
        blob[seedRow * mw + seedCol] = 255
        var minX = seedCol, maxX = seedCol, minY = seedRow, maxY = seedRow

        while head < queue.count {
            let (cx, cy) = queue[head]
            head += 1
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let nx = cx + dx
                let ny = cy + dy
                guard nx >= 0, nx < mw, ny >= 0, ny < mh else { continue }
                let nidx = ny * mw + nx
                if blob[nidx] != 0 { continue }
                if !isBuilding(buildingMask, col: nx, row: ny, width: mw) { continue }
                blob[nidx] = 255
                queue.append((nx, ny))
                if nx < minX { minX = nx }
                if nx > maxX { maxX = nx }
                if ny < minY { minY = ny }
                if ny > maxY { maxY = ny }
            }
        }

        // Downsample to the existing ≤64×64 contract. Use nearest-neighbour
        // since the mask is binary — averaging would blur the edge.
        let blobW = maxX - minX + 1
        let blobH = maxY - minY + 1
        let maxDim = max(blobW, blobH)
        let scale: Double
        if maxDim > maskTargetMaxDim {
            scale = Double(maskTargetMaxDim) / Double(maxDim)
        } else {
            scale = 1.0
        }
        let outW = max(1, Int((Double(mw) * scale).rounded()))
        let outH = max(1, Int((Double(mh) * scale).rounded()))

        var outBytes = [UInt8](repeating: 0, count: outW * outH)
        for oy in 0..<outH {
            let srcY = min(mh - 1, Int(Double(oy) / Double(outH) * Double(mh)))
            for ox in 0..<outW {
                let srcX = min(mw - 1, Int(Double(ox) / Double(outW) * Double(mw)))
                outBytes[oy * outW + ox] = blob[srcY * mw + srcX]
            }
        }

        // Recompute bounding box in the downsampled buffer so it
        // matches the bytes the backend will read.
        var outMinX = outW, outMinY = outH, outMaxX = -1, outMaxY = -1
        for y in 0..<outH {
            for x in 0..<outW {
                if outBytes[y * outW + x] >= 128 {
                    if x < outMinX { outMinX = x }
                    if x > outMaxX { outMaxX = x }
                    if y < outMinY { outMinY = y }
                    if y > outMaxY { outMaxY = y }
                }
            }
        }
        if outMaxX < 0 { return nil }

        let bbox = CGRect(
            x: CGFloat(outMinX) / CGFloat(outW),
            y: CGFloat(outMinY) / CGFloat(outH),
            width: CGFloat(outMaxX - outMinX + 1) / CGFloat(outW),
            height: CGFloat(outMaxY - outMinY + 1) / CGFloat(outH)
        )

        return ScanTapMask(
            boundingBox: bbox,
            maskBytes: Data(outBytes),
            downscale: CGSize(width: outW, height: outH)
        )
    }

    private static func isBuilding(_ mask: Data, col: Int, row: Int, width: Int) -> Bool {
        let idx = row * width + col
        guard idx >= 0, idx < mask.count else { return false }
        return mask[idx] >= 128
    }
}

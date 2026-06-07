import UIKit
import Vision
import CoreML

/// On-device foreground occlusion mask using DeepLabV3 (Apple Core ML).
///
/// The scan pipeline depends on the user's tap landing on a building
/// facade. In real scenes that often fails: tents and crowds occlude the
/// building in a market square, parked cars sit between the camera and
/// the target building, awnings of adjacent storefronts dominate the
/// bottom of the frame. The result is either a tap on non-building
/// pixels (Century Building scan: tap landed in the greenmarket) or a
/// tap on the wrong building (LIC courthouse: tap landed on the
/// car-parcel between user and courthouse).
///
/// DeepLabV3's COCO+VOC classes include exactly the foreground objects
/// that cause those misses: `person`, `car`, `bus`, `motorbike`,
/// `bicycle`, `pottedPlant`, `chair`, `diningTable`, `sofa`. We treat
/// the union as a negative mask: anything NOT in those classes is
/// "could be building." The backend's existing `tap_mask_b64` field
/// accepts this directly.
///
/// **Setup requirement:** add `DeepLabV3.mlmodel` (or `DeepLabV3.mlpackage`)
/// to the Xcode bundle. Apple provides a converted version at
/// https://developer.apple.com/machine-learning/models/ — search
/// "DeepLabV3". Without the bundled model this service no-ops (returns
/// `nil`), and ScanViewModel falls back to the pre-mask behaviour.
///
/// Typical latency: 30-60ms on the Neural Engine (iPhone 12+).
enum ForegroundSegmenter {
    /// DeepLabV3's class index for the union of foreground objects we
    /// want to mask out. Indices follow the VOC 2012 + COCO labelling
    /// that Apple's converted model uses.
    private static let foregroundClassIndices: Set<UInt8> = [
        2,   // bicycle
        6,   // bus
        7,   // car
        9,   // chair
        11,  // diningTable
        14,  // motorbike
        15,  // person
        16,  // pottedPlant
        18,  // sofa
    ]

    /// Result of a segmentation pass.
    struct Result {
        /// Width of the mask grid (DeepLabV3 default: 513).
        let width: Int
        /// Height of the mask grid.
        let height: Int
        /// One byte per pixel: 255 = building (keep), 0 = foreground
        /// (mask out). Row-major, top-left origin.
        let buildingMask: Data
        /// Fraction of the lower half of the image that is foreground.
        /// Used to surface a "// PEOPLE/CARS IN FRAME" hint when this
        /// goes above 0.7 — the scan is unlikely to identify a building
        /// that's mostly occluded.
        let lowerHalfForegroundFraction: Double
    }

    /// Segment the image. Returns nil when the model isn't bundled or
    /// inference fails — callers should treat nil as "no mask available"
    /// and proceed with the un-masked pipeline.
    static func segment(image: UIImage) async -> Result? {
        guard let cg = image.cgImage else { return nil }
        guard let model = loadModel() else { return nil }
        return await withCheckedContinuation { (cont: CheckedContinuation<Result?, Never>) in
            let request = VNCoreMLRequest(model: model) { req, _ in
                guard let obs = (req.results as? [VNCoreMLFeatureValueObservation])?.first,
                      let multiArray = obs.featureValue.multiArrayValue else {
                    cont.resume(returning: nil)
                    return
                }
                cont.resume(returning: buildResult(from: multiArray))
            }
            // DeepLabV3 was trained on 513x513 input. Vision handles the
            // resize for us with .scaleFill, which preserves the full
            // frame at the cost of a slight stretch — fine for our
            // "is this pixel building?" use case.
            request.imageCropAndScaleOption = .scaleFill

            DispatchQueue.global(qos: .userInitiated).async {
                let handler = VNImageRequestHandler(cgImage: cg, orientation: .up)
                do { try handler.perform([request]) }
                catch { cont.resume(returning: nil) }
            }
        }
    }

    /// Snap a tap point upward (toward sky) until it leaves foreground
    /// pixels. Used when the user's tap landed on a person/car/tent and
    /// we want to recover "the building behind that thing."
    ///
    /// Tap coordinates are normalised 0..1 with origin top-left, matching
    /// the backend's tap_x/tap_y convention.
    ///
    /// Returns the original point if it's already on building, or a new
    /// point with the same X and a Y stepped upward by at most 30% of
    /// the image height. Returns nil if no non-foreground pixel exists
    /// above the tap (whole column is foreground — user pointed straight
    /// at a wall of people).
    static func snapTapAboveForeground(tapX: Double, tapY: Double, mask: Result) -> (x: Double, y: Double)? {
        let col = max(0, min(mask.width - 1, Int(tapX * Double(mask.width))))
        let startRow = max(0, min(mask.height - 1, Int(tapY * Double(mask.height))))
        let maxStepRows = mask.height * 30 / 100
        // If tap is already on building, return unchanged.
        if pixelIsBuilding(mask: mask, col: col, row: startRow) {
            return (tapX, tapY)
        }
        for row in stride(from: startRow - 1, through: max(0, startRow - maxStepRows), by: -1) {
            if pixelIsBuilding(mask: mask, col: col, row: row) {
                let snappedY = Double(row) / Double(mask.height)
                return (tapX, snappedY)
            }
        }
        return nil
    }

    // MARK: - Internals

    private static var cachedModel: VNCoreMLModel?

    private static func loadModel() -> VNCoreMLModel? {
        if let cached = cachedModel { return cached }
        // Try both .mlmodelc (compiled, expected at runtime) and .mlpackage.
        // Apple's downloadable DeepLabV3 ships as .mlmodel — Xcode compiles
        // it to .mlmodelc at build time and bundles that.
        let candidateNames = ["DeepLabV3", "DeepLabV3Int8LUT", "DeepLabV3FP16"]
        for name in candidateNames {
            guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else {
                continue
            }
            do {
                let config = MLModelConfiguration()
                config.computeUnits = .all  // Neural Engine + GPU fallback
                let mlModel = try MLModel(contentsOf: url, configuration: config)
                let vnModel = try VNCoreMLModel(for: mlModel)
                cachedModel = vnModel
                return vnModel
            } catch {
                print("[ForegroundSegmenter] failed to load \(name): \(error)")
            }
        }
        return nil
    }

    private static func pixelIsBuilding(mask: Result, col: Int, row: Int) -> Bool {
        let idx = row * mask.width + col
        guard idx >= 0, idx < mask.buildingMask.count else { return false }
        return mask.buildingMask[idx] >= 128
    }

    private static func buildResult(from array: MLMultiArray) -> Result? {
        // DeepLabV3's output shape is [1, H, W] (or [H, W]) with int32
        // class indices per pixel. We collapse to a flat 513*513 byte
        // array where each byte is either 255 (building/keep) or 0
        // (foreground/mask).
        let shape = array.shape.map { $0.intValue }
        let height: Int
        let width: Int
        if shape.count == 3 {
            height = shape[1]
            width = shape[2]
        } else if shape.count == 2 {
            height = shape[0]
            width = shape[1]
        } else {
            return nil
        }
        let total = height * width
        guard total > 0 else { return nil }

        var bytes = Data(count: total)
        var lowerHalfForegroundCount = 0
        let lowerHalfStart = height / 2
        let lowerHalfTotal = (height - lowerHalfStart) * width

        bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            guard let dst = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            // Read class index at each pixel. MLMultiArray strides are
            // expensive in a tight loop — read the underlying pointer
            // directly. The dataType drives interpretation.
            let strides = array.strides.map { $0.intValue }
            switch array.dataType {
            case .int32:
                let ptr = array.dataPointer.assumingMemoryBound(to: Int32.self)
                for row in 0..<height {
                    for col in 0..<width {
                        let offset: Int
                        if shape.count == 3 {
                            offset = row * strides[1] + col * strides[2]
                        } else {
                            offset = row * strides[0] + col * strides[1]
                        }
                        let cls = UInt8(truncatingIfNeeded: ptr[offset])
                        let isForeground = foregroundClassIndices.contains(cls)
                        dst[row * width + col] = isForeground ? 0 : 255
                        if isForeground && row >= lowerHalfStart {
                            lowerHalfForegroundCount += 1
                        }
                    }
                }
            case .float32:
                // Some DeepLabV3 conversions emit one-hot floats per class.
                // Walk the channels dim and pick argmax.
                let ptr = array.dataPointer.assumingMemoryBound(to: Float32.self)
                let channels = shape.count == 4 ? shape[1] : 0
                if channels > 0, strides.count == 4 {
                    for row in 0..<height {
                        for col in 0..<width {
                            var bestCls = 0
                            var bestVal: Float = -.infinity
                            for c in 0..<channels {
                                let off = c * strides[1] + row * strides[2] + col * strides[3]
                                let v = ptr[off]
                                if v > bestVal { bestVal = v; bestCls = c }
                            }
                            let cls = UInt8(truncatingIfNeeded: bestCls)
                            let isForeground = foregroundClassIndices.contains(cls)
                            dst[row * width + col] = isForeground ? 0 : 255
                            if isForeground && row >= lowerHalfStart {
                                lowerHalfForegroundCount += 1
                            }
                        }
                    }
                }
            default:
                break
            }
        }

        let lowerFrac = lowerHalfTotal > 0 ? Double(lowerHalfForegroundCount) / Double(lowerHalfTotal) : 0.0
        return Result(width: width, height: height, buildingMask: bytes, lowerHalfForegroundFraction: lowerFrac)
    }
}

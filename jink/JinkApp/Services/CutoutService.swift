import UIKit
import Vision
import CoreImage

/// Cuts a building out of its photo for the Collected sticker book, using
/// Apple's on-device subject lifting (iOS 17+). Results are cached in memory
/// and on disk by BIN, so each building is processed once.
///
/// Subject lifting is tuned for people and objects; on a dense street it can
/// return nothing or merge neighbours. A nil result means "no clean subject",
/// and callers fall back to the plain photo.
actor CutoutService {
    static let shared = CutoutService()

    private var memory: [String: UIImage] = [:]
    /// BINs that produced no subject, so a failed photo isn't re-run on every scroll.
    private var misses: Set<String> = []
    private let context = CIContext()

    private var cacheDir: URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        // v2: v1 cached whatever Vision lifted, including cars and people.
        // A new folder discards those; the old one is removed below.
        let old = base.appendingPathComponent("cutouts", isDirectory: true)
        if FileManager.default.fileExists(atPath: old.path) { try? FileManager.default.removeItem(at: old) }
        let dir = base.appendingPathComponent("cutouts-v2", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fileURL(for bin: String) -> URL? {
        cacheDir?.appendingPathComponent("\(bin.replacingOccurrences(of: ".0", with: "")).png")
    }

    /// Only what's already been made (memory or disk). Never runs Vision, so
    /// it is safe on paths that must respond instantly, like sharing.
    func cached(bin: String) -> UIImage? {
        if let hit = memory[bin] { return hit }
        if let url = fileURL(for: bin),
           let data = try? Data(contentsOf: url),
           let image = UIImage(data: data) {
            memory[bin] = image
            return image
        }
        return nil
    }

    /// `replacing`: a fresh scan photo. Ignore what's cached for this BIN
    /// (it may be cut from a stock photo) and keep this one if it lifts.
    func cutout(bin: String, from image: UIImage, replacing: Bool = false) async -> UIImage? {
        if replacing {
            guard let result = lift(image) else { return nil }
            memory[bin] = result
            misses.remove(bin)
            if let url = fileURL(for: bin), let png = result.pngData() {
                try? png.write(to: url, options: .atomic)
            }
            return result
        }
        if let hit = memory[bin] { return hit }
        if misses.contains(bin) { return nil }
        if let url = fileURL(for: bin),
           let data = try? Data(contentsOf: url),
           let cached = UIImage(data: data) {
            memory[bin] = cached
            return cached
        }
        guard let result = lift(image) else {
            misses.insert(bin)
            return nil
        }
        memory[bin] = result
        if let url = fileURL(for: bin), let png = result.pngData() {
            try? png.write(to: url, options: .atomic)
        }
        return result
    }

    /// Labels that mean "this is the building". Vision's taxonomy names.
    private static let buildingLabels: Set<String> = [
        "building", "structure", "architecture", "skyscraper", "tower", "house",
        "church", "castle", "facade", "office_building", "apartment", "cathedral",
        "temple", "palace", "museum", "brick", "column", "arch", "cityscape"
    ]
    /// Labels that mean the lift grabbed something in front of the building.
    private static let rejectLabels: Set<String> = [
        "car", "vehicle", "automobile", "truck", "bus", "taxi", "suv", "van",
        "people", "person", "adult", "child", "portrait", "face", "selfie",
        "clothing", "coat", "hair", "animal", "dog", "bicycle", "motorcycle"
    ]

    /// Lift every foreground instance, keep only ones that are large, fill a
    /// fair share of the frame and classify as a building (not a car or a
    /// person), and return the biggest. Nil means use the photo instead.
    private func lift(_ image: UIImage) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let imgW = CGFloat(cg.width), imgH = CGFloat(cg.height)
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first,
                  !observation.allInstances.isEmpty else { return nil }

            var best: (image: CGImage, area: CGFloat)? = nil
            for instance in observation.allInstances {
                let buffer = try observation.generateMaskedImage(
                    ofInstances: IndexSet(integer: instance),
                    from: handler,
                    croppedToInstancesExtent: true
                )
                let ci = CIImage(cvPixelBuffer: buffer)
                guard let out = context.createCGImage(ci, from: ci.extent) else { continue }
                let w = CGFloat(out.width), h = CGFloat(out.height)
                // A building fills a good part of the frame: at least ~35% of
                // the height and a quarter of the width.
                guard h >= imgH * 0.35, w >= imgW * 0.25 else { continue }
                guard looksLikeBuilding(out) else { continue }
                let area = w * h
                if best == nil || area > best!.area { best = (out, area) }
            }
            return best.map { UIImage(cgImage: $0.image) }
        } catch {
            return nil
        }
    }

    /// On-device scene classification of the lifted shape. Accept only when a
    /// building label is present and no vehicle/person label outranks it.
    private func looksLikeBuilding(_ cg: CGImage) -> Bool {
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil,
              let results = request.results else { return false }
        let top = results.filter { $0.confidence > 0.1 }.prefix(12)
        var buildingScore: Float = 0
        var rejectScore: Float = 0
        for c in top {
            let id = c.identifier.lowercased()
            if Self.buildingLabels.contains(where: { id.contains($0) }) { buildingScore = max(buildingScore, c.confidence) }
            if Self.rejectLabels.contains(where: { id.contains($0) }) { rejectScore = max(rejectScore, c.confidence) }
        }
        return buildingScore > 0.2 && buildingScore >= rejectScore
    }
}

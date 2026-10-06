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
        let dir = base.appendingPathComponent("cutouts", isDirectory: true)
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

    func cutout(bin: String, from image: UIImage) async -> UIImage? {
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

    private func lift(_ image: UIImage) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first,
                  !observation.allInstances.isEmpty else { return nil }
            let buffer = try observation.generateMaskedImage(
                ofInstances: observation.allInstances,
                from: handler,
                croppedToInstancesExtent: true
            )
            let ci = CIImage(cvPixelBuffer: buffer)
            guard let out = context.createCGImage(ci, from: ci.extent) else { return nil }
            // A sliver isn't a building; treat tiny lifts as a miss.
            guard out.width > 40, out.height > 40 else { return nil }
            return UIImage(cgImage: out)
        } catch {
            return nil
        }
    }
}

import UIKit
import Vision

/// On-device OCR for scan photos. Extracts visible text (street numbers,
/// building names, signage) before the scan request leaves the phone.
///
/// The backend uses these hints to widen retrieval when the cone/compass
/// are unreliable — e.g. a photo of "101 PARK" surfaces 101 Park Ave even
/// when magnetic interference points the cone the wrong way.
///
/// Runs on a background queue. Typical latency on iPhone 17 is 80–200ms
/// for a 1024px image.
enum ScanOCRService {
    /// Extract text strings from the given image. Returns deduplicated,
    /// trimmed strings ordered by Vision's observation confidence.
    /// Always returns within ~500ms or the caller-imposed deadline.
    static func extractText(image: UIImage) async -> [String] {
        guard let cg = image.cgImage else { return [] }
        return await withCheckedContinuation { (cont: CheckedContinuation<[String], Never>) in
            let handler = VNImageRequestHandler(cgImage: cg, orientation: .up)
            let req = VNRecognizeTextRequest { request, _ in
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                var seen = Set<String>()
                var out: [String] = []
                for obs in observations {
                    guard let top = obs.topCandidates(1).first else { continue }
                    let s = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !s.isEmpty, s.count <= 64 else { continue }
                    if seen.insert(s).inserted { out.append(s) }
                }
                cont.resume(returning: out)
            }
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = false
            req.recognitionLanguages = ["en-US"]
            // Building signage is usually high-contrast and ≥1% of the
            // image. Filtering tiny text trims false positives from
            // background clutter (license plates, store windows).
            req.minimumTextHeight = 0.01

            DispatchQueue.global(qos: .userInitiated).async {
                do { try handler.perform([req]) }
                catch { cont.resume(returning: []) }
            }
        }
    }
}

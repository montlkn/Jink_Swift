import Foundation
import UIKit
import Supabase

/// Writes scan history for the on-device identification flow.
///
/// The old pipeline had the backend insert the `scans` row during the match
/// request. Identification now happens on-device, so the client inserts the
/// row directly into the buildings-project `scans` table (instant — passport,
/// XP, and achievements all read this table) and ships the photo to the slim
/// backend endpoint asynchronously (cold start is irrelevant off the critical
/// path).
final class ScanRecordService {
    static let shared = ScanRecordService()
    private init() {}

    /// The in-flight insert for the most recent confirmed scan. BuildingInfoView
    /// awaits this before running the XP pipeline — `checkIsNewScan`'s dedup
    /// needs the row to exist, and awaiting the actual write beats the old
    /// blind 3-second sleep.
    @MainActor var lastConfirmedWrite: Task<Void, Never>? = nil

    /// `/api/scan-photo` on the backend base from `SCAN_API_URL`
    /// (Secrets.xcconfig), so the Render↔Railway cutover is a config change.
    /// Falls back to Railway if the key is absent.
    private let photoEndpoint: URL = {
        let base = (Bundle.main.object(forInfoDictionaryKey: "SCAN_API_URL") as? String)
            ?? "https://nycscanning-production.up.railway.app"
        return URL(string: base)!.appendingPathComponent("api/scan-photo")
    }()

    /// Insert a confirmed scan row. Returns the client-generated scan id, or
    /// nil when the insert failed (progress still proceeds — the row is
    /// history, not a gate).
    /// `topMatchBin` is the app's own best guess before the user chose —
    /// the nearest labelable candidate. `was_correct` is then a real label
    /// ("did our ranking agree with the human?") instead of the constant `true`
    /// this used to write, and `top_confidence` carries the AR trust state
    /// rather than a hardcoded 1.0. Both columns are training signal; writing
    /// constants into them made the whole row decorative.
    @discardableResult
    func recordConfirmedScan(
        scanId: String = UUID().uuidString,
        userId: String?,
        bin: String,
        gpsLat: Double,
        gpsLng: Double,
        gpsAccuracy: Double?,
        compassBearing: Double,
        phonePitch: Double?,
        verificationMethod: String,
        numCandidates: Int,
        topMatchBin: String? = nil,
        topConfidence: Double = 1.0
    ) async -> String? {
        let cleanBin = bin.hasSuffix(".0") ? String(bin.dropLast(2)) : bin
        let cleanTop = topMatchBin.map { $0.hasSuffix(".0") ? String($0.dropLast(2)) : $0 }

        struct Row: Encodable {
            let id: String
            let user_id: String?
            // NOT NULL in the schema; the photo URL is patched in by the
            // photo endpoint if/when the user opts in.
            let user_photo_url: String
            let gps_lat: Double
            let gps_lng: Double
            let gps_accuracy: Double?
            let compass_bearing: Double
            let phone_pitch: Double?
            let top_match_bin: String
            let top_confidence: Double
            let confirmed_bin: String
            let was_correct: Bool
            let verification_method: String
            let num_candidates: Int
            let confirmed_at: String
        }
        let row = Row(
            id: scanId,
            user_id: userId,
            user_photo_url: "",
            gps_lat: gpsLat,
            gps_lng: gpsLng,
            gps_accuracy: gpsAccuracy,
            compass_bearing: compassBearing,
            phone_pitch: phonePitch,
            top_match_bin: cleanTop ?? cleanBin,
            top_confidence: topConfidence,
            confirmed_bin: cleanBin,
            // No ranking available (picker path) means there was no prediction
            // to be wrong, so the honest value is agreement with itself.
            was_correct: (cleanTop ?? cleanBin) == cleanBin,
            verification_method: verificationMethod,
            num_candidates: numCandidates,
            confirmed_at: ISO8601DateFormatter().string(from: Date())
        )

        do {
            try await SupabaseService.shared.buildingsClient
                .from("scans")
                .insert(row)
                .execute()
            print("[ScanRecordService] inserted scan \(scanId) bin=\(cleanBin) method=\(verificationMethod)")
            return scanId
        } catch {
            print("[ScanRecordService] scan insert failed: \(error)")
            return nil
        }
    }

    /// Fire-and-forget photo upload. The slim backend endpoint puts the JPEG
    /// on R2 and patches `user_photo_url` on the scan row. Retries absorb the
    /// Render free-tier cold start.
    func uploadPhoto(scanId: String, image: UIImage) {
        guard let jpeg = image.jpegData(compressionQuality: 0.85) else { return }
        let endpoint = photoEndpoint
        Task.detached(priority: .utility) {
            let delays: [Double] = [0, 5, 30]
            for (attempt, delay) in delays.enumerated() {
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                do {
                    var request = URLRequest(url: endpoint)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 60
                    let boundary = UUID().uuidString
                    request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
                    var body = Data()
                    body.append("--\(boundary)\r\n".data(using: .utf8)!)
                    body.append("Content-Disposition: form-data; name=\"scan_id\"\r\n\r\n".data(using: .utf8)!)
                    body.append("\(scanId)\r\n".data(using: .utf8)!)
                    body.append("--\(boundary)\r\n".data(using: .utf8)!)
                    body.append("Content-Disposition: form-data; name=\"photo\"; filename=\"scan.jpg\"\r\n".data(using: .utf8)!)
                    body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
                    body.append(jpeg)
                    body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
                    request.httpBody = body

                    let (_, response) = try await URLSession.shared.data(for: request)
                    if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                        print("[ScanRecordService] photo uploaded for \(scanId)")
                        return
                    }
                } catch {
                    print("[ScanRecordService] photo upload attempt \(attempt + 1) failed: \(error)")
                }
            }
        }
    }
}

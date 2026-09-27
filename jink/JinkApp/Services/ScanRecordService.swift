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
    /// blind 3-second sleep. `true` means the row is confirmed written; `false`
    /// means the insert failed even after retry, so the caller must NOT award
    /// XP or claim the building was scanned.
    @MainActor var lastConfirmedWrite: Task<Bool, Never>? = nil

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

        // Scans are written by the BUILDINGS `record-scan` function, which
        // checks the MAIN sign-in and takes user_id from it. The anon key can
        // no longer insert here: it let anyone log scans under any user id.
        // Guests (no account) keep scans in GuestActivityStore until signup.
        guard userId != nil,
              let token = try? await SupabaseService.shared.client.auth.session.accessToken
        else {
            print("[ScanRecordService] no signed-in session, scan not recorded remotely")
            return nil
        }
        // One retry after a short delay: a scan confirmation happens once per
        // building and silently losing it to a transient network blip (the
        // symptom this was written to fix — confirm succeeds, XP shows, but
        // the building never appears as scanned) is worse than a half-second
        // delay on the rare real failure.
        for attempt in 0..<2 {
            do {
                try await SupabaseService.shared.buildingsClient.functions.invoke(
                    "record-scan",
                    options: FunctionInvokeOptions(
                        headers: ["Authorization": "Bearer \(token)"],
                        body: row
                    )
                )
                print("[ScanRecordService] inserted scan \(scanId) bin=\(cleanBin) method=\(verificationMethod)")
                if let userId { await recordScanTasteEvent(userId: userId, bin: cleanBin) }
                return scanId
            } catch {
                print("[ScanRecordService] scan insert failed (attempt \(attempt + 1)): \(error)")
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                }
            }
        }
        return nil
    }

    /// Record the scan as a taste event on MAIN.
    ///
    /// **`building_scan` had never been recorded once** before 2026-08-10.
    /// `AestheticService.insertScanEvent` produces it from the `default:` branch
    /// of its subtype switch, and every call site passes a subtype — so the
    /// branch was dead code and the event type had zero rows.
    ///
    /// It matters because `building_scan` is weight 1.0 in
    /// `aesthetic_signal_map`: "the dominant signal; the unit the others are
    /// expressed in." Every other signal feeding the profile — dwell, like,
    /// save, share — is a *browse* signal, available while panning the map on a
    /// sofa. 212 of the first 354 events were 15-second dwells at weight 0.1, so
    /// roughly 60% of all profile mass was "looked at a card". A scan is the
    /// only evidence that someone physically stood in front of the building,
    /// and at 10x a dwell a handful of real visits outweigh an evening of
    /// browsing. It is also what makes `building` mean something different from
    /// `lore_event` in `user_entity_affinity` — without it both sides are the
    /// same kind of signal and the cross-type comparison is close to meaningless.
    ///
    /// Lives here rather than at the AR call site because this is the single
    /// choke point for "a confirmed scan happened": the AR overlay and
    /// `GuestActivityStore`'s post-signup replay both come through here, so
    /// scans made before signup land too.
    ///
    /// Best-effort. The scan row is the durable record; a missing taste event
    /// costs a little signal and must never fail the scan.
    private func recordScanTasteEvent(userId: String, bin: String) async {
        // The archetype vector is what lets the event move the profile. Prefer
        // the cache (already warm — the confirm card just rendered this
        // building), fall back to a fetch. If neither has it, still record the
        // event: the processor skips the archetype update for a vectorless
        // event but it correctly counts toward entity affinity and confidence.
        var building = BuildingCacheService.shared.cachedBuilding(for: bin)
        if building == nil {
            building = await BuildingQueryService.shared.building(bin: bin)
        }

        let vector: [String: Double]? = building?.aestheticProfile.map { profile in
            var dict: [String: Double] = [:]
            for item in profile.all { dict[item.name.lowercased()] = item.score }
            return dict
        }

        try? await AestheticService.shared.record(
            userId: userId,
            entity: .building,
            entityId: bin,
            eventType: "building_scan",
            payload: ["verified": "true"],
            aestheticVector: vector
        )
    }

    /// Fire-and-forget photo upload. The slim backend endpoint puts the JPEG
    /// on R2 and patches `user_photo_url` on the scan row. Retries absorb the
    /// cold start and the case where the photo beats the scan-row insert (the
    /// backend answers 404 until the row exists).
    ///
    /// Authenticated: the backend requires the MAIN Supabase access token and
    /// checks the scan row belongs to that user, so nobody can overwrite
    /// someone else's photo by guessing a scan id. Anonymous (guest) sessions
    /// never upload; guest scans are replayed at signup without photos.
    func uploadPhoto(scanId: String, image: UIImage) {
        guard let jpeg = image.jpegData(compressionQuality: 0.85) else { return }
        let endpoint = photoEndpoint
        // SAVE dismisses the banner immediately, so the user is very likely to
        // close the sheet or background the app before this finishes — the
        // retry ladder alone spans up to 35s. A plain detached Task has no
        // protection from suspension the moment the app backgrounds, which
        // silently dropped photos mid-upload (the photo never appears on the
        // building). `beginBackgroundTask` buys the OS-granted grace window to
        // actually finish the request.
        var bgTaskId: UIBackgroundTaskIdentifier = .invalid
        bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "scan-photo-upload-\(scanId)") {
            UIApplication.shared.endBackgroundTask(bgTaskId)
            bgTaskId = .invalid
        }
        Task.detached(priority: .utility) {
            defer {
                if bgTaskId != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskId)
                    bgTaskId = .invalid
                }
            }
            let delays: [Double] = [0, 5, 30]
            var refreshedAfter401 = false
            for (attempt, delay) in delays.enumerated() {
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                // Read the session per attempt: `auth.session` refreshes an
                // expired token, and the retry ladder can span 35 seconds.
                guard let session = try? await SupabaseService.shared.client.auth.session,
                      !session.user.isAnonymous else {
                    print("[ScanRecordService] photo upload skipped for \(scanId): no signed-in session")
                    return
                }
                do {
                    var request = URLRequest(url: endpoint)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 60
                    request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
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
                    // 429 means the server is already telling us to stop. The
                    // retry ladder exists for cold starts, and retrying a rate
                    // limit just spends two more of the day's slots to be told
                    // the same thing — the daily cap is what actually bounds
                    // cost, so each wasted attempt is a real scan the user
                    // cannot upload later.
                    if let http = response as? HTTPURLResponse, http.statusCode == 429 {
                        let retryAfter = http.value(forHTTPHeaderField: "Retry-After") ?? "unspecified"
                        print("[ScanRecordService] photo upload rate-limited for \(scanId), Retry-After: \(retryAfter) — not retrying")
                        return
                    }
                    // 401: the token was rejected (revoked, or expired between
                    // read and use). Force one refresh and retry. A second 401
                    // means the session is dead and retrying cannot help.
                    if let http = response as? HTTPURLResponse, http.statusCode == 401 {
                        if refreshedAfter401 {
                            print("[ScanRecordService] photo upload unauthorized for \(scanId) after refresh, giving up")
                            return
                        }
                        refreshedAfter401 = true
                        _ = try? await SupabaseService.shared.client.auth.refreshSession()
                        print("[ScanRecordService] photo upload 401 for \(scanId), refreshed session, retrying")
                        continue
                    }
                    // 403 (not this user's scan, or a guest) and other 4xx
                    // besides 404 are permanent; retrying repeats the answer.
                    if let http = response as? HTTPURLResponse,
                       (400..<500).contains(http.statusCode), http.statusCode != 404 {
                        print("[ScanRecordService] photo upload refused for \(scanId): HTTP \(http.statusCode)")
                        return
                    }
                } catch {
                    print("[ScanRecordService] photo upload attempt \(attempt + 1) failed: \(error)")
                }
            }
        }
    }
}

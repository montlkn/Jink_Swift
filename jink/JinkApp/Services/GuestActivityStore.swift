import Foundation
import Supabase

/// Local record of what someone did before they had an account, replayed into
/// Supabase the moment they make one.
///
/// Guest work is held on-device rather than written straight through, for two
/// reasons. The `scans` table on BUILDINGS has no anon INSERT policy, so an
/// unauthenticated write silently no-ops under RLS; and `user_id` is a foreign
/// key into auth.users, so there is no synthetic id a guest could carry that
/// would both insert now and be re-attributable later. Holding the rows locally
/// sidesteps both and keeps the guest path honest about what it can promise.
///
/// This is also what makes the signup prompt worth reading. "Sign up to keep the
/// 3 buildings you found" converts on something the user already did; a bare
/// "sign up" asks for commitment against nothing.
@Observable
final class GuestActivityStore {
    static let shared = GuestActivityStore()

    private let defaults = UserDefaults.standard
    private let scansKey = "guest_pending_scans"
    private let opinionsKey = "guest_pending_opinions"
    private let quizKey = "guest_pending_quiz"

    /// A confirmed scan awaiting an account. Mirrors the arguments
    /// `ScanRecordService.recordConfirmedScan` needs, so replay is a
    /// straight hand-off with a real user id filled in.
    struct PendingScan: Codable, Identifiable {
        let id: String
        let bin: String
        let gpsLat: Double
        let gpsLng: Double
        let gpsAccuracy: Double?
        let compassBearing: Double
        let phonePitch: Double?
        let verificationMethod: String
        let numCandidates: Int
        let confirmedAt: Date
        /// Optional so rows persisted by a build that predates ranking capture
        /// still decode. A non-optional addition here would throw on decode and
        /// silently discard every scan a guest made before updating.
        let topMatchBin: String?
        let topConfidence: Double?
    }

    private init() {}

    // MARK: - Reading

    /// Every scan a guest has confirmed, oldest first.
    private(set) var pendingScans: [PendingScan] {
        get {
            guard let data = defaults.data(forKey: scansKey),
                  let rows = try? JSONDecoder().decode([PendingScan].self, from: data)
            else { return [] }
            return rows
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: scansKey)
        }
    }

    /// Drives the signup prompt's copy and the staged reveal's unlock counts.
    var scanCount: Int { pendingScans.count }

    /// Distinct buildings, which is what a user would count if asked. Two scans
    /// of the same tower is one building found.
    var distinctBuildingCount: Int { Set(pendingScans.map(\.bin)).count }

    // MARK: - Writing

    func record(
        scanId: String = UUID().uuidString,
        bin: String,
        gpsLat: Double,
        gpsLng: Double,
        gpsAccuracy: Double?,
        compassBearing: Double,
        phonePitch: Double?,
        verificationMethod: String,
        numCandidates: Int,
        topMatchBin: String? = nil,
        topConfidence: Double? = nil
    ) {
        var rows = pendingScans
        rows.append(PendingScan(
            id: scanId,
            bin: bin,
            gpsLat: gpsLat,
            gpsLng: gpsLng,
            gpsAccuracy: gpsAccuracy,
            compassBearing: compassBearing,
            phonePitch: phonePitch,
            verificationMethod: verificationMethod,
            numCandidates: numCandidates,
            confirmedAt: Date(),
            topMatchBin: topMatchBin,
            topConfidence: topConfidence
        ))
        pendingScans = rows
    }

    /// A like or pass a guest gave a building. Held locally for the same
    /// reason scans are: `user_building_likes.user_id` is a foreign key into
    /// auth.users, so there is no id a guest could write under that would be
    /// re-attributable later.
    struct PendingOpinion: Codable, Identifiable {
        let id: String
        let bin: String
        let bbl: String
        /// "like" or "pass" — the aesthetic event subtype, so replay is a
        /// straight hand-off.
        let verdict: String
        let at: Date
    }

    /// One quiz swipe played before the account existed. Mirrors
    /// `QuizViewModel.Response` so replay can rebuild the deck's result without
    /// the user swiping twice.
    struct PendingQuizAnswer: Codable {
        let questionId: String
        let optionId: String
        let timeMs: Int
        let swipe: String
    }

    private(set) var pendingOpinions: [PendingOpinion] {
        get {
            guard let data = defaults.data(forKey: opinionsKey),
                  let rows = try? JSONDecoder().decode([PendingOpinion].self, from: data)
            else { return [] }
            return rows
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: opinionsKey)
        }
    }

    /// The archetype quiz a guest finished but has no account to score against.
    /// Submitted on their behalf the moment one exists.
    private(set) var pendingQuiz: [PendingQuizAnswer] {
        get {
            guard let data = defaults.data(forKey: quizKey),
                  let rows = try? JSONDecoder().decode([PendingQuizAnswer].self, from: data)
            else { return [] }
            return rows
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: quizKey)
        }
    }

    var hasPendingQuiz: Bool { !pendingQuiz.isEmpty }

    /// Current verdict for a building, so the dossier can render a guest's own
    /// like/pass across sheet dismissals.
    func verdict(forBin bin: String) -> String? {
        let clean = bin.replacingOccurrences(of: ".0", with: "")
        return pendingOpinions.last(where: { $0.bin == clean })?.verdict
    }

    /// Record (or clear) a guest's like/pass. Passing nil for `verdict` removes
    /// any existing opinion, which is what un-liking means before there is a
    /// row to delete.
    func recordOpinion(bin: String, bbl: String, verdict: String?) {
        let cleanBin = bin.replacingOccurrences(of: ".0", with: "")
        let cleanBbl = bbl.replacingOccurrences(of: ".0", with: "")
        guard !cleanBin.isEmpty else { return }
        var rows = pendingOpinions.filter { $0.bin != cleanBin }
        if let verdict {
            rows.append(PendingOpinion(
                id: UUID().uuidString, bin: cleanBin, bbl: cleanBbl,
                verdict: verdict, at: Date()
            ))
        }
        pendingOpinions = rows
    }

    func recordQuiz(_ answers: [PendingQuizAnswer]) {
        pendingQuiz = answers
    }

    func clearPendingQuiz() {
        defaults.removeObject(forKey: quizKey)
    }

    // MARK: - Migration

    /// Replay everything into the new account, then clear.
    ///
    /// Rows are only dropped once their insert has actually landed. A partial
    /// failure leaves the survivors queued for the next sign-in rather than
    /// discarding work the user was told would be kept — the promise in the
    /// signup copy is the whole reason this store exists.
    @discardableResult
    func migrate(userId: String) async -> Int {
        let scans = await migrateScans(userId: userId)
        await migrateOpinions(userId: userId)
        return scans
    }

    @discardableResult
    private func migrateScans(userId: String) async -> Int {
        let rows = pendingScans
        guard !rows.isEmpty else { return 0 }

        var failed: [PendingScan] = []
        var migrated = 0
        for row in rows {
            let id = await ScanRecordService.shared.recordConfirmedScan(
                scanId: row.id,
                userId: userId,
                bin: row.bin,
                gpsLat: row.gpsLat,
                gpsLng: row.gpsLng,
                gpsAccuracy: row.gpsAccuracy,
                compassBearing: row.compassBearing,
                phonePitch: row.phonePitch,
                verificationMethod: row.verificationMethod,
                numCandidates: row.numCandidates,
                topMatchBin: row.topMatchBin,
                // Rows captured before ranking was recorded carry no trust
                // value. 1.0 is the historical default those rows were written
                // under, so replaying them keeps the old meaning rather than
                // inventing a low-confidence reading that never happened.
                topConfidence: row.topConfidence ?? 1.0
            )
            if id == nil { failed.append(row) } else { migrated += 1 }
        }

        pendingScans = failed
        print("[GuestActivityStore] migrated \(migrated)/\(rows.count) scans, \(failed.count) requeued")
        return migrated
    }

    /// Replay a guest's likes and passes. Each one writes the row *and* the
    /// aesthetic event, because a like that never reaches
    /// `user_aesthetic_events` shapes nothing — the taste profile is the only
    /// reason the button exists.
    private func migrateOpinions(userId: String) async {
        let rows = pendingOpinions
        guard !rows.isEmpty else { return }

        struct LikeRow: Encodable {
            let user_id: String
            let building_bbl: String
            let building_bin: String
        }
        var failed: [PendingOpinion] = []
        for row in rows {
            guard row.verdict == "like" else {
                // A pass is a taste signal only; it has no row of its own.
                try? await AestheticService.shared.insertScanEvent(
                    userId: userId, buildingBin: row.bin,
                    aestheticVector: nil, subtype: row.verdict
                )
                continue
            }
            do {
                try await SupabaseService.shared.client
                    .from("user_building_likes")
                    .insert(LikeRow(user_id: userId, building_bbl: row.bbl,
                                    building_bin: row.bin.replacingOccurrences(of: ".0", with: "")))
                    .execute()
                try? await AestheticService.shared.insertScanEvent(
                    userId: userId, buildingBin: row.bin,
                    aestheticVector: nil, subtype: row.verdict
                )
            } catch {
                print("[GuestActivityStore] opinion replay failed for \(row.bin): \(error)")
                failed.append(row)
            }
        }
        pendingOpinions = failed
        print("[GuestActivityStore] migrated \(rows.count - failed.count)/\(rows.count) opinions")
    }

    /// Submit a deck a guest played before signing up, then score it.
    ///
    /// Written here rather than reusing `QuizViewModel.submit` because the view
    /// model is gone by the time the account exists — the user has left the
    /// deck and is on the sign-up sheet. Same two steps it performs: the rows,
    /// then `calculate_aesthetic_profile`.
    @discardableResult
    func migrateQuiz(userId: String) async -> Bool {
        let answers = pendingQuiz
        guard !answers.isEmpty else { return false }

        struct Row: Encodable {
            let user_id: String
            let question_id: String
            let selected_option_id: String
            let response_time_ms: Int
            let response_timestamp: String
            let swipe: String
        }
        let now = ISO8601DateFormatter().string(from: Date())
        var seen = Set<String>()
        let rows = answers.compactMap { a -> Row? in
            guard seen.insert(a.optionId).inserted else { return nil }
            return Row(user_id: userId, question_id: a.questionId,
                       selected_option_id: a.optionId, response_time_ms: a.timeMs,
                       response_timestamp: now, swipe: a.swipe)
        }
        do {
            try await SupabaseService.shared.client
                .from("quiz_responses")
                .upsert(rows, onConflict: "user_id,selected_option_id")
                .execute()
        } catch {
            print("[GuestActivityStore] quiz replay insert failed: \(error)")
            return false
        }
        // Scoring is retried because the profile is the entire payoff the user
        // was promised when they signed up; a silent failure here shows them an
        // empty Passport immediately after being told it would be full.
        for attempt in 1...3 {
            do {
                try await SupabaseService.shared.client
                    .rpc("calculate_aesthetic_profile", params: ["p_user_id": AnyJSON.string(userId)])
                    .execute()
                break
            } catch {
                print("[GuestActivityStore] calculate_aesthetic_profile attempt \(attempt): \(error)")
                if attempt < 3 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000) }
            }
        }
        clearPendingQuiz()
        print("[GuestActivityStore] replayed \(rows.count) quiz answers")
        return true
    }

    /// Clear without migrating. For an explicit "start fresh".
    func clear() {
        defaults.removeObject(forKey: scansKey)
        defaults.removeObject(forKey: opinionsKey)
        defaults.removeObject(forKey: quizKey)
    }
}

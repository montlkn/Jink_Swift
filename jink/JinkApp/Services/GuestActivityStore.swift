import Foundation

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

    // MARK: - Migration

    /// Replay everything into the new account, then clear.
    ///
    /// Rows are only dropped once their insert has actually landed. A partial
    /// failure leaves the survivors queued for the next sign-in rather than
    /// discarding work the user was told would be kept — the promise in the
    /// signup copy is the whole reason this store exists.
    @discardableResult
    func migrate(userId: String) async -> Int {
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

    /// Clear without migrating. For an explicit "start fresh".
    func clear() {
        defaults.removeObject(forKey: scansKey)
    }
}

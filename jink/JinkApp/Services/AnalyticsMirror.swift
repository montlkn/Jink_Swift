import Foundation
import Supabase
import UIKit

/// Mirrors every PostHog event into Postgres (`public.app_events` on MAIN).
///
/// PostHog is for reading dashboards. It is not the record: its free tier
/// expires events, its export is rate-limited, and none of it joins to
/// `profiles`, `walks`, or `user_aesthetic_events`. The beta's three numbers —
/// installs, first scan completed, week-one return — are computed in SQL from
/// this table (`v_beta_installs`, `v_beta_activation`, `v_beta_retention_w1`).
///
/// Everything here is best-effort and off the UI path. A dropped batch costs
/// rows, never a frame and never a user-visible error.
final class AnalyticsMirror {
    static let shared = AnalyticsMirror()

    /// Stable per-install id. Persisted, so it survives sign-out and the
    /// guest→account upgrade; regenerated only on delete-and-reinstall, which
    /// is exactly the semantics "installs" needs. It is the only denominator
    /// the client can honestly produce — a user id would miss every guest, and
    /// `identifierForVendor` is not stable across a full app removal either but
    /// is a device identifier we have no reason to collect.
    private let installId: String
    /// Read-only copy for other logs that need to join back to `app_events`
    /// cohorts (route stop ratings carry it for the guest->account uid change).
    var currentInstallId: String { installId }
    /// Per process launch. Sessions, not devices.
    private let sessionId = UUID().uuidString
    private let appVersion: String

    private let lock = NSLock()
    private var buffer: [Row] = []
    private var flushTask: Task<Void, Never>?
    private var failedAttempts = 0

    /// Batches are small and frequent rather than large and rare: a beta's
    /// whole dataset is a few thousand rows, and losing the tail of a session
    /// to a crash matters more than the request count.
    private static let maxBatch = 20
    private static let flushInterval: Duration = .seconds(20)
    /// Events buffered across a cold launch, capped so a device that is offline
    /// for a week does not grow an unbounded blob in UserDefaults.
    private static let maxPersisted = 500
    /// Consecutive failed flushes before the batch is abandoned.
    private static let maxAttempts = 5
    private static let pendingKey = "analytics_mirror_pending_v1"
    private static let installIdKey = "analytics_install_id_v1"

    private nonisolated struct Row: Codable {
        /// Client-generated identity for this event, stable across retries.
        ///
        /// The dedupe key used to be (install_id, session_id, event,
        /// occurred_at). That is content, not identity, and content collides:
        /// occurred_at has millisecond precision while real events fire faster
        /// than that. A multi-row INSERT fails atomically, so one collision
        /// killed the whole batch, the batch went back into the buffer, and the
        /// client retried the same doomed rows forever — three days of silence
        /// from an index added to make retries SAFE.
        let event_id: String
        let user_id: String?
        let install_id: String
        let session_id: String
        let event: String
        let props: [String: AnyCodableValue]
        let app_version: String?
        let platform: String
        let occurred_at: String
    }

    private init() {
        let defaults = UserDefaults.standard
        if let existing = defaults.string(forKey: Self.installIdKey) {
            installId = existing
        } else {
            let fresh = UUID().uuidString
            defaults.set(fresh, forKey: Self.installIdKey)
            installId = fresh
        }
        appVersion = [
            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
            Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
        ]
        .compactMap { $0 }
        .joined(separator: "+")

        // Anything buffered when the app was last killed. Restored before the
        // first new event so ordering is preserved.
        if let data = defaults.data(forKey: Self.pendingKey),
           let restored = try? JSONDecoder().decode([Row].self, from: data) {
            buffer = restored
            defaults.removeObject(forKey: Self.pendingKey)
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.flushNow(persistOnFailure: true)
        }
    }

    // MARK: - Recording

    /// Called from `PostHogService.capture`, so nothing has to be instrumented
    /// twice and the two stores can never disagree about what happened.
    func record(_ event: String, properties: [String: Any], userId: String?) {
        // Stamped on every row rather than at the call sites. Without it there
        // is no way to tell a simulator session from a real one after the fact,
        // and the two mean opposite things: the simulator has no VPS and no
        // camera, so it CANNOT complete a scan, and its failures are noise
        // while a device's are the product breaking. Five sub-second scan
        // abandons on 2026-09-21 could not be classified for exactly this
        // reason. `device` narrows it further — a model string separates the
        // field-test phone from the desk.
        var properties = properties
        properties["simulator"] = Self.isSimulator
        properties["device"] = Self.deviceModel

        let row = Row(
            event_id: UUID().uuidString,
            user_id: userId,
            install_id: installId,
            session_id: sessionId,
            event: event,
            props: properties.compactMapValues(AnyCodableValue.init(_:)),
            app_version: appVersion.isEmpty ? nil : appVersion,
            platform: "ios",
            // Millisecond precision matters: the table's dedupe index is
            // (install_id, session_id, event, occurred_at), so a coarser clock
            // would make two genuine back-to-back events collide and silently
            // drop one.
            occurred_at: Self.iso.string(from: Date())
        )

        lock.lock()
        buffer.append(row)
        let shouldFlushNow = buffer.count >= Self.maxBatch
        lock.unlock()

        if shouldFlushNow {
            flushNow(persistOnFailure: false)
        } else {
            scheduleFlush()
        }
    }

    // MARK: - Writing

    private func scheduleFlush() {
        lock.lock()
        defer { lock.unlock() }
        guard flushTask == nil else { return }
        flushTask = Task.detached(priority: .background) { [weak self] in
            try? await Task.sleep(for: Self.flushInterval)
            self?.lock.lock()
            self?.flushTask = nil
            self?.lock.unlock()
            self?.flushNow(persistOnFailure: false)
        }
    }

    private func flushNow(persistOnFailure: Bool) {
        lock.lock()
        let batch = buffer
        buffer = []
        lock.unlock()
        guard !batch.isEmpty else { return }

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            // The signed-in user, if any, resolved at send time rather than at
            // record time — a batch fired moments after signup should land
            // under the account. Anonymous (guest proxy) sessions count: that
            // uid is a real auth.users row and keeping it attached is what lets
            // a guest's pre-signup week-one return be measured at all.
            let sessionUserId = try? await SupabaseService.shared.client.auth.session.user.id.uuidString
            let rows = batch.map { row in
                Row(
                    event_id: row.event_id,
                    user_id: row.user_id ?? sessionUserId,
                    install_id: row.install_id,
                    session_id: row.session_id,
                    event: row.event,
                    props: row.props,
                    app_version: row.app_version,
                    platform: row.platform,
                    occurred_at: row.occurred_at
                )
            }
            do {
                try await SupabaseService.shared.client
                    .from("app_events")
                    .insert(rows)
                    .execute()
                self.lock.lock(); self.failedAttempts = 0; self.lock.unlock()
            } catch {
                print("[AnalyticsMirror] insert failed (\(rows.count) rows): \(error)")
                // Requeue for the next flush — but BOUNDED. An unbounded retry
                // of a batch the server will never accept is what turned one
                // bad row into three days of total data loss. After
                // `maxAttempts` the batch is dropped and the pipe keeps
                // flowing: losing a few events beats losing all of them, and a
                // stuck queue is invisible while a gap in the data is not.
                self.lock.lock()
                self.failedAttempts += 1
                if self.failedAttempts >= Self.maxAttempts {
                    print("[AnalyticsMirror] dropping \(rows.count) rows after \(self.failedAttempts) failed attempts")
                    self.failedAttempts = 0
                    self.lock.unlock()
                    return
                }
                self.buffer = Array((rows + self.buffer).suffix(Self.maxPersisted))
                let toPersist = self.buffer
                self.lock.unlock()
                if persistOnFailure, let data = try? JSONEncoder().encode(toPersist) {
                    UserDefaults.standard.set(data, forKey: Self.pendingKey)
                }
            }
        }
    }

    /// `targetEnvironment` is compile-time, so this is free and cannot be
    /// wrong the way a runtime guess off the model string can.
    private static let isSimulator: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }()

    /// The hardware identifier (`iPhone17,1`), not the marketing name. It is
    /// what `uname` reports and needs no lookup table that goes stale with
    /// every new phone — see the standing rule against hand-maintained
    /// vocabularies. Under the simulator this reports the HOST Mac, which is
    /// why `simulator` is recorded separately rather than inferred from here.
    private static let deviceModel: String = {
        var info = utsname()
        uname(&info)
        let machine = info.machine
        return withUnsafeBytes(of: machine) { raw in
            let bytes = raw.prefix(while: { $0 != 0 })
            return String(decoding: bytes, as: UTF8.self)
        }
    }()

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

/// Minimal JSON value so event properties survive the round trip to `jsonb`.
/// `[String: Any]` is not `Encodable`, and the alternative — stringifying every
/// property — would make numeric properties like `duration_ms` unusable in SQL
/// without a cast at every call site.
enum AnyCodableValue: Codable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([AnyCodableValue])

    init?(_ value: Any) {
        switch value {
        case let v as Bool: self = .bool(v)
        case let v as Int: self = .int(v)
        case let v as Double: self = .double(v)
        case let v as String: self = .string(v)
        case let v as [Any]:
            self = .array(v.compactMap(AnyCodableValue.init(_:)))
        default:
            // Silently dropping a property would be worse than dropping the
            // event: the row would look complete and be wrong.
            print("[AnalyticsMirror] unsupported property type: \(type(of: value))")
            return nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else { self = .array(try c.decode([AnyCodableValue].self)) }
    }
}

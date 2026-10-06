import Foundation
import Supabase

/// The one place XP is priced and spent.
///
/// XP existed for a long time as a number that only ever went up: every scan,
/// contribution and daily paid out, and the single sink in the whole app was a
/// 25-point map reveal buried inside the walk flow. A currency with no price
/// list is a score, and a score that nobody spends stops being read after the
/// first week.
///
/// Two rules shape everything here.
///
/// **Never charge for the core verb.** Scanning, walking and playing the daily
/// stay free forever. What XP buys is an *advantage* layered on top — knowing
/// where to point the camera, keeping the one stop you liked, eliminating a
/// wrong answer. Pricing the thing the app is for would rebuild the entry wall
/// the whole legibility pass exists to remove.
///
/// **Give the first one away.** Every sink has a daily free allowance, because
/// a mechanic nobody has performed cannot be a mechanic anybody wants to pay
/// for. The free ping teaches what a ping is; the price is for the second one.
@Observable
final class XPEconomy {
    static let shared = XPEconomy()

    /// What XP can be spent on. The raw value is the ledger `reason` prefix, so
    /// a spend is traceable in `xp_transactions` and the daily counters key off
    /// the same string.
    enum Sink: String, CaseIterable {
        case sonarPing = "sonar_ping"
        case quizHint = "quiz_hint"
        case routeReroll = "route_reroll"
        case stopLock = "stop_lock"

        /// Price in XP once the free allowance is gone.
        ///
        /// Calibrated against the earn rate, not picked for roundness: a new
        /// building scan is 50 and a perfect daily is 60, so an active day
        /// earns 150–250. Everything here costs a fraction of one scan, which
        /// is what keeps a spend an easy yes rather than a hoarding decision.
        var cost: Int {
            switch self {
            case .sonarPing:   return 25
            case .quizHint:    return 15
            case .routeReroll: return 15
            case .stopLock:    return 20
            }
        }

        /// How many are free each day. Zero means every use is paid.
        ///
        /// `stopLock` is zero here because its freebie is per-route rather than
        /// per-day — see `freeLockConsumed(routeId:)`.
        var freePerDay: Int {
            switch self {
            case .sonarPing:   return 1
            case .quizHint:    return 0
            case .routeReroll: return 3
            case .stopLock:    return 0
            }
        }

        /// Shown on the button when the next use is free.
        var freeLabel: String {
            switch self {
            case .sonarPing:   return "FREE PING"
            case .routeReroll: return "FREE"
            default:           return "FREE"
            }
        }
    }

    /// What happened when the user tried to spend.
    enum Outcome: Equatable {
        /// Covered by the daily allowance — nothing was deducted.
        case free(remaining: Int)
        /// Deducted. Carries the amount so the caller can toast it.
        case paid(Int)
        /// Not enough banked. Carries the shortfall, which is a far more
        /// useful thing to show than "insufficient XP".
        case short(by: Int)
        /// Signed out. Guests keep every free allowance — they just have no
        /// profile to deduct against.
        case needsAccount
    }

    // MARK: - Balance

    /// Last known `total_xp`. Nil until first read. Held here rather than
    /// re-fetched per button so several price labels on one screen don't each
    /// open their own round trip.
    private(set) var balance: Int? = nil

    private let defaults = UserDefaults.standard
    private let counterPrefix = "xp_spend_count_"
    private let freeLockPrefix = "xp_free_lock_"

    private init() {}

    @discardableResult
    func refreshBalance(userId: String?) async -> Int? {
        guard let userId else { balance = nil; return nil }
        struct Row: Decodable {
            let totalXp: Int
            enum CodingKeys: String, CodingKey { case totalXp = "total_xp" }
        }
        do {
            let rows: [Row] = try await SupabaseService.shared.client
                .from("profiles")
                .select("total_xp")
                .eq("id", value: userId)
                .execute()
                .value
            balance = rows.first?.totalXp
        } catch {
            print("[XPEconomy] balance read failed: \(error)")
        }
        return balance
    }

    // MARK: - Allowances

    /// The local day key. Matches `DailyQuizService.dayKey` on purpose: the
    /// daily puzzle and the daily allowances must roll over at the same moment
    /// or "today" means two different things on one screen.
    private func dayKey() -> String { DailyQuizService.dayKey() }

    private func usedToday(_ sink: Sink) -> Int {
        defaults.integer(forKey: counterPrefix + sink.rawValue + "_" + dayKey())
    }

    private func recordUse(_ sink: Sink) {
        let key = counterPrefix + sink.rawValue + "_" + dayKey()
        defaults.set(defaults.integer(forKey: key) + 1, forKey: key)
    }

    /// Free uses left today. Drives the button label, so it must be cheap.
    func freeRemaining(_ sink: Sink) -> Int {
        max(0, sink.freePerDay - usedToday(sink))
    }

    /// True when the next use costs nothing.
    /// v1 redesign: XP is no longer shown or spent. Every sink is free;
    /// earned XP still accrues server-side for scoring.
    static let spendingEnabled = false

    func isFree(_ sink: Sink) -> Bool { !Self.spendingEnabled || freeRemaining(sink) > 0 }

    /// What the next use of this sink will cost — 0 when free. The single
    /// value a price label should read.
    func nextCost(_ sink: Sink) -> Int { isFree(sink) ? 0 : sink.cost }

    // MARK: - Per-route lock freebie

    /// Locking is the one sink whose freebie is per-route rather than per-day,
    /// because a route is the unit the decision belongs to: the first "keep
    /// this one" on a walk teaches the mechanic, and the second is the one
    /// worth paying for. Keyed by route id, which is derived from the stop
    /// chain, so a rerolled route gets a fresh freebie only if its stops
    /// actually changed.
    func freeLockAvailable(routeId: String) -> Bool {
        !Self.spendingEnabled || !defaults.bool(forKey: freeLockPrefix + routeId)
    }

    private func consumeFreeLock(routeId: String) {
        defaults.set(true, forKey: freeLockPrefix + routeId)
    }

    // MARK: - Spend

    /// Spend on a sink, taking the daily allowance first.
    ///
    /// `context` is appended to the ledger reason so a spend says what it
    /// bought — `sonar_ping:40.7549,-73.9840`, `stop_lock:b:1001234` — rather
    /// than only that it happened. The refund path in `routeReroll` depends on
    /// nothing, so a failed build after a paid reroll must call `refund`.
    @discardableResult
    func spend(_ sink: Sink, userId: String?, context: String? = nil) async -> Outcome {
        if isFree(sink) {
            recordUse(sink)
            let left = freeRemaining(sink)
            PostHogService.shared.capture("xp_spend", properties: [
                "sink": sink.rawValue, "cost": 0, "free": true
            ])
            return .free(remaining: left)
        }

        guard let userId else { return .needsAccount }

        let current: Int?
        if let cached = balance { current = cached }
        else { current = await refreshBalance(userId: userId) }
        if let current, current < sink.cost {
            return .short(by: sink.cost - current)
        }

        let reason = context.map { "\(sink.rawValue):\($0)" } ?? sink.rawValue
        let ok = await ProgressService.shared.deductXP(
            userId: userId, amount: sink.cost, reason: reason
        )
        guard ok else {
            // deductXP does its own balance check, so a false here after our
            // own check passed means the cached balance was stale. Re-read so
            // the next attempt prices honestly.
            let fresh = await refreshBalance(userId: userId) ?? 0
            return .short(by: max(1, sink.cost - fresh))
        }

        recordUse(sink)
        balance = (balance ?? sink.cost) - sink.cost
        PostHogService.shared.capture("xp_spend", properties: [
            "sink": sink.rawValue, "cost": sink.cost, "free": false
        ])
        return .paid(sink.cost)
    }

    /// Spend a lock, honouring the per-route freebie before the daily path.
    ///
    /// Separate entry point rather than a flag on `spend` because the freebie
    /// it consults is keyed on the route, and folding two different allowance
    /// scopes into one function is how one of them ends up silently ignored.
    @discardableResult
    func spendLock(routeId: String, stopId: String, userId: String?) async -> Outcome {
        if freeLockAvailable(routeId: routeId) {
            consumeFreeLock(routeId: routeId)
            PostHogService.shared.capture("xp_spend", properties: [
                "sink": Sink.stopLock.rawValue, "cost": 0, "free": true
            ])
            return .free(remaining: 0)
        }
        return await spend(.stopLock, userId: userId, context: stopId)
    }

    /// Hand back a free use that bought nothing.
    ///
    /// The XP refund had an invisible hole: a free ping that found nothing
    /// refunded zero XP, correctly, and still burned the day's only free use.
    /// The user paid in the currency the allowance is denominated in and got
    /// nothing, which is the same wrong as a lost 25 XP — it just doesn't show
    /// up in the ledger, which is exactly why it went unnoticed.
    ///
    /// Floors at zero so a double refund cannot mint allowance.
    func refundFreeUse(_ sink: Sink) {
        let key = counterPrefix + sink.rawValue + "_" + dayKey()
        let used = defaults.integer(forKey: key)
        guard used > 0 else { return }
        defaults.set(used - 1, forKey: key)
    }

    /// Undo whatever `spend` actually charged, free or paid.
    ///
    /// One call site for "that produced nothing", so a caller cannot refund
    /// the XP and forget the allowance — the bug this exists to prevent.
    func refund(_ outcome: Outcome, sink: Sink, userId: String?) async {
        switch outcome {
        case .free:
            refundFreeUse(sink)
        case .paid:
            await refund(sink, userId: userId)
        case .short, .needsAccount:
            break
        }
    }

    /// Give XP back when the thing it bought failed to arrive. Only the reroll
    /// path can fail after payment, and a user charged for a route that never
    /// built would be right to stop trusting the number.
    func refund(_ sink: Sink, userId: String?) async {
        guard let userId else { return }
        await ProgressService.shared.awardXP(
            userId: userId, amount: sink.cost, reason: "refund:" + sink.rawValue
        )
        balance = (balance ?? 0) + sink.cost
    }
}

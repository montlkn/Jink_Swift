import Foundation
import CoreLocation

/// The ping: spend XP, get pointed at five buildings near you that you have
/// never scanned, ranked against your own taste vector.
///
/// This is the only XP sink that pays itself back. Everything else drains the
/// balance; a ping costs 25 and puts five 50-point scans within a few minutes'
/// walk, so spending is how the number goes *up*. That loop is what makes XP
/// circulate instead of accumulating — a currency nobody spends is a score.
///
/// Deliberately temporary. A permanent reveal is a map unlock, bought once and
/// never thought about again; a ping that fades is a thing you do, repeatedly,
/// the way you actually use a map. The highlight expires on its own and the
/// pins return to their ordinary tier.
///
/// The ranking is not new work. `KitCanonService.fetchCanon` already fuses
/// proximity with the user's aesthetic vector and returns its editorial picks;
/// this filters that by what the user has not scanned and takes the nearest
/// five. Building a second ranker beside the one the map already trusts would
/// be two answers to one question.
@Observable
final class SonarService {
    static let shared = SonarService()

    /// How long a ping stays lit. Long enough to walk a block or two, short
    /// enough that it is never mistaken for a permanent layer.
    static let duration: TimeInterval = 10 * 60

    /// How far out to look. Tight on purpose — a ping is "what's around this
    /// corner", and a hit 900m away is a walk, not a redirect.
    private let radiusMeters = 500

    /// How many buildings a ping lights up.
    private let targetCount = 5

    /// Clean BINs currently lit. Empty when no ping is active.
    private(set) var litBins: Set<String> = []
    /// When the current ping fades. Nil when nothing is lit.
    private(set) var expiresAt: Date? = nil
    private(set) var isPinging = false

    private var expiryTask: Task<Void, Never>? = nil

    private init() {}

    var isActive: Bool {
        guard let expiresAt else { return false }
        return expiresAt > Date() && !litBins.isEmpty
    }

    /// Seconds left, for the button's countdown. Zero when inactive.
    var secondsRemaining: Int {
        guard let expiresAt else { return 0 }
        return max(0, Int(expiresAt.timeIntervalSinceNow))
    }

    /// Run a ping. Returns the buildings lit, nearest first, or an empty array
    /// when there was nothing unscanned nearby.
    ///
    /// The caller is responsible for having charged for it. Keeping the price
    /// out of here means the free daily ping and a paid one run the exact same
    /// code path, which is the only way to be sure the free one is not a
    /// second-class version of the thing being sold.
    @discardableResult
    func ping(
        near coord: CLLocationCoordinate2D,
        userId: String?,
        userVector: [Double]?
    ) async -> [Building] {
        isPinging = true
        defer { isPinging = false }

        // What the user has already logged. A ping that pointed at a building
        // in their own passport would be worse than no ping — it would read as
        // the app not knowing what they had done.
        let scanned: Set<String> = await {
            guard let userId else { return [] }
            return await ScanQueryService.shared.scannedBins(userId: userId)
        }()
        let scannedClean = Set(scanned.map { $0.replacingOccurrences(of: ".0", with: "") })

        guard let canon = await KitCanonService.shared.fetchCanon(
            near: (lat: coord.latitude, lng: coord.longitude),
            radiusMeters: radiusMeters,
            userVector: userVector
        ) else {
            return []
        }

        let origin = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let picks = canon.picks
        let ranked = canon.buildings
            .filter { b in
                let clean = b.bin.replacingOccurrences(of: ".0", with: "")
                return !scannedClean.contains(clean) && b.latitude != nil && b.longitude != nil
            }
            .sorted { a, b in
                // A pick beats a non-pick; within a tier, nearer wins. That
                // ordering is the whole product claim — "worth your attention,
                // and close" — so it is two comparisons, not a blended score
                // nobody can explain when it looks wrong.
                let aPick = picks.contains(a.bin)
                let bPick = picks.contains(b.bin)
                if aPick != bPick { return aPick }
                let da = CLLocation(latitude: a.latitude ?? 0, longitude: a.longitude ?? 0).distance(from: origin)
                let db = CLLocation(latitude: b.latitude ?? 0, longitude: b.longitude ?? 0).distance(from: origin)
                return da < db
            }
            .prefix(targetCount)

        let result = Array(ranked)
        guard !result.isEmpty else { return [] }

        litBins = Set(result.map { $0.bin.replacingOccurrences(of: ".0", with: "") })
        let until = Date().addingTimeInterval(Self.duration)
        expiresAt = until
        scheduleExpiry(at: until)

        PostHogService.shared.capture("sonar_ping", properties: [
            "count": result.count,
            "picks": result.filter { picks.contains($0.bin) }.count
        ])
        return result
    }

    /// Clear early — used when the user pings again before the last one faded.
    func clear() {
        expiryTask?.cancel()
        expiryTask = nil
        litBins = []
        expiresAt = nil
    }

    private func scheduleExpiry(at date: Date) {
        expiryTask?.cancel()
        expiryTask = Task { @MainActor [weak self] in
            let seconds = max(0, date.timeIntervalSinceNow)
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.litBins = []
            self?.expiresAt = nil
        }
    }
}

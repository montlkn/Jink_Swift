import Foundation
import Supabase

/// "Unusual for THIS block" — the map's anomaly layer.
///
/// Kept as its own keyed lookup rather than as a column on the map RPCs. The
/// eight map RPCs return `SETOF building_row` with explicit column lists, so
/// adding an attribute to that composite type breaks all eight at once and
/// needs a coordinated redeploy. One extra call per viewport costs less than
/// that coupling.
///
/// The server returns a BAND and a sentence, never the sigma values behind
/// them — same rule as every other ranking surface here.
@Observable
final class AnomalyBandService {
    static let shared = AnomalyBandService()
    private init() {}

    struct Band: Decodable {
        let bin: String
        let anomalyBand: String?
        let anomalyReason: String?
        enum CodingKeys: String, CodingKey {
            case bin
            case anomalyBand = "anomaly_band"
            case anomalyReason = "anomaly_reason"
        }
    }

    /// bin -> band. Session cache: a building's relationship to its block does
    /// not change while the app is open.
    private(set) var bands: [String: String] = [:]
    private(set) var reasons: [String: String] = [:]
    /// In-flight chunk fetches, keyed by their first bin. A second caller for
    /// the same bins AWAITS the running task rather than being turned away —
    /// the previous skip-and-return handed it nothing and never retried, so a
    /// pin's ebb appeared "on some later recompute, maybe".
    private var inFlight: [String: Task<Void, Never>] = [:]

    /// Fetch bands for bins not already known. Silent on failure: this is a
    /// decoration, and a map that renders without it is correct, just plainer.
    @MainActor
    func load(bins: [String]) async {
        let wanted = Set(bins.map { $0.replacingOccurrences(of: ".0", with: "") })
            .subtracting(bands.keys)
        guard !wanted.isEmpty else { return }

        // The RPC caps at 500 per call server-side; chunk rather than let the
        // tail be silently dropped. Sorted so chunk boundaries are stable.
        let chunks = Array(wanted).sorted().chunked(into: 500)

        for chunk in chunks {
            guard let first = chunk.first else { continue }
            if let running = inFlight[first] {
                await running.value
                continue
            }
            let task = Task { @MainActor in
                guard let rows: [Band] = try? await SupabaseService.shared.buildingsClient
                    .rpc("anomaly_bands", params: ["p_bins": AnyJSON.array(chunk.map { .string($0) })])
                    .execute()
                    .value
                else { return }

                for row in rows {
                    let key = row.bin.replacingOccurrences(of: ".0", with: "")
                    // A nil band means "not measured" — 1,360 buildings have no
                    // neighbours recorded. Stored so we stop asking, but it is
                    // never a claim about the building; `band(for:)` hides
                    // everything that isn't "high".
                    bands[key] = row.anomalyBand ?? "low"
                    if let reason = row.anomalyReason { reasons[key] = reason }
                }
            }
            inFlight[first] = task
            await task.value
            inFlight[first] = nil
        }
    }

    /// Only "high" is surfaced. Returning the band verbatim meant every pin
    /// flipped nil -> "low" on first fold-in, which changed BuildingPinMeta for
    /// ~95% of annotations and defeated the Equatable early-out in the
    /// annotation diff — a full visual restyle one network round-trip after the
    /// map had already settled. Now ~4.3% of pins change and the rest are
    /// untouched.
    func band(for bin: String) -> String? {
        let v = bands[bin.replacingOccurrences(of: ".0", with: "")]
        return v == "high" ? v : nil
    }

    /// The stored band as-is ("high" | "mid" | "low"), nil until loaded. For
    /// scoring (sticker rarity), not for the map, which only shows "high".
    func rawBand(for bin: String) -> String? {
        bands[bin.replacingOccurrences(of: ".0", with: "")]
    }

    func reason(for bin: String) -> String? {
        reasons[bin.replacingOccurrences(of: ".0", with: "")]
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map {
            Array(self[$0 ..< Swift.min($0 + size, count)])
        }
    }
}

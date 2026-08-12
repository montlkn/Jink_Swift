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
    private var inFlight: Set<String> = []

    /// Fetch bands for bins not already known. Silent on failure: this is a
    /// decoration, and a map that renders without it is correct, just plainer.
    @MainActor
    func load(bins: [String]) async {
        let wanted = Set(bins.map { $0.replacingOccurrences(of: ".0", with: "") })
            .subtracting(bands.keys)
            .subtracting(inFlight)
        guard !wanted.isEmpty else { return }

        // The RPC caps at 500 per call server-side; chunk rather than let the
        // tail be silently dropped.
        let chunks = Array(wanted).chunked(into: 500)
        inFlight.formUnion(wanted)
        defer { inFlight.subtract(wanted) }

        for chunk in chunks {
            guard let rows: [Band] = try? await SupabaseService.shared.buildingsClient
                .rpc("anomaly_bands", params: ["p_bins": AnyJSON.array(chunk.map { .string($0) })])
                .execute()
                .value
            else { continue }

            for row in rows {
                // A nil band means "not measured" — 1,360 buildings have no
                // neighbours recorded. Store it as low so we stop asking, but
                // never render it as a claim about the building.
                bands[row.bin] = row.anomalyBand ?? "low"
                if let reason = row.anomalyReason { reasons[row.bin] = reason }
            }
        }
    }

    func band(for bin: String) -> String? {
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

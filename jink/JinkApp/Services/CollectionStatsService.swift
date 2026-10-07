import Foundation
import Supabase

/// Numbers for the Collected page that only exist because people scan:
/// how many people have each building, and how far along each set is.
///
/// Backed by two aggregate RPCs on BUILDINGS
/// (supabase/migrations/20261007_collection_stats_BUILDINGS_DB.sql). Both
/// fail silently: before the SQL runs, stickers show no collector line and
/// sets show a plain count with no total.
@Observable
final class CollectionStatsService {
    static let shared = CollectionStatsService()
    private init() {}

    /// bin -> distinct collectors.
    private(set) var collectors: [String: Int] = [:]
    /// bin -> historic district, for buildings that sit in one.
    private(set) var districts: [String: String] = [:]
    /// "district|Name" / "architect|Name" -> set size.
    private(set) var setTotals: [String: Int] = [:]

    private var loadedBins: Set<String> = []

    private struct CollectorRow: Decodable { let bin: String; let collectors: Int }
    private struct TotalRow: Decodable { let kind: String; let name: String; let total: Int }

    static func clean(_ bin: String) -> String { bin.replacingOccurrences(of: ".0", with: "") }

    @MainActor
    func load(collected: [ScannedBuilding]) async {
        let bins = Set(collected.map { Self.clean($0.bin) })
        let fresh = bins.subtracting(loadedBins)
        guard !fresh.isEmpty else { return }
        loadedBins.formUnion(fresh)
        let client: SupabaseClient = SupabaseService.shared.buildingsClient
        let binArray: AnyJSON = .array(Array(fresh).sorted().map { AnyJSON.string($0) })

        if let rows: [CollectorRow] = try? await client
            .rpc("collector_counts", params: ["p_bins": binArray] as [String: AnyJSON])
            .execute().value {
            for r in rows { collectors[Self.clean(r.bin)] = r.collectors }
        }

        // District membership comes from the building rows themselves.
        for b in await BuildingQueryService.shared.buildings(bins: Array(fresh)) {
            if let d = b.historicDistrict?.trimmingCharacters(in: .whitespaces), !d.isEmpty {
                districts[Self.clean(b.bin)] = d
            }
        }

        let allDistricts = Set(districts.values)
        let allArchitects = Set(collected.compactMap { Self.architect($0.architect) })
        let totalsParams: [String: AnyJSON] = [
            "p_districts": .array(allDistricts.sorted().map { AnyJSON.string($0) }),
            "p_architects": .array(allArchitects.sorted().map { AnyJSON.string($0) }),
        ]
        if let rows: [TotalRow] = try? await client
            .rpc("collection_set_totals", params: totalsParams)
            .execute().value {
            for r in rows { setTotals["\(r.kind)|\(r.name)"] = r.total }
        }
    }

    static func architect(_ raw: String?) -> String? {
        guard let a = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !a.isEmpty, a.lowercased() != "unknown" else { return nil }
        return a
    }

    struct CollectionSet: Identifiable {
        enum Kind: String { case district, architect }
        let kind: Kind
        let name: String
        let collected: Int
        /// Nil until the totals RPC exists, or when the set is too big to be
        /// a goal (a 2,000-building district is a place, not a set).
        let total: Int?
        var id: String { "\(kind.rawValue)|\(name)" }
    }

    func isMember(_ b: ScannedBuilding, of set: CollectionSet) -> Bool {
        switch set.kind {
        case .district:  return districts[Self.clean(b.bin)] == set.name
        case .architect: return Self.architect(b.architect) == set.name
        }
    }

    /// Sets the user has started: a historic district with one or more of
    /// their stickers, or an architect with two or more. Biggest first.
    func sets(for collected: [ScannedBuilding]) -> [CollectionSet] {
        var byDistrict: [String: Int] = [:]
        var byArchitect: [String: Int] = [:]
        for b in collected {
            if let d = districts[Self.clean(b.bin)] { byDistrict[d, default: 0] += 1 }
            if let a = Self.architect(b.architect) { byArchitect[a, default: 0] += 1 }
        }
        func total(_ kind: CollectionSet.Kind, _ name: String) -> Int? {
            guard let t = setTotals["\(kind.rawValue)|\(name)"], t <= 150 else { return nil }
            return t
        }
        let d = byDistrict.map { CollectionSet(kind: .district, name: $0.key, collected: $0.value, total: total(.district, $0.key)) }
        let a = byArchitect.filter { $0.value >= 2 }
            .map { CollectionSet(kind: .architect, name: $0.key, collected: $0.value, total: total(.architect, $0.key)) }
        return (d + a).sorted { $0.collected > $1.collected }
    }
}

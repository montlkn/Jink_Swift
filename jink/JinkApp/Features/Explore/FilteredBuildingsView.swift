import SwiftUI
import Supabase
import CoreLocation

// MARK: - ViewModel

/// One row of a filtered list: the building plus the ranking facts the RPC
/// picked it by (archetype lists only — nil for plain column filters).
struct FilteredRow: Identifiable {
    let building: Building
    let fit: Double?
    let distanceM: Double?
    var id: String { building.bin }
}

@Observable
final class FilteredBuildingsViewModel {
    var rows: [FilteredRow] = []
    var isLoading = false
    var errorMessage: String? = nil

    /// Session cache keyed by "field|value" — filter results are deterministic
    /// per query, so revisits render instantly with zero network. (Distances
    /// freeze at first fetch; fine at session scale.)
    @MainActor private static var cache: [String: [FilteredRow]] = [:]

    private static let rowColumns = "bin, building_name, address, architect, style, year_built, primary_aesthetic, borough, geocoded_lat, geocoded_lng, normalized_profile"

    @MainActor
    func load(field: String, value: String, userLat: Double? = nil, userLng: Double? = nil) async {
        let cacheKey = "\(field)|\(value)"
        if let hit = Self.cache[cacheKey] {
            rows = hit
            return
        }
        isLoading = true
        defer {
            isLoading = false
            if !rows.isEmpty { Self.cache[cacheKey] = rows }
        }
        do {
            if field == "Archetype" {
                try await loadArchetype(value, userLat: userLat, userLng: userLng)
                return
            }

            // Map human-facing field names to DB column names
            let column = Self.columnName(for: field)

            let data: PostgrestResponse<[Building]>
            if column == "year_built" {
                // year_built is numeric — use eq rather than ilike
                data = try await SupabaseService.shared.buildingsClient
                    .from("buildings_full_merge_scanning")
                    .select(Self.rowColumns)
                    .eq(column, value: value)
                    .not("building_name", operator: .is, value: AnyJSON.null)
                    .neq("building_name", value: "")
                    .neq("building_name", value: "0")
                    .limit(100)
                    .execute()
            } else {
                data = try await SupabaseService.shared.buildingsClient
                    .from("buildings_full_merge_scanning")
                    .select(Self.rowColumns)
                    .ilike(column, pattern: "%\(value)%")
                    .not("building_name", operator: .is, value: AnyJSON.null)
                    .neq("building_name", value: "")
                    .neq("building_name", value: "0")
                    .limit(100)
                    .execute()
            }

            rows = try JSONDecoder().decode([Building].self, from: data.data)
                .map { FilteredRow(building: $0, fit: nil, distanceM: nil) }
        } catch {
            errorMessage = error.localizedDescription
            print("[FilteredBuildingsViewModel] Error: \(error)")
        }
    }

    /// Fit / distance columns riding alongside the Building fields in each
    /// `buildings_by_archetype` row.
    private struct ArchetypeMeta: Decodable {
        let fit: Double?
        let distanceM: Double?
        enum CodingKeys: String, CodingKey {
            case fit
            case distanceM = "distance_m"
        }
    }

    /// Archetype taps come from the aesthetic ledger with a display name
    /// ("Pop Culturalist"). The `buildings_by_archetype` RPC matches the
    /// snake_case `primary_aesthetic` value and ranks server-side: strongest
    /// fit first, nearest among equals — so the list is the archetype's true
    /// citywide canon, not an arbitrary subset.
    private func loadArchetype(_ displayName: String, userLat: Double?, userLng: Double?) async throws {
        let key = displayName.lowercased().replacingOccurrences(of: " ", with: "_")
        var params: [String: AnyJSON] = [
            "archetype": .string(key),
            "match_count": .integer(10)
        ]
        if let userLat, let userLng {
            params["user_lat"] = .double(userLat)
            params["user_lng"] = .double(userLng)
        }
        let data = try await SupabaseService.shared.buildingsClient
            .rpc("buildings_by_archetype", params: params)
            .execute()
            .data
        let decoder = JSONDecoder()
        let buildings = try decoder.decode([Building].self, from: data)
        let metas = try decoder.decode([ArchetypeMeta].self, from: data)
        rows = zip(buildings, metas).map { b, m in
            FilteredRow(building: b, fit: m.fit, distanceM: m.distanceM)
        }
    }

    private static func columnName(for field: String) -> String {
        switch field {
        case "Architect":    return "architect"
        case "Style":        return "style"
        case "Materials":    return "mat_prim"
        case "Use":          return "building_type"
        case "Year Built":   return "year_built"
        case "Archetype":    return "primary_aesthetic"
        default:             return field.lowercased()
        }
    }
}

// MARK: - Filter Identifier (Identifiable for .sheet(item:))

struct BuildingFilter: Identifiable {
    let id = UUID()
    let field: String   // Human-readable field name, e.g. "Architect"
    let value: String   // The value to filter by
}

// MARK: - View

struct FilteredBuildingsView: View {
    let filter: BuildingFilter

    @State private var vm = FilteredBuildingsViewModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(LocationService.self) private var locationService

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TerminalHeader(
                    title: filter.field.uppercased(),
                    count: vm.rows.isEmpty ? nil : vm.rows.count,
                    backAction: { dismiss() },
                    context: .sheet
                )

                // The filter value as a call-sign line under the header, with
                // the ranking rule spelled out so the order is never a mystery.
                HStack(spacing: 6) {
                    if filter.field == "Archetype" {
                        Circle()
                            .fill(AppColors.archetypeColor(for: filter.value))
                            .frame(width: 6, height: 6)
                    }
                    Text(filter.value.uppercased())
                        .font(.appMonospacedCaption(size: 9, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    if filter.field == "Archetype" {
                        Text("STRONGEST FIRST")
                            .font(.appMonospacedCaption(size: 8, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)

                content
            }
            .background(Color(.systemBackground))
            .toolbar(.hidden, for: .navigationBar)
        }
        .task {
            let coord = locationService.location?.coordinate
            await vm.load(
                field: filter.field, value: filter.value,
                userLat: coord?.latitude, userLng: coord?.longitude
            )
        }
    }

    @ViewBuilder
    private var content: some View {
        if vm.isLoading {
            DossierLoadingRegister(caption: "READING THE RECORD — 35K STRUCTURES")
        } else if vm.rows.isEmpty {
            VStack(spacing: 8) {
                Text("NOTHING ON FILE")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(.secondary)
                Text("No structures in the record match this entry.")
                    .font(.appCaption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(vm.rows.enumerated()), id: \.element.id) { index, row in
                        Group {
                            NavigationLink {
                                BuildingInfoView(
                                    bin: row.building.bin,
                                    name: row.building.displayName,
                                    address: row.building.address ?? "",
                                    latitude: row.building.latitude,
                                    longitude: row.building.longitude
                                )
                            } label: {
                                DossierBuildingRow(
                                    building: row.building,
                                    distanceM: row.distanceM,
                                    badgePct: row.fit.map { min(99, Int($0.rounded())) },
                                    badgeLabel: "FIT"
                                )
                            }
                            .buttonStyle(.plain)

                            Divider()
                        }
                        .staggeredReveal(index: index)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

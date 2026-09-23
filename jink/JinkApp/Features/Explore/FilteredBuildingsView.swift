import SwiftUI
import Supabase
import CoreLocation

// MARK: - ViewModel

/// One row of a filtered list: the building plus the ranking facts the RPC
/// picked it by (archetype lists only — nil for plain column filters).
struct FilteredRow: Identifiable {
    let building: Building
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
                    .select("bin, building_name, address, geocoded_lat, geocoded_lng")
                    .eq(column, value: value)
                    .not("building_name", operator: .is, value: AnyJSON.null)
                    .neq("building_name", value: "")
                    .neq("building_name", value: "0")
                    .limit(100)
                    .execute()
            } else {
                // Normalise value: lowercase, trim, and for multi-valued fields
                // (e.g. materials "Brick, Stone") match the first token so we find
                // rows where the token is one of many. Wrap in %…% so the match
                // tolerates trailing qualifiers ("Neo-Renaissance Revival").
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                let firstToken = trimmed.split(separator: ",").first.map(String.init) ?? trimmed
                let needle = firstToken.trimmingCharacters(in: .whitespaces).lowercased()
                let pattern = "%\(needle)%"
                data = try await SupabaseService.shared.buildingsClient
                    .from("buildings_full_merge_scanning")
                    .select("bin, building_name, address, geocoded_lat, geocoded_lng")
                    .ilike(column, pattern: pattern)
                    .not("building_name", operator: .is, value: AnyJSON.null)
                    .neq("building_name", value: "")
                    .neq("building_name", value: "0")
                    .limit(100)
                    .execute()
            }

            let decoder = JSONDecoder()
            buildings = try decoder.decode([Building].self, from: data.data)
        } catch {
            errorMessage = error.userMessage
            print("[FilteredBuildingsViewModel] Error: \(error)")
        }
    }

    /// Fit / distance columns riding alongside the Building fields in each
    /// `buildings_by_archetype` row.
    private struct ArchetypeMeta: Decodable {
        let distanceM: Double?
        enum CodingKeys: String, CodingKey {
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
            FilteredRow(building: b, distanceM: m.distanceM)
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
                BottomSheetHeader(
                    title: filter.field.uppercased(),
                    subtitle: filter.value.uppercased(),
                    showBackButton: false
                )

                if vm.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, 40)
                } else if vm.buildings.isEmpty {
                    Text("No records found.")
                        .font(.appCaption.monospaced())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, 40)
                } else {
                    List(vm.buildings) { building in
                        NavigationLink(destination: BuildingInfoView(
                            bin: building.bin,
                            name: building.displayName,
                            address: building.address ?? "",
                            latitude: building.latitude,
                            longitude: building.longitude
                        )) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(building.displayName)
                                    .font(.appSubheadlineBold)
                                if let addr = building.address, !addr.isEmpty {
                                    Text(addr)
                                        .font(.appCaption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listStyle(.plain)
                }
            }
        }
    }
}

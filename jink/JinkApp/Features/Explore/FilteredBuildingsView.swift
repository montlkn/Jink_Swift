import SwiftUI
import Supabase

// MARK: - ViewModel

@Observable
final class FilteredBuildingsViewModel {
    var buildings: [Building] = []
    var isLoading = false
    var errorMessage: String? = nil

    func load(field: String, value: String) async {
        isLoading = true
        defer { isLoading = false }
        do {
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
            errorMessage = error.localizedDescription
            print("[FilteredBuildingsViewModel] Error: \(error)")
        }
    }

    private static func columnName(for field: String) -> String {
        switch field {
        case "Architect":    return "architect"
        case "Style":        return "style"
        case "Materials":    return "mat_prim"
        case "Use":          return "building_type"
        case "Year Built":   return "year_built"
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
            .terminalHeaderScreenChrome()
        }
        .task { await vm.load(field: filter.field, value: filter.value) }
    }
}

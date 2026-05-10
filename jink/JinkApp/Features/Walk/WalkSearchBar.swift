import SwiftUI
import CoreLocation

struct WalkSearchBar: View {
    @Binding var isActive: Bool
    let onSelectBuilding: (Building) -> Void
    var onSubmitQuery: ((String) -> Void)? = nil

    @Environment(LocationService.self) private var locationService
    @State private var text = ""
    @State private var vm = ExploreViewModel()
    @State private var debounceTask: Task<Void, Never>? = nil
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.appCaption)

                TextField("Search buildings, styles, architects...", text: $text)
                    .font(.appFootnote)
                    .focused($fieldFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
                    .onSubmit {
                        guard !text.isEmpty else { return }
                        let submitted = text
                        text = ""
                        vm.searchSuggestions = []
                        fieldFocused = false
                        onSubmitQuery?(submitted)
                    }

                if !text.isEmpty {
                    Button {
                        text = ""
                        vm.searchSuggestions = []
                        fieldFocused = false
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 56)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.1), lineWidth: 1))
            .shadow(color: .black.opacity(0.05), radius: 4, y: 2)

            if !vm.searchSuggestions.isEmpty && !text.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(vm.searchSuggestions.prefix(5).enumerated()), id: \.element.id) { index, building in
                        Button {
                            onSelectBuilding(building)
                            text = ""
                            vm.searchSuggestions = []
                            fieldFocused = false
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "building.2")
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(building.displayName)
                                        .font(.appFootnoteBold)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let style = building.style ?? building.primaryAesthetic {
                                        Text(style)
                                            .font(.appCaption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer()

                                if let coord = locationService.location?.coordinate,
                                   let lat = building.latitude, let lng = building.longitude {
                                    let dist = CLLocation(latitude: lat, longitude: lng)
                                        .distance(from: CLLocation(latitude: coord.latitude, longitude: coord.longitude))
                                    Text(dist < 1000
                                         ? String(format: "%.0fm", dist)
                                         : String(format: "%.1fkm", dist / 1000))
                                        .font(.appMonospacedCaption(size: 10))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)

                        if index < min(vm.searchSuggestions.count, 5) - 1 {
                            Divider().padding(.leading, 46)
                        }
                    }
                }
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                .padding(.top, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: vm.searchSuggestions.isEmpty)
        .onChange(of: fieldFocused) { _, focused in
            withAnimation(.easeInOut(duration: 0.2)) {
                isActive = focused || !text.isEmpty
            }
        }
        .onChange(of: text) { _, newValue in
            withAnimation(.easeInOut(duration: 0.2)) {
                isActive = !newValue.isEmpty || fieldFocused
            }
            debounceTask?.cancel()
            guard !newValue.isEmpty else { vm.searchSuggestions = []; return }
            debounceTask = Task {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
                await vm.quickSearch(query: newValue)
            }
        }
    }
}

import SwiftUI
import MapKit

// MARK: - SearchSuggestionsView
//
// Predictive dropdown shown inside the pinned KitAskBar, directly under
// the search field, while it's focused and either (a) text is empty (recents
// only) or (b) text.count >= 2 and no results are showing yet. Three lanes,
// in priority order: building/name matches, query completions, recents.
// Capped at ~6 rows total. Matches the app's row language — .thinMaterial,
// compact ~40pt rows, NO leading edge accent bars (CLAUDE.md rule).

struct SearchSuggestionsView: View {
    let vm: ExploreViewModel
    let query: String

    /// Building suggestion tapped — recenter + hydrate selection.
    let onSelectBuilding: (Building) -> Void
    /// Completion / recent text tapped — set search text and run it.
    let onSelectQuery: (String) -> Void

    private let maxRows = 6

    private var buildingRows: [Building] {
        Array(vm.searchSuggestions.prefix(maxRows))
    }

    private var completionRows: [String] {
        guard buildingRows.count < maxRows else { return [] }
        return Array(vm.suggestedCompletions.prefix(maxRows - buildingRows.count))
    }

    private var recentRows: [String] {
        let budget = maxRows - buildingRows.count - completionRows.count
        guard budget > 0 else { return [] }
        // When there's text, filter recents by prefix so they stay relevant.
        let pool = query.isEmpty
            ? vm.recentSearches
            : vm.recentSearches.filter { $0.localizedCaseInsensitiveContains(query) }
        return Array(pool.prefix(budget))
    }

    private var isEmpty: Bool {
        buildingRows.isEmpty && completionRows.isEmpty && recentRows.isEmpty
    }

    var body: some View {
        if !isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(buildingRows) { building in
                    SuggestionRow(
                        icon: "building.columns",
                        title: building.displayName,
                        subtitle: building.style ?? building.primaryAesthetic
                    ) {
                        onSelectBuilding(building)
                    }
                }
                ForEach(completionRows, id: \.self) { completion in
                    SuggestionRow(icon: "magnifyingglass", title: completion, subtitle: nil) {
                        onSelectQuery(completion)
                    }
                }
                ForEach(recentRows, id: \.self) { recent in
                    SuggestionRow(icon: "clock", title: recent, subtitle: nil) {
                        onSelectQuery(recent)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            .transition(.opacity)
        }
    }
}

private struct SuggestionRow: View {
    let icon: String
    let title: String
    let subtitle: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.appCaptionSemi)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)

                if let subtitle, !subtitle.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.appFootnoteBold).foregroundStyle(.primary).lineLimit(1)
                        Text(subtitle).font(.appCaption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else {
                    Text(title).font(.appFootnoteBold).foregroundStyle(.primary).lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .frame(height: 38)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Plain rows on hairlines, like every list in the app.
            .overlay(alignment: .bottom) {
                Rectangle().fill(AppColors.ink.hairline.opacity(0.5)).frame(height: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

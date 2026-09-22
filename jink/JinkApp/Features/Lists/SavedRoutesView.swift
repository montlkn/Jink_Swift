import SwiftUI

/// The one route list. Deliberately not a grid of lists like SAVED_LISTS: a
/// route is already a list — the itinerary is the entries — so nesting routes
/// inside user-made lists would ask the user to file a walk before taking it.
struct SavedRoutesView: View {
    @State private var store = SavedRouteService.shared
    @State private var opened: SavedRoute? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: "SAVED_ROUTES",
                    count: store.routes.count,
                    status: "LOCAL",
                    backAction: { dismiss() }
                )

                if store.routes.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(store.routes) { saved in
                                Button { opened = saved } label: { row(saved) }
                                    .buttonStyle(.plain)
                            }
                        }
                        .padding(16)
                    }
                }
            }
        }
        .terminalHeaderScreenChrome()
        .onAppear { store.backfillMissingNeighborhoods() }
        .fullScreenCover(item: $opened) { saved in
            RouteSummaryView(
                route: saved.route,
                intent: saved.intent,
                onStart: { route in
                    opened = nil
                    appState.pendingWalkRoute = route
                    appState.requestedTab = "map"
                },
                onDismiss: { opened = nil }
                // No reroll: rerolling a saved route would rebuild it around
                // where the user is standing now, which is a different walk
                // wearing the name of the one they kept. Spin the wheel for
                // that.
            )
        }
    }

    private func row(_ saved: SavedRoute) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(saved.headline)
                    .font(.appHeadlineSM)
                    .foregroundStyle(AppColors.ink.primary)

                Text(saved.subtitle.uppercased())
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(AppColors.ink.secondary)

                // The itinerary itself, which is what makes the row worth
                // reading: a stop count says nothing about where you'd go.
                Text(saved.route.stops.map(\.title).joined(separator: " → "))
                    .font(.appSubheadline)
                    .foregroundStyle(AppColors.ink.tertiary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            Text(saved.savedLabel)
                .font(.appMonospacedCaption(size: 9, weight: .bold))
                .tracking(1)
                .foregroundStyle(AppColors.ink.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dossierCard(radius: 10)
        .contextMenu {
            Button(role: .destructive) { store.remove(id: saved.id) } label: {
                Label("Delete route", systemImage: "trash")
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                .font(.appNumericMD)
                .foregroundStyle(AppColors.ink.tertiary)
            Text("NO ROUTES YET")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(AppColors.ink.secondary)
            Text("Spin the wheel, then hit SAVE on a route you like.")
                .font(.appSubheadline)
                .foregroundStyle(AppColors.ink.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
    }
}

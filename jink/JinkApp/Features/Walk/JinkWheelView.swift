import CoreLocation
import SwiftUI

/// The orb screen. What WalkStartView was, with the duration dial replaced.
///
/// The layout is deliberately unchanged — big label, arc, orb in the middle,
/// a line of shimmer underneath — because the screen was never the problem.
/// The question was. It used to ask how many minutes you had before showing a
/// single thing, which is pricing a walk you haven't seen; now it asks what
/// you're in the mood for, which is answerable cold. Same instrument, better
/// question, and the route arrives before any commitment is requested.
///
/// The old NEW/ALL toggle is gone with the duration: a discovery route is
/// built from what's around you, not filtered by what you've already logged.
struct JinkWheelView: View {
    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    @Environment(\.dismiss) private var dismiss

    /// Which detent to open on — set by the pill the user tapped on the map.
    let seededIntent: JinkIntent?
    let onRoute: (DiscoveryRoute, JinkIntent) -> Void

    @State private var selection: JinkIntent = .buildings
    @State private var isBuilding = false
    @State private var failure: String? = nil
    /// What Kit is doing right now. Replaces a frozen "Looking around…" that
    /// sat there for seconds and said nothing about which of several stages
    /// the user was waiting on.
    @State private var status: String? = nil
    /// The last wheel route, if it is still owed a rating. Asked here, where
    /// the next spin starts, since spinning again is what clears it.
    @State private var routeRatings = RouteRatingService.shared
    @State private var ratingContext: RouteRatingContext? = nil
    private let clock = TimeContext()

    /// Hint plus, when the user is hours away from New York, the city's own
    /// time. Someone in Sofia seeing bakeries at 19:42 their time needs to know
    /// the app is answering for a city at lunch.
    private var hintLine: String {
        // What you will actually get, when that differs from what the label
        // promises. "a drink" at 7am comes back as coffee shops, and saying so
        // here is the difference between a time-aware result and a wrong one.
        var line = clock.resolvedNoun(for: selection).map { "\($0) at this hour" }
            ?? selection.hint
        if TimeContext.deviceIsFarFromCity {
            line += ". it's \(clock.cityClock) in new york"
        }
        return line
    }

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.appCalloutBold)
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle())
                            .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)

                Spacer(minLength: 0)

                // Where the minute count used to sit.
                Text(selection.label)
                    .font(.appDisplaySM)
                    .foregroundStyle(AppColors.accent)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.18), value: selection)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 24)

                // Detent labels never change: the dial has to be learnable and
                // a control that renames itself between sessions reads as
                // instability. The HINT carries the clock instead.
                Text(hintLine.uppercased())
                    .font(.appCaptionBold)
                    .foregroundStyle(.secondary)
                    .kerning(2)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                    .padding(.horizontal, 24)
                    .animation(.easeOut(duration: 0.18), value: selection)

                ZStack {
                    IntentWheel(selection: $selection)

                    // No spinner. The orb already animates, and stacking a
                    // system throbber on top of the app's one signature object
                    // reads as a stall pasted over it. The line underneath
                    // carries the progress instead.
                    ArchetypeOrb(
                        aesthetic: appState.aestheticProfile ?? .default,
                        tapAction: { Task { await spin() } }
                    )
                    .scaleEffect(0.72)
                    .allowsHitTesting(!isBuilding)
                }
                .frame(width: 310, height: 310)

                ShimmerInstructionText(
                    text: failure ?? status ?? "Press orb to start"
                )
                .contentTransition(.opacity)
                .id(failure ?? status ?? "idle")
                .transition(.opacity)
                .animation(.easeInOut(duration: 0.2), value: status)
                .padding(.top, 22)
                .padding(.horizontal, 32)
                .multilineTextAlignment(.center)
                .frame(minHeight: 40)

                Spacer(minLength: 0)

                // Low on the screen, centered: the rating ask is secondary to
                // the spin, so it waits below the wheel rather than beside it.
                if routeRatings.showsRateTab {
                    RateLastRouteTab { ratingContext = routeRatings.tabContext }
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 28)
                        .transition(.opacity)
                }
            }
        }
        .navigationBarHidden(true)
        .sheet(item: $ratingContext) { ctx in
            RouteRatingSheet(context: ctx, onClose: { ratingContext = nil })
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .onAppear { if let seededIntent { selection = seededIntent } }
        .onChange(of: selection) { _, _ in failure = nil }
    }

    private func spin() async {
        guard !isBuilding else { return }
        isBuilding = true
        failure = nil
        status = nil
        defer { isBuilding = false; status = nil }

        let coord = locationService.location?.coordinate
        guard let coord else {
            failure = "I need your location to find anything."
            return
        }
        let userVector = IntentInterpreter.blend(
            userVector: appState.retrievalProfile?.normalizedVector,
            intent: selection
        )
        let route = await DiscoveryRouteService.shared.buildRoute(
            near: coord, intent: selection, userVector: userVector,
            progress: { line in status = line }
        )
        guard let route else {
            // Spoken, not silent. An empty result with no explanation is how a
            // feature gets read as broken rather than as honest.
            failure = "Nothing worth walking to for that around here. Try another."
            return
        }
        onRoute(route, selection)
    }
}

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

                Text(selection.hint.uppercased())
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

                    ArchetypeOrb(
                        aesthetic: appState.aestheticProfile ?? .default,
                        tapAction: { Task { await spin() } }
                    )
                    .scaleEffect(0.72)
                    .opacity(isBuilding ? 0.45 : 1)
                    .overlay { if isBuilding { ProgressView().scaleEffect(1.2) } }
                    .allowsHitTesting(!isBuilding)
                }
                .frame(width: 310, height: 310)

                ShimmerInstructionText(
                    text: failure ?? (isBuilding ? "Looking around…" : "Press orb to start")
                )
                .contentTransition(.opacity)
                .padding(.top, 22)
                .padding(.horizontal, 32)
                .multilineTextAlignment(.center)

                Spacer(minLength: 0)
            }
        }
        .navigationBarHidden(true)
        .onAppear { if let seededIntent { selection = seededIntent } }
        .onChange(of: selection) { _, _ in failure = nil }
    }

    private func spin() async {
        guard !isBuilding else { return }
        isBuilding = true
        failure = nil
        defer { isBuilding = false }

        appState.activeIntent = selection
        let coord = locationService.location?.coordinate
        guard let coord else {
            failure = "I need your location to find anything."
            return
        }
        let userVector = IntentInterpreter.blend(
            userVector: appState.aestheticProfile?.normalizedVector,
            intent: selection
        )
        let route = await DiscoveryRouteService.shared.buildRoute(
            near: coord, intent: selection, userVector: userVector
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

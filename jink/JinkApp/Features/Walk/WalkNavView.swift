import SwiftUI
import CoreLocation
import MapKit
import UIKit
import Auth
import Supabase

// MARK: - WalkNavView

struct WalkNavView: View {
    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    @Bindable var vm: WalkViewModel
    @Environment(\.dismiss) private var dismiss
    /// Light mode, used by the wheel.
    ///
    /// The AR proximity surface was built for a committed multi-stop tour: you
    /// chose a duration, so earning each stop with the camera was proportionate
    /// to what you had already agreed to. A wheel result is three stops and
    /// twelve minutes, and asking for the same ceremony on it is what makes the
    /// feature feel heavy — the thing that was too optimistic about audience
    /// and time in the first place.
    ///
    /// Same engine either way: arrival detection, stop advance, XP and the
    /// summary are untouched. This only declines to mount the camera.
    var isLight: Bool = false
    var onWalkComplete: (() -> Void)? = nil

    // Verify celebration state
    @State private var flashOpacity: Double = 0
    @State private var xpBumpScale: Double = 1
    @State private var isVerifyCooldown: Bool = false

    // Camera states
    @State private var showAdHocScan = false
    @State private var showVerifyScan = false
    @State private var showWalkCoach = false
    @State private var showQuitConfirm = false
    /// Wheel routes only: the stop just checked in, awaiting a 1-5 rating.
    @State private var ratingPromptStop: WheelRatingSession.Stop? = nil
    @State private var routeRatings = RouteRatingService.shared

    private let arProximityThreshold: Double = 150 // metres
    /// Auto-complete distance for non-building (lore/wiki) stops.
    private let proximityCompleteThreshold: Double = 45 // metres

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 0) {
                WalkNavHeader(vm: vm, onPause: { dismiss() }, onQuit: { showQuitConfirm = true }, xpScale: xpBumpScale)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)

                WalkBuildingCard(vm: vm)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .id(vm.currentBuildingIndex)

                if vm.currentStop != nil {
                    xpMapSection
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                } else {
                    Spacer(minLength: 0)
                }

                GlassCompass(vm: vm)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)

                Spacer(minLength: 0)

                WalkNavFooter(
                    vm: vm,
                    completeAction: { Task { await completeWalk() } },
                    adHocScanAction: { showAdHocScan = true },
                    verifyAction: {
                    vm.showARProximity = false
                    showVerifyScan = true
                },
                    routeInstruction: vm.currentRouteInstruction
                )
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }


            // Green flash overlay on verify
            Color.green
                .ignoresSafeArea()
                .opacity(flashOpacity)
                .allowsHitTesting(false)

            // Per-stop rating for wheel routes. Dismissable; anything skipped
            // is asked again on the full sheet when the route ends.
            if let stop = ratingPromptStop {
                VStack {
                    Spacer()
                    StopRatingPrompt(
                        stop: stop,
                        onSave: { value in
                            routeRatings.rate(stopId: stop.id, rating: value, note: nil, context: .inRoute)
                            withAnimation(.easeOut(duration: 0.2)) { ratingPromptStop = nil }
                        },
                        onSkip: {
                            routeRatings.markPrompted(stopId: stop.id)
                            withAnimation(.easeOut(duration: 0.2)) { ratingPromptStop = nil }
                        }
                    )
                    .id(stop.id)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(10)
            }

            // Walk coach overlay — fires once ever on first Jink
            if showWalkCoach {
                SpotlightCoachOverlay(
                    surfaceKey: "walk",
                    steps: [
                        CoachStep(icon: "location.fill", title: "Follow the compass", body: "The compass points to your next stop. Kit's built the route — you pick the pace."),
                        CoachStep(icon: "checkmark.seal.fill", title: "Verify each stop", body: "Tap VERIFY when you're close — it launches AR to confirm you're there and logs XP."),
                        CoachStep(icon: "bolt.fill", title: "Scan off-route anytime", body: "Tap SCAN to log any building even if it's not on your Jink. Everything counts."),
                    ],
                    isPresented: $showWalkCoach
                )
                .zIndex(20)
            }
        }
        .navigationBarHidden(true)
        .toolbar(vm.isWalkActive ? .hidden : .visible, for: .tabBar)
        .alert("Quit this walk?", isPresented: $showQuitConfirm) {
            Button("Quit", role: .destructive) {
                vm.cancelWalk(userId: appState.currentUser?.id.uuidString)
                dismiss()
            }
            Button("Keep going", role: .cancel) {}
        } message: {
            Text(vm.walkXP > 0 ? "You keep the \(vm.walkXP) XP you've earned so far." : "You can start it again later.")
        }
        .onChange(of: vm.distanceToCurrentStop) { _, dist in
            guard let dist,
                  !vm.showARProximity,
                  !showVerifyScan,
                  !vm.showInsights,
                  !isVerifyCooldown,
                  let stop = vm.currentStop,
                  !vm.visitedBuildingIds.contains(stop.id) else { return }
            // Lore/wiki stops have nothing to point a camera at — arrival is
            // the completion. Buildings keep the AR verify gate.
            if stop.sourceKind != .building {
                if dist <= proximityCompleteThreshold,
                   vm.completeProximityStop(userId: appState.currentUser?.id.uuidString ?? "") {
                    triggerVerifyCelebration()
                }
                return
            }
            if dist <= arProximityThreshold {
                isVerifyCooldown = true
                vm.showARProximity = true
            }
        }
        .onChange(of: vm.visitedBuildingIds) { old, new in
            promptRating(for: new.subtracting(old))
        }
        .onChange(of: vm.showARProximity) { _, show in
            // Only clear cooldown if AR was dismissed without a successful verification
            if !show && !vm.verificationSucceeded {
                isVerifyCooldown = false
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { vm.showARProximity && !isLight },
            set: { vm.showARProximity = $0 }
        )) {
            WalkARProximityView(vm: vm)
                .environment(appState)
                .environment(locationService)
        }
        .fullScreenCover(isPresented: $showAdHocScan) {
            ARScanOverlayView(showDismissButton: true)
                .environment(appState)
                .environment(locationService)
        }
        .fullScreenCover(isPresented: $showVerifyScan) {
            ARScanOverlayView(showDismissButton: true, onVerified: { match in
                let userId = appState.currentUser?.id.uuidString ?? ""
                Task { await vm.handleWalkVerification(match: match, userId: userId) }
            }, allowContribute: false)
            .environment(appState)
            .environment(locationService)
        }
        .onChange(of: vm.showInsights) { _, show in
            if show { showVerifyScan = false }
        }
        .sheet(isPresented: $vm.showInsights) {
            if let detail = vm.verifiedBuildingDetail {
                WalkStopInsightsView(detail: detail, onContinue: {
                    vm.showInsights = false
                    triggerVerifyCelebration()
                })
            }
        }
        .sheet(isPresented: $vm.showXPSummary) {
            if let stats = vm.completionStats {
                WalkSummaryView(stats: stats, onDone: {
                    dismiss()
                    onWalkComplete?()
                    refreshAppState()
                })
            } else {
                XPSummarySheet(xpEarned: vm.xpEarned ?? 100)
                    .onDisappear { refreshAppState() }
            }
        }
        .alert("Error", isPresented: .constant(vm.errorMessage != nil), actions: {
            Button("OK") { vm.errorMessage = nil }
        }, message: {
            Text(vm.errorMessage ?? "")
        })
        .onAppear {
            locationService.startUpdating()
            if SpotlightCoachOverlay.shouldShow("walk") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    showWalkCoach = true
                }
            }
        }
        .onDisappear {
            locationService.startLowPowerUpdating()
            // The nav view leaving the screen means the walk is over by ANY
            // path — finished, paused, or abandoned. Clear the mood here so it
            // can never linger past the walk it was scoped to. (completeWalk()
            // also clears, but a paused/abandoned walk never reaches it.)
        }
    }

    /// Ask for a rating on a stop that was just checked in, when this walk is
    /// a wheel route and the stop has not been rated or waved off yet.
    private func promptRating(for newlyVisited: Set<String>) {
        guard !newlyVisited.isEmpty,
              let session = routeRatings.walkingSession(stopIds: vm.buildings.map(\.id)),
              let stop = session.stops.first(where: {
                  newlyVisited.contains($0.id)
                      && session.ratings[$0.id] == nil
                      && !session.prompted.contains($0.id)
              }) else { return }
        // Let the check-in celebration land before asking for anything.
        Task {
            try? await Task.sleep(for: .milliseconds(1_200))
            // A still-open prompt for an earlier stop counts as skipped.
            if let pending = ratingPromptStop, pending.id != stop.id {
                routeRatings.markPrompted(stopId: pending.id)
            }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                ratingPromptStop = stop
            }
        }
    }

    private func refreshAppState() {
        Task {
            if appState.currentUser != nil {
                _ = try? await SupabaseService.shared.client.auth.refreshSession()
            }
        }
    }

    private func triggerVerifyCelebration() {
        guard !isVerifyCooldown else { return }
        if let stop = vm.currentStop, vm.visitedBuildingIds.contains(stop.id) { return }

        vm.visitBuilding()
        isVerifyCooldown = true

        withAnimation(.easeOut(duration: 0.08)) { flashOpacity = 0.18 }
        withAnimation(.easeIn(duration: 0.35).delay(0.08)) { flashOpacity = 0 }
        withAnimation(.spring(response: 0.2, dampingFraction: 0.4)) { xpBumpScale = 1.4 }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6).delay(0.2)) { xpBumpScale = 1 }

        Task {
            try? await Task.sleep(for: .seconds(1.5))
            isVerifyCooldown = false
        }
    }

    private func completeWalk() async {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        await vm.completeWalk(userId: userId, appState: appState)
    }

    // MARK: - XP Map Section

    @ViewBuilder
    private var xpMapSection: some View {
        if let snapshot = vm.mapSnapshotImage, vm.mapRevealedForStopId == vm.currentStop?.id {
            // Revealed: frozen Nolli-style map image
            ZStack(alignment: .topTrailing) {
                Image(uiImage: snapshot)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(height: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                // "MAP" label
                Text("MAP")
                    .font(.appMonospacedCaption(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.4), in: Capsule())
                    .padding(10)
            }
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        } else {
            // Not revealed: XP spend button
            VStack(spacing: 6) {
                if vm.isMapRevealing {
                    HStack(spacing: 8) {
                        ProgressView().tint(AppColors.accent)
                        Text("Loading map…")
                            .font(.appCaption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .frame(height: 44)
                } else {
                    Button {
                        Task {
                            guard let userId = appState.currentUser?.id.uuidString else { return }
                            await vm.revealMap(userId: userId)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "map.fill")
                                .font(.appFootnote)
                            Text("Reveal Map")
                                .font(.appFootnoteBold)
                            Spacer()
                            HStack(spacing: 3) {
                                Image(systemName: "bolt.fill")
                                    .font(.appCaption2)
                                Text("25 XP")
                                    .font(.appCaptionBold)
                            }
                        }
                        .foregroundStyle(AppColors.accent)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(AppColors.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppColors.accent.opacity(0.3), lineWidth: 1))
                    }

                    if let err = vm.mapRevealError {
                        Text(err)
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

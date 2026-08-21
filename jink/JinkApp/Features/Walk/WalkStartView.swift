import Auth
import Supabase
import SwiftUI
import UIKit
import Combine



// MARK: - Walk Start View

struct WalkStartView: View {
    let seededIntent: JinkIntent?

    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    @Environment(\.dismiss) private var dismiss
    @State private var vm: WalkViewModel
    @State private var time: Double = 30
    @State private var includeVisited = false
    @State private var navigateToNav = false
    @State private var aestheticProfile: AestheticProfile? = nil
    @State private var instructionToggle = false
    @State private var showAbandonConfirm = false
    private let instructionTimer = Timer.publish(every: 3.0, on: .main, in: .common).autoconnect()

    init(seededIntent: JinkIntent? = nil) {
        self.seededIntent = seededIntent
        _vm = State(initialValue: WalkViewModel(locationService: LocationService()))
    }

    // Kit-voiced caption responding to jink duration. Placeholder copy — final pass in Phase 5.
    private var jinkCaption: String {
        switch time {
        case ..<15: return "a quick look around"
        case ..<30: return "enough to find one good thing"
        case ..<45: return "a real walk"
        case ..<70: return "you'll cover ground"
        default:    return "go far"
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemBackground).ignoresSafeArea()

                VStack(spacing: 0) {
                    // ── Header: dismiss only ──
                    // Jink-start view is a focused entry, not a search re-entry.
                    // User arrived here from a mood pick on the map.
                    HStack(alignment: .center) {
                        Spacer()
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.appCalloutBold)
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .background(.regularMaterial, in: Circle())
                                .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Cancel jink")
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 8)

                    // Seeded mood chip (when arriving from Kit orb)
                    if let mood = seededIntent {
                        Text(mood.label.lowercased())
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .foregroundStyle(AppColors.accent)
                            .tracking(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(AppColors.accent.opacity(0.12), in: Capsule())
                            .overlay(Capsule().stroke(AppColors.accent.opacity(0.3), lineWidth: 0.5))
                            .padding(.top, 24)
                            .padding(.bottom, 6)
                    } else {
                        Spacer().frame(height: 24)
                    }

                    // Kit caption above the number counter
                    Text(jinkCaption)
                        .font(.appFootnoteBold)
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                        .animation(.easeOut(duration: 0.18), value: jinkCaption)
                        .padding(.bottom, 8)

                        // ── Time row: − number + ──
                        HStack(alignment: .center, spacing: 0) {
                            Button { adjustTime(-1) } label: {
                                Text("−")
                                    .font(.appNumericXS)
                                    .foregroundStyle(.primary)
                                    .opacity(0.5)
                                    .frame(width: 52, height: 64)
                            }
                            .buttonStyle(.plain)

                            Text("\(Int(time))")
                                .font(.appHero)
                                .foregroundStyle(AppColors.accent)
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .animation(.easeOut(duration: 0.10), value: time)
                                .frame(width: 130, alignment: .center)
                                .lineLimit(1)

                            Button { adjustTime(1) } label: {
                                Text("+")
                                    .font(.appNumericXS)
                                    .foregroundStyle(.primary)
                                    .opacity(0.5)
                                    .frame(width: 52, height: 64)
                            }
                            .buttonStyle(.plain)
                        }

                        Text("MIN")
                            .font(.appCaptionBold)
                            .foregroundStyle(.secondary)
                            .kerning(4)
                            .padding(.bottom, 12)

                        // ── Arc slider with orb centred inside ──
                        ZStack {
                            ArcTimeSlider(value: $time, min: 5, max: 95, arcColor: AppColors.accent) {}

                            let orbAesthetic = aestheticProfile ?? AestheticProfile.default
                            ArchetypeOrb(
                                aesthetic: orbAesthetic,
                                tapAction: {
                                    Task { await startWalk() }
                                },
                                doubleTapAction: {
                                    if vm.isWalkActive {
                                        showAbandonConfirm = true
                                    } else {
                                        Task { await startWalk() }
                                    }
                                }
                            )
                            .scaleEffect(0.72)
                        }
                        .frame(width: 310, height: 310)

                        // ── Shimmer text under the orb ──
                        // While startWalk() is preparing a jink, surface its staged
                        // progress text here instead of the static idle/resume copy.
                        ShimmerInstructionText(
                            text: vm.startProgress ?? (vm.isWalkActive ? (instructionToggle ? "New jink — tap twice" : "Resume") : "Press orb to start")
                        )
                        .contentTransition(.opacity)
                        .padding(.top, 22)
                        .onReceive(instructionTimer) { _ in
                            if vm.isWalkActive {
                                withAnimation(.easeInOut(duration: 0.6)) { instructionToggle.toggle() }
                            }
                        }

                    Spacer()

                    // ── NEW/ALL toggle pinned near bottom tab ──
                    NewAllToggle(includeVisited: $includeVisited)
                        .padding(.bottom, 28)
                }
            }
            .navigationBarHidden(true)
            .navigationDestination(isPresented: $navigateToNav) {
                WalkNavView(vm: vm, onWalkComplete: {
                    navigateToNav = false
                })
            }
            .onAppear {
                if !vm.isWalkActive {
                    vm = WalkViewModel(locationService: locationService)
                }
                vm.seededIntent = seededIntent
                loadProfile()
            }
            .alert("Error", isPresented: .constant(vm.errorMessage != nil)) {
                Button("OK") { vm.errorMessage = nil }
            } message: {
                Text(vm.errorMessage ?? "")
            }
            .alert("Abandon Jink?", isPresented: $showAbandonConfirm) {
                Button("Abandon", role: .destructive) {
                    Task { await startNewWalk() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your current jink progress will be lost.")
            }
        }
        .toolbar(navigateToNav ? .hidden : .visible, for: .tabBar)
        .animation(.default, value: navigateToNav)
        .onDisappear {
            // Clear mood when the user dismisses without starting a jink.
            // If a walk is active, WalkNavView clears it on its own disappear.
            if !vm.isWalkActive { appState.clearIntent() }
        }
    }

    private func loadProfile() {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        Task {
            do {
                struct Row: Decodable {
                    let normalizedScores: AestheticProfile?
                    enum CodingKeys: String, CodingKey { case normalizedScores = "normalized_scores" }
                }
                let rows: [Row] = try await SupabaseService.shared.client
                    .from("user_aesthetic_profiles")
                    .select("normalized_scores")
                    .eq("user_id", value: userId)
                    .execute()
                    .value
                aestheticProfile = rows.first?.normalizedScores
            } catch {
                print("[WalkStartView] Failed to load profile: \(error)")
            }
        }
    }

    private func adjustTime(_ delta: Double) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        time = min(95, max(5, time + delta))
    }

    private func startWalk() async {
        if vm.isWalkActive {
            navigateToNav = true
            return
        }
        guard let userId = appState.currentUser?.id.uuidString else { return }
        // Pass dominant archetype to vm so insights can reference the user's taste
        if let dominant = aestheticProfile?.dominant?.name {
            vm.userDominantArchetype = dominant
        }
        let routeType: WalkRouteType = time >= 60 ? .wildcard : time >= 30 ? .aesthetic : .behavioral
        await vm.startWalk(routeType: routeType, userId: userId, durationMinutes: Int(time), includeVisited: includeVisited)
        if vm.isWalkActive { navigateToNav = true }
    }

    private func startNewWalk() async {
        if vm.isWalkActive {
            vm.cancelWalk(userId: appState.currentUser?.id.uuidString)
        }
        await startWalk()
    }

}

// MARK: - NEW/ALL Toggle

struct NewAllToggle: View {
    @Binding var includeVisited: Bool

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeInOut(duration: 0.18)) { includeVisited.toggle() }
        } label: {
            VStack(spacing: 6) {
                HStack(spacing: 0) {
                    Text("NEW")
                        .frame(width: 46)
                        .opacity(includeVisited ? 0.32 : 0.9)
                        .fontWeight(includeVisited ? .regular : .bold)
                    // Separator
                    Rectangle()
                        .fill(Color.primary.opacity(0.18))
                        .frame(width: 1, height: 12)
                        .padding(.horizontal, 2)
                    Text("ALL")
                        .frame(width: 46)
                        .opacity(includeVisited ? 0.9 : 0.32)
                        .fontWeight(includeVisited ? .bold : .regular)
                }
                .font(.appFootnoteBold)
                .kerning(2.5)
                .foregroundStyle(.primary)

                // Sliding underline
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.12))
                        .frame(width: 96, height: 2)
                    Rectangle()
                        .fill(Color.primary.opacity(0.85))
                        .frame(width: 48, height: 2)
                        .offset(x: includeVisited ? 48 : 0)
                        .animation(.easeInOut(duration: 0.18), value: includeVisited)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    WalkStartView()
        .environment(AppState())
        .environment(LocationService())
}

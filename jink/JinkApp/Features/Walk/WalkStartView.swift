import Auth
import Supabase
import SwiftUI
import UIKit
import Combine



// MARK: - Walk Start View

struct WalkStartView: View {
    let seededMood: JinkMood?

    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    @State private var vm: WalkViewModel
    @State private var time: Double = 30
    @State private var includeVisited = false
    @State private var navigateToNav = false
    @State private var showExplore = false
    @State private var searchIsActive = false
    @State private var showExploreWithBuilding: Building? = nil
    @State private var exploreSearchQuery: String? = nil
    @State private var aestheticProfile: AestheticProfile? = nil
    @State private var instructionToggle = false
    @State private var showAbandonConfirm = false
    private let instructionTimer = Timer.publish(every: 3.0, on: .main, in: .common).autoconnect()

    init(seededMood: JinkMood? = nil) {
        self.seededMood = seededMood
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

                if searchIsActive {
                    Color.clear
                        .contentShape(Rectangle())
                        .ignoresSafeArea()
                        .onTapGesture {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                }

                VStack(spacing: 0) {
                    // ── Header: search bar + map button ──
                    HStack(alignment: .center, spacing: 0) {
                        WalkSearchBar(isActive: $searchIsActive, onSelectBuilding: { building in
                            showExploreWithBuilding = building
                        }, onSubmitQuery: { query in
                            exploreSearchQuery = query
                        })
                        .environment(locationService)

                        if !searchIsActive {
                            Button { showExplore = true } label: {
                                ZStack {
                                    Circle()
                                        .fill(Color(.systemGray5))
                                        .frame(width: 56, height: 56)
                                    Image(systemName: "map.fill")
                                        .font(.appBodyMD)
                                        .foregroundStyle(AppColors.accent)
                                }
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 12)
                            .transition(.scale(scale: 0.7).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                    .animation(.spring(response: 0.38, dampingFraction: 0.78), value: searchIsActive)

                    if !searchIsActive {
                        Spacer()

                        // Seeded mood chip (when arriving from Kit orb)
                        if let mood = seededMood {
                            Text(mood.label.lowercased())
                                .font(.appMonospacedCaption(size: 11, weight: .bold))
                                .foregroundStyle(AppColors.accent)
                                .tracking(1)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(AppColors.accent.opacity(0.12), in: Capsule())
                                .overlay(Capsule().stroke(AppColors.accent.opacity(0.3), lineWidth: 0.5))
                                .padding(.bottom, 6)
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
                        ShimmerInstructionText(
                            text: vm.isWalkActive ? (instructionToggle ? "Tap twice to start new" : "Tap to resume") : "Press orb to start jink"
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
                    } else {
                        Spacer()
                    }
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
                vm.seededMood = seededMood
                loadProfile()
            }
            .sheet(isPresented: $showExplore) {
                MapView()
                    .environment(locationService)
                    .environment(appState)
            }
            .sheet(item: $showExploreWithBuilding) { building in
                MapView(focusedBuilding: building)
                    .environment(locationService)
                    .environment(appState)
            }
            .sheet(isPresented: Binding(
                get: { exploreSearchQuery != nil },
                set: { if !$0 { exploreSearchQuery = nil } }
            )) {
                MapView(initialQuery: exploreSearchQuery)
                    .environment(locationService)
                    .environment(appState)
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
            vm.cancelWalk()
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

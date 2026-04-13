import Auth
import Supabase
import SwiftUI
import UIKit
import Combine



// MARK: - Walk Start View

struct WalkStartView: View {
    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    @State private var vm: WalkViewModel
    @State private var time: Double = 30
    @State private var includeVisited = false
    @State private var navigateToNav = false
    @State private var showXPDetail = false
    @State private var showExplore = false
    @State private var xp: Int = 0
    @State private var level: Int = 1
    @State private var streakCount: Int = 0
    @State private var aestheticProfile: AestheticProfile? = nil
    @State private var instructionToggle = false
    private let instructionTimer = Timer.publish(every: 3.0, on: .main, in: .common).autoconnect()

    init() {
        _vm = State(initialValue: WalkViewModel(locationService: LocationService()))
    }

    private var xpBonusColor: Color {
        switch time {
        case ..<10: return Color(hex: "#9E9E9E") // 1x Gray
        case ..<15: return Color(hex: "#4FC3F7") // 1.25x Blue
        case ..<30: return Color(hex: "#66BB6A") // 1.5x Green
        case ..<40: return Color(hex: "#9E9E9E") // 1x Gray
        case ..<60: return Color(hex: "#EF5350") // 2x Red
        case ..<70: return Color(hex: "#4FC3F7") // 1.25x Blue
        case ..<80: return Color(hex: "#9E9E9E") // 1x Gray
        default:    return Color(hex: "#EF5350") // 2x Red (80+)
        }
    }

    private var xpMultiplierString: String {
        switch time {
        case ..<10: return "1X XP"
        case ..<15: return "1.25X XP"
        case ..<30: return "1.5X XP"
        case ..<40: return "1X XP"
        case ..<60: return "2X XP"
        case ..<70: return "1.25X XP"
        case ..<80: return "1X XP"
        default:    return "2X XP"
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemBackground).ignoresSafeArea()

                VStack(spacing: 0) {

                    // ── Header: XP level orb (tappable) + map placeholder ──
                    let prog = getProgressToNextLevel(xp)
                    let tierCol = getTierColor(prog.currentTier)

                    HStack(alignment: .center) {
                        // XP Orb — tap to expand inline banner
                        Button {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                                showXPDetail.toggle()
                            }
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color(.systemGray6))
                                    .frame(width: 56, height: 56)
                                Circle()
                                    .trim(from: 0, to: CGFloat(prog.progressPercent / 100))
                                    .stroke(tierCol.opacity(0.3 + 0.7 * (prog.progressPercent / 100)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                    .frame(width: 54, height: 54)
                                    .rotationEffect(.degrees(-90))
                                Circle()
                                    .stroke(tierCol.opacity(0.15), lineWidth: 3)
                                    .frame(width: 54, height: 54)
                                Text("\(prog.currentLevel)")
                                    .font(.appTitle4)
                                    .foregroundStyle(Color(.label))
                            }
                            .frame(width: 56, height: 56)
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Text(xpMultiplierString)
                            .font(.appFootnoteBold)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(xpBonusColor))
                            .shadow(color: xpBonusColor.opacity(0.4), radius: 6, y: 3)
                            .zIndex(1)

                        Spacer()

                        // Map button → ExploreView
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
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 16)

                    // XP detail banner — expands below header on tap
                    if showXPDetail {
                        XPBanner(xp: xp, streakCount: streakCount)
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                            .transition(.scale(scale: 0.95, anchor: .topLeading).combined(with: .opacity))
                    }

                    Spacer()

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
                            .foregroundStyle(xpBonusColor)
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
                        ArcTimeSlider(value: $time, min: 5, max: 95, arcColor: xpBonusColor) {}

                        let orbAesthetic = aestheticProfile ?? AestheticProfile.default
                        ArchetypeOrb(
                            aesthetic: orbAesthetic,
                            tapAction: {
                                Task { await startWalk() }
                            },
                            doubleTapAction: {
                                Task { await startNewWalk() }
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
                }
            }
            .navigationBarHidden(true)
            .navigationDestination(isPresented: $navigateToNav) {
                WalkNavView(vm: vm, onWalkComplete: {
                    navigateToNav = false
                    loadXP()
                })
            }
            .onAppear {
                if !vm.isWalkActive {
                    vm = WalkViewModel(locationService: locationService)
                }
                loadXP()
                loadProfile()
            }
            .sheet(isPresented: $showExplore) {
                ExploreView()
                    .environment(locationService)
                    .environment(appState)
            }
            .alert("Error", isPresented: .constant(vm.errorMessage != nil)) {
                Button("OK") { vm.errorMessage = nil }
            } message: {
                Text(vm.errorMessage ?? "")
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

    private func loadXP() {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        Task {
            do {
                struct XPRow: Decodable { let total_xp: Int; let level: Int; let daily_streak_count: Int? }
                let row: XPRow = try await SupabaseService.shared.client
                    .from("profiles")
                    .select("total_xp, level, daily_streak_count")
                    .eq("id", value: userId)
                    .single()
                    .execute()
                    .value
                xp = row.total_xp
                level = getLevelFromXP(row.total_xp)
                streakCount = row.daily_streak_count ?? 0
            } catch {}
        }
    }
}

// MARK: - XP Banner (inline pop-out)

struct XPBanner: View {
    let xp: Int
    let streakCount: Int

    private var progress: XPProgress { getProgressToNextLevel(xp) }
    private var tierColor: Color { getTierColor(progress.currentTier) }

    var body: some View {
        VStack(spacing: 10) {
            // Title + tier | XP count
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(progress.currentTitle.uppercased())
                        .font(.appHeadlineSM)
                        .foregroundStyle(tierColor)
                        .kerning(0.5)
                    Text(progress.currentTier.uppercased())
                        .font(.appMicroBold)
                        .foregroundStyle(.secondary)
                        .kerning(1.5)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(progress.xpInLevel)")
                        .font(.appTitle4)
                        .foregroundStyle(tierColor)
                    Text("/ \(progress.xpNeeded) XP")
                        .font(.appMicro)
                        .foregroundStyle(.secondary)
                }
            }

            // Progress bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(tierColor.opacity(0.12)).frame(height: 4)
                    Rectangle()
                        .fill(tierColor)
                        .frame(width: geo.size.width * CGFloat(progress.progressPercent / 100), height: 4)
                }
            }
            .frame(height: 4)

            // Streak + XP to next rank
            HStack {
                HStack(spacing: 4) {
                    Image(systemName: "flame.fill").foregroundStyle(AppColors.daily)
                    let multiplier = min(1.0 + Double(streakCount) * 0.1, 2.5)
                    Text("\(streakCount) DAY STREAK  |  \(String(format: "%.1f", multiplier))X XP")
                        .font(.appMicroBold)
                        .foregroundStyle(AppColors.daily)
                        .kerning(0.5)
                }
                .opacity(streakCount > 0 ? 1 : 0.4)
                Spacer()
                Text("\(progress.xpNeeded - progress.xpInLevel) XP TO NEXT RANK")
                    .font(.appNano)
                    .foregroundStyle(.secondary)
                    .kerning(0.5)
                    .italic()
            }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: tierColor.opacity(0.12), radius: 8, y: 4)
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

import SwiftUI
import Auth

struct AchievementsView: View {
    @Environment(AppState.self) private var appState
    @State private var vm = AchievementsViewModel()

    let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]

    static func crestType(for slug: String) -> Int {
        if slug.contains("first") || slug.contains("scan") { return 0 }
        if slug.contains("walk") || slug.contains("travel") { return 6 }
        if slug.contains("streak") || slug.contains("week") { return 3 }
        if slug.contains("style") || slug.contains("explorer") { return 4 }
        if slug.contains("collection") || slug.contains("champion") { return 5 }
        if slug.contains("dawn") { return 7 }
        if slug.contains("milestone") { return 2 }
        return 1
    }

    var body: some View {
        ZStack {
            // Same parchment background as stamps for visual consistency
            Color(red: 0.94, green: 0.91, blue: 0.86).ignoresSafeArea()
            Canvas { ctx, size in
                var rng = SeededAchRNG(seed: 42)
                for _ in 0..<Int(size.width * size.height / 20) {
                    let x = rng.next() * size.width
                    let y = rng.next() * size.height
                    let r = rng.next() * 0.7 + 0.2
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                             with: .color(.black.opacity(0.04)))
                }
            }
            .ignoresSafeArea()

            Group {
                if vm.isLoading {
                    ProgressView("Loading achievements…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if vm.achievements.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "medal")
                            .font(.system(size: 48))
                            .foregroundStyle(.secondary)
                        Text("No achievements yet")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text("Scan buildings and complete walks to earn achievements.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(vm.achievements) { achievement in
                                AchievementShieldCard(
                                    achievement: achievement,
                                    crestType: AchievementsView.crestType(for: achievement.definition.id)
                                )
                            }
                        }
                        .padding()
                    }
                }
            }
        }
        .navigationTitle("Achievements")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.light, for: .navigationBar)
        .task {
            if let userId = appState.currentUser?.id.uuidString {
                await vm.load(userId: userId)
            }
        }
        .refreshable {
            if let userId = appState.currentUser?.id.uuidString {
                await vm.load(userId: userId)
            }
        }
    }
}

// MARK: - Seeded RNG (matches StampsView pattern)
private struct SeededAchRNG {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((state >> 33)) / CGFloat(UInt32.max)
    }
}

// MARK: - Achievement Shield Card

struct AchievementShieldCard: View {
    let achievement: AchievementWithStatus
    let crestType: Int
    @State private var showDetail = false

    private var rarityIndex: Int {
        switch achievement.definition.xpReward {
        case 0..<25:   return 0
        case 25..<50:  return 1
        case 50..<100: return 2
        default:       return 3
        }
    }

    private var rarityLabel: String {
        switch rarityIndex {
        case 0: return "COMMON"
        case 1: return "RARE"
        case 2: return "EPIC"
        default: return "LEGENDARY"
        }
    }

    private var rarityColor: Color {
        switch rarityIndex {
        case 0: return Color(red: 0.54, green: 0.25, blue: 0.28)
        case 1: return Color(red: 0.29, green: 0.42, blue: 0.54)
        case 2: return Color(red: 0.42, green: 0.29, blue: 0.54)
        default: return Color(red: 0.54, green: 0.47, blue: 0.22)
        }
    }

    var body: some View {
        Button {
            showDetail = true
        } label: {
            cardContent
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(achievement.definition.title), \(achievement.isUnlocked ? "unlocked" : "locked")")
        .sheet(isPresented: $showDetail) {
            AchievementDetailSheet(achievement: achievement)
                .presentationBackground(Color(hex: "#0A0A0C"))
        }
    }

    @ViewBuilder
    private var cardContent: some View {
        if achievement.isUnlocked {
            ZStack {
                MetalStampCard(rarity: rarityIndex, crestType: crestType, size: CGSize(width: 112, height: 142))
                    .frame(width: 112, height: 142)
                    .allowsHitTesting(false)
                Color.clear
                    .contentShape(Rectangle())
            }
            .frame(width: 112, height: 142)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.2), radius: 4, x: 1, y: 2)
            .frame(maxWidth: .infinity)
        } else {
            ZStack {
                Color(red: 0.88, green: 0.85, blue: 0.80).opacity(0.65)
                Circle()
                    .stroke(Color(red: 0.55, green: 0.45, blue: 0.35).opacity(0.25),
                            style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .frame(width: 56, height: 56)
                    .offset(y: -8)
                VStack(spacing: 5) {
                    Spacer()
                    Image(systemName: "lock.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Color(red: 0.45, green: 0.35, blue: 0.28).opacity(0.5))
                    Text(achievement.definition.title)
                        .font(.system(size: 8, weight: .semibold, design: .serif))
                        .foregroundStyle(Color(red: 0.35, green: 0.28, blue: 0.22).opacity(0.45))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 8)
                    Spacer().frame(height: 6)
                }
            }
            .frame(width: 112, height: 142)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.08), radius: 2, x: 0, y: 1)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Achievement Detail Sheet

struct AchievementDetailSheet: View {
    let achievement: AchievementWithStatus

    private var rarityIndex: Int {
        switch achievement.definition.xpReward {
        case 0..<25:   return 0
        case 25..<50:  return 1
        case 50..<100: return 2
        default:       return 3
        }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(hex: "#0A0A0C").ignoresSafeArea()

                VStack(spacing: 0) {
                    // ── Compact info header ──────────────────────
                    VStack(spacing: 10) {
                        // Status chip + XP
                        HStack(spacing: 10) {
                            HStack(spacing: 5) {
                                Image(systemName: achievement.isUnlocked ? "checkmark.seal.fill" : "lock.fill")
                                    .font(.system(size: 9))
                                Text(achievement.isUnlocked ? "EARNED" : "LOCKED")
                            }
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(achievement.isUnlocked ? AppColors.accent : .white.opacity(0.4))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background((achievement.isUnlocked ? AppColors.accent : Color.white).opacity(0.1), in: Capsule())

                            Text("+\(achievement.definition.xpReward) XP")
                                .font(.system(size: 11, weight: .black, design: .monospaced))
                                .foregroundStyle(AppColors.accent)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(AppColors.accent.opacity(0.1), in: Capsule())
                        }

                        // Title
                        Text(achievement.definition.title)
                            .font(.system(size: 26, weight: .black, design: .serif))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)

                        // Requirement / How to earn
                        Text(achievement.definition.requirementText)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)

                        // Earned date
                        if let earnedAt = achievement.earnedAt {
                            Text(earnedAt.formatted(date: .abbreviated, time: .omitted).uppercased())
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.3))
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
                    .padding(.bottom, 12)

                    // ── Full-bleed medal hero ────────────────────
                    if achievement.isUnlocked {
                        let medalSize = min(geo.size.width, geo.size.height * 0.65)
                        ZStack {
                            RadialGradient(
                                colors: [Color.white.opacity(0.06), .clear],
                                center: .center,
                                startRadius: 0,
                                endRadius: medalSize * 0.7
                            )

                            MetalStampCard(
                                rarity: rarityIndex,
                                crestType: AchievementsView.crestType(for: achievement.definition.id),
                                size: CGSize(width: medalSize, height: medalSize * 1.2)
                            )
                            .frame(width: medalSize, height: medalSize * 1.2)
                            .shadow(color: .black.opacity(0.6), radius: 30, x: 0, y: 15)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ZStack {
                            VStack(spacing: 16) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 80))
                                    .foregroundStyle(.white.opacity(0.04))
                                Text(achievement.definition.title.uppercased())
                                    .font(.system(size: 11, weight: .black, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.06))
                                    .kerning(3)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }
}

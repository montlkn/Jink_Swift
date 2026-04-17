import SwiftUI
import Auth

struct AchievementsView: View {
    @Environment(AppState.self) private var appState
    private var vm: AchievementsViewModel { appState.achievementsVM }

    @Environment(\.dismiss) private var dismiss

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

    static func crestSymbol(for crestType: Int) -> String {
        switch crestType {
        case 0: return "camera.viewfinder"
        case 2: return "star.fill"
        case 3: return "flame.fill"
        case 4: return "safari.fill"
        case 5: return "laurel.leading"
        case 6: return "figure.walk"
        case 7: return "sunrise.fill"
        default: return "shield.lefthalf.filled"
        }
    }

    static func material(for rarity: Int) -> ForgedMedalMaterial {
        switch rarity {
        case 0: return .bronze
        case 1: return .silver
        case 2: return .iridescent
        default: return .gold
        }
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                TerminalHeader(
                    title: "ACHIEVEMENTS",
                    count: vm.achievements.count,
                    status: "SYNCED",
                    backAction: { dismiss() }
                )
                
                Group {
                    if vm.isLoading && vm.achievements.isEmpty {
                        ProgressView("Loading achievements…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if vm.achievements.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "medal")
                                .font(.appNumericMD)
                                .foregroundStyle(.secondary)
                            Text("No achievements yet")
                                .font(.appHeadline)
                                .foregroundStyle(.secondary)
                            Text("Scan buildings and complete walks to earn achievements.")
                                .font(.appCaption)
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 40)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 20) {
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
        }
        .terminalHeaderScreenChrome()
        .task {
            if let userId = appState.currentUser?.id.uuidString {
                await vm.load(userId: userId)
            }
        }
        .refreshable {
            if let userId = appState.currentUser?.id.uuidString {
                await vm.load(userId: userId, force: true)
            }
        }
    }
}

// MARK: - Achievement Shield Card (Grid Item)
struct AchievementShieldCard: View {
    let achievement: AchievementWithStatus
    let crestType: Int
    @State private var showDetail = false

    private var rarityIndex: Int {
        switch achievement.definition.xpReward {
        case 0..<100:    return 0
        case 100..<500:  return 1
        case 500..<1500: return 2
        default:         return 3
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
        VStack(spacing: 10) {
            medalShape
                .frame(width: 104, height: 150)
                .shadow(color: .black.opacity(achievement.isUnlocked ? 0.35 : 0.18), radius: 8, x: 1, y: 4)

            Text(achievement.definition.title)
                .font(.appBadge)
                .foregroundStyle(achievement.isUnlocked ? Color.primary.opacity(0.85) : Color.secondary.opacity(0.55))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 4)
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var medalShape: some View {
        if achievement.isUnlocked {
            ForgedMedal(
                material: AchievementsView.material(for: rarityIndex),
                face: .front,
                crestSymbol: AchievementsView.crestSymbol(for: crestType),
                size: CGSize(width: 104, height: 150)
            )
            .allowsHitTesting(false)
        } else {
            ZStack {
                ShieldShape()
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: "#2A2823"), Color(hex: "#1A1815")],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                ShieldShape()
                    .stroke(Color.white.opacity(0.06), lineWidth: 1)
                Image(systemName: "lock.fill")
                    .font(.appBodyMD)
                    .foregroundStyle(Color.white.opacity(0.22))
                    .shadow(color: .black.opacity(0.6), radius: 2, x: 0, y: 1)
            }
        }
    }
}

// MARK: - Achievement Detail Sheet (The Interactive Overhaul)
struct AchievementDetailSheet: View {
    let achievement: AchievementWithStatus
    
    @State private var isFlipped = false
    @State private var pulseGlow = false
    @AppStorage("hasFlippedAchievement") private var hasFlipped = false

    private var rarityIndex: Int {
        switch achievement.definition.xpReward {
        case 0..<100:    return 0
        case 100..<500:  return 1
        case 500..<1500: return 2
        default:         return 3
        }
    }

    private var rarityColor: Color {
        switch rarityIndex {
        case 0: return Color(red: 0.45, green: 0.32, blue: 0.22) // Common — warm brown
        case 1: return Color(red: 0.22, green: 0.38, blue: 0.58) // Rare — steel blue
        case 2: return Color(red: 0.48, green: 0.28, blue: 0.62) // Epic — purple
        default: return Color(red: 0.68, green: 0.52, blue: 0.15) // Legendary — gold
        }
    }

    var body: some View {
        GeometryReader { geo in
            let medalWidth = geo.size.width * 0.85
            let medalHeight = medalWidth * 1.25

            ZStack {
                // Subtle pulsing vignette glow — warm metallic, not colored
                if achievement.isUnlocked {
                    RadialGradient(
                        colors: [Color.white.opacity(pulseGlow ? 0.06 : 0.02), .clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: geo.size.width * 0.9
                    )
                    .ignoresSafeArea()
                    .animation(.easeInOut(duration: 2.5).repeatForever(autoreverses: true), value: pulseGlow)
                    .onAppear { pulseGlow = true }
                }

                // Medal + flip content — force exact size via explicit frame
                ZStack {
                    if isFlipped {
                        AchievementBackFace(
                            achievement: achievement,
                            rarityIndex: rarityIndex,
                            rarityColor: rarityColor,
                            size: CGSize(width: medalWidth, height: medalHeight)
                        )
                        .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
                    } else {
                        if achievement.isUnlocked {
                            ForgedMedal(
                                material: AchievementsView.material(for: rarityIndex),
                                face: .front,
                                crestSymbol: AchievementsView.crestSymbol(
                                    for: AchievementsView.crestType(for: achievement.definition.id)
                                ),
                                size: CGSize(width: medalWidth, height: medalHeight)
                            )
                        } else {
                            LockedShieldFace(title: achievement.definition.title)
                        }
                    }
                }
                .frame(width: medalWidth, height: medalHeight)
                .rotation3DEffect(.degrees(isFlipped ? 180 : 0), axis: (x: 0, y: 1, z: 0))
                .animation(.spring(response: 0.6, dampingFraction: 0.75), value: isFlipped)
                .shadow(color: .black.opacity(0.55), radius: 40, x: 0, y: 16)
                .shadow(color: .black.opacity(0.35), radius: 20, x: 0, y: 8)

                // Full-screen tap target
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        isFlipped.toggle()
                        hasFlipped = true
                    }

                // Hint — bottom of screen, fades after first flip
                if !hasFlipped || !isFlipped {
                    VStack {
                        Spacer()
                        HStack(spacing: 8) {
                            Image(systemName: "hand.point.up.left.fill")
                                .font(.appFootnote)
                            Text("TAP TO FLIP")
                                .font(.appFootnoteBold)
                                .kerning(2)
                        }
                        .foregroundStyle(rarityColor.opacity(0.5))
                        .padding(.bottom, 48)
                        .opacity(isFlipped ? 0 : 1)
                        .animation(.easeInOut(duration: 0.3), value: isFlipped)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

// MARK: - The Back Face (engraved into the same piece of metal)
struct AchievementBackFace: View {
    let achievement: AchievementWithStatus
    let rarityIndex: Int
    let rarityColor: Color
    let size: CGSize

    var body: some View {
        ForgedMedal(
            material: AchievementsView.material(for: rarityIndex),
            face: .back,
            size: size
        ) {
            VStack(spacing: 20) {
                Text(achievement.isUnlocked ? "ACHIEVEMENT UNLOCKED" : "LOCKED ACHIEVEMENT")
                    .font(.appLabelXS)
                    .kerning(2)

                Text(achievement.definition.title)
                    .font(.appTitle)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.5)

                Rectangle()
                    .fill(Color.black.opacity(0.35))
                    .frame(height: 1)
                    .padding(.horizontal, 24)

                Text(achievement.definition.requirementText.replacingOccurrences(of: "1 unique buildings", with: "1 unique building"))
                    .font(.appFootnoteBold)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7)

                HStack(spacing: 6) {
                    Image(systemName: "star.fill")
                    Text("\(achievement.definition.xpReward) XP")
                }
                .font(.appTitle4)

                Spacer(minLength: 0)

                if let earnedAt = achievement.earnedAt {
                    Text("ACQUIRED\n\(earnedAt.formatted(date: .abbreviated, time: .omitted).uppercased())")
                        .font(.appCaption2Bold)
                        .multilineTextAlignment(.center)
                        .kerning(0.5)
                } else {
                    Image(systemName: "lock.fill")
                        .font(.appBodyMD)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 36)
        }
    }
}

// MARK: - Locked State Front Face
struct LockedShieldFace: View {
    let title: String

    var body: some View {
        ZStack {
            ShieldShape()
                .fill(Color(hex: "#121215"))
            ShieldShape()
                .stroke(Color.white.opacity(0.1), style: StrokeStyle(lineWidth: 2, dash: [6, 6]))
            VStack(spacing: 16) {
                Image(systemName: "lock.fill")
                    .font(.appNumericXL)
                    .foregroundStyle(.white.opacity(0.08))
                    .shadow(color: .black, radius: 10, y: 5)
                Text(title.uppercased())
                    .font(.appCaption2Bold)
                    .foregroundStyle(.white.opacity(0.15))
                    .multilineTextAlignment(.center)
                    .kerning(1)
                    .padding(.horizontal, 24)
            }
        }
    }
}

// MARK: - Custom Shield Shape to match the Medal outline
struct ShieldShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let h = rect.height
        let r = w * 0.06  // top corner radius

        // Top-left corner
        path.move(to: CGPoint(x: r, y: 0))
        // Top edge
        path.addLine(to: CGPoint(x: w - r, y: 0))
        // Top-right rounded corner
        path.addQuadCurve(to: CGPoint(x: w, y: r), control: CGPoint(x: w, y: 0))
        // Right straight edge down to curve start
        path.addLine(to: CGPoint(x: w, y: h * 0.6))
        // Curve to bottom point
        path.addCurve(to: CGPoint(x: w * 0.5, y: h),
                      control1: CGPoint(x: w, y: h * 0.85),
                      control2: CGPoint(x: w * 0.65, y: h))
        // Curve up to left straight edge
        path.addCurve(to: CGPoint(x: 0, y: h * 0.6),
                      control1: CGPoint(x: w * 0.35, y: h),
                      control2: CGPoint(x: 0, y: h * 0.85))
        // Top-left rounded corner
        path.addLine(to: CGPoint(x: 0, y: r))
        path.addQuadCurve(to: CGPoint(x: r, y: 0), control: CGPoint(x: 0, y: 0))

        path.closeSubpath()
        return path
    }
}

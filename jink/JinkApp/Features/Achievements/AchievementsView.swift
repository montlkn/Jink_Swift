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

// MARK: - Seeded RNG
private struct SeededAchRNG {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((state >> 33)) / CGFloat(UInt32.max)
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
        if achievement.isUnlocked {
            ZStack {
                MetalStampCard(rarity: rarityIndex, crestType: crestType, size: CGSize(width: 112, height: 142))
                    .frame(width: 140, height: 180)
                    .scaleEffect(1.15)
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
                // Warm parchment/off-white background
                Color(red: 0.96, green: 0.94, blue: 0.90).ignoresSafeArea()

                // Subtle pulsing vignette glow
                if achievement.isUnlocked {
                    RadialGradient(
                        colors: [rarityColor.opacity(pulseGlow ? 0.18 : 0.08), .clear],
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
                            MetalStampCard(
                                rarity: rarityIndex,
                                crestType: AchievementsView.crestType(for: achievement.definition.id),
                                size: CGSize(width: medalWidth, height: medalHeight)
                            )
                            .scaleEffect(1.15)
                        } else {
                            LockedShieldFace(title: achievement.definition.title)
                        }
                    }
                }
                .frame(width: medalWidth, height: medalHeight)
                .rotation3DEffect(.degrees(isFlipped ? 180 : 0), axis: (x: 0, y: 1, z: 0))
                .animation(.spring(response: 0.6, dampingFraction: 0.75), value: isFlipped)
                .shadow(color: rarityColor.opacity(0.35), radius: 40, x: 0, y: 16)
                .shadow(color: .black.opacity(0.25), radius: 20, x: 0, y: 8)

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
                                .font(.system(size: 13))
                            Text("TAP TO FLIP")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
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

// MARK: - The Back Face (3D Engraved Details)
struct AchievementBackFace: View {
    let achievement: AchievementWithStatus
    let rarityIndex: Int
    let rarityColor: Color
    let size: CGSize
    
    var body: some View {
        ZStack {
            // 3D Engraved Metal Plate
            MetalStampCard(
                rarity: rarityIndex,
                crestType: AchievementsView.crestType(for: achievement.definition.id),
                size: size,
                isBack: true
            )
            .scaleEffect(1.15)
            
            // Physical Content Overlay
            VStack(spacing: 24) {
                // Status Header — engraved, subtle
                Text(achievement.isUnlocked ? "ACHIEVEMENT UNLOCKED" : "LOCKED ACHIEVEMENT")
                    .font(.system(size: 10, weight: .black, design: .rounded))
                    .foregroundStyle(achievement.isUnlocked ? rarityColor.opacity(0.9) : .white.opacity(0.25))
                    .kerning(2)
                    .shadow(color: .black.opacity(0.9), radius: 0, x: 0, y: -1)
                    .shadow(color: .white.opacity(0.1), radius: 0, x: 0, y: 1)

                // Title — raised metal lettering
                Text(achievement.definition.title)
                    .font(.system(size: 28, weight: .heavy, design: .rounded))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.white, Color(white: 0.6)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.5)
                    .shadow(color: .black.opacity(0.95), radius: 2, x: 0, y: 2)
                    .shadow(color: .white.opacity(0.3), radius: 0, x: 0, y: -1)

                // Divider — stamped line
                ZStack {
                    Rectangle()
                        .fill(Color.black.opacity(0.7))
                        .frame(height: 1)
                    Rectangle()
                        .fill(rarityColor.opacity(0.4))
                        .frame(height: 1)
                        .offset(y: 1)
                }
                .padding(.horizontal, 24)

                // Requirement — recessed/engraved look
                Text(achievement.definition.requirementText.replacingOccurrences(of: "1 unique buildings", with: "1 unique building"))
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(white: 0.55))
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7)
                    .shadow(color: .black.opacity(0.9), radius: 0, x: 0, y: 1)
                    .shadow(color: .white.opacity(0.1), radius: 0, x: 0, y: -1)

                // Reward — stamped XP
                HStack(spacing: 6) {
                    Image(systemName: "star.fill")
                    Text("\(achievement.definition.xpReward) XP")
                }
                .font(.system(size: 20, weight: .black, design: .rounded))
                .foregroundStyle(
                    LinearGradient(
                        colors: [rarityColor.opacity(1.0), rarityColor.opacity(0.7)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .shadow(color: .black.opacity(0.9), radius: 2, x: 0, y: 2)
                .shadow(color: .white.opacity(0.2), radius: 0, x: 0, y: -1)

                Spacer(minLength: 0)

                // Date Stamped — deeply recessed
                if let earnedAt = achievement.earnedAt {
                    Text("ACQUIRED\n\(earnedAt.formatted(date: .abbreviated, time: .omitted).uppercased())")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(white: 0.35))
                        .multilineTextAlignment(.center)
                        .kerning(0.5)
                        .shadow(color: .black.opacity(0.95), radius: 0, x: 0, y: 1)
                        .shadow(color: .white.opacity(0.1), radius: 0, x: 0, y: -1)
                } else {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Color(white: 0.15))
                        .shadow(color: .black.opacity(0.9), radius: 2, y: 2)
                        .shadow(color: .white.opacity(0.1), radius: 0, y: -1)
                }
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 48)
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
                    .font(.system(size: 64))
                    .foregroundStyle(.white.opacity(0.08))
                    .shadow(color: .black, radius: 10, y: 5)
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .bold, design: .rounded))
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

import SwiftUI
import Auth

struct StampsView: View {
    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    private var vm: StampsViewModel { appState.stampsVM }

    let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        ZStack {
            Group {
            if vm.isLoading && vm.stamps.isEmpty {
                ProgressView("Collecting stamps…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.stamps.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "mappin.circle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("No stamps yet")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    // Legendary stamps get a full-width featured row; others use 3-col grid
                    let legendary = vm.stamps.filter { $0.rarity == .legendary && $0.isUnlocked }
                    let rest = vm.stamps.filter { $0.rarity != .legendary || !$0.isUnlocked }

                    LazyVStack(spacing: 16) {
                        if !legendary.isEmpty {
                            VStack(spacing: 10) {
                                Text("LEGENDARY")
                                    .font(.system(size: 10, weight: .black, design: .monospaced))
                                    .foregroundStyle(Color(red: 0.54, green: 0.47, blue: 0.22).opacity(0.8))
                                    .tracking(1.5)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 14) {
                                        ForEach(legendary) { stamp in
                                            NavigationLink(destination: StampDetailSheet(stamp: stamp)) {
                                                VintageStampCard(
                                                    title: stamp.title,
                                                    rarity: stamp.rarity,
                                                    iconName: StampsViewModel.iconName(for: stamp.stampSlug),
                                                    size: CGSize(width: 160, height: 200)
                                                )
                                                .shadow(color: Color(red: 0.54, green: 0.47, blue: 0.22).opacity(0.35), radius: 10, x: 0, y: 4)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal)
                                }
                            }
                        }

                        if !rest.isEmpty {
                            LazyVGrid(columns: columns, spacing: 12) {
                                ForEach(rest) { stamp in
                                    NavigationLink(destination: StampDetailSheet(stamp: stamp)) {
                                        if stamp.isUnlocked {
                                            StampCard(stamp: stamp)
                                        } else {
                                            LockedStampCard(stamp: stamp)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                    .padding(.vertical)
                }
            }
            }
        }
        .navigationTitle("Stamps")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.light, for: .navigationBar)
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

// MARK: - Stamp Card (grid cell) — Vintage Postage Stamp

struct StampCard: View {
    let stamp: StampWithDefinition

    var body: some View {
        VintageStampCard(
            title: stamp.title,
            rarity: stamp.rarity,
            iconName: StampsViewModel.iconName(for: stamp.stampSlug),
            size: CGSize(width: 112, height: 142)
        )
        .frame(maxWidth: .infinity)
        .shadow(color: .black.opacity(0.18), radius: 4, x: 1, y: 2)
    }
}

// MARK: - Locked Stamp Card

struct LockedStampCard: View {
    let stamp: StampWithDefinition

    var body: some View {
        ZStack {
            // Ghost parchment background clipped to stamp shape
            Color(red: 0.88, green: 0.85, blue: 0.80)
                .opacity(0.65)

            // Faint medallion circle hint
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
                Text(stamp.title)
                    .font(.system(size: 8, weight: .semibold, design: .serif))
                    .foregroundStyle(Color(red: 0.35, green: 0.28, blue: 0.22).opacity(0.45))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 8)
                Spacer().frame(height: 6)
            }
        }
        .clipShape(PerforatedStampShape(perforationRadius: 4.0))
        .frame(width: 112, height: 142)
        .shadow(color: .black.opacity(0.08), radius: 2, x: 0, y: 1)
    }
}

// MARK: - Stamp Detail Sheet

struct StampDetailSheet: View {
    let stamp: StampWithDefinition
    @State private var shareItem: UIImage? = nil
    @State private var showShare = false

    var rarityFrameColor: Color {
        switch stamp.rarity {
        case .common:    return Color(red: 0.54, green: 0.25, blue: 0.28)
        case .rare:      return Color(red: 0.29, green: 0.42, blue: 0.54)
        case .epic:      return Color(red: 0.42, green: 0.29, blue: 0.54)
        case .legendary: return Color(red: 0.54, green: 0.47, blue: 0.22)
        }
    }

    var seriesLabel: String { stamp.series.uppercased() }
    var seriesIcon: String {
        switch stamp.series {
        case "building": return "building.2.fill"
        case "quest":    return "flag.fill"
        default:         return "star.fill"
        }
    }

    var body: some View {
        ZStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {

                    // ── Large Vintage Stamp ────────────────────────
                    if stamp.isUnlocked {
                        VintageStampCard(
                            title: stamp.title,
                            rarity: stamp.rarity,
                            iconName: StampsViewModel.iconName(for: stamp.stampSlug),
                            size: CGSize(width: 240, height: 300)
                        )
                        .shadow(color: .black.opacity(0.25), radius: 16, x: 2, y: 6)
                        .padding(.top, 40)
                        .padding(.bottom, 32)
                    } else {
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Color(.systemGray6))
                            .frame(width: 240, height: 300)
                            .overlay(
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 64))
                                    .foregroundStyle(.tertiary)
                            )
                            .padding(.top, 40)
                            .padding(.bottom, 32)
                    }

                    // ── Title block ────────────────────────────────
                    VStack(spacing: 8) {
                        // Series type chip
                        Label(seriesLabel, systemImage: seriesIcon)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(rarityFrameColor.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(rarityFrameColor.opacity(0.12), in: Capsule())

                        Text(stamp.title)
                            .font(.system(size: 32, weight: .black, design: .serif))
                            .foregroundStyle(Color(red: 0.18, green: 0.15, blue: 0.12))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                    .padding(.bottom, 24)

                    // ── Content area (locked vs unlocked) ─────────
                    VStack(spacing: 16) {
                        if stamp.isUnlocked {
                            // Flavor lore + description for earned stamps
                            VStack(spacing: 12) {
                                Text(rarityLore)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(Color(red: 0.35, green: 0.30, blue: 0.25))
                                    .italic()
                                    .multilineTextAlignment(.center)

                                Divider().opacity(0.5)

                                Text(stamp.description)
                                    .font(.system(size: 16, weight: .regular, design: .serif))
                                    .foregroundStyle(Color(red: 0.18, green: 0.15, blue: 0.12))
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(20)
                            .background(rarityFrameColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(rarityFrameColor.opacity(0.2), lineWidth: 0.8))
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)

                            // Earned stats
                            HStack(spacing: 12) {
                                if let earnedAt = stamp.earnedAt {
                                    StatPill(
                                        icon: "calendar",
                                        label: "EARNED",
                                        value: earnedAt.formatted(date: .abbreviated, time: .omitted),
                                        accentColor: rarityFrameColor
                                    )
                                }
                                if let source = stamp.userStamp?.sourceType, !source.isEmpty {
                                    StatPill(
                                        icon: "bolt.fill",
                                        label: "SOURCE",
                                        value: source.replacingOccurrences(of: "_", with: " ").capitalized,
                                        accentColor: rarityFrameColor
                                    )
                                }
                            }
                            .padding(.horizontal, 20)
                        } else {
                            // HOW TO EARN for locked stamps
                            VStack(alignment: .leading, spacing: 8) {
                                Text("HOW TO EARN")
                                    .font(.system(size: 10, weight: .black, design: .monospaced))
                                    .foregroundStyle(Color.orange.opacity(0.8))
                                    .tracking(1)
                                Text(StampsViewModel.requirementText(for: stamp.stampSlug, description: stamp.description))
                                    .font(.system(size: 15, weight: .medium, design: .serif))
                                    .foregroundStyle(Color(red: 0.35, green: 0.30, blue: 0.25))
                                    .lineSpacing(4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(18)
                            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.25), lineWidth: 0.8))
                            .padding(.horizontal, 20)
                        }
                    }

                    Spacer(minLength: 60)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if stamp.isUnlocked {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { @MainActor in
                            let stampSize = CGSize(width: 240, height: 300)
                            let shareView = VStack(spacing: 16) {
                                VintageStampCard(
                                    title: stamp.title,
                                    rarity: stamp.rarity,
                                    iconName: StampsViewModel.iconName(for: stamp.stampSlug),
                                    size: stampSize
                                )
                                .frame(width: stampSize.width, height: stampSize.height)

                                Text(stamp.title)
                                    .font(.system(size: 16, weight: .black, design: .serif))
                                    .foregroundStyle(Color(red: 0.18, green: 0.15, blue: 0.12))

                                Text(stamp.rarity.displayName.uppercased())
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(rarityFrameColor)

                                Text("jink.app")
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Color(red: 0.4, green: 0.35, blue: 0.30))
                            }
                            .padding(30)
                            .background(Color(red: 0.94, green: 0.92, blue: 0.88))

                            let renderer = ImageRenderer(content: shareView)
                            renderer.scale = UIScreen.main.scale
                            if let img = renderer.uiImage {
                                shareItem = img
                                showShare = true
                            }
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
        }
        .sheet(isPresented: $showShare) {
            if let img = shareItem {
                ShareSheet(items: [img])
            }
        }
    }

    var rarityLore: String {
        switch stamp.rarity {
        case .common:
            return "Every great explorer begins with a single step. This mark recognizes the curiosity that starts a journey."
        case .rare:
            return "Few pause to truly see what stands before them. This seal belongs to those who look beyond the surface."
        case .epic:
            return "Granted only to those who have walked the hidden paths of the city, reading its stones like ancient text."
        case .legendary:
            return "A relic of singular dedication. Those who bear this crest have left their mark on the city's living record."
        }
    }
}

// MARK: - Share Sheet

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Stat Pill

private struct StatPill: View {
    let icon: String
    let label: String
    let value: String
    let accentColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label, systemImage: icon)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(accentColor.opacity(0.6))

            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .serif))
                .foregroundStyle(Color(red: 0.18, green: 0.15, blue: 0.12))
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(accentColor.opacity(0.2), lineWidth: 0.8))
    }
}

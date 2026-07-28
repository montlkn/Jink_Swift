import SwiftUI
import Auth

struct StampsView: View {
    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    @Environment(\.dismiss) private var dismiss
    private var vm: StampsViewModel { appState.stampsVM }

    let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()
            Group {
            if vm.isLoading && vm.stamps.isEmpty {
                ProgressView("Collecting stamps…")
                    .tint(AppColors.accent)
                    .foregroundStyle(AppColors.ink.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.stamps.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "mappin.circle")
                        .font(.appLargeTitle)
                        .foregroundStyle(AppColors.ink.tertiary)
                    Text("NO STAMPS YET")
                        .font(.appMonospacedCaption(size: 12, weight: .bold))
                        .tracking(1.5)
                        .foregroundStyle(AppColors.ink.secondary)
                    Text("Scan buildings to earn your first stamp")
                        .font(.appFootnote)
                        .foregroundStyle(AppColors.ink.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    // Custom Terminal Header
                    TerminalHeader(
                        title: "STAMP_COLLECTION",
                        count: vm.stamps.count,
                        status: vm.isLoading ? "SYNCING" : "SYNCED",
                        backAction: { dismiss() }
                    )

                    ScrollView {
                        // Subtle refresh indicator — only visible while refreshing existing stamps
                        if vm.isLoading {
                            ProgressView()
                                .progressViewStyle(.linear)
                                .tint(AppColors.accent)
                                .padding(.horizontal)
                                .padding(.top, 4)
                                .transition(.opacity.animation(.easeInOut(duration: 0.2)))
                        }

                        // Legendary stamps get a full-width featured row; others use 3-col grid
                        let legendary = vm.stamps.filter { $0.rarity == .legendary && $0.isUnlocked }
                        let rest = vm.stamps.filter { $0.rarity != .legendary || !$0.isUnlocked }

                    LazyVStack(spacing: 16) {
                        if !legendary.isEmpty {
                            VStack(spacing: 10) {
                                DossierSectionLabel(text: "LEGENDARY", tint: Color(red: 0.54, green: 0.47, blue: 0.22).opacity(0.8))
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
                            if !legendary.isEmpty {
                                DossierSectionLabel(text: "COLLECTION")
                                    .padding(.horizontal)
                            }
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

    private var progressFraction: Double {
        guard let p = stamp.progress, let g = stamp.goal, g > 0 else { return 0 }
        return Double(p) / Double(g)
    }

    private var hasProgress: Bool { stamp.progress != nil && stamp.goal != nil }

    var body: some View {
        ZStack {
            // Un-earned slot: an inset paper well clipped to the stamp shape
            AppColors.paper.inset
                .opacity(0.85)

            // Faint medallion circle hint
            Circle()
                .stroke(AppColors.ink.hairline.opacity(0.6),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(width: 56, height: 56)
                .offset(y: hasProgress ? -14 : -8)

            VStack(spacing: 4) {
                Spacer()
                Image(systemName: "lock.fill")
                    .font(.appBodySM)
                    .foregroundStyle(AppColors.ink.tertiary.opacity(0.7))
                Text(stamp.title)
                    .font(.appBadge)
                    .foregroundStyle(AppColors.ink.secondary.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 8)

                if hasProgress {
                    Text("\(stamp.progress!) / \(stamp.goal!)")
                        .font(.appMonospacedCaption(size: 9, weight: .bold))
                        .foregroundStyle(AppColors.ink.tertiary)
                        .padding(.top, 1)
                }
                Spacer().frame(height: hasProgress ? 2 : 6)
            }

            // Progress bar pinned to bottom inside perforated shape
            if hasProgress {
                VStack {
                    Spacer()
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            AppColors.ink.hairline.opacity(0.35)
                            AppColors.accent.opacity(0.75)
                                .frame(width: geo.size.width * progressFraction)
                        }
                        .frame(height: 2)
                        .clipShape(Capsule())
                    }
                    .frame(height: 2)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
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
    @Environment(\.dismiss) private var dismiss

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
        VStack(spacing: 0) {
            TerminalHeader(
                title: "STAMP_DETAIL",
                status: "SYNCED",
                backAction: { dismiss() },
                rightView: {
                    AnyView(
                        Group {
                            if stamp.isUnlocked {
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
                                                .font(.appHeadlineSM)
                                                .foregroundStyle(Color(red: 0.18, green: 0.15, blue: 0.12))

                                            Text(stamp.rarity.displayName.uppercased())
                                                .font(.appMonospacedCaption(size: 10, weight: .bold))
                                                .foregroundStyle(rarityFrameColor)

                                            Text("jink.quest")
                                                .font(.appMonospacedCaption(size: 9, weight: .semibold))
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
                                .font(.appCalloutSemi)
                            }
                        }
                    )
                }
            )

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
                        RoundedRectangle(cornerRadius: 14)
                            .fill(AppColors.paper.inset)
                            .frame(width: 240, height: 300)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14)
                                    .stroke(AppColors.ink.hairline.opacity(0.6),
                                            style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            )
                            .overlay(
                                Image(systemName: "lock.fill")
                                    .font(.appNumericXL)
                                    .foregroundStyle(AppColors.ink.tertiary)
                            )
                            .padding(.top, 40)
                            .padding(.bottom, 32)
                    }

                    // ── Title block ────────────────────────────────
                    VStack(spacing: 8) {
                        // Series type chip
                        Label(seriesLabel, systemImage: seriesIcon)
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .foregroundStyle(rarityFrameColor.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(rarityFrameColor.opacity(0.12), in: Capsule())

                        Text(stamp.title)
                            .font(.appDisplaySM)
                            .foregroundStyle(AppColors.ink.primary)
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
                                    .font(.appFootnote)
                                    .foregroundStyle(AppColors.ink.secondary)
                                    .italic()
                                    .multilineTextAlignment(.center)

                                Rectangle()
                                    .fill(AppColors.ink.hairline.opacity(0.45))
                                    .frame(height: 1)

                                Text(stamp.description)
                                    .font(.appHeadlineSM)
                                    .foregroundStyle(AppColors.ink.primary)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(20)
                            .dossierCard()
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)

                            // Earned stats
                            HStack(spacing: 12) {
                                if let earnedAt = stamp.earnedAt {
                                    StatPill(
                                        icon: "calendar",
                                        label: "CLAIMED",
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
                            // HOW TO CLAIM for locked stamps
                            VStack(alignment: .leading, spacing: 8) {
                                Text("HOW TO CLAIM")
                                    .font(.appMonospacedCaption(size: 10, weight: .black))
                                    .foregroundStyle(AppColors.accent)
                                    .tracking(1.5)
                                Text(StampsViewModel.requirementText(for: stamp.stampSlug, description: stamp.description))
                                    .font(.appHeadlineSM)
                                    .foregroundStyle(AppColors.ink.secondary)
                                    .lineSpacing(4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(18)
                            .background(AppColors.accentWash, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppColors.accent.opacity(0.3), lineWidth: 1))
                            .padding(.horizontal, 20)
                        }
                    }

                    Spacer(minLength: 60)
                }
            }
        }
        .background(AppColors.paper.background.ignoresSafeArea())
        .terminalHeaderScreenChrome()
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

// MARK: - Stat Pill

private struct StatPill: View {
    let icon: String
    let label: String
    let value: String
    let accentColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label, systemImage: icon)
                .font(.appMonospacedCaption(size: 9, weight: .bold))
                .foregroundStyle(accentColor.opacity(0.6))

            Text(value)
                .font(.appLabelSM)
                .foregroundStyle(AppColors.ink.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(accentColor.opacity(0.2), lineWidth: 1))
    }
}

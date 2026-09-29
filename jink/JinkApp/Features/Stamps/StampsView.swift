import SwiftUI
import Auth

struct StampsView: View {
    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    @Environment(\.dismiss) private var dismiss
    private var vm: StampsViewModel { appState.stampsVM }

    /// Another user's unlocked stamps, already loaded. Nil shows your own.
    var profileStamps: [StampWithDefinition]? = nil

    private var stamps: [StampWithDefinition] { profileStamps ?? vm.stamps }
    private var isLoading: Bool { profileStamps == nil && vm.isLoading }

    let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()
            Group {
            if isLoading && stamps.isEmpty {
                ProgressView("Collecting stamps…")
                    .tint(AppColors.accent)
                    .foregroundStyle(AppColors.ink.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if stamps.isEmpty {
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
                        count: stamps.count,
                        status: isLoading ? "SYNCING" : "SYNCED",
                        backAction: { dismiss() }
                    )

                    ScrollView {
                        // Subtle refresh indicator — only visible while refreshing existing stamps
                        if isLoading {
                            ProgressView()
                                .progressViewStyle(.linear)
                                .tint(AppColors.accent)
                                .padding(.horizontal)
                                .padding(.top, 4)
                                .transition(.opacity.animation(.easeInOut(duration: 0.2)))
                        }

                        // Legendary stamps get a full-width featured row; others use 3-col grid
                        let legendary = stamps.filter { $0.rarity == .legendary && $0.isUnlocked }
                        let rest = stamps.filter { $0.rarity != .legendary || !$0.isUnlocked }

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
            guard profileStamps == nil, let userId = appState.currentUser?.id.uuidString else { return }
            await vm.load(userId: userId)
        }
        .refreshable {
            guard profileStamps == nil, let userId = appState.currentUser?.id.uuidString else { return }
            await vm.load(userId: userId, force: true)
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
    @Environment(\.dismiss) private var dismiss

    var rarityFrameColor: Color {
        switch stamp.rarity {
        case .common:    return Color(red: 0.54, green: 0.25, blue: 0.28)
        case .rare:      return Color(red: 0.29, green: 0.42, blue: 0.54)
        case .epic:      return Color(red: 0.42, green: 0.29, blue: 0.54)
        case .legendary: return Color(red: 0.54, green: 0.47, blue: 0.22)
        }
    }

    /// The stamp, its info, the link — nothing else. The artwork is the content.
    @MainActor
    private func shareStamp() {
        let card = StampShareCard(
            title: stamp.title,
            rarity: stamp.rarity,
            iconName: StampsViewModel.iconName(for: stamp.stampSlug),
            earnedAt: stamp.earnedAt,
            accent: rarityFrameColor
        )
        SharePresenter.present(
            image: ShareCardRenderer.image(card),
            url: JinkLink.stamp(slug: stamp.stampSlug)
        )
    }

    private static let claimedFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    /// Label/value pairs for the single metadata line. Earned stamps say when
    /// and how; locked ones say where they stand. Series fills in when nothing
    /// else would, so the line is never empty.
    private var metadata: [(label: String, value: String)] {
        var items: [(String, String)] = []
        if stamp.isUnlocked {
            if let earnedAt = stamp.earnedAt {
                items.append(("CLAIMED", Self.claimedFormat.string(from: earnedAt).uppercased()))
            }
            if let source = stamp.userStamp?.sourceType, !source.isEmpty {
                items.append(("SOURCE", source.replacingOccurrences(of: "_", with: " ").uppercased()))
            }
        } else {
            items.append(("STATUS", "LOCKED"))
            if let p = stamp.progress, let g = stamp.goal {
                items.append(("PROGRESS", "\(p) / \(g)"))
            }
        }
        if items.count < 2, !stamp.series.isEmpty {
            items.append(("SERIES", stamp.series.replacingOccurrences(of: "_", with: " ").uppercased()))
        }
        return items
    }

    private var metadataRow: some View {
        metadata.enumerated().reduce(Text("")) { line, entry in
            let (i, item) = entry
            let sep = i == 0 ? Text("") : Text("  |  ").foregroundColor(AppColors.ink.hairline)
            return line + sep
                + Text(item.label + " ").foregroundColor(AppColors.ink.tertiary)
                + Text(item.value).foregroundColor(AppColors.ink.primary)
        }
        .font(.appMonospacedCaption(size: 11, weight: .semibold))
        .tracking(1)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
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
                                    shareStamp()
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

                    // ── Title ──────────────────────────────────────
                    Text(stamp.title)
                        .font(.appDisplaySM)
                        .foregroundStyle(AppColors.ink.primary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)

                    // ── Metadata: one mono line, pipe-separated ───
                    metadataRow
                        .padding(.horizontal, 24)
                        .padding(.bottom, 20)

                    Rectangle()
                        .fill(AppColors.ink.hairline)
                        .frame(height: 1)
                        .padding(.horizontal, 24)

                    // ── Info: requirement, then flavor as plain text ─
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(stamp.isUnlocked ? "EARNED FOR" : "HOW TO CLAIM")
                                .font(.appMonoCaption)
                                .tracking(1.5)
                                .foregroundStyle(AppColors.ink.tertiary)
                            Text(stamp.isUnlocked
                                 ? stamp.description
                                 : StampsViewModel.requirementText(for: stamp.stampSlug, description: stamp.description))
                                .font(.appHeadlineSM)
                                .foregroundStyle(AppColors.ink.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if stamp.isUnlocked {
                            Text(rarityLore)
                                .font(.appFootnote)
                                .foregroundStyle(AppColors.ink.secondary)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.top, 20)

                    Spacer(minLength: 60)
                }
            }
        }
        .background(AppColors.paper.background.ignoresSafeArea())
        .terminalHeaderScreenChrome()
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

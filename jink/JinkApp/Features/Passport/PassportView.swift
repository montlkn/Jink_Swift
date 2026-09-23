import SwiftUI
import UIKit
import Auth
import MapKit

struct PassportView: View {
    @Environment(AppState.self) private var appState
    private var vm: PassportViewModel { appState.passportVM }
    @State private var showProfileDetail = false
    @State private var showScannedBuildings = false
    @State private var showDailyPuzzle = false
    @State private var showMyContributions = false
    /// Index the vertical post feed opens at. Declared here, alongside the other
    /// destinations, rather than inside PostsSection's scrolling body.
    @State private var postFeedStartIndex: Int? = nil
    @State private var selectedFeaturedBuilding: Building? = nil
    @State private var selectedWalk: WalkSummary? = nil
    @State private var lastSeenTrigger = -1
    @State private var showCoach = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Group {
                    if vm.isLoading && vm.profile == nil {
                        ProgressView("Loading passport…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let profile = vm.profile {
                        ScrollView {
                            VStack(spacing: 24) {
                            // Passport Header
                            HStack(alignment: .top) {
                                PassportHeaderView(vm: vm, onScanTap: { showScannedBuildings = true })
                                Spacer()
                                Button {
                                    showSignOutConfirm = true
                                } label: {
                                    Image(systemName: "rectangle.portrait.and.arrow.right")
                                        .font(.appCalloutSemi)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 36, height: 36)
                                        .background(Color(.systemGray5), in: Circle())
                                }
                                .padding(.trailing, 20)
                                .padding(.top, 12)
                                .confirmationDialog("Sign Out?", isPresented: $showSignOutConfirm, titleVisibility: .visible) {
                                    Button("Sign Out", role: .destructive) {
                                        Task { try? await appState.signOut() }
                                    }
                                    Button("Cancel", role: .cancel) { }
                                }
                            }

                            // Archetype Orb — use live profile from AppState, fall back to VM, then default
                            let orbAesthetic = appState.aestheticProfile ?? vm.aestheticProfile ?? AestheticProfile.default
                            ArchetypeOrb(aesthetic: orbAesthetic, tapAction: { showProfileDetail = true })
                                .navigationDestination(isPresented: $showProfileDetail) {
                                    ProfileDetailView(profile: profile, aestheticProfile: orbAesthetic)
                                }

                            // Getting started CTA for new users
                            if vm.scanCount == 0 && vm.walkSummaries.isEmpty {
                                VStack(spacing: 16) {
                                    Text("Your passport is empty.")
                                        .font(.appTitle5)
                                        .multilineTextAlignment(.center)
                                    Text("Scan your first building to claim it.")
                                        .font(.appSubheadline)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                    Button {
                                        appState.requestedTab = "scan"
                                    } label: {
                                        Label("Open Scanner", systemImage: "camera.viewfinder")
                                            .font(.appSubheadlineSemi)
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 24)
                                            .padding(.vertical, 12)
                                            .background(AppColors.accent, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 32)
                                .padding(.vertical, 24)
                                .frame(maxWidth: .infinity)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                                .padding(.horizontal)
                            }

                            // Stat strip
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    NavigationLink(destination: StampsView()) {
                                        StatStripItem(icon: "mappin.circle.fill", text: "\(vm.stampCount) Stamps", color: AppColors.passport.stamp)
                                    }
                                    .buttonStyle(.plain)
                                    NavigationLink(destination: AchievementsView()) {
                                        StatStripItem(icon: "trophy.fill", text: "\(vm.achievementCount) Achievements", color: AppColors.passport.achievement)
                                    }
                                    .buttonStyle(.plain)
                                    NavigationLink(destination: ListsView()) {
                                        StatStripItem(icon: "list.bullet", text: "Lists", color: AppColors.accent)
                                    }
                                    .buttonStyle(.plain)
                                    NavigationLink(destination: SavedConversationsView()) {
                                        StatStripItem(icon: "message.fill", text: "Conversations", color: AppColors.accent)
                                    }
                                    .buttonStyle(.plain)
                                    Button { showContributions = true } label: {
                                        StatStripItem(icon: "camera.badge.plus", text: "\(vm.contributions.count) Contributions", color: .orange)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal)
                            }

                            // Daily Featured Landmark
                            if let featured = vm.featuredBuilding {
                                DailyFeaturedCard(building: featured) {
                                    selectedFeaturedBuilding = featured
                                }
                            }

                            // Past Jinks
                            if !vm.walkSummaries.isEmpty {
                                VStack(spacing: 10) {
                                    Text("PAST JINKS")
                                        .font(.appMonospacedCaption(size: 10, weight: .black))
                                        .foregroundStyle(.tertiary)
                                        .tracking(1.5)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal)

                                    VStack(spacing: 8) {
                                        ForEach(vm.walkSummaries.prefix(3)) { walk in
                                            Button { selectedWalk = walk } label: {
                                                WalkRichCard(walk: walk)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        if vm.walkSummaries.count > 3 {
                                            Button {
                                                // show all — expand state could be added later
                                            } label: {
                                                Text("See all \(vm.walkSummaries.count) jinks ›")
                                                    .font(.appFootnoteBold)
                                                    .foregroundStyle(AppColors.accent)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal)
                                }
                                .sheet(item: $selectedWalk) { walk in
                                    WalkSummaryDetailSheet(walk: walk, vm: vm)
                                        .environment(appState)
                                }
                            }

                        }
                        .padding(.vertical, 16)

                    }
                }
                .navigationDestination(isPresented: $showProfileDetail) {
                    if let p = vm.profile {
                        let orbAesthetic = appState.aestheticProfile ?? vm.aestheticProfile ?? AestheticProfile.default
                        ProfileDetailView(profile: p, aestheticProfile: orbAesthetic)
                    }
                }
                .navigationDestination(isPresented: $showScannedBuildings) {
                    ScansView()
                }
                // Declared here, alongside Buildings, rather than as a
                // NavigationLink inside the scrolling stat row — that is the
                // difference between a clean pop and the blank-parent artifact.
                .navigationDestination(isPresented: $showMyContributions) {
                    MyContributionsView()
                }
                .navigationDestination(item: $postFeedStartIndex) { start in
                    CommunityPostFeed(posts: vm.posts, startIndex: start)
                }
                .fullScreenCover(item: $selectedFeaturedBuilding) { building in
                    FeaturedLandmarkView(building: building)
                        .environment(appState)
                }
                .fullScreenCover(isPresented: $showDailyPuzzle) {
                    DailyPuzzleView()
                        .environment(appState)
                }
                .refreshable {
                    if let userId = appState.currentUser?.id.uuidString {
                        await vm.load(userId: userId, force: true)
                    }
                }
                .terminalHeaderScreenChrome()
        }
        .task(id: "\(appState.passportRefreshTrigger)-\(appState.currentUser?.id.uuidString ?? "")") {
            if let userId = appState.currentUser?.id.uuidString {
                let trigger = appState.passportRefreshTrigger
                let isForce = trigger > 0 && trigger != lastSeenTrigger
                lastSeenTrigger = trigger
                await vm.load(userId: userId, force: isForce)
                // First-run coach once the profile (and thus counts) exist.
                if SpotlightCoachOverlay.shouldShow("passport") && vm.profile != nil {
                    showCoach = true
                }
            }
        }
    }

    /// Passport coach steps. Section names are derived from the same live counts
    /// PassportHeaderView's stat row renders, so the copy never drifts from the UI.
    private var passportCoachSteps: [CoachStep] {
        let sections: [String] = [
            "Scans", "Liked", "Added", "Stamps", "Lists", "Passages"
        ]
        let sectionList = sections.joined(separator: ", ")
        return [
            CoachStep(
                icon: "circle.hexagongrid.fill",
                title: "This orb is you",
                body: "It's your aesthetic read — the nine archetypes weighted by what you scan and keep. Tap it to see your dominant style and how it's shifting."
            ),
            CoachStep(
                icon: "number",
                title: "Your tallies",
                body: "\(sectionList). Tap any to open it — Scans is every building you've logged, Liked is what you've hearted, Added is every fact and photo you've contributed, Stamps are what you've earned."
            ),
            CoachStep(
                icon: "star.square.fill",
                title: "Today & your jinks",
                body: "The featured card is Kit's pick for today — scan it for a bonus. Below it sits the history of your past jinks through the city."
            )
        ]
    }

    @ViewBuilder
    private var passportContent: some View {
        if vm.isLoading && vm.profile == nil {
            ProgressView("Loading…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let profile = vm.profile {
            let orbAesthetic = appState.aestheticProfile ?? vm.aestheticProfile ?? AestheticProfile.default
            ScrollView {
                VStack(spacing: 0) {
                    PassportHeaderView(vm: vm)

                    ArchetypeOrb(aesthetic: orbAesthetic, tapAction: { showProfileDetail = true })
                        .padding(.top, 8)

                    if vm.scanCount == 0 && vm.walkSummaries.isEmpty {
                        VStack(spacing: 16) {
                            Text("Nothing in your passport yet.")
                                .font(.appTitle5)
                                .multilineTextAlignment(.center)
                            Text("Scan a building to start.")
                                .font(.appSubheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button {
                                appState.requestedTab = "scan"
                            } label: {
                                Label("Open scanner", systemImage: "camera.viewfinder")
                                    .font(.appSubheadlineSemi)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 24)
                                    .padding(.vertical, 12)
                                    .background(AppColors.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 32)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                        .padding(.horizontal)
                        .padding(.top, 16)
                    }

                    // 1. Stats — quiet row, near the top under the orb
                    PassportStatRow(
                        scanCount: vm.scanCount,
                        stampCount: vm.stampCount,
                        listCount: vm.listCount,
                        conversationCount: vm.conversationCount,
                        likedCount: vm.likedCount,
                        contributionCount: vm.contributionCount,
                        onScanTap: { showScannedBuildings = true },
                        onContributionsTap: { showMyContributions = true }
                    )
                    .padding(.top, 16)

                    // 2. Today — the puzzle first, then the featured building.
                    // The featured building is something to read; the puzzle is
                    // something to do, and it is the only surface here that
                    // supports a daily open with no walk, no time and no NYC.
                    DailyPuzzleCard(onPlay: { showDailyPuzzle = true })
                        .padding(.horizontal)
                        .padding(.top, 24)

                    if let featured = vm.featuredBuilding {
                        DailyFeaturedCard(
                            building: featured,
                            action: { selectedFeaturedBuilding = featured }
                        )
                        .padding(.top, 24)
                    }

                    // 2b. Posts — the user's own map posts (community_posts),
                    // always open, with an always-present add button. Distinct
                    // from the Added stat above, which is the field-level
                    // contributions ledger.
                    PostsSection(onOpenFeed: { postFeedStartIndex = $0 })
                        .padding(.top, 24)

                    // 3. Past jinks
                    if !vm.walkSummaries.isEmpty {
                        VStack(spacing: 10) {
                            Text("Past jinks")
                                .font(.appMonospacedCaption(size: 10, weight: .black))
                                .foregroundStyle(.tertiary)
                                .tracking(1.5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal)

                            VStack(spacing: 8) {
                                ForEach(vm.walkSummaries.prefix(3)) { walk in
                                    Button { selectedWalk = walk } label: {
                                        WalkRichCard(walk: walk)
                                    }
                                    .buttonStyle(.plain)
                                }
                                if vm.walkSummaries.count > 3 {
                                    Button { } label: {
                                        Text("See all \(vm.walkSummaries.count) jinks ›")
                                            .font(.appFootnoteBold)
                                            .foregroundStyle(AppColors.accent)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                        }
                        .padding(.top, 24)
                        .sheet(item: $selectedWalk) { walk in
                            WalkSummaryDetailSheet(walk: walk, vm: vm)
                                .environment(appState)
                        }
                    }

                    Spacer(minLength: 16)
                }
                .padding(.top, 16)
            }
        } else {
            VStack(spacing: 12) {
                Text("Passport unavailable")
                    .font(.appHeadline)
                if let error = vm.errorMessage {
                    Text(error)
                        .font(.appCaption)
                        .foregroundStyle(.red)
                }
                Button("Try again") {
                    if let userId = appState.currentUser?.id.uuidString {
                        Task { await vm.load(userId: userId) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Passport Header
struct PassportHeaderView: View {
    let vm: PassportViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let profile = vm.profile {
                let passportNumber = "JNK-" + profile.id.replacingOccurrences(of: "-", with: "").prefix(6).uppercased()
                Text(passportNumber)
                    .font(.appMonospacedCaption(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .kerning(2)
            }

            Text("Passport")
                .font(.appLargeTitle)

            if let profile = vm.profile {
                let progress = getProgressToNextLevel(profile.totalXp)
                HStack(spacing: 5) {
                    if profile.streakCount > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "flame.fill")
                                .font(.appMicro)
                                .foregroundStyle(.orange.opacity(0.8))
                            Text("\(profile.streakCount) day streak")
                        }
                        Text("|")
                            .foregroundStyle(.secondary.opacity(0.5))
                    }
                    Text("\(progress.xpInLevel)/\(progress.xpNeeded) XP (LVL \(progress.currentLevel))")
                }
                .font(.appMonospacedCaption(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }
}

// MARK: - Scanned Buildings Sheet
private let archetypeFilterNames = [
    "Classicist", "Romantic", "Stylist", "Modernist", "Industrialist",
    "Visionary", "Pop Culturalist", "Vernacularist", "Austerist"
]

/// Maps a raw style string (e.g. "Romanesque Revival") to an archetype name,
/// mirroring the keyword logic in ExploreHelpers.archetypeColor(for:).
private func styleToArchetype(_ style: String?) -> String? {
    let s = style?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    guard !s.isEmpty else { return nil }
    if s.contains("vernacular") || s.contains("local") || s.contains("rooted") || s.contains("colonial") || s.contains("revival") || s.contains("neighborhood") || s.contains("garden") { return "Vernacularist" }
    if s.contains("classic") || s.contains("renaissance") || s.contains("beaux") || s.contains("greek") { return "Classicist" }
    if s.contains("modern") || s.contains("international") { return "Modernist" }
    if s.contains("brutalist") || s.contains("minimal") { return "Austerist" }
    if s.contains("gothic") || s.contains("tudor") || s.contains("romantic") || s.contains("queen anne") { return "Romantic" }
    if s.contains("deco") || s.contains("nouveau") { return "Stylist" }
    if s.contains("industrial") || s.contains("factory") || s.contains("warehouse") { return "Industrialist" }
    return nil
}

struct ScannedBuildingsSheet: View {
    let buildings: [ScannedBuilding]
    @State private var selectedBuilding: ScannedBuilding? = nil
    @State private var selectedArchetype: String? = nil

    private var filtered: [ScannedBuilding] {
        guard let arch = selectedArchetype else { return buildings }
        return buildings.filter { styleToArchetype($0.style) == arch }
    }

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "SCANNED_STRUCTURES",
                count: buildings.count,
                status: "SYNCED",
                context: .sheet
            )

            if buildings.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "building.2")
                        .font(.appLargeTitle)
                        .foregroundStyle(.secondary)
                    Text("No scanned buildings yet")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    // Archetype filter pills
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            FilterPill(label: "All", isSelected: selectedArchetype == nil, color: .secondary) {
                                selectedArchetype = nil
                            }
                            ForEach(archetypeFilterNames, id: \.self) { arch in
                                FilterPill(
                                    label: arch,
                                    isSelected: selectedArchetype == arch,
                                    color: AppColors.archetypeColor(for: arch)
                                ) {
                                    selectedArchetype = selectedArchetype == arch ? nil : arch
                                }
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }

                    LazyVStack(spacing: 12) {
                        ForEach(filtered) { building in
                            Button {
                                selectedBuilding = building
                            } label: {
                                ScannedBuildingCard(building: building)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                }
            }
        }
        .sheet(item: $selectedBuilding) { building in
            BuildingInfoView(bin: building.bin, name: building.displayName, address: building.address ?? "", asSheet: true)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }
}

// MARK: - Scanned Building Card

/// Full-page list row for a scanned building. Shares the Passages card
/// language: dossier surface, mono-caps meta line, accent glyph header.
/// Every field is optional on the model, so nothing renders unless present.
struct ScannedBuildingCard: View {
    let building: ScannedBuilding

    /// The pipeline's archetype for this building. Drives the accent so the
    /// list reads as a spread of the user's taste, not a grey stack.
    private var archetype: String? { scannedArchetype(building) }

    private var accent: Color {
        guard let archetype else { return AppColors.accent }
        return AppColors.archetypeColor(for: archetype)
    }

    /// Address is only worth a line of its own when it isn't already the title.
    private var address: String? {
        guard let a = building.address?.trimmingCharacters(in: .whitespacesAndNewlines),
              !a.isEmpty, a != building.displayName else { return nil }
        return a
    }

    private var architect: String? {
        guard let a = building.architect?.trimmingCharacters(in: .whitespacesAndNewlines),
              !a.isEmpty, a != "0" else { return nil }
        return a
    }

    /// Style · Year, whichever of the two the record actually has.
    private var styleLine: String? {
        let parts = [building.style, building.yearBuilt]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "0" }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var metaLine: String? {
        var parts: [String] = []
        if let date = building.scannedAt {
            parts.append(date.formatted(.dateTime.month(.abbreviated).day().year()).uppercased())
        }
        let bin = building.bin.replacingOccurrences(of: ".0", with: "")
        if !bin.isEmpty { parts.append("BIN \(bin)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header: archetype reading (or a neutral glyph) + affordance.
            HStack(spacing: 6) {
                if let archetype {
                    ArchetypeSwatchLabel(name: archetype, color: accent, isSelected: true)
                } else {
                    Image(systemName: "building.2")
                        .font(.appCaption2)
                        .foregroundStyle(accent)
                    Text("UNREAD")
                        .font(.appMonospacedCaption(size: 10))
                        .tracking(0.8)
                        .foregroundStyle(AppColors.ink.tertiary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.appCaption2)
                    .foregroundStyle(AppColors.ink.tertiary)
            }

            HStack(alignment: .top, spacing: 12) {
                // User's scan photo with R2 CDN fallback for older scans
                thumbnailImage

                VStack(alignment: .leading, spacing: 4) {
                    Text(building.displayName)
                        .font(.appSubheadlineSemi)
                        .foregroundStyle(AppColors.ink.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let address {
                        Text(address)
                            .font(.appCaption)
                            .foregroundStyle(AppColors.ink.secondary)
                            .lineLimit(1)
                    }

                    if let styleLine {
                        Text(styleLine)
                            .font(.appCaption)
                            .foregroundStyle(AppColors.ink.secondary)
                            .lineLimit(1)
                    }

                    if let architect {
                        HStack(spacing: 5) {
                            Image(systemName: "pencil.and.ruler")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(accent)
                            Text(architect)
                                .font(.appCaption)
                                .foregroundStyle(AppColors.ink.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }

            if let metaLine {
                Text(metaLine)
                    .font(.appMonospacedCaption(size: 10))
                    .foregroundStyle(AppColors.ink.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dossierCard()
    }

    private var thumbnailImage: some View {
        let cleanBin = building.bin.replacingOccurrences(of: ".0", with: "")
        let userUrl: URL? = {
            guard let urlStr = building.photoUrl else { return nil }
            return URL(string: urlStr) ?? URL(string: urlStr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
        }()
        let heroUrl: URL? = building.heroImageUrl.flatMap { URL(string: $0) }
        let userContentUrls = [userUrl, heroUrl].compactMap { $0 }

        return CachedFirstAvailableImage(urls: urls, contentMode: .fill) {
            Color(.systemGray5)
                .overlay {
                    Image(systemName: "building.columns")
                        .font(.appBody)
                        .foregroundStyle(.tertiary)
                }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Shimmer

struct ShimmerView: View {
    @State private var phase: CGFloat = -1

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack {
                Color(hex: "#0A0A0C")
                LinearGradient(
                    colors: [.clear, .white.opacity(0.07), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: width * 0.4)
                .offset(x: phase * (width + width * 0.4))
            }
        }
        .onAppear {
            withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) {
                phase = 1
            }
        }
    }
}

// MARK: - Daily Featured Card

private let halftoneImage: UIImage = {
    // Seamlessly-tiling hex dot grid.
    // Row height = spacing * sqrt(3)/2 so columns interlock perfectly.
    // Tile width  = spacing * N (integer multiple), height = rowHeight * M.
    // Dots that fall outside [0, tileSize) are also drawn at (x - tileSize.width)
    // and (y - tileSize.height) so the tile edges wrap without seams.
    let spacing: CGFloat = 10
    let dotRadius: CGFloat = 1.8
    let rowHeight = spacing * 0.866  // sqrt(3)/2
    // Pick tile dimensions that are exact multiples of the grid period
    let cols = 16
    let rows = 12
    let tileW = spacing * CGFloat(cols)
    let tileH = rowHeight * CGFloat(rows)
    let tileSize = CGSize(width: tileW, height: tileH)

    UIGraphicsBeginImageContextWithOptions(tileSize, false, 0)
    guard let ctx = UIGraphicsGetCurrentContext() else { return UIImage() }
    ctx.setFillColor(UIColor.black.withAlphaComponent(0.55).cgColor)

    for row in 0..<rows {
        let y = rowHeight * (CGFloat(row) + 0.5)
        // Odd rows shift right by half a spacing
        let xStart: CGFloat = row % 2 == 0 ? spacing * 0.5 : spacing
        var col = 0
        var x = xStart
        while x < tileW + spacing {
            // Draw at canonical position + wrapping copies for seamless tile edges
            let drawX = x < tileW ? x : x - tileW
            let drawY = y
            ctx.fillEllipse(in: CGRect(x: drawX - dotRadius, y: drawY - dotRadius,
                                       width: dotRadius * 2, height: dotRadius * 2))
            col += 1
            x = xStart + CGFloat(col) * spacing
        }
    }

    let img = UIGraphicsGetImageFromCurrentImageContext() ?? UIImage()
    UIGraphicsEndImageContext()
    return img
}()

private struct HalftoneOverlay: View {
    var body: some View {
        Image(uiImage: halftoneImage)
            .resizable(resizingMode: .tile)
            .allowsHitTesting(false)
    }
}

struct DailyFeaturedCard: View {
    let building: Building
    let action: () -> Void

    private let cardHeight: CGFloat = 170

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottom) {
                GyroParallaxHeroView(building: building)
                    .frame(height: cardHeight)

                LinearGradient(
                    colors: [.clear, .black.opacity(0.80)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .frame(height: cardHeight)

                HalftoneOverlay()
                    .frame(height: cardHeight)
                    .blendMode(.multiply)

                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let style = building.style {
                            Text(style.uppercased())
                                .font(.appMonospacedCaption(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .kerning(0.8)
                        }
                        Rectangle()
                            .fill(.white.opacity(0.35))
                            .frame(width: 24, height: 1)
                        Text(building.name ?? building.address ?? "Featured Landmark")
                            .font(.appTitle4)
                            .fontWeight(.semibold)
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.4), radius: 4, x: 0, y: 1)
                            .lineLimit(2)
                    }
                    Spacer()
                }
                .padding(16)
            }
            .frame(height: cardHeight)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.08), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
    }
}

// MARK: - Passport Stat Row
struct PassportStatRow: View {
    let scanCount: Int
    let stampCount: Int
    let listCount: Int
    let conversationCount: Int
    let likedCount: Int
    let contributionCount: Int
    let onScanTap: () -> Void
    let onContributionsTap: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Button(action: onScanTap) { statItem(value: "\(scanCount)", label: "Scans") }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
            NavigationLink(destination: LikedView()) {
                statItem(value: "\(likedCount)", label: "Liked")
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            Button(action: onContributionsTap) {
                statItem(value: "\(contributionCount)", label: "Added")
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            NavigationLink(destination: StampsView()) {
                statItem(value: "\(stampCount)", label: "Stamps")
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            NavigationLink(destination: ListsView()) {
                statItem(value: "\(listCount)", label: "Lists")
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            NavigationLink(destination: PassagesView()) {
                statItem(value: "\(conversationCount)", label: "Passages")
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal)
    }

    private func statItem(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.appHeadline.weight(.regular))
                .foregroundStyle(.secondary)
            Text(label.uppercased())
                .font(.appMicro)
                .foregroundStyle(.tertiary)
                .tracking(0.8)
                // Six columns now share the row — let the longest label shrink
                // rather than truncate.
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}

// MARK: - Walk Rich Card
struct WalkRichCard: View {
    let walk: WalkSummary

    var walkDateStr: String {
        guard let date = walk.endedAt else { return "—" }
        let f = DateFormatter(); f.dateFormat = "MMM d, yyyy"
        return f.string(from: date).uppercased()
    }

    var walkDurationStr: String {
        guard let secs = walk.durationSeconds else { return "—" }
        let h = secs / 3600; let m = (secs % 3600) / 60
        return h > 0 ? String(format: "%dh %02dm", h, m) : String(format: "%dm", m)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
                // Header row
                HStack {
                    Text(walkDateStr)
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let borough = walk.borough, !borough.isEmpty {
                        Text(borough.uppercased())
                            .font(.appMonospacedCaption(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }

                // Stat chips row
                HStack(spacing: 10) {
                    StatChip(icon: "clock", value: walkDurationStr)
                    if let dist = walk.distanceKm {
                        StatChip(icon: "figure.walk", value: String(format: "%.1f km", dist))
                    }
                    if let n = walk.scanCount, n > 0 {
                        StatChip(icon: "building.2", value: "\(n) bldgs")
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.appCaption2)
                        .foregroundStyle(.tertiary)
                }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.systemGray5), lineWidth: 0.5))
    }
}

private struct StatChip: View {
    let icon: String
    let value: String
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.appCaption2)
            Text(value).font(.appCaption)
        }
        .foregroundStyle(.secondary)
    }
}

// MARK: - Walk Summary Detail Sheet
struct WalkSummaryDetailSheet: View {
    let walk: WalkSummary
    let vm: PassportViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var aiSummary: String? = nil
    @State private var loadingSummary = false

    var durationStr: String {
        guard let secs = walk.durationSeconds else { return "—" }
        let h = secs / 3600; let m = (secs % 3600) / 60
        return h > 0 ? String(format: "%dh %02dm", h, m) : String(format: "%dm", m)
    }

    private func generateSummary() async {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        loadingSummary = true
        defer { loadingSummary = false }
        aiSummary = await vm.walkSummaryText(for: walk, userId: userId)
    }

    private var walkCoordinate: CLLocationCoordinate2D? {
        guard let lat = walk.originLat, let lng = walk.originLng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    var body: some View {
        VStack(spacing: 0) {
                TerminalHeader(
                    title: "Walk summary",
                    backAction: { dismiss() }
                )

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                    // Full-width map
                    if let coord = walkCoordinate {
                        Map(initialPosition: .region(MKCoordinateRegion(
                            center: coord,
                            span: MKCoordinateSpan(latitudeDelta: 0.018, longitudeDelta: 0.018)
                        ))) {
                            Marker("Walk Start", coordinate: coord)
                                .tint(AppColors.accent)
                        }
                        .frame(height: 240)
                        .allowsHitTesting(false)
                    }

                    VStack(alignment: .leading, spacing: 24) {
                        // Date + borough header
                        VStack(alignment: .leading, spacing: 4) {
                            if let date = walk.endedAt {
                                Text(date.formatted(date: .complete, time: .omitted))
                                    .font(.appTitle3)
                            }
                            if let borough = walk.borough, !borough.isEmpty {
                                Text(borough.uppercased())
                                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                                    .foregroundStyle(AppColors.accent)
                            }
                        }

                        // Stats grid
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            WalkStatCell(icon: "clock", label: "Duration", value: durationStr)
                            if let dist = walk.distanceKm {
                                WalkStatCell(icon: "figure.walk", label: "Distance", value: String(format: "%.1f km", dist))
                            } else {
                                WalkStatCell(icon: "figure.walk", label: "Distance", value: "—")
                            }
                            WalkStatCell(icon: "building.2", label: "Buildings", value: walk.scanCount.map { "\($0)" } ?? "—")
                        }

                        // AI walk summary
                        if let summary = aiSummary {
                            Text(summary)
                                .font(.appSubheadline)
                                .lineSpacing(5)
                                .foregroundStyle(.primary.opacity(0.85))
                                .fixedSize(horizontal: false, vertical: true)
                        } else if loadingSummary {
                            HStack(spacing: 8) {
                                ProgressView().scaleEffect(0.75)
                                Text("Reading…")
                                    .font(.appSubheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // Footer ID
                        Text("JINK \u{00B7} \(walk.id.prefix(8).uppercased())")
                            .font(.appMonospacedCaption(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(20)
                }
            }
            .terminalHeaderScreenChrome()
            .navigationBarHidden(true)
            .task(id: walk.id) {
                await generateSummary()
            }
        }
    }
}

private struct WalkStatCell: View {
    let icon: String
    let label: String
    let value: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.appTitle3)
                .foregroundStyle(AppColors.accent)
            Text(value)
                .font(.appTitle3.bold())
            Text(label)
                .font(.appCaption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Post Card
struct PostCard: View {
    let post: CommunityPost

    private var encodedUrl: URL? {
        URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
    }

    var body: some View {
        // Instagram-style tile: photo only, square, sharp corners. Caption,
        // place, date, and likes live in the detail sheet on tap.
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay(CachedAsyncImage(url: encodedUrl, contentMode: .fill))
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if post.likeCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 10))
                        Text("\(post.likeCount)")
                            .font(.appCaption2Bold)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.45), in: Capsule())
                    .padding(6)
                }
            }
    }
}

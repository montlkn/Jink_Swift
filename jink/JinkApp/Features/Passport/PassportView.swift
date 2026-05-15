import SwiftUI
import UIKit
import Auth
import MapKit

struct PassportView: View {
    @Environment(AppState.self) private var appState
    private var vm: PassportViewModel { appState.passportVM }
    @State private var showProfileDetail = false
    @State private var showScannedBuildings = false
    @State private var selectedFeaturedBuilding: Building? = nil
    @State private var selectedWalk: WalkSummary? = nil
    @State private var showContributions = false
    @State private var lastSeenTrigger = -1

    var body: some View {
        NavigationStack {
            passportContent
                .navigationDestination(isPresented: $showProfileDetail) {
                    if let p = vm.profile {
                        let orbAesthetic = appState.aestheticProfile ?? vm.aestheticProfile ?? AestheticProfile.default
                        ProfileDetailView(profile: p, aestheticProfile: orbAesthetic)
                    }
                }
                .navigationDestination(isPresented: $showContributions) {
                    ContributionsView().environment(appState)
                }
                .sheet(isPresented: $showScannedBuildings) {
                    ScannedBuildingsSheet()
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                }
                .fullScreenCover(item: $selectedFeaturedBuilding) { building in
                    FeaturedLandmarkView(building: building)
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
            }
        }
    }

    @ViewBuilder
    private var passportContent: some View {
        if vm.isLoading && vm.profile == nil {
            ProgressView("Loading passport…")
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
                        .padding(.top, 16)
                    }

                    PassportStatRow(
                        scanCount: vm.scanCount,
                        stampCount: vm.stampCount,
                        achievementCount: vm.achievementCount,
                        listCount: vm.listCount,
                        contributionCount: vm.contributions.count,
                        conversationCount: vm.conversationCount,
                        onScanTap: { showScannedBuildings = true },
                        onContributionsTap: { showContributions = true }
                    )
                    .padding(.top, 16)

                    if let featured = vm.featuredBuilding {
                        DailyFeaturedCard(
                            building: featured,
                            action: { selectedFeaturedBuilding = featured }
                        )
                        .padding(.top, 24)
                    }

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
                Text("No Passport Data")
                    .font(.appHeadline)
                if let error = vm.errorMessage {
                    Text(error)
                        .font(.appCaption)
                        .foregroundStyle(.red)
                }
                Button("Retry") {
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
                let tierColor = getTierColor(progress.currentTier)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("\(progress.currentTitle.uppercased())  ·  \(progress.currentTier.uppercased()) TIER")
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .foregroundStyle(.secondary)
                            .kerning(0.5)
                            .fixedSize()

                        if profile.streakCount > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "flame.fill")
                                    .font(.appMicro)
                                    .foregroundStyle(.orange.opacity(0.8))
                                Text("\(profile.streakCount)")
                                    .font(.appMicroBold)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    // Bar width = intrinsic width of this VStack (driven by rank text above)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(tierColor.opacity(0.10))
                                .frame(height: 2)
                            Capsule()
                                .fill(tierColor.opacity(0.5))
                                .frame(width: geo.size.width * CGFloat(progress.progressPercent / 100), height: 2)
                                .animation(.easeInOut(duration: 0.6), value: progress.progressPercent)
                        }
                    }
                    .frame(height: 2)
                }
                .fixedSize(horizontal: true, vertical: false)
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
    @Environment(BuildingCacheService.self) private var buildingCache
    @State private var selectedBuilding: ScannedBuilding? = nil
    @State private var selectedArchetype: String? = nil

    private var buildings: [ScannedBuilding] { buildingCache.scannedBuildings }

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
            BuildingInfoView(
                bin: building.bin,
                name: building.displayName,
                address: building.address ?? "",
                latitude: building.latitude,
                longitude: building.longitude,
                preloadedBuilding: BuildingCacheService.shared.cachedBuilding(for: building.bin)
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }
}

// MARK: - Scanned Building Card
struct ScannedBuildingCard: View {
    let building: ScannedBuilding

    var body: some View {
        HStack(spacing: 12) {
            // User's scan photo with R2 CDN fallback for older scans
            thumbnailImage


            VStack(alignment: .leading, spacing: 3) {
                // Line 1: Name or address
                Text(building.displayName)
                    .font(.appSubheadlineBold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                // Line 2: Style · Year
                let detail = [building.style, building.yearBuilt].compactMap { $0 }.joined(separator: " · ")
                if !detail.isEmpty {
                    Text(detail)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if building.name != nil, let addr = building.address {
                    // If we have a name, show address as secondary info
                    Text(addr)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                // Line 3: Date scanned
                if let date = building.scannedAt {
                    Text("Scanned \(date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.appCaption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.appCaption)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
    }

    private var thumbnailImage: some View {
        let cleanBin = building.bin.replacingOccurrences(of: ".0", with: "")
        let r2Pitch = URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(cleanBin)/0deg_40pitch.jpg")
        let r2Flat = URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(cleanBin)/0deg_0pitch.jpg")
        let userUrl: URL? = {
            guard let urlStr = building.photoUrl,
                  !urlStr.contains("/scans/") else { return nil }
            return URL(string: urlStr) ?? URL(string: urlStr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
        }()
        let heroUrl: URL? = building.heroImageUrl.flatMap { URL(string: $0) }
        let streetViewUrl: URL? = {
            guard let key = Bundle.main.infoDictionary?["MAPS_API_KEY"] as? String,
                  !key.isEmpty, !key.hasPrefix("$(") else { return nil }
            let location: String
            if let address = building.address, !address.isEmpty,
               let encoded = "\(address) New York NY".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                location = encoded
            } else if let lat = building.latitude, let lng = building.longitude {
                location = "\(lat),\(lng)"
            } else { return nil }
            return URL(string: "https://maps.googleapis.com/maps/api/streetview?size=400x400&location=\(location)&fov=90&pitch=20&source=outdoor&key=\(key)")
        }()
        let urls = [userUrl, heroUrl, r2Pitch, r2Flat, streetViewUrl].compactMap { $0 }

        return CachedFirstAvailableImage(urls: urls, contentMode: .fill) {
            Color(.systemGray5)
                .overlay {
                    Image(systemName: "building.2")
                        .font(.system(size: 22))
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

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottom) {
                GyroParallaxHeroView(building: building)
                    .frame(height: 240)

                LinearGradient(
                    colors: [.clear, .black.opacity(0.80)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .frame(height: 240)

                HalftoneOverlay()
                    .frame(height: 240)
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
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                            .font(.appCaption2)
                        Text("+75 XP")
                            .font(.appCaptionBold)
                    }
                    .foregroundStyle(AppColors.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.5), in: Capsule())
                    .overlay(Capsule().stroke(AppColors.accent.opacity(0.5), lineWidth: 1))
                }
                .padding(16)
            }
            .frame(height: 240)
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
    let achievementCount: Int
    let listCount: Int
    let contributionCount: Int
    let conversationCount: Int
    let onScanTap: () -> Void
    let onContributionsTap: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 28) {
                Button(action: onScanTap) { statItem(value: "\(scanCount)", label: "Scans") }
                    .buttonStyle(.plain)
                NavigationLink(destination: StampsView()) {
                    statItem(value: "\(stampCount)", label: "Stamps")
                }
                .buttonStyle(.plain)
                NavigationLink(destination: AchievementsView()) {
                    statItem(value: "\(achievementCount)", label: "Achievements")
                }
                .buttonStyle(.plain)
                NavigationLink(destination: ListsView()) {
                    statItem(value: "\(listCount)", label: "Lists")
                }
                .buttonStyle(.plain)
                NavigationLink(destination: SavedConversationsView()) {
                    statItem(value: "\(conversationCount)", label: "Conversations")
                }
                .buttonStyle(.plain)
                Button(action: onContributionsTap) {
                    statItem(value: "\(contributionCount)", label: "Contributions")
                }
                .buttonStyle(.plain)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 8)
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
    }

    private func statItem(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.appTitle2.weight(.regular))
                .foregroundStyle(.primary)
            Text(label)
                .font(.appMicro)
                .foregroundStyle(.secondary)
                .tracking(0.5)
        }
    }
}

// MARK: - Filter Pill
struct FilterPill: View {
    let label: String
    let isSelected: Bool
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.appCaption)
                .foregroundStyle(isSelected ? color : .secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    Capsule()
                        .fill(isSelected ? color.opacity(0.15) : Color(.systemGray6))
                )
                .overlay(
                    Capsule().stroke(isSelected ? color.opacity(0.5) : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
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
                    if let xp = walk.xpEarned, xp > 0 {
                        Text("+\(xp) XP")
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .foregroundStyle(AppColors.accent)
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
        NavigationStack {
            VStack(spacing: 0) {
                TerminalHeader(
                    title: "JINK_DEBRIEF",
                    status: loadingSummary ? "ANALYZING" : "SYNCED",
                    backAction: { dismiss() },
                    rightView: { AnyView(Button("Done") { dismiss() }.fontWeight(.semibold)) }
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

                        // XP badge
                        if let xp = walk.xpEarned, xp > 0 {
                            HStack(spacing: 6) {
                                Image(systemName: "bolt.fill")
                                    .foregroundStyle(AppColors.accent)
                                Text("+\(xp) XP EARNED")
                                    .font(.appMonospacedCaption(size: 13, weight: .black))
                                    .foregroundStyle(AppColors.accent)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(AppColors.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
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
                                Text("Analysing your walk…")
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
            .task(id: walk.id) {
                await generateSummary()
            }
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

// MARK: - Contribution Card
struct ContributionCard: View {
    let post: CommunityPost

    var displayName: String {
        if let place = post.placeName, !place.isEmpty { return place }
        return post.caption.isEmpty ? "Untitled contribution" : post.caption
    }

    var dateStr: String {
        guard let date = post.createdAt else { return "" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        HStack(spacing: 12) {
            let encodedUrl = URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
            CachedAsyncImage(url: encodedUrl, contentMode: .fill)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 3) {
                Text(displayName)
                    .font(.appSubheadlineBold)
                    .lineLimit(2)
                if !dateStr.isEmpty {
                    Text(dateStr)
                        .font(.appCaption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            if post.likeCount > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "heart.fill")
                        .font(.appCaption2)
                        .foregroundStyle(.red)
                    Text("\(post.likeCount)")
                        .font(.appCaption2)
                        .foregroundStyle(.secondary)
                }
            }

            Image(systemName: "chevron.right")
                .font(.appCaption)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
    }
}

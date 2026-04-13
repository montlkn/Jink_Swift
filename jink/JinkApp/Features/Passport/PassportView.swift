import SwiftUI
import Auth
import MapKit

struct PassportView: View {
    @Environment(AppState.self) private var appState
    private var vm: PassportViewModel { appState.passportVM }
    @State private var showProfileDetail = false
    @State private var showScannedBuildings = false
    @State private var selectedFeaturedBuilding: Building? = nil
    @State private var selectedWalk: WalkSummary? = nil
    @State private var selectedContribution: CommunityPost? = nil
    @State private var showSignOutConfirm = false
    @State private var lastSeenTrigger = -1

    var body: some View {
        NavigationStack {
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
                                .sheet(isPresented: $showProfileDetail) {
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

                            // Daily Featured Landmark
                            if let featured = vm.featuredBuilding {
                                DailyFeaturedCard(building: featured) {
                                    selectedFeaturedBuilding = featured
                                }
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
                                    NavigationLink(destination: TourSelectView()) {
                                        StatStripItem(icon: "map.fill", text: "Tours", color: AppColors.accent)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal)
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
                                            WalkRichCard(walk: walk)
                                                .onTapGesture { selectedWalk = walk }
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

                            // Contributions
                            if !vm.contributions.isEmpty {
                                VStack(spacing: 10) {
                                    Text("CONTRIBUTIONS")
                                        .font(.appMonospacedCaption(size: 10, weight: .black))
                                        .foregroundStyle(.tertiary)
                                        .tracking(1.5)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal)

                                    VStack(spacing: 8) {
                                        ForEach(vm.contributions) { post in
                                            Button { selectedContribution = post } label: {
                                                ContributionCard(post: post)
                                            }
                                            .buttonStyle(.plain)
                                            .contextMenu {
                                                Button(role: .destructive) {
                                                    Task { await vm.deleteContribution(id: post.id) }
                                                } label: {
                                                    Label("Delete", systemImage: "trash")
                                                }
                                            }
                                        }
                                    }
                                    .padding(.horizontal)
                                }
                            }
                        }
                        .padding(.vertical, 16)

                    }
                    .sheet(item: $selectedContribution) { post in
                        CommunityPostDetailSheet(post: post)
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
                                Task {
                                    await vm.load(userId: userId)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            .sheet(isPresented: $showScannedBuildings) {
                ScannedBuildingsSheet(buildings: vm.scannedBuildings)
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
            .navigationTitle("Passport")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
        .task(id: "\(appState.passportRefreshTrigger)-\(appState.currentUser?.id.uuidString ?? "")") {
            if let userId = appState.currentUser?.id.uuidString {
                let trigger = appState.passportRefreshTrigger
                let isNewTrigger = trigger != lastSeenTrigger && lastSeenTrigger != -1
                lastSeenTrigger = trigger
                await vm.load(userId: userId, force: isNewTrigger)
            }
        }
    }
}

// MARK: - Passport Header
struct PassportHeaderView: View {
    let vm: PassportViewModel
    let onScanTap: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let profile = vm.profile {
                let passportNumber = "JNK-" + profile.id.replacingOccurrences(of: "-", with: "").prefix(6).uppercased()
                Text(passportNumber)
                    .font(.appMonospacedCaption(size: 11, weight: .regular))
                    .foregroundStyle(.tertiary)
                    .kerning(1.5)
            }
            Text("Passport")
                .font(.appLargeTitle)

            HStack(spacing: 16) {
                Button(action: onScanTap) {
                    HStack(spacing: 4) {
                        Text("\(vm.scanCount)")
                            .fontWeight(.semibold)
                        Text("Scanned")
                        Image(systemName: "chevron.right")
                            .font(.appCaption)
                    }
                    .font(.appCallout)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

if let profile = vm.profile, profile.streakCount > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "flame.fill")
                            .font(.appCaption)
                            .foregroundStyle(.orange)
                        Text("\(profile.streakCount)")
                            .fontWeight(.semibold)
                    }
                    .font(.appCallout)
                    .foregroundStyle(.secondary)
                }
            }

            // Level indicator + XP progress bar
            if let profile = vm.profile {
                let progress = getProgressToNextLevel(profile.totalXp)
                let levelConfig = getLevelConfig(progress.currentLevel)
                VStack(alignment: .leading, spacing: 6) {
                    let title = levelConfig.title.isEmpty ? (profile.levelTitle ?? "") : levelConfig.title
                    Text("LVL \(progress.currentLevel)\(title.isEmpty ? "" : " · \(title.uppercased())")")
                        .font(.appMonospacedCaption(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color(.systemGray5))
                                .frame(height: 4)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(AppColors.accent)
                                .frame(width: geo.size.width * CGFloat(progress.progressPercent / 100), height: 4)
                        }
                    }
                    .frame(height: 4)
                    .frame(maxWidth: 200)

                    Text("\(progress.xpNeeded - progress.xpInLevel) XP to Level \(progress.nextLevel)")
                        .font(.appMonospacedCaption(size: 10))
                        .foregroundStyle(.tertiary)
                }
                .padding(.top, 2)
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
        NavigationStack {
            Group {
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
                    }
                }
            }
            .navigationTitle("Scanned Buildings")
            .navigationBarTitleDisplayMode(.inline)
        }
        .sheet(item: $selectedBuilding) { building in
            BuildingInfoView(bin: building.bin, name: building.displayName, address: building.address ?? "")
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

    @ViewBuilder
    private var thumbnailImage: some View {
        let cleanBin = building.bin.replacingOccurrences(of: ".0", with: "")
        let r2Pitch = URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(cleanBin)/0deg_40pitch.jpg")
        let r2Flat  = URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(cleanBin)/0deg_0pitch.jpg")
        
        let userUrl: URL? = {
            guard let urlStr = building.photoUrl else { return nil }
            return URL(string: urlStr) ?? URL(string: urlStr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
        }()

        // Priority: user scan photo → R2 40pitch → R2 0pitch → placeholder
        if let userUrl {
            AsyncImage(url: userUrl) { phase in
                if let img = phase.image {
                    img.resizable().aspectRatio(contentMode: .fill)
                } else if phase.error != nil {
                    r2FallbackView(pitch: r2Pitch, flat: r2Flat)
                } else {
                    Rectangle().fill(Color(.systemGray5)).overlay(ProgressView().scaleEffect(0.7))
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            r2FallbackView(pitch: r2Pitch, flat: r2Flat)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    @ViewBuilder
    private func r2FallbackView(pitch: URL?, flat: URL?) -> some View {
        AsyncImage(url: pitch) { phase in
            if let img = phase.image {
                img.resizable().aspectRatio(contentMode: .fill)
            } else if phase.error != nil {
                AsyncImage(url: flat) { p in
                    if let img = p.image {
                        img.resizable().aspectRatio(contentMode: .fill)
                    } else if p.error != nil {
                        Rectangle().fill(Color(.systemGray5)).overlay(Image(systemName: "building.2").foregroundStyle(.secondary))
                    } else {
                        Rectangle().fill(Color(.systemGray5)).overlay(ProgressView().scaleEffect(0.7))
                    }
                }
            } else {
                Rectangle().fill(Color(.systemGray5)).overlay(ProgressView().scaleEffect(0.7))
            }
        }
    }
}

// MARK: - Shimmer

private struct ShimmerView: View {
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

struct DailyFeaturedCard: View {
    let building: Building
    let action: () -> Void

    private var cleanBin: String { building.bin.replacingOccurrences(of: ".0", with: "") }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottom) {
                // Hero image with pitch fallback
                AsyncImage(url: URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(cleanBin)/0deg_40pitch.jpg")) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else if phase.error != nil {
                        AsyncImage(url: URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(cleanBin)/0deg_0pitch.jpg")) { phase2 in
                            if let image2 = phase2.image {
                                image2.resizable().scaledToFill()
                            } else {
                                Color(hex: "#0A0A0C")
                                    .overlay(Image(systemName: "building.columns").font(.appNumericSM).foregroundStyle(.white.opacity(0.15)))
                            }
                        }
                    } else {
                        ShimmerView()
                    }
                }
                .frame(height: 240)
                .clipped()

                // Gradient overlay
                LinearGradient(
                    colors: [.clear, .black.opacity(0.75)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 240)

                // Bottom content
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let style = building.style {
                            Text(style.uppercased())
                                .font(.appMonospacedCaption(size: 9, weight: .bold))
                                .foregroundStyle(.white.opacity(0.6))
                                .kerning(0.8)
                        }
                        Text(building.name ?? building.address ?? "Featured Landmark")
                            .font(.appTitle5)
                            .foregroundStyle(.white)
                            .lineLimit(2)
                    }
                    Spacer()
                    // XP bonus badge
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
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.08), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
    }
}

// MARK: - Stat Strip Item
struct StatStripItem: View {
    let icon: String
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.appFootnote)
                .foregroundStyle(color)
            Text(text)
                .font(.appFootnoteBold)
                .foregroundStyle(.primary)
            Image(systemName: "chevron.right")
                .font(.appNano)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Capsule().stroke(Color(.systemGray4), lineWidth: 0.5))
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
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct StatChip: View {
    let icon: String
    let value: String
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.appMicro)
            Text(value).font(.appCaption2Semi)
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
            .navigationTitle("Jink Debrief")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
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

// MARK: - Contribution Card
struct ContributionCard: View {
    let post: CommunityPost

    var displayName: String {
        post.caption.isEmpty ? "Untitled contribution" : post.caption
    }

    var dateStr: String {
        guard let date = post.createdAt else { return "" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        HStack(spacing: 12) {
            let encodedUrl = URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
            AsyncImage(url: encodedUrl) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else if phase.error != nil {
                    Rectangle().fill(Color(.systemGray5))
                        .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                } else {
                    Rectangle().fill(Color(.systemGray5))
                        .overlay(ProgressView().scaleEffect(0.7))
                }
            }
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

            Image(systemName: "chevron.right")
                .font(.appCaption)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
    }
}

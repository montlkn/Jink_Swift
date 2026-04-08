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
                                        .font(.system(size: 16, weight: .semibold))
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
                                        .font(.system(size: 18, weight: .bold, design: .serif))
                                        .multilineTextAlignment(.center)
                                    Text("Scan your first building to claim it.")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                    Button {
                                        appState.requestedTab = "scan"
                                    } label: {
                                        Label("Open Scanner", systemImage: "camera.viewfinder")
                                            .font(.system(size: 15, weight: .semibold))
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
                                    NavigationLink(destination: TourSelectView()) {
                                        StatStripItem(icon: "map.fill", text: "Tours", color: AppColors.accent)
                                    }
                                    .buttonStyle(.plain)
                                    NavigationLink(destination: ListsView()) {
                                        StatStripItem(icon: "list.bullet", text: "Lists", color: AppColors.accent)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal)
                            }

                            // Past Jinks
                            if !vm.walkSummaries.isEmpty {
                                VStack(spacing: 10) {
                                    Text("PAST JINKS")
                                        .font(.system(size: 10, weight: .black, design: .monospaced))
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
                                                    .font(.system(size: 13, weight: .semibold))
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
                                        .font(.system(size: 10, weight: .black, design: .monospaced))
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
                            .font(.headline)
                        if let error = vm.errorMessage {
                            Text(error)
                                .font(.caption)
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
            Text("Passport")
                .font(.system(size: 34, weight: .bold))

            HStack(spacing: 16) {
                Button(action: onScanTap) {
                    HStack(spacing: 4) {
                        Text("\(vm.scanCount)")
                            .fontWeight(.semibold)
                        Text("Scanned")
                        Image(systemName: "chevron.right")
                            .font(.caption)
                    }
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

if let profile = vm.profile, profile.streakCount > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "flame.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text("\(profile.streakCount)")
                            .fontWeight(.semibold)
                    }
                    .font(.system(size: 16))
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
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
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
                        .font(.system(size: 10, design: .monospaced))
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
struct ScannedBuildingsSheet: View {
    let buildings: [ScannedBuilding]
    @State private var selectedBuilding: ScannedBuilding? = nil

    var body: some View {
        NavigationStack {
            Group {
                if buildings.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "building.2")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("No scanned buildings yet")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(buildings) { building in
                                Button {
                                    selectedBuilding = building
                                } label: {
                                    ScannedBuildingCard(building: building)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.top, 8)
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
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                // Line 2: Style · Year
                let detail = [building.style, building.yearBuilt].compactMap { $0 }.joined(separator: " · ")
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if building.name != nil, let addr = building.address {
                    // If we have a name, show address as secondary info
                    Text(addr)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                // Line 3: Date scanned
                if let date = building.scannedAt {
                    Text("Scanned \(date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var thumbnailImage: some View {
        let r2Url = URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(building.bin)/0deg_40pitch.jpg")
        let userUrl = building.photoUrl.flatMap(URL.init)
        if let userUrl {
            AsyncImage(url: userUrl) { phase in
                if let img = phase.image {
                    img.resizable().aspectRatio(contentMode: .fill)
                } else if phase.error != nil {
                    AsyncImage(url: r2Url) { p in
                        if let img = p.image { img.resizable().aspectRatio(contentMode: .fill) }
                        else { Rectangle().fill(Color(.systemGray5)).overlay(Image(systemName: "building.2").foregroundStyle(.secondary)) }
                    }
                } else {
                    Rectangle().fill(Color(.systemGray5)).overlay(ProgressView().scaleEffect(0.7))
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            AsyncImage(url: r2Url) { phase in
                if let img = phase.image {
                    img.resizable().aspectRatio(contentMode: .fill)
                } else if phase.error != nil {
                    Rectangle().fill(Color(.systemGray5)).overlay(Image(systemName: "building.2").foregroundStyle(.secondary))
                } else {
                    Rectangle().fill(Color(.systemGray5)).overlay(ProgressView().scaleEffect(0.7))
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10))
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
                                    .overlay(Image(systemName: "building.columns").font(.system(size: 40)).foregroundStyle(.white.opacity(0.15)))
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
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.6))
                                .kerning(0.8)
                        }
                        Text(building.name ?? building.address ?? "Featured Landmark")
                            .font(.system(size: 18, weight: .black, design: .serif))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                    }
                    Spacer()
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
                .font(.system(size: 13))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
            Image(systemName: "chevron.right")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Capsule().stroke(Color(.systemGray4), lineWidth: 0.5))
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
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let borough = walk.borough, !borough.isEmpty {
                        Text(borough.uppercased())
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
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
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(AppColors.accent)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2)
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
            Image(systemName: icon).font(.system(size: 10))
            Text(value).font(.system(size: 11, weight: .semibold))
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
                                    .font(.system(size: 22, weight: .black))
                            }
                            if let borough = walk.borough, !borough.isEmpty {
                                Text(borough.uppercased())
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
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
                                    .font(.system(size: 13, weight: .black, design: .monospaced))
                                    .foregroundStyle(AppColors.accent)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(AppColors.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                        }

                        // AI walk summary
                        if let summary = aiSummary {
                            Text(summary)
                                .font(.system(size: 15))
                                .lineSpacing(5)
                                .foregroundStyle(.primary.opacity(0.85))
                                .fixedSize(horizontal: false, vertical: true)
                        } else if loadingSummary {
                            HStack(spacing: 8) {
                                ProgressView().scaleEffect(0.75)
                                Text("Analysing your walk…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // Footer ID
                        Text("JINK \u{00B7} \(walk.id.prefix(8).uppercased())")
                            .font(.system(size: 10, design: .monospaced))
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
                .font(.title3)
                .foregroundStyle(AppColors.accent)
            Text(value)
                .font(.title3.bold())
            Text(label)
                .font(.caption2)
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
            AsyncImage(url: URL(string: post.imageUrl)) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    Rectangle().fill(Color(.systemGray5))
                        .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 3) {
                Text(displayName)
                    .font(.subheadline.bold())
                    .lineLimit(2)
                if !dateStr.isEmpty {
                    Text(dateStr)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
    }
}

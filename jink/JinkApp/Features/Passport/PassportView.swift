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
                                VStack(spacing: 12) {
                                    Image(systemName: "building.2.crop.circle")
                                        .font(.system(size: 40))
                                        .foregroundStyle(AppColors.accent)
                                    Text("Welcome to Jink")
                                        .font(.headline)
                                    Text("Scan buildings and take walks to fill your passport. Use the Scan and Walk tabs to get started.")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                }
                                .padding(.horizontal, 32)
                                .padding(.vertical, 16)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                                .padding(.horizontal)
                            }

                            // Daily Featured Landmark
                            if let featured = vm.featuredBuilding {
                                DailyFeaturedCard(building: featured) {
                                    selectedFeaturedBuilding = featured
                                }
                            }

                            // Stats Grid — unified 2x2
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                                NavigationLink(destination: StampsView()) {
                                    PassportStatCard(icon: "mappin.circle.fill", value: "\(vm.stampCount)", label: "Stamps", color: AppColors.passport.stamp)
                                }
                                .buttonStyle(.plain)
                                NavigationLink(destination: AchievementsView()) {
                                    PassportStatCard(icon: "trophy.fill", value: "\(vm.achievementCount)", label: "Achievements", color: AppColors.passport.achievement)
                                }
                                .buttonStyle(.plain)
                                NavigationLink(destination: TourSelectView()) {
                                    PassportStatCard(icon: "map.fill", value: "Tours", label: "Guided Walks", color: Color(hex: "#00AEEF"))
                                }
                                .buttonStyle(.plain)
                                NavigationLink(destination: ListsView()) {
                                    PassportStatCard(icon: "list.bullet", value: "Lists", label: "Saved Buildings", color: Color(hex: "#00AEEF"))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal)

                            // Past Jinks
                            if !vm.walkSummaries.isEmpty {
                                VStack(spacing: 10) {
                                    Text("Past Jinks")
                                        .font(.headline)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal)

                                    VStack(spacing: 8) {
                                        ForEach(vm.walkSummaries) { walk in
                                            WalkRichCard(walk: walk)
                                                .onTapGesture { selectedWalk = walk }
                                        }
                                    }
                                    .padding(.horizontal)
                                }
                                .sheet(item: $selectedWalk) { walk in
                                    WalkSummaryDetailSheet(walk: walk)
                                }
                            }

                            // Contributions
                            if !vm.contributions.isEmpty {
                                VStack(spacing: 10) {
                                    Text("Your Contributions")
                                        .font(.headline)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal)

                                    List {
                                        ForEach(vm.contributions) { post in
                                            Button { selectedContribution = post } label: {
                                                ContributionCard(post: post)
                                            }
                                            .buttonStyle(.plain)
                                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                                            .listRowSeparator(.hidden)
                                            .listRowBackground(Color.clear)
                                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                                Button(role: .destructive) {
                                                    Task { await vm.deleteContribution(id: post.id) }
                                                } label: {
                                                    Label("Delete", systemImage: "trash")
                                                }
                                            }
                                        }
                                    }
                                    .listStyle(.plain)
                                    .scrollDisabled(true)
                                    .frame(height: CGFloat(vm.contributions.count) * 92)
                                }
                            }
                        }
                        .padding(.vertical, 16)

                        // Version footer
                        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                           let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                            Text("v\(version) (\(build))")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .padding(.bottom, 8)
                        }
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
                                    await vm.load(userId: userId, appState: appState)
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
                    await vm.load(userId: userId, appState: appState)
                }
            }
        }
        .task(id: "\(appState.passportRefreshTrigger)-\(appState.currentUser?.id.uuidString ?? "")") {
            if let userId = appState.currentUser?.id.uuidString {
                await vm.load(userId: userId, appState: appState)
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

                if let profile = vm.profile, profile.totalXp > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                            .font(.caption)
                            .foregroundStyle(AppColors.accent)
                        Text("\(profile.totalXp) XP")
                            .fontWeight(.semibold)
                    }
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                }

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

            // Level indicator — compute from total_xp to avoid stale DB level column
            if let profile = vm.profile {
                let computedLevel = getLevelFromXP(profile.totalXp)
                let levelConfig = getLevelConfig(computedLevel)
                if computedLevel > 1 || profile.levelTitle != nil {
                    HStack(spacing: 6) {
                        Text("LEVEL \(computedLevel)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(AppColors.accent, in: Capsule())

                        let title = levelConfig.title.isEmpty ? (profile.levelTitle ?? "") : levelConfig.title
                        if !title.isEmpty {
                            Text(title.uppercased())
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 2)
                }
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
            // User's scan photo
            AsyncImage(url: URL(string: building.photoUrl ?? "")) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    Rectangle().fill(Color(.systemGray5))
                        .overlay(Image(systemName: "building.2").foregroundStyle(.secondary))
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10))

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
}

// MARK: - Daily Featured Card

struct DailyFeaturedCard: View {
    let building: Building
    let action: () -> Void

    private var cdnUrl: URL? {
        let bin = building.bin.replacingOccurrences(of: ".0", with: "")
        return URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(bin)/0deg_40pitch.jpg")
    }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottom) {
                // Hero image
                AsyncImage(url: cdnUrl) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Color(hex: "#0A0A0C")
                            .overlay(
                                Image(systemName: "building.columns")
                                    .font(.system(size: 40))
                                    .foregroundStyle(.white.opacity(0.15))
                            )
                    }
                }
                .frame(height: 200)
                .clipped()

                // Gradient overlay
                LinearGradient(
                    colors: [.clear, .black.opacity(0.75)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 200)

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
                    Text("DOSSIER")
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(AppColors.accent, in: Capsule())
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

// MARK: - Passport Stat Card (unified)
struct PassportStatCard: View {
    let icon: String
    let value: String
    let label: String
    let color: Color

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
            Text(value)
                .font(.title.bold().monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Walk Rich Card
struct WalkRichCard: View {
    let walk: WalkSummary

    var walkDateStr: String {
        guard let date = walk.endedAt else { return "—" }
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, yyyy"
        return formatter.string(from: date).uppercased()
    }

    var walkDurationStr: String {
        guard let start = walk.startedAt, let end = walk.endedAt else { return "—" }
        let interval = Int(end.timeIntervalSince(start))
        let hours = interval / 3600
        let minutes = (interval % 3600) / 60
        if hours > 0 { return String(format: "%dh %02dm", hours, minutes) }
        return String(format: "%dm", minutes)
    }

    var walkDistanceStr: String? {
        guard let dist = walk.distanceKm else { return nil }
        return String(format: "%.1f km", dist)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Top row: date + borough
            HStack {
                Text(walkDateStr)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                if let borough = walk.borough, !borough.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "mappin")
                            .font(.system(size: 9))
                        Text(borough.capitalized)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                }
            }

            // Stats row: duration, distance, XP
            HStack(spacing: 12) {
                Label(walkDurationStr, systemImage: "clock")
                if let dist = walkDistanceStr {
                    Label(dist, systemImage: "figure.walk")
                }
                if let xp = walk.xpEarned, xp > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(AppColors.accent)
                        Text("+\(xp) XP")
                    }
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(AppColors.accent)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .font(.subheadline.bold())
        }
        .padding(12)
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - Walk Summary Detail Sheet
struct WalkSummaryDetailSheet: View {
    let walk: WalkSummary
    @Environment(\.dismiss) private var dismiss

    var durationStr: String {
        guard let start = walk.startedAt, let end = walk.endedAt else { return "—" }
        let interval = Int(end.timeIntervalSince(start))
        let hours = interval / 3600
        let minutes = (interval % 3600) / 60
        if hours > 0 { return String(format: "%dh %02dm", hours, minutes) }
        return String(format: "%dm", minutes)
    }

    var dateStr: String {
        guard let date = walk.endedAt else { return "—" }
        return date.formatted(date: .long, time: .omitted)
    }

    private var walkCoordinate: CLLocationCoordinate2D? {
        guard let lat = walk.originLat, let lng = walk.originLng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    // Map snapshot at top if we have origin coordinates
                    if let coord = walkCoordinate {
                        Map(initialPosition: .region(MKCoordinateRegion(
                            center: coord,
                            span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
                        ))) {
                            Marker("Walk Start", coordinate: coord)
                                .tint(AppColors.accent)
                        }
                        .frame(height: 200)
                        .clipShape(RoundedRectangle(cornerRadius: 0))
                        .allowsHitTesting(false)
                    }

                    VStack(spacing: 24) {
                        VStack(spacing: 4) {
                            Text(dateStr)
                                .font(.title3.bold())
                            if let borough = walk.borough, !borough.isEmpty {
                                Text(borough.uppercased())
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 24)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            WalkStatCell(icon: "clock", label: "Duration", value: durationStr)
                            if let dist = walk.distanceKm {
                                WalkStatCell(icon: "figure.walk", label: "Distance", value: String(format: "%.1f km", dist))
                            }
                        }
                        .padding(.horizontal)

                        Text("JINK \u{00B7} \(walk.id.prefix(8).uppercased())")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .navigationTitle("Walk Summary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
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

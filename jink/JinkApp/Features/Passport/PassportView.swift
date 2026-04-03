import SwiftUI
import Auth

struct PassportView: View {
    @Environment(AppState.self) private var appState
    @State private var showProfileDetail = false
    @State private var showScannedBuildings = false
    @State private var showStamps = false
    @State private var selectedWalk: WalkSummary? = nil
    @State private var selectedLandmark: Building? = nil

    var body: some View {
        NavigationStack {
            Group {
                if appState.passportVM.isLoading && appState.passportVM.profile == nil {
                    ProgressView("Loading passport…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let profile = appState.passportVM.profile {
                    ScrollView {
                        VStack(spacing: 24) {
                            // Passport Header
                            PassportHeaderView(vm: appState.passportVM, onScanTap: { showScannedBuildings = true })

                            // Archetype Orb — use live profile from AppState, fall back to VM, then default
                            let orbAesthetic = appState.aestheticProfile ?? appState.passportVM.aestheticProfile ?? AestheticProfile.default
                            ArchetypeOrb(aesthetic: orbAesthetic, tapAction: { showProfileDetail = true })
                                .sheet(isPresented: $showProfileDetail) {
                                    ProfileDetailView(profile: profile, aestheticProfile: orbAesthetic)
                                }

                            // Featured Landmark
                            if let landmark = appState.passportVM.featuredLandmark {
                                FeaturedLandmarkCard(building: landmark)
                                    .padding(.horizontal)
                                    .onTapGesture { selectedLandmark = landmark }
                                    .sheet(item: $selectedLandmark) { b in
                                        LandmarkDossierSheet(building: b)
                                    }
                            }

                            // Getting started CTA for new users (only after first real load)
                            if appState.passportVM.hasLoadedOnce && appState.passportVM.scanCount == 0 && appState.passportVM.walkSummaries.isEmpty {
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

                            // Stats Grid
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                                Button { showStamps = true } label: {
                                    PassportStatCard(icon: "mappin.circle.fill", value: "\(appState.passportVM.stampCount)", label: "Stamps", color: AppColors.passport.stamp)
                                }
                                .buttonStyle(.plain)
                                NavigationLink(destination: AchievementsView()) {
                                    PassportStatCard(icon: "trophy.fill", value: "\(appState.passportVM.achievementCount)", label: "Achievements", color: AppColors.passport.achievement)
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
                            if !appState.passportVM.walkSummaries.isEmpty {
                                VStack(spacing: 10) {
                                    Text("Past Jinks")
                                        .font(.headline)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal)

                                    VStack(spacing: 8) {
                                        ForEach(appState.passportVM.walkSummaries) { walk in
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
                            if !appState.passportVM.contributions.isEmpty {
                                VStack(spacing: 10) {
                                    Text("Your Contributions")
                                        .font(.headline)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal)

                                    VStack(spacing: 8) {
                                        ForEach(appState.passportVM.contributions) { post in
                                            ContributionCard(post: post)
                                                .swipeActions(edge: .trailing) {
                                                    Button(role: .destructive) {
                                                        Task { await appState.passportVM.deleteContribution(id: post.id) }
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

                        // Sign out + version footer
                        VStack(spacing: 16) {
                            Button(action: {
                                Task { try? await appState.signOut() }
                            }) {
                                Text("Sign Out")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.red)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                            }
                            .padding(.horizontal)

                            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                               let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                                Text("v\(version) (\(build))")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.bottom, 8)
                    }
                } else {
                    VStack(spacing: 12) {
                        Text("No Passport Data")
                            .font(.headline)
                        if let error = appState.passportVM.errorMessage {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        Button("Retry") {
                            if let userId = appState.currentUser?.id.uuidString {
                                Task {
                                    await appState.passportVM.load(userId: userId)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            .sheet(isPresented: $showScannedBuildings) {
                    ScannedBuildingsSheet(buildings: appState.passportVM.scannedBuildings)
                }
            .sheet(isPresented: $showStamps) {
                    StampsView()
                        .environment(appState)
                }
            .refreshable {
                if let userId = appState.currentUser?.id.uuidString {
                    await appState.passportVM.load(userId: userId)
                }
            }
        }
        .task(id: "\(appState.passportRefreshTrigger)-\(appState.currentUser?.id.uuidString ?? "")") {
            if let userId = appState.currentUser?.id.uuidString {
                await appState.passportVM.load(userId: userId)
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
                                NavigationLink(destination: BuildingInfoView(bin: building.bin, name: building.displayName, address: building.address ?? "")) {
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
                // Line 1: Name or address (never show raw BINs)
                let safeDisplayName: String = {
                    let n = building.displayName
                    let isRawBin = n.allSatisfy({ $0.isNumber }) && n.count >= 5
                    return isRawBin ? "Unnamed Building" : n
                }()
                Text(safeDisplayName)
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

// MARK: - Featured Landmark Card
struct FeaturedLandmarkCard: View {
    let building: Building

    private var cdnImageUrl: URL? {
        URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(building.bin)/0deg_40pitch.jpg")
    }

    private var pullQuote: String {
        guard let desc = building.description, !desc.isEmpty else { return "" }
        let sentence = desc.components(separatedBy: ". ").first ?? desc
        return sentence
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            AsyncImage(url: cdnImageUrl) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    Rectangle().fill(Color(.systemGray4))
                        .overlay(Image(systemName: "building.2").font(.largeTitle).foregroundStyle(.secondary))
                }
            }
            .aspectRatio(16/9, contentMode: .fit)
            .clipped()

            // Gradient overlay
            LinearGradient(
                colors: [.clear, .black.opacity(0.72)],
                startPoint: .center,
                endPoint: .bottom
            )

            // Text content
            VStack(alignment: .leading, spacing: 4) {
                if !pullQuote.isEmpty {
                    Text(pullQuote)
                        .font(.caption.italic())
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(2)
                }
                Text(building.displayName)
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }
            .padding(14)

            // Read Dossier button
            VStack {
                HStack {
                    Spacer()
                    Text("Read Dossier")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(AppColors.accent, in: Capsule())
                }
                .padding(12)
                Spacer()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: - Landmark Dossier Sheet
struct LandmarkDossierSheet: View {
    let building: Building
    @Environment(\.dismiss) private var dismiss

    private var cdnImageUrl: URL? {
        URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(building.bin)/0deg_40pitch.jpg")
    }

    private var mapsUrl: URL? {
        guard let lat = building.latitude, let lng = building.longitude else { return nil }
        return URL(string: "maps://?daddr=\(lat),\(lng)&dirflg=w")
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    // Hero image
                    AsyncImage(url: cdnImageUrl) { phase in
                        if let image = phase.image {
                            image.resizable().aspectRatio(contentMode: .fill)
                        } else {
                            Rectangle().fill(Color(.systemGray4))
                                .overlay(Image(systemName: "building.2").font(.largeTitle).foregroundStyle(.secondary))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .aspectRatio(16/9, contentMode: .fit)
                    .clipped()

                    VStack(alignment: .leading, spacing: 20) {
                        // Category + style chips
                        HStack(spacing: 8) {
                            if let style = building.style, !style.isEmpty, style != "0" {
                                Text(style.uppercased())
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(AppColors.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(AppColors.accent.opacity(0.12), in: Capsule())
                            }
                            if building.landmark == "1" || building.landmark?.lowercased() == "true" {
                                Text("NYC LANDMARK")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.orange.opacity(0.12), in: Capsule())
                            }
                        }

                        // Headline
                        Text(building.displayName)
                            .font(.system(size: 28, weight: .bold))

                        if let address = building.address, !address.isEmpty {
                            Text(address)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        // Navigation CTA
                        if let url = mapsUrl {
                            Link(destination: url) {
                                HStack {
                                    Image(systemName: "location.fill")
                                    Text("Begin Navigation")
                                        .fontWeight(.semibold)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(AppColors.accent, in: RoundedRectangle(cornerRadius: 12))
                                .foregroundStyle(.white)
                            }
                        }

                        Divider()

                        // Article body
                        if let description = building.description, !description.isEmpty {
                            Text(description)
                                .font(.body)
                                .lineSpacing(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        // Technical specifications
                        VStack(alignment: .leading, spacing: 12) {
                            Text("TECHNICAL SPECIFICATIONS")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.secondary)

                            let specs: [(String, String?)] = [
                                ("Year Built", building.yearBuilt.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }),
                                ("Architect", building.architect.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }),
                                ("Style", building.style.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }),
                                ("Materials", building.materials.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 })
                            ]
                            ForEach(specs.filter { $0.1 != nil }, id: \.0) { spec in
                                HStack {
                                    Text(spec.0)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(spec.1!)
                                        .font(.caption.bold())
                                }
                                Divider()
                            }
                        }
                    }
                    .padding(20)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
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
        if hours > 0 {
            return String(format: "%dh %02dm", hours, minutes)
        }
        return String(format: "%dm", minutes)
    }

    var walkDistanceStr: String? {
        guard let dist = walk.distanceKm else { return nil }
        return String(format: "%.1f km", dist)
    }

    var boroughStr: String {
        (walk.borough?.isEmpty == false ? walk.borough! : "Jink").uppercased()
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left accent bar
            Rectangle()
                .fill(AppColors.passport.walk)
                .frame(width: 3)
                .clipShape(RoundedRectangle(cornerRadius: 2))

            VStack(alignment: .leading, spacing: 6) {
                // Top row: date + borough
                HStack {
                    Text(walkDateStr)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(boroughStr)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(AppColors.passport.walk.opacity(0.7), in: Capsule())
                }

                // Middle: duration + distance
                HStack(spacing: 12) {
                    Label(walkDurationStr, systemImage: "clock")
                    if let dist = walkDistanceStr {
                        Label(dist, systemImage: "figure.walk")
                    }
                }
                .font(.subheadline.bold())

                // Bottom: XP
                if let xp = walk.xpEarned, xp > 0 {
                    Text("+\(xp) XP")
                        .font(.caption.bold())
                        .foregroundStyle(AppColors.accent)
                }
            }
            .padding(12)

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.trailing, 12)
        }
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

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // Header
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

                    // Stats grid
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        WalkStatCell(icon: "clock", label: "Duration", value: durationStr)
                        if let dist = walk.distanceKm {
                            WalkStatCell(icon: "figure.walk", label: "Distance", value: String(format: "%.1f km", dist))
                        }
                        if let xp = walk.xpEarned, xp > 0 {
                            WalkStatCell(icon: "bolt.fill", label: "XP Earned", value: "+\(xp)")
                        }
                    }
                    .padding(.horizontal)

                    // Jink ID
                    Text("JINK · \(walk.id.prefix(8).uppercased())")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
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

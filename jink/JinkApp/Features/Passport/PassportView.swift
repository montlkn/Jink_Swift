import SwiftUI
import UIKit
import Auth
import MapKit

struct PassportView: View {
    @Environment(AppState.self) private var appState
    /// Set when the Passport is raised from the map orb as a full-screen
    /// page. Shows a close chip in the header.
    var onClose: (() -> Void)? = nil
    private var vm: PassportViewModel { appState.passportVM }
    @State private var showProfileDetail = false
    /// Grabs your live orb for the Passport share card.
    @State private var orbSnapshotter = OrbSnapshotter()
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
    @State private var showQuiz = false

    var body: some View {
        NavigationStack {
            passportContent
                // Loading or failed: no header yet, so the close chip
                // lives here.
                .overlay(alignment: .topTrailing) {
                    if let onClose, vm.profile == nil {
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.appCaption)
                                .foregroundStyle(AppColors.ink.primary)
                                .frame(width: 36, height: 36)
                                .background(AppColors.paper.inset, in: Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(16)
                    }
                }
                .overlay {
                    if showCoach {
                        SpotlightCoachOverlay(
                            surfaceKey: "passport",
                            steps: passportCoachSteps,
                            isPresented: $showCoach
                        )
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
                .fullScreenCover(isPresented: $showQuiz) {
                    OnboardingQuizView(isPresented: $showQuiz)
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
            "Collected", "Lists", "Saved", "Added"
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
                body: "\(sectionList). Tap any to open it. Collected is every building you've scanned, Lists are your collections, Saved holds your likes and Kit passages, Added is every fact and photo you've contributed."
            ),
            CoachStep(
                icon: "star.square.fill",
                title: "Today & your jinks",
                body: "Today's puzzle is a quick daily read on the city. Below it sit your spots and the history of your past jinks."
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
                    PassportHeaderView(vm: vm, aesthetic: orbAesthetic, snapshotter: orbSnapshotter, onClose: onClose)

                    ArchetypeOrb(aesthetic: orbAesthetic, tapAction: {
                        if appState.hasTakenQuiz == false { showQuiz = true } else { showProfileDetail = true }
                    }, snapshotter: orbSnapshotter)
                    .overlay(alignment: .bottom) {
                        // No quiz yet: the orb is a default, not them. It says
                        // so and offers the way to make it theirs.
                        if appState.hasTakenQuiz == false {
                            Button(action: { showQuiz = true }) {
                                VStack(spacing: 3) {
                                    Text("Want to make me yours?")
                                        .font(.appCaption)
                                        .foregroundStyle(AppColors.ink.primary)
                                    Text("TAKE THE QUIZ")
                                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                                        .tracking(1.2)
                                        .foregroundStyle(AppColors.accent)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(AppColors.paper.card, in: RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(AppColors.ink.hairline, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .offset(y: 14)
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, appState.hasTakenQuiz == false ? 18 : 0)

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
                                    .background(AppColors.accent, in: Rectangle())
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
                        listCount: vm.listCount,
                        savedCount: SavedView.total(conversationCount: vm.conversationCount),
                        contributionCount: vm.contributionCount,
                        conversationCount: vm.conversationCount,
                        onScanTap: { showScannedBuildings = true },
                        onContributionsTap: { showMyContributions = true }
                    )
                    .padding(.top, 16)

                    // 2. Today's puzzle. The featured building was cut in the
                    // v1 redesign: the puzzle is the daily reason to open.
                    DailyPuzzleCard(onPlay: { showDailyPuzzle = true })
                        .padding(.horizontal)
                        .padding(.top, 24)

                    // 2a. Collected — the sticker book's first six, as in the
                    // Figma. "ALL" opens the full Collected page.
                    CollectedStrip(onAll: { showScannedBuildings = true })
                        .padding(.top, 24)

                    // 2b. Posts — the user's own map posts (community_posts),
                    // always open, with an always-present add button. Distinct
                    // from the Added stat above, which is the field-level
                    // contributions ledger.
                    PostsSection(onOpenFeed: { postFeedStartIndex = $0 })
                        .padding(.top, 24)

                    // 3. Past jinks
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
    /// Your orb, for the share card.
    var aesthetic: AestheticProfile = .default
    var snapshotter: OrbSnapshotter? = nil
    var onClose: (() -> Void)? = nil

    @State private var isEditingUsername = false
    @State private var draftUsername = ""
    @State private var usernameError: String? = nil
    @State private var isSaving = false
    @State private var confirmPrivacy = false
    @State private var privacyError: String? = nil
    @State private var isSavingPrivacy = false
    @FocusState private var usernameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let profile = vm.profile {
                if isEditingUsername {
                    HStack(spacing: 8) {
                        Text("@")
                            .font(.appMonospacedCaption(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                        TextField("username", text: $draftUsername)
                            .font(.appMonospacedCaption(size: 13, weight: .semibold))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($usernameFocused)
                            .onSubmit { saveUsername() }
                        if isSaving {
                            ProgressView().scaleEffect(0.7)
                        } else {
                            Button { saveUsername() } label: {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(AppColors.accent)
                            }
                            Button {
                                isEditingUsername = false
                                usernameError = nil
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let usernameError {
                        Text(usernameError)
                            .font(.appCaption2)
                            .foregroundStyle(.red)
                    }
                } else {
                    HStack(spacing: 10) {
                        Button {
                            draftUsername = profile.username ?? ""
                            usernameError = nil
                            isEditingUsername = true
                            usernameFocused = true
                        } label: {
                            HStack(spacing: 5) {
                                Text("@" + (profile.username ?? "unnamed"))
                                    .font(.appMonospacedCaption(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .kerning(1)
                                Image(systemName: "pencil")
                                    .font(.appMicro)
                                    .foregroundStyle(.secondary.opacity(0.6))
                            }
                        }
                        .buttonStyle(.plain)

                        PrivacyChip(isPrivate: profile.isPrivate, isSaving: isSavingPrivacy) {
                            confirmPrivacy = true
                        }

                        ShareChip {
                            // A share says "Find @you", so it needs a handle.
                            guard let username = profile.username, !username.isEmpty else {
                                draftUsername = ""
                                usernameError = "Pick a username to share your Passport."
                                isEditingUsername = true
                                usernameFocused = true
                                return
                            }
                            Task {
                                await ProfileSharer.share(username: username, aesthetic: aesthetic, snapshotter: snapshotter)
                            }
                        }
                        // Settings moved here from the archetype page.
                        NavigationLink(destination: ProfileDetailView(
                            profile: profile,
                            aestheticProfile: aesthetic,
                            settingsOnly: true
                        )) {
                            Image(systemName: "gearshape")
                                .font(.appMicro)
                                .foregroundStyle(AppColors.ink.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(AppColors.paper.inset, in: Rectangle())
                                .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.5), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Settings")
                        if let onClose {
                            Spacer()
                            Button(action: onClose) {
                                Image(systemName: "xmark")
                                    .font(.appMicro)
                                    .foregroundStyle(AppColors.ink.primary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(AppColors.paper.inset, in: Rectangle())
                                    .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.5), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Close")
                        }
                    }
                    if let privacyError {
                        Text(privacyError)
                            .font(.appCaption2)
                            .foregroundStyle(.red)
                    }
                }
            }

            Text("Passport")
                .font(.appLargeTitle)

            if let profile = vm.profile {
                // v1 redesign (Figma): one line under the title, streak then
                // followers and following. XP level is gone.
                HStack(spacing: 12) {
                    if profile.streakCount > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "flame.fill")
                                .font(.appMicro)
                                .foregroundStyle(.orange.opacity(0.8))
                            Text("\(profile.streakCount) day streak")
                        }
                        .font(.appMonospacedCaption(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        Text("|")
                            .font(.appMonospacedCaption(size: 11, weight: .medium))
                            .foregroundStyle(.secondary.opacity(0.5))
                    }
                    NavigationLink(destination: FollowListView(ownerId: profile.id, mode: .followers)) {
                        followCount(vm.followerCount, vm.followerCount == 1 ? "follower" : "followers")
                    }
                    .buttonStyle(.plain)
                    NavigationLink(destination: FollowListView(ownerId: profile.id, mode: .following)) {
                        followCount(vm.followingCount, "following")
                    }
                    .buttonStyle(.plain)
                    if vm.followRequestCount > 0 {
                        NavigationLink(destination: FollowRequestsView()) {
                            Text("\(vm.followRequestCount) \(vm.followRequestCount == 1 ? "request" : "requests")")
                                .font(.appCaptionSemi)
                                .foregroundStyle(AppColors.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .confirmationDialog(
            vm.profile?.isPrivate == true ? "Make your Passport public?" : "Make your Passport private?",
            isPresented: $confirmPrivacy,
            titleVisibility: .visible
        ) {
            Button(vm.profile?.isPrivate == true ? "Make public" : "Make private") { togglePrivacy() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(vm.profile?.isPrivate == true
                 ? "Anyone can see your Passport and posts and follow you. Pending requests are accepted."
                 : "Only people you approve can see your Passport and posts. Your orb, username and level stay visible. People who already follow you stay.")
        }
    }

    private func followCount(_ value: Int, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text("\(value)")
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .foregroundStyle(AppColors.ink.primary)
            Text(label)
                .font(.appMonospacedCaption(size: 11, weight: .medium))
                .foregroundStyle(AppColors.ink.secondary)
        }
    }

    private func togglePrivacy() {
        guard let current = vm.profile, !isSavingPrivacy else { return }
        isSavingPrivacy = true
        privacyError = nil
        Task {
            privacyError = await vm.setPrivate(!current.isPrivate)
            isSavingPrivacy = false
        }
    }

    private func saveUsername() {
        guard !isSaving else { return }
        let trimmed = draftUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != vm.profile?.username else {
            isEditingUsername = false
            return
        }
        isSaving = true
        usernameFocused = false
        Task {
            let error = await vm.setUsername(trimmed)
            isSaving = false
            usernameError = error
            if error == nil { isEditingUsername = false }
        }
    }
}

// MARK: - Privacy chip

/// Public / Private, beside your @username. Always visible so you know which
/// you are; tapping asks before changing anything.
struct PrivacyChip: View {
    let isPrivate: Bool
    var isSaving: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if isSaving {
                    ProgressView().scaleEffect(0.5).frame(width: 10, height: 10)
                } else {
                    Image(systemName: isPrivate ? "lock.fill" : "globe")
                        .font(.appMicro)
                }
                Text(isPrivate ? "Private" : "Public")
                    .font(.appCaption2Semi)
            }
            .foregroundStyle(isPrivate ? AppColors.ink.primary : AppColors.ink.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(AppColors.paper.inset, in: Rectangle())
            .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.5), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(isSaving)
        .accessibilityLabel(isPrivate ? "Private account. Tap to change." : "Public account. Tap to change.")
    }
}

/// Share your Passport. Same capsule as PrivacyChip so the two read as a pair.
struct ShareChip: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "square.and.arrow.up")
                .font(.appMicro)
                .foregroundStyle(AppColors.ink.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(AppColors.paper.inset, in: Rectangle())
                .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.5), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Share your Passport")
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
            // Same stale `/scans/` guard as the other surfaces once lived here;
            // it suppressed every saved photo. Keepers are shown as-is.
            guard let urlStr = building.photoUrl, !urlStr.isEmpty else { return nil }
            return URL(string: urlStr) ?? URL(string: urlStr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
        }()
        let heroUrl: URL? = building.heroImageUrl.flatMap { URL(string: $0) }
        let userContentUrls = [userUrl, heroUrl].compactMap { $0 }

        // User photo / curated hero take priority. If neither resolves,
        // fall through to BuildingImageProvider (Apple Look Around → R2),
        // which dedupes across every thumbnail site in the app.
        return Group {
            if !userContentUrls.isEmpty {
                CachedFirstAvailableImage(urls: userContentUrls, contentMode: .fill) {
                    LookAroundThumb(bin: cleanBin, address: building.address, lat: building.latitude, lng: building.longitude, heroURL: building.heroImageUrl)
                }
            } else {
                LookAroundThumb(bin: cleanBin, address: building.address, lat: building.latitude, lng: building.longitude, heroURL: building.heroImageUrl)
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
/// Four doors, down from six. Stamps became the collection (Collected);
/// Liked and Passages moved behind one Saved page. Lists keep
/// their own door. Spots live in the grid below, not as a stat.
struct PassportStatRow: View {
    let scanCount: Int
    let listCount: Int
    let savedCount: Int
    let contributionCount: Int
    let conversationCount: Int
    let onScanTap: () -> Void
    let onContributionsTap: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Button(action: onScanTap) { statItem(value: "\(scanCount)", label: "Collected") }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
            NavigationLink(destination: ListsView()) {
                statItem(value: "\(listCount)", label: "Lists")
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            NavigationLink(destination: SavedView(conversationCount: conversationCount)) {
                statItem(value: "\(savedCount)", label: "Saved")
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            Button(action: onContributionsTap) {
                statItem(value: "\(contributionCount)", label: "Added")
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
                    .background(.black.opacity(0.45), in: Rectangle())
                    .padding(6)
                }
            }
    }
}

import SwiftUI
import UIKit

/// Someone else's Passport: a simplified version of your own. Their orb,
/// streak and level, what they've scanned, liked, added, stamped and listed,
/// and their posts. Passages stay private, and today's puzzle and featured
/// building are yours alone, so neither appears.
///
/// Visibility is enforced by MAIN (profile_* RPCs and community_posts RLS).
/// Scans live on BUILDINGS, which can't check a login, so for a private
/// account this screen simply doesn't fetch them.
struct UserProfileView: View {
    let profileId: String

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var vm: OtherPassportViewModel
    @State private var destination: ProfileDestination? = nil
    @State private var isActing = false
    @State private var actionError: String? = nil
    @State private var showUsernamePrompt = false
    @State private var confirmUnfollow = false
    @State private var confirmBlock = false
    @State private var confirmRemoveFollower = false
    @State private var showReport = false
    @State private var reportSent = false

    init(profileId: String) {
        self.profileId = profileId
        _vm = State(initialValue: OtherPassportViewModel(userId: profileId))
    }

    private var summary: ProfileSummary? { vm.summary }
    private var handle: String { "@" + (summary?.displayName ?? "explorer") }
    private var contentVisible: Bool { (summary?.canView ?? false) && !(summary?.youBlocked ?? false) }

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                content
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .task { await vm.load() }
        .navigationDestination(item: $destination) { dest in
            destinationView(dest)
        }
        .sheet(isPresented: $showUsernamePrompt) {
            UsernamePromptSheet(reason: "Pick a username so \(handle) knows who's following.") {
                Task { await follow() }
            }
            .environment(appState)
            .presentationDetents([.medium])
        }
        .confirmationDialog("Unfollow \(handle)?", isPresented: $confirmUnfollow, titleVisibility: .visible) {
            Button("Unfollow", role: .destructive) { Task { await unfollow() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            if summary?.isPrivate == true {
                Text("Their account is private. You'll need to request again to see their Passport.")
            }
        }
        .confirmationDialog("Remove \(handle) as a follower?", isPresented: $confirmRemoveFollower, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { await removeFollower() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They won't be told.")
        }
        .alert("Block \(handle)?", isPresented: $confirmBlock) {
            Button("Cancel", role: .cancel) {}
            Button("Block", role: .destructive) { Task { await block() } }
        } message: {
            Text("You won't see each other's profiles, posts or comments, and any follows between you are removed. They won't be told.")
        }
        .confirmationDialog("Why are you reporting \(handle)?", isPresented: $showReport, titleVisibility: .visible) {
            ForEach(ReportReason.allCases, id: \.self) { reason in
                Button(reason.label) { Task { await report(reason) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Thanks for the report", isPresented: $reportSent) {
            Button("Block \(handle)", role: .destructive) {
                // Let this alert finish dismissing before raising the next.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { confirmBlock = true }
            }
            Button("Done", role: .cancel) {}
        } message: {
            Text("We review every report. You can also block them.")
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.appHeadline.bold())
                    .foregroundStyle(AppColors.ink.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")

            Spacer()

            if let summary {
                Menu {
                    // Their orb as the picture, the @handle as the words. No
                    // link: jink.quest has no profile pages yet.
                    if let username = summary.username {
                        let caption = "Find @\(username) on jink"
                        if let image = vm.shareImage {
                            ShareLink(
                                item: Image(uiImage: image),
                                message: Text(caption),
                                preview: SharePreview(caption, image: Image(uiImage: image))
                            ) {
                                Label("Share profile", systemImage: "square.and.arrow.up")
                            }
                        } else {
                            ShareLink(item: caption) {
                                Label("Share profile", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                    if summary.relationship != .isSelf && appState.isLoggedIn {
                        if summary.followsYou {
                            Button { confirmRemoveFollower = true } label: {
                                Label("Remove follower", systemImage: "person.badge.minus")
                            }
                        }
                        Button { showReport = true } label: {
                            Label("Report", systemImage: "exclamationmark.bubble")
                        }
                        if summary.youBlocked {
                            Button { Task { await unblock() } } label: {
                                Label("Unblock", systemImage: "hand.raised.slash")
                            }
                        } else {
                            Button(role: .destructive) { confirmBlock = true } label: {
                                Label("Block", systemImage: "hand.raised")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.appHeadline.bold())
                        .foregroundStyle(AppColors.ink.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More")
            }
        }
        .padding(.horizontal, 8)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if vm.isLoading && summary == nil {
            ProgressView()
                .tint(AppColors.accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.unavailable {
            messageState(icon: "person.crop.circle.badge.questionmark",
                         title: "This profile isn't available.")
        } else if vm.loadError && summary == nil {
            VStack(spacing: 10) {
                messageState(icon: "wifi.exclamationmark", title: "Couldn't load this Passport.")
                Button("Try again") { Task { await vm.load() } }
                    .font(.appSubheadlineSemi)
                    .foregroundStyle(AppColors.accent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let summary {
            ScrollView {
                VStack(spacing: 0) {
                    header(summary)

                    orbSection
                        .padding(.top, 8)

                    if summary.youBlocked {
                        noticeCard(
                            icon: "hand.raised",
                            title: "You blocked \(handle)",
                            body: "Unblock them from the ••• menu to see their Passport again."
                        )
                        .padding(.top, 16)
                    } else if !summary.canView {
                        noticeCard(
                            icon: "lock",
                            title: summary.relationship == .requested ? "Request sent" : "This Passport is private",
                            body: summary.relationship == .requested
                                ? "You'll see their scans, stamps, lists and posts once they accept."
                                : "Follow \(handle) to see their scans, stamps, lists and posts."
                        )
                        .padding(.top, 16)
                    } else {
                        ProfileStatRow(
                            scans: vm.scanCount,
                            liked: summary.likedCount,
                            added: summary.contributionCount,
                            stamps: summary.stampCount,
                            lists: summary.listCount,
                            onTap: { destination = $0 }
                        )
                        .padding(.top, 16)

                        postsGrid
                            .padding(.top, 24)
                    }

                    Spacer(minLength: 24)
                }
                .padding(.top, 4)
            }
            .refreshable { await vm.load() }
        }
    }

    private func header(_ summary: ProfileSummary) -> some View {
        let progress = getProgressToNextLevel(summary.totalXp)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(handle) Passport")
                        .font(.appLargeTitle)
                        .foregroundStyle(AppColors.ink.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                    if summary.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.appCaption)
                            .foregroundStyle(AppColors.ink.tertiary)
                            .accessibilityLabel("Private account")
                    }
                }

                HStack(spacing: 5) {
                    if summary.streak > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "flame.fill")
                                .font(.appMicro)
                                .foregroundStyle(.orange.opacity(0.8))
                            Text("\(summary.streak) day streak")
                        }
                        Text("|")
                            .foregroundStyle(.secondary.opacity(0.5))
                    }
                    Text("\(progress.xpInLevel)/\(progress.xpNeeded) XP (LVL \(progress.currentLevel))")
                }
                .font(.appMonospacedCaption(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 16) {
                countButton(summary.followerCount, label: summary.followerCount == 1 ? "follower" : "followers") {
                    destination = .followers
                }
                countButton(summary.followingCount, label: "following") {
                    destination = .following
                }
                if summary.followsYou && summary.relationship != .isSelf {
                    Text("Follows you")
                        .font(.appCaptionSemi)
                        .foregroundStyle(AppColors.ink.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(AppColors.paper.inset, in: Capsule())
                }
                Spacer(minLength: 0)
            }

            if summary.relationship != .isSelf {
                followButton(summary)
                if let actionError {
                    Text(actionError)
                        .font(.appCaption)
                        .foregroundStyle(AppColors.error)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }

    /// Lists open only when the viewer can see content: a private account's
    /// follower lists are as private as the rest of it.
    private func countButton(_ value: Int, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text("\(value)")
                    .font(.appSubheadlineSemi)
                    .foregroundStyle(AppColors.ink.primary)
                Text(label)
                    .font(.appSubheadline)
                    .foregroundStyle(AppColors.ink.secondary)
            }
        }
        .buttonStyle(.plain)
        .disabled(!contentVisible)
    }

    private func followButton(_ summary: ProfileSummary) -> some View {
        let style: (title: String, filled: Bool) = {
            if summary.youBlocked { return ("Unblock", false) }
            switch summary.relationship {
            case .following: return ("Following", false)
            case .requested: return ("Requested", false)
            default: return (summary.followsYou ? "Follow back" : "Follow", true)
            }
        }()
        return Button {
            Task { await followTapped(summary) }
        } label: {
            HStack(spacing: 6) {
                if isActing {
                    ProgressView().tint(style.filled ? .white : AppColors.ink.primary)
                }
                Text(style.title)
                    .font(.appCalloutSemi)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .foregroundStyle(style.filled ? .white : AppColors.ink.primary)
            .background(style.filled ? AppColors.accent : AppColors.paper.card,
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(AppColors.ink.hairline.opacity(style.filled ? 0 : 0.6), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(isActing)
    }

    @ViewBuilder
    private var orbSection: some View {
        VStack(spacing: 4) {
            ArchetypeOrb(aesthetic: vm.orb ?? AestheticProfile.default, size: 200)
            if let dominant = vm.dominantArchetype {
                HStack(spacing: 6) {
                    Rectangle()
                        .fill(dominant.color)
                        .frame(width: 8, height: 8)
                    Text("Mostly \(dominant.name)")
                        .font(.appCaptionSemi)
                        .foregroundStyle(AppColors.ink.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var postsGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Posts (\(vm.posts.count))")
                .font(.appTitle4)
                .fontWeight(.semibold)
                .foregroundStyle(AppColors.ink.primary)
                .padding(.horizontal, 20)

            if vm.posts.isEmpty {
                Text("No posts yet.")
                    .font(.appSubheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                    ForEach(Array(vm.posts.enumerated()), id: \.element.id) { index, post in
                        Button { destination = .posts(index) } label: {
                            PostCard(post: post)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func noticeCard(icon: String, title: String, body: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.appTitle3)
                .foregroundStyle(AppColors.ink.tertiary)
            Text(title)
                .font(.appHeadline)
                .foregroundStyle(AppColors.ink.primary)
            Text(body)
                .font(.appCaption)
                .foregroundStyle(AppColors.ink.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .dossierCard()
        .padding(.horizontal, 20)
    }

    private func messageState(icon: String, title: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.appLargeTitle)
                .foregroundStyle(AppColors.ink.tertiary)
            Text(title)
                .font(.appSubheadline)
                .foregroundStyle(AppColors.ink.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Destinations

    @ViewBuilder
    private func destinationView(_ dest: ProfileDestination) -> some View {
        switch dest {
        case .scans:
            ProfileLoadingGate(title: "Buildings", vm: vm, isReady: { $0.scans != nil }, load: vm.loadScans) {
                ScansView(profileBuildings: $0.scans ?? [])
            }
        case .liked:
            ProfileLoadingGate(title: "Liked", vm: vm, isReady: { $0.liked != nil }, load: vm.loadLiked) {
                LikedView(profileRefs: $0.liked ?? [])
            }
        case .added:
            ProfileLoadingGate(title: "Contributions", vm: vm, isReady: { $0.fields != nil }, load: vm.loadAdded) {
                MyContributionsView(profileFields: $0.fields ?? [], profileLore: $0.lore ?? [])
            }
        case .stamps:
            ProfileLoadingGate(title: "Stamps", vm: vm, isReady: { $0.stamps != nil }, load: vm.loadStamps) {
                StampsView(profileStamps: $0.stamps ?? [])
            }
        case .lists:
            PublicListsView(ownerId: profileId, ownerHandle: handle)
        case .followers:
            FollowListView(ownerId: profileId, mode: .followers)
        case .following:
            FollowListView(ownerId: profileId, mode: .following)
        case .posts(let index):
            CommunityPostFeed(posts: vm.posts, startIndex: index)
        }
    }

    // MARK: - Actions

    private func followTapped(_ summary: ProfileSummary) async {
        if summary.youBlocked { await unblock(); return }
        switch summary.relationship {
        case .following, .requested: confirmUnfollow = true
        default: await follow()
        }
    }

    private func follow() async {
        guard appState.requireAccount(toDo: "follow people") else { return }
        await act {
            let relationship = try await SocialService.shared.follow(profileId)
            vm.applyFollow(relationship)
        }
    }

    private func unfollow() async {
        await act {
            try await SocialService.shared.unfollow(profileId)
            await vm.load()
        }
    }

    private func removeFollower() async {
        await act {
            try await SocialService.shared.removeFollower(profileId)
            await vm.load()
        }
    }

    private func block() async {
        await act {
            try await SocialService.shared.block(profileId)
            await vm.load()
        }
    }

    private func unblock() async {
        await act {
            try await SocialService.shared.unblock(profileId)
            await vm.load()
        }
    }

    private func report(_ reason: ReportReason) async {
        await act {
            try await SocialService.shared.report(profileId, reason: reason.rawValue)
            reportSent = true
        }
    }

    /// One action at a time, with the error shown under the button. A missing
    /// username opens the prompt instead, which retries the follow when done.
    private func act(_ work: () async throws -> Void) async {
        guard !isActing else { return }
        isActing = true
        actionError = nil
        defer { isActing = false }
        do {
            try await work()
        } catch SocialError.usernameRequired {
            showUsernamePrompt = true
        } catch {
            actionError = (error as? SocialError ?? .failed).errorDescription
        }
    }
}

// MARK: - Destinations

enum ProfileDestination: Hashable {
    case scans, liked, added, stamps, lists, followers, following
    case posts(Int)
}

private enum ReportReason: String, CaseIterable {
    case spam, harassment, inappropriate, impersonation, other

    var label: String {
        switch self {
        case .spam:          return "Spam"
        case .harassment:    return "Harassment or bullying"
        case .inappropriate: return "Inappropriate content"
        case .impersonation: return "Pretending to be someone else"
        case .other:         return "Something else"
        }
    }
}

// MARK: - View model

@Observable
final class OtherPassportViewModel {
    let userId: String

    var summary: ProfileSummary? = nil
    var orb: AestheticProfile? = nil
    /// Still of the orb for Share profile, rendered once the orb loads.
    var shareImage: UIImage? = nil
    var posts: [CommunityPost] = []
    /// From BUILDINGS. Nil while loading or when content is hidden.
    var scanCount: Int? = nil
    var isLoading = true
    var unavailable = false
    var loadError = false

    // Loaded when their page is opened.
    var scans: [ScannedBuilding]? = nil
    var liked: [SavedRef]? = nil
    var stamps: [StampWithDefinition]? = nil
    var fields: [CommunityContributionService.MyContribution]? = nil
    var lore: [LoreContributionService.MyContribution]? = nil

    init(userId: String) { self.userId = userId }

    var dominantArchetype: (name: String, color: Color)? {
        guard let orb, let top = orb.all.max(by: { $0.score < $1.score }), top.score > 0 else { return nil }
        return (top.name, top.color)
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            guard let fresh = try await SocialService.shared.summary(of: userId) else {
                summary = nil
                unavailable = true
                return
            }
            summary = fresh
            unavailable = false
            loadError = false

            async let orbTask = SocialService.shared.orb(of: userId)
            if fresh.canView && !fresh.youBlocked {
                // Count from the same list the Buildings page shows (scans of
                // buildings the DB doesn't know are dropped there, as on your
                // own Passport), so the number and the list always agree.
                async let postsTask = CommunityPostService.shared.fetchUserPosts(userId: userId, limit: 60)
                async let scansTask = BuildingCacheService.shared.fetchScannedBuildings(forUser: userId)
                posts = (try? await postsTask) ?? []
                let loadedScans = await scansTask
                scans = loadedScans
                scanCount = loadedScans.count
            } else {
                posts = []
                scanCount = nil
                clearContent()
            }
            orb = await orbTask
            shareImage = ShareCardRenderer.image(OrbShareCard(aesthetic: orb ?? AestheticProfile.default))
        } catch {
            loadError = true
        }
    }

    /// Optimistic update after a follow, then a quiet refresh so a newly
    /// visible private account fills in.
    func applyFollow(_ relationship: FollowRelationship) {
        guard let summary else { return }
        let delta = relationship == .following && summary.relationship != .following ? 1 : 0
        self.summary = summary.with(relationship: relationship, followerDelta: delta)
        if relationship == .following {
            Task { await load() }
        }
    }

    func loadScans() async {
        guard scans == nil else { return }
        scans = await BuildingCacheService.shared.fetchScannedBuildings(forUser: userId)
    }

    func loadLiked() async {
        guard liked == nil else { return }
        liked = await SocialService.shared.liked(of: userId)
    }

    func loadStamps() async {
        guard stamps == nil else { return }
        stamps = await SocialService.shared.stamps(of: userId)
    }

    func loadAdded() async {
        guard fields == nil else { return }
        async let loreTask = LoreContributionService.fetchMine(userId: userId)
        let loaded = (try? await CommunityContributionService.shared.fetchContributions(userId: userId)) ?? []
        lore = await loreTask
        fields = loaded
    }

    private func clearContent() {
        scans = nil
        liked = nil
        stamps = nil
        fields = nil
        lore = nil
    }
}

// MARK: - Stat row

/// Same read as the Passport's stat row, minus Passages (always private).
struct ProfileStatRow: View {
    let scans: Int?
    let liked: Int?
    let added: Int?
    let stamps: Int?
    let lists: Int?
    let onTap: (ProfileDestination) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            item(scans, "Scans", .scans)
            item(liked, "Liked", .liked)
            item(added, "Added", .added)
            item(stamps, "Stamps", .stamps)
            item(lists, "Lists", .lists)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal)
    }

    private func item(_ value: Int?, _ label: String, _ dest: ProfileDestination) -> some View {
        Button { onTap(dest) } label: {
            VStack(spacing: 2) {
                Text(value.map { "\($0)" } ?? "–")
                    .font(.appHeadline.weight(.regular))
                    .foregroundStyle(.secondary)
                Text(label.uppercased())
                    .font(.appMicro)
                    .foregroundStyle(.tertiary)
                    .tracking(0.8)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Loading gate

/// Shows a header and spinner until the data lands, then the real page.
/// Reads the view model inside its own body: a navigation destination is
/// built once, so a Bool passed in at push time would never flip to ready.
private struct ProfileLoadingGate<Content: View>: View {
    let title: String
    let vm: OtherPassportViewModel
    let isReady: (OtherPassportViewModel) -> Bool
    let load: () async -> Void
    @ViewBuilder let content: (OtherPassportViewModel) -> Content

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if isReady(vm) {
                content(vm)
            } else {
                ZStack {
                    AppColors.paper.background.ignoresSafeArea()
                    VStack(spacing: 0) {
                        TerminalHeader(title: title, backAction: { dismiss() })
                        ProgressView()
                            .tint(AppColors.accent)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .navigationBarHidden(true)
                .terminalHeaderScreenChrome()
            }
        }
        .task { await load() }
    }
}

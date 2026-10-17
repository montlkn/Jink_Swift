import SwiftUI
import Auth

/// The Spots tab. Same feed that used to slide up from under the map:
/// Following, Everyone, Activity. A spot tapped here opens on the map.
struct SpotsTabView: View {
    var body: some View {
        // A stack so the Profile grid can push the scrolling post feed.
        NavigationStack {
            PostsFeedContent()
                .background(AppColors.paper.background.ignoresSafeArea())
                .navigationBarHidden(true)
        }
    }
}

/// The feed itself.
///
/// Following is the default: posts from you and the people you follow, newest
/// first. Everyone is the discovery feed (every post you're allowed to see,
/// ranked). Guests can't follow anyone, so they start on Everyone.
private struct PostsFeedContent: View {
    @Environment(AppState.self) private var appState

    @State private var tab: FeedTab = .following
    @State private var followingPosts: [CommunityPost] = []
    @State private var everyonePosts: [CommunityPost] = []
    /// Per tab: whether the last page was full, and where the next one starts.
    @State private var followingMore: (hasMore: Bool, cursor: Date?) = (false, nil)
    @State private var everyoneMore: (hasMore: Bool, cursor: Date?) = (false, nil)
    private var currentMore: (hasMore: Bool, cursor: Date?) {
        tab == .following ? followingMore : everyoneMore
    }
    @State private var authorNames: [String: String] = [:]
    @State private var isLoading = false
    @State private var unreadCount = 0
    @State private var postToDelete: CommunityPost? = nil
    /// Bumped to rebuild Activity, which loads itself on appear.
    @State private var activityReload = 0

    enum FeedTab: Int, CaseIterable { case following, everyone, activity, profile }
    /// Your own spots feed opened from the Profile grid, at this index.
    @State private var profileFeedStart: Int? = nil
    /// Which way the last swipe went, so the new list slides in from that side.
    @State private var swipeForward = true
    /// Last time a sideways drag moved. A swipe also lands as a tap on the
    /// post under the finger; taps this soon after one are ignored.
    private var lastSwipeAt: Date {
        get { FeedSwipeGuard.lastSwipeAt }
        nonmutating set { FeedSwipeGuard.lastSwipeAt = newValue }
    }
    private var justSwiped: Bool { FeedSwipeGuard.justSwiped }

    /// The post list for the selected tab. Activity has none.
    private var posts: [CommunityPost] {
        switch tab {
        case .following: return followingPosts
        case .everyone:  return everyonePosts
        case .activity, .profile: return []
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            tabPicker

            ScrollView {
                Group {
                    switch tab {
                    case .following, .everyone: feedList
                    case .activity:
                        NotificationsList(
                            onOpenPost: { focus(postId: $0) },
                            onMarkedRead: { unreadCount = 0 }
                        )
                        .id(activityReload)
                    case .profile:
                        // Your spots, moved here from Passport: the grid, and
                        // a tap opens the scrolling feed at that spot.
                        PostsSection(onOpenFeed: { if !justSwiped { profileFeedStart = $0 } })
                            .padding(.top, 8)
                    }
                }
                .id(tab)
                .transition(.asymmetric(
                    insertion: .move(edge: swipeForward ? .trailing : .leading).combined(with: .opacity),
                    removal: .opacity
                ))
                .padding(.bottom, 24)
            }
            .refreshable { await refresh() }
            // Swipe left or right to move between Following, Everyone and
            // Activity. Only a clearly sideways drag counts, so scrolling the
            // feed never flips tabs.
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { v in
                        if abs(v.translation.width) > abs(v.translation.height) { lastSwipeAt = Date() }
                    }
                    .onEnded { v in
                        let dx = v.translation.width, dy = v.translation.height
                        if abs(dx) > abs(dy) { lastSwipeAt = Date() }
                        guard abs(dx) > 60, abs(dx) > abs(dy) * 1.5 else { return }
                        switchTab(by: dx < 0 ? 1 : -1)
                    }
            )
            // Toggling scrollDisabled dynamically (true while collapsed,
            // false once expanded) is a known SwiftUI hazard: it can leave
            // the underlying scroll view's interaction disabled even after
            // switching back to false, blocking taps on everything inside
            // it, not just panning. Collapsed content is clipped away by
            // the panel below anyway, so there's nothing to gain from
            // disabling scroll while collapsed — just leave it enabled
            // always and let the header's own drag/tap overlay own expand
            // vs. collapse.
        }
        .confirmationDialog(
            "Delete this post?",
            isPresented: Binding(
                get: { postToDelete != nil },
                set: { if !$0 { postToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let p = postToDelete {
                    Task {
                        await appState.passportVM.deletePost(id: p.id)
                        followingPosts.removeAll { $0.id == p.id }
                        everyonePosts.removeAll { $0.id == p.id }
                    }
                }
                postToDelete = nil
            }
            Button("Cancel", role: .cancel) { postToDelete = nil }
        }
        .frame(maxWidth: .infinity)
        .task {
            if !appState.isLoggedIn { tab = .everyone }
            await loadFeed()
            await refreshUnread()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await refreshUnread()
            }
        }
        // Coming back to the tab picks up new spots.
        .onAppear {
            Task {
                await loadFeed()
                await refreshUnread()
            }
        }
        .onChange(of: tab) { _, _ in
            Task { await loadFeed() }
        }
        .navigationDestination(item: $profileFeedStart) { start in
            CommunityPostFeed(posts: appState.passportVM.posts, startIndex: start)
        }
        .onChange(of: appState.isLoggedIn) { _, loggedIn in
            followingPosts = []
            tab = loggedIn ? .following : .everyone
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("SPOTS")
                    .font(.syne(size: 22, weight: .heavy))
                    .tracking(1.2)
                    .foregroundStyle(AppColors.ink.primary)
                if !posts.isEmpty {
                    Text("\(posts.count)")
                        .font(.appFootnoteMedium)
                        .foregroundStyle(AppColors.ink.tertiary)
                }
                Spacer()
                if unreadCount > 0 {
                    Text(unreadCount > 9 ? "9+ new" : "\(unreadCount) new")
                        .font(.appCaptionSemi)
                        .foregroundStyle(AppColors.accent)
                }
                // Adding a spot needs a photo and a place, which the map's
                // composer owns. Hop there and open it.
                Button {
                    guard appState.requireAccount(toDo: "post what you find") else { return }
                    appState.requestedTab = "map"
                    appState.requestComposeSpot = true
                } label: {
                    Text("+ ADD")
                        .font(.appMonospacedCaption(size: 11, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(AppColors.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
        }
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private var tabPicker: some View {
        HStack(spacing: 20) {
            tabButton("Following", .following)
            tabButton("Everyone", .everyone)
            tabButton(unreadCount > 0 ? "Activity ·" : "Activity", .activity)
            if appState.isLoggedIn { tabButton("Profile", .profile) }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private func switchTab(by step: Int) {
        guard let next = FeedTab(rawValue: tab.rawValue + step) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        swipeForward = step > 0
        withAnimation(.easeOut(duration: 0.22)) { tab = next }
    }

    private func tabButton(_ title: String, _ value: FeedTab) -> some View {
        Button {
            swipeForward = value.rawValue > tab.rawValue
            withAnimation(.easeOut(duration: 0.22)) { tab = value }
        } label: {
            Text(title)
                .font(.appCalloutSemi)
                .foregroundStyle(tab == value ? AppColors.accent : AppColors.ink.tertiary)
        }
        .buttonStyle(.plain)
    }

    private var feedList: some View {
        LazyVStack(spacing: 12) {
            if isLoading && posts.isEmpty {
                ProgressView().padding(.vertical, 40)
            } else if posts.isEmpty {
                emptyState
            } else {
                ForEach(posts) { post in
                    CommunityPostPage(
                        post: post,
                        onDeleteRequest: { postToDelete = post },
                        authorName: authorNames[post.userId] ?? "Explorer"
                    )
                    .id(post.id)
                    Divider()
                        .background(AppColors.ink.hairline.opacity(0.3))
                        .padding(.horizontal, 16)
                }
                if currentMore.hasMore {
                    Button {
                        Task { await loadMore() }
                    } label: {
                        Text(isLoading ? "Loading…" : "Load more")
                            .font(.appCalloutSemi)
                            .foregroundStyle(AppColors.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoading)
                    .padding(.vertical, 16)
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 12) {
            if tab == .following {
                Text(appState.isLoggedIn
                     ? "Posts from people you follow land here. Find someone on Everyone, or search their @username."
                     : "Sign in to follow people and see their posts here.")
                    .font(.appCaption)
                    .foregroundStyle(AppColors.ink.tertiary)
                    .multilineTextAlignment(.center)
                Button {
                    if appState.isLoggedIn {
                        tab = .everyone
                    } else {
                        appState.requireAccount(toDo: "follow people")
                    }
                } label: {
                    Text(appState.isLoggedIn ? "Browse everyone" : "Sign in")
                        .font(.appCalloutSemi)
                        .foregroundStyle(AppColors.accent)
                }
                .buttonStyle(.plain)
            } else {
                Text("Nothing here yet. Add the first spot with + ADD.")
                    .font(.appCaption)
                    .foregroundStyle(AppColors.ink.tertiary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.vertical, 40)
        .padding(.horizontal, 32)
    }

    private func focus(postId: String) {
        guard !justSwiped else { return }
        appState.requestedTab = "map"
        appState.focusPostId = postId
    }

    // MARK: - Data

    private func refreshUnread() async {
        guard appState.isLoggedIn else { return }
        if let count = try? await NotificationsService.shared.unreadCount(), count != unreadCount {
            unreadCount = count
        }
    }

    /// Pull to refresh. Activity reloads itself when rebuilt.
    private func refresh() async {
        if tab == .activity {
            activityReload += 1
        } else if tab == .profile {
            await loadProfileSpots(force: true)
        } else {
            await loadFeed()
        }
        await refreshUnread()
    }

    /// Your spots live on the Passport view model; load it if Passport hasn't.
    private func loadProfileSpots(force: Bool = false) async {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        await appState.passportVM.load(userId: userId, force: force)
    }

    private func loadFeed() async {
        let loading = tab
        if loading == .profile {
            await loadProfileSpots()
            return
        }
        guard loading != .activity else { return }
        if loading == .following && !appState.isLoggedIn { return }
        // Spinner only on the first load; a refresh swaps rows in place.
        let first = posts.isEmpty
        if first { isLoading = true }
        defer { if first { isLoading = false } }

        if loading == .following {
            guard let page = try? await CommunityPostService.shared.fetchFollowingFeed() else { return }
            let fetched = page.posts
            followingMore = (page.hasMore, page.cursor)
            if fetched.map(\.id) != followingPosts.map(\.id)
                || fetched.map(\.likeCount) != followingPosts.map(\.likeCount) {
                followingPosts = fetched
            }
            await loadAuthorNames(for: fetched)
        } else {
            guard let page = try? await CommunityPostService.shared.fetchGlobalFeed() else { return }
            let fetched = page.posts
            everyoneMore = (page.hasMore, page.cursor)
            let sorted = CommunityPost.feedSorted(fetched)
            if sorted.map(\.id) != everyonePosts.map(\.id)
                || sorted.map(\.likeCount) != everyonePosts.map(\.likeCount) {
                everyonePosts = sorted
            }
            await loadAuthorNames(for: fetched)
        }
    }

    private func loadMore() async {
        // Page by creation time. Everyone's order is not chronological, so the
        // cursor is the oldest post fetched, not the last row shown.
        // The cursor is the oldest row the database returned, including
        // ended events the list never shows.
        guard let oldest = currentMore.cursor ?? posts.compactMap(\.createdAt).min() else { return }
        isLoading = true
        defer { isLoading = false }
        if tab == .following {
            guard let page = try? await CommunityPostService.shared.fetchFollowingFeed(before: oldest) else { return }
            followingMore = (page.hasMore, page.cursor ?? oldest)
            let have = Set(followingPosts.map(\.id))
            followingPosts += page.posts.filter { !have.contains($0.id) }
            await loadAuthorNames(for: page.posts)
        } else {
            guard let page = try? await CommunityPostService.shared.fetchGlobalFeed(before: oldest) else { return }
            everyoneMore = (page.hasMore, page.cursor ?? oldest)
            let have = Set(everyonePosts.map(\.id))
            everyonePosts = CommunityPost.feedSorted(everyonePosts + page.posts.filter { !have.contains($0.id) })
            await loadAuthorNames(for: page.posts)
        }
    }

    private func loadAuthorNames(for posts: [CommunityPost]) async {
        let unknown = Set(posts.map(\.userId)).subtracting(authorNames.keys)
        guard !unknown.isEmpty else { return }
        if let fetched = try? await CommunityPostService.shared.fetchCommenterProfiles(userIds: Array(unknown)) {
            authorNames.merge(fetched) { _, new in new }
        }
    }
}

/// "now", "12m", "3h", "4d", "2w", "5mo", "1y": a feed row has room for an
/// age, not a sentence.
func shortAge(_ date: Date, now: Date = Date()) -> String {
    let s = max(0, now.timeIntervalSince(date))
    switch s {
    case ..<60: return "now"
    case ..<3600: return "\(Int(s / 60))m"
    case ..<86_400: return "\(Int(s / 3600))h"
    case ..<604_800: return "\(Int(s / 86_400))d"
    case ..<2_592_000: return "\(Int(s / 604_800))w"
    case ..<31_536_000: return "\(Int(s / 2_592_000))mo"
    default: return "\(Int(s / 31_536_000))y"
    }
}

/// Shared with the post cards: a sideways swipe also lands as a tap on the
/// card under the finger, which jumped to the map. Taps right after a swipe
/// are ignored.
enum FeedSwipeGuard {
    static var lastSwipeAt = Date.distantPast
    static var justSwiped: Bool { Date().timeIntervalSince(lastSwipeAt) < 0.5 }
}

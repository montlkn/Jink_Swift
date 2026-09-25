import SwiftUI

/// The Map tab: the map ends in rounded bottom corners above a POSTS strip,
/// and the strip swipes up into a feed of every community post (the social
/// layer without panning around to find it).
///
/// The strip sits inside the tab's safe area, so it stays above the tab bar
/// and clear of the home indicator. A swipe on it never reaches the system's
/// app-switcher gesture.
struct MapWithPostsView: View {
    @State private var containerHeight: CGFloat = 0

    static let stripHeight: CGFloat = 58
    private let mapCornerRadius: CGFloat = 26

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                MapView()
                    // Masked rather than clipped: a clip cuts at the frame,
                    // which stops at the top safe-area edge, while MapView
                    // draws under the status bar. The mask reaches past the
                    // top so only the bottom corners are cut.
                    .mask(alignment: .bottom) {
                        UnevenRoundedRectangle(
                            bottomLeadingRadius: mapCornerRadius,
                            bottomTrailingRadius: mapCornerRadius,
                            style: .continuous
                        )
                        .padding(.top, -400)
                    }
                // Reserves the strip's space so the map stops above it.
                Color.clear.frame(height: Self.stripHeight)
            }

            // Its own view so drag state lives there: a frame of drag
            // re-renders the panel, never this container or the map.
            PostsPanel(containerHeight: containerHeight)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { containerHeight = $0 }
        // Paper runs behind the rounded corners and under the floating tab
        // bar, so the map's cut reads as a cut and not as map tiles peeking
        // around the tab pill.
        .background(AppColors.paper.background.ignoresSafeArea())
    }
}

/// The POSTS strip and the feed it opens into.
///
/// The panel is always laid out at its full open height and slid with
/// `offset`, so a drag moves one layer instead of resizing and re-laying out
/// the list every frame.
///
/// Drag state lives here and the feed lives in `PostsFeedContent`, which is
/// `Equatable` on the resting state only. A frame of drag re-renders this
/// small view and its offset, never the list and its image rows.
private struct PostsPanel: View {
    let containerHeight: CGFloat

    @State private var isExpanded = false
    /// Plain state, not `@GestureState`: a gesture state snaps back to 0
    /// outside the release animation, so the panel jumped home for a frame
    /// and then sprang (the flicker). Resetting it inside the same
    /// `withAnimation` as `isExpanded` hands the finger's position straight
    /// to the spring.
    @State private var drag: CGFloat = 0

    private var stripHeight: CGFloat { MapWithPostsView.stripHeight }
    /// How much map stays visible above the open feed, measured from the top
    /// of the tab's safe area. Enough to keep the ASK KIT bar and a band of
    /// map in view so the feed reads as a layer over the map.
    private let mapSliver: CGFloat = 132
    private let settle = Animation.spring(response: 0.34, dampingFraction: 0.86)

    private var openHeight: CGFloat { max(stripHeight, containerHeight - mapSliver) }
    /// How far down the panel sits when docked: everything but the strip is
    /// below the container's bottom edge and clipped away.
    private var closedOffset: CGFloat { openHeight - stripHeight }

    private var offset: CGFloat {
        let base = isExpanded ? 0 : closedOffset
        return min(closedOffset, max(0, base + drag))
    }

    var body: some View {
        PostsFeedContent(
            isExpanded: isExpanded,
            onSetExpanded: { setExpanded($0) }
        )
        .equatable()
        // The strip is the handle. An overlay, not a gesture inside the
        // content, so dragging never touches the content's state; the tab
        // row below stays tappable.
        .overlay(alignment: .top) {
            Color.clear
                .frame(height: stripHeight)
                .contentShape(Rectangle())
                .gesture(dragGesture)
                .onTapGesture { setExpanded(!isExpanded) }
        }
        .frame(height: openHeight, alignment: .top)
        .offset(y: offset)
        // Hide the part slid below the container so it never draws behind
        // the tab bar. The clip is on a frame the size of the open panel,
        // bottom-aligned, so it never cuts the map above.
        .frame(height: openHeight, alignment: .top)
        .clipped()
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                // Track the finger 1:1; the spring only runs on release.
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { drag = value.translation.height }
            }
            .onEnded { value in
                // Where the panel would come to rest, including the fling.
                let base = isExpanded ? 0 : closedOffset
                let projected = base + value.predictedEndTranslation.height
                setExpanded(projected < closedOffset / 2)
            }
    }

    private func setExpanded(_ open: Bool) {
        withAnimation(settle) {
            isExpanded = open
            drag = 0
        }
    }
}

/// The feed itself. Owns its data so the panel's drag never re-renders it.
private struct PostsFeedContent: View, Equatable {
    let isExpanded: Bool
    let onSetExpanded: (Bool) -> Void

    static func == (a: Self, b: Self) -> Bool { a.isExpanded == b.isExpanded }

    @Environment(AppState.self) private var appState

    @State private var tab: FeedTab = .posts
    @State private var posts: [CommunityPost] = []
    @State private var authorNames: [String: String] = [:]
    @State private var isLoading = false
    @State private var unreadCount = 0

    enum FeedTab { case posts, activity }

    private var stripHeight: CGFloat { MapWithPostsView.stripHeight }

    var body: some View {
        VStack(spacing: 0) {
            header
            tabPicker

            ScrollView {
                Group {
                    switch tab {
                    case .posts: feedList
                    case .activity:
                        NotificationsList(
                            onOpenPost: { focus(postId: $0) },
                            onMarkedRead: { unreadCount = 0 }
                        )
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollDisabled(!isExpanded)
        }
        .frame(maxWidth: .infinity)
        .background(
            AppColors.paper.background
                .clipShape(UnevenRoundedRectangle(
                    topLeadingRadius: 22,
                    topTrailingRadius: 22,
                    style: .continuous
                ))
                // Tied to the resting state, not the drag, so the shadow is
                // not recomputed every frame.
                .shadow(color: .black.opacity(isExpanded ? 0.14 : 0), radius: 14, y: -4)
        )
        .task {
            await loadFeed()
            await refreshUnread()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await refreshUnread()
            }
        }
        .task(id: isExpanded) {
            // Refresh after the spring has settled, so rows never change
            // under a moving panel.
            guard isExpanded else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await loadFeed()
            await refreshUnread()
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Capsule()
                .fill(AppColors.ink.hairline)
                .frame(width: 36, height: 4)
                .padding(.top, 8)
            HStack(spacing: 8) {
                Text("POSTS")
                    .font(.appMonospacedCaption(size: 16, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(AppColors.ink.primary)
                if !posts.isEmpty {
                    Text("\(posts.count)")
                        .font(.appMonospacedCaption(size: 11, weight: .semibold))
                        .foregroundStyle(AppColors.ink.tertiary)
                }
                Spacer()
                if unreadCount > 0 {
                    Text("\(unreadCount > 9 ? "9+" : "\(unreadCount)") NEW")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(AppColors.accent)
                }
            }
            .padding(.horizontal, 20)
        }
        .frame(height: stripHeight, alignment: .top)
    }

    private var tabPicker: some View {
        HStack(spacing: 20) {
            tabButton("RECENT", .posts)
            tabButton(unreadCount > 0 ? "ACTIVITY ·" : "ACTIVITY", .activity)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private func tabButton(_ title: String, _ value: FeedTab) -> some View {
        Button {
            tab = value
        } label: {
            Text(title)
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .tracking(1)
                .foregroundStyle(tab == value ? AppColors.accent : AppColors.ink.tertiary)
        }
        .buttonStyle(.plain)
    }

    private var feedList: some View {
        LazyVStack(spacing: 0) {
            if isLoading && posts.isEmpty {
                ProgressView().padding(.vertical, 40)
            } else if posts.isEmpty {
                Text("No posts yet. Add one from the map with +.")
                    .font(.appCaption)
                    .foregroundStyle(AppColors.ink.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 40)
                    .padding(.horizontal, 32)
            } else {
                ForEach(posts) { post in
                    PostFeedRow(
                        post: post,
                        authorName: authorNames[post.userId] ?? "Explorer",
                        onTap: { focus(postId: post.id) }
                    )
                    Divider().background(AppColors.ink.hairline.opacity(0.25))
                        .padding(.horizontal, 16)
                }
                if posts.count >= 30 {
                    Button {
                        Task { await loadMore() }
                    } label: {
                        Text(isLoading ? "LOADING" : "LOAD MORE")
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(AppColors.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoading)
                    .padding(.vertical, 16)
                }
            }
        }
    }

    private func focus(postId: String) {
        onSetExpanded(false)
        appState.focusPostId = postId
    }

    // MARK: - Data

    private func refreshUnread() async {
        guard appState.isLoggedIn else { return }
        if let count = try? await NotificationsService.shared.unreadCount(), count != unreadCount {
            unreadCount = count
        }
    }

    private func loadFeed() async {
        // Spinner only on the first load; a refresh swaps rows in place.
        let first = posts.isEmpty
        if first { isLoading = true }
        defer { if first { isLoading = false } }
        guard let fetched = try? await CommunityPostService.shared.fetchGlobalFeed() else { return }
        let sorted = CommunityPost.feedSorted(fetched)
        if sorted.map(\.id) != posts.map(\.id)
            || sorted.map(\.likeCount) != posts.map(\.likeCount) {
            posts = sorted
        }
        await loadAuthorNames(for: fetched)
    }

    private func loadMore() async {
        // Page by creation time: the feed's own order is not chronological,
        // so the cursor is the oldest post fetched, not the last row shown.
        guard let oldest = posts.compactMap(\.createdAt).min() else { return }
        isLoading = true
        defer { isLoading = false }
        guard let more = try? await CommunityPostService.shared.fetchGlobalFeed(before: oldest) else { return }
        posts = CommunityPost.feedSorted(posts + more)
        await loadAuthorNames(for: more)
    }

    private func loadAuthorNames(for posts: [CommunityPost]) async {
        let unknown = Set(posts.map(\.userId)).subtracting(authorNames.keys)
        guard !unknown.isEmpty else { return }
        if let fetched = try? await CommunityPostService.shared.fetchCommenterProfiles(userIds: Array(unknown)) {
            authorNames.merge(fetched) { _, new in new }
        }
    }
}

private struct PostFeedRow: View {
    let post: CommunityPost
    let authorName: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 12) {
                let url = URL(string: post.imageUrl)
                    ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
                CachedAsyncImage(url: url, contentMode: .fill)
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("@" + authorName)
                            .font(.appCaptionBold)
                            .foregroundStyle(AppColors.ink.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let date = post.createdAt {
                            Text(shortAge(date))
                                .font(.appMonospacedCaption(size: 10, weight: .medium))
                                .foregroundStyle(AppColors.ink.tertiary)
                                .lineLimit(1)
                        }
                    }
                    if !post.caption.isEmpty {
                        Text(post.caption)
                            .font(.appCaption)
                            .foregroundStyle(AppColors.ink.secondary)
                            .lineLimit(2)
                    }
                    HStack(spacing: 10) {
                        if let place = post.placeName, !place.isEmpty {
                            Text(place.uppercased())
                                .font(.appMonospacedCaption(size: 10, weight: .semibold))
                                .foregroundStyle(AppColors.ink.tertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if post.likeCount > 0 {
                            Text("♥ \(post.likeCount)")
                                .font(.appMonospacedCaption(size: 10, weight: .semibold))
                                .foregroundStyle(AppColors.ink.tertiary)
                        }
                        if post.latitude != nil, post.longitude != nil {
                            Button(action: openDirections) {
                                Image(systemName: "arrow.triangle.turn.up.right.circle")
                                    .font(.appCaption)
                                    .foregroundStyle(AppColors.ink.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func openDirections() {
        guard let lat = post.latitude, let lng = post.longitude else { return }
        if let url = URL(string: "maps://?daddr=\(lat),\(lng)&dirflg=w") {
            UIApplication.shared.open(url)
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

import SwiftUI

/// The Map tab: the map ends in rounded bottom corners above a POSTS strip,
/// and the strip swipes up into a feed of every community post (the social
/// layer without panning around to find it).
///
/// This used to be a hand-rolled panel (manual offset + DragGesture + a
/// clipped oversized frame sitting on top of the map). Two attempts at
/// fixing why nothing inside it responded to touch (removing an
/// `.equatable()` optimization, then double-checking the gesture wiring)
/// didn't resolve it, and the panel was never proven working code to begin
/// with. Replaced with `.sheet` + `presentationDetents` +
/// `presentationBackgroundInteraction` — Apple's own mechanism for exactly
/// this "small persistent bar that expands into a scrollable sheet with the
/// content behind still interactive" pattern, so touch handling is Apple's
/// problem, not hand-rolled gesture math.
struct MapWithPostsView: View {
    static let stripHeight: CGFloat = 58
    private let mapCornerRadius: CGFloat = 26

    /// Never set back to false — this is a persistent strip, not a
    /// dismissible sheet. `interactiveDismissDisabled` backs that up.
    @State private var showFeed = true
    @State private var selectedDetent: PresentationDetent = .height(MapWithPostsView.stripHeight)

    var body: some View {
        MapView()
            // Masked rather than clipped: a clip cuts at the frame, which
            // stops at the top safe-area edge, while MapView draws under
            // the status bar. The mask reaches past the top so only the
            // bottom corners are cut.
            .mask(alignment: .bottom) {
                UnevenRoundedRectangle(
                    bottomLeadingRadius: mapCornerRadius,
                    bottomTrailingRadius: mapCornerRadius,
                    style: .continuous
                )
                .padding(.top, -400)
            }
            // Paper runs behind the rounded corners and under the floating
            // tab bar, so the map's cut reads as a cut and not as map tiles
            // peeking around the tab pill.
            .background(AppColors.paper.background.ignoresSafeArea())
            .sheet(isPresented: $showFeed) {
                PostsFeedContent(
                    isExpanded: selectedDetent != .height(Self.stripHeight),
                    onSetExpanded: { open in
                        withAnimation { selectedDetent = open ? .large : .height(Self.stripHeight) }
                    }
                )
                .presentationDetents([.height(Self.stripHeight), .medium, .large], selection: $selectedDetent)
                .presentationBackgroundInteraction(.enabled(upThrough: .height(Self.stripHeight)))
                .presentationDragIndicator(.hidden)
                .interactiveDismissDisabled()
            }
    }
}

/// The feed itself: a persistent-strip header (POSTS · count · NEW) that
/// expands via the sheet's own drag, RECENT/ACTIVITY tabs, and the list.
private struct PostsFeedContent: View {
    let isExpanded: Bool
    let onSetExpanded: (Bool) -> Void

    @Environment(AppState.self) private var appState

    @State private var tab: FeedTab = .posts
    @State private var posts: [CommunityPost] = []
    @State private var authorNames: [String: String] = [:]
    @State private var isLoading = false
    @State private var unreadCount = 0
    @State private var postToDelete: CommunityPost? = nil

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
                        posts.removeAll { $0.id == p.id }
                    }
                }
                postToDelete = nil
            }
            Button("Cancel", role: .cancel) { postToDelete = nil }
        }
        .frame(maxWidth: .infinity)
        .task {
            await loadFeed()
            await refreshUnread()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await refreshUnread()
            }
        }
        .task(id: isExpanded) {
            guard isExpanded else { return }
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
        .contentShape(Rectangle())
        .onTapGesture { onSetExpanded(!isExpanded) }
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
        LazyVStack(spacing: 12) {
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

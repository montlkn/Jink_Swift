import SwiftUI

/// Bottom-tab-style sheet that swipes up from the map into a scrollable,
/// chronologically-sorted (with upvote resurfacing) feed of every community
/// post — the social layer without having to pan around to find it.
///
/// Two states: peeked (a rounded "POSTS" pull tab sitting over the map, same
/// idea as a bottom tab) and expanded (near-full-height scroll feed, map
/// still faintly visible through the top radius). Tapping a row hands the
/// post to `AppState.focusPostId`, which `MapView` consumes to fly to that
/// pin and open its detail sheet — same handoff shape as `pendingWalkRoute`.
struct PostsFeedSheet: View {
    @Environment(AppState.self) private var appState

    @State private var isExpanded = false
    @State private var dragOffset: CGFloat = 0
    @State private var posts: [CommunityPost] = []
    @State private var isLoading = false
    @State private var loadedOnce = false
    @State private var authorNames: [String: String] = [:]

    private let peekHeight: CGFloat = 64
    private var expandedHeight: CGFloat { UIScreen.main.bounds.height * 0.72 }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                dragHandle
                if isExpanded {
                    feedList
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: max(peekHeight, (isExpanded ? expandedHeight : peekHeight) - dragOffset))
            .background(
                AppColors.paper.background
                    .clipShape(.rect(topLeadingRadius: 22, topTrailingRadius: 22))
                    .shadow(color: .black.opacity(0.18), radius: 14, y: -4)
            )
            .frame(maxHeight: .infinity, alignment: .bottom)
            .gesture(dragGesture)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: isExpanded)
            .onAppear { if !loadedOnce { Task { await loadFeed() } } }
        }
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(true)
    }

    private var dragHandle: some View {
        VStack(spacing: 6) {
            Capsule()
                .fill(AppColors.ink.hairline)
                .frame(width: 40, height: 4)
                .padding(.top, 8)
            HStack(spacing: 8) {
                Image(systemName: "text.bubble.fill")
                    .font(.appCaptionBold)
                    .foregroundStyle(AppColors.accent)
                Text("POSTS")
                    .font(.appMonospacedCaption(size: 13, weight: .bold))
                    .foregroundStyle(AppColors.ink.primary)
                    .tracking(1.5)
                if !posts.isEmpty {
                    Text("\(posts.count)")
                        .font(.appMonospacedCaption(size: 11, weight: .semibold))
                        .foregroundStyle(AppColors.ink.tertiary)
                }
                Spacer()
                Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                    .font(.appCaption2)
                    .foregroundStyle(AppColors.ink.tertiary)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 10)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            isExpanded.toggle()
            if isExpanded && !loadedOnce { Task { await loadFeed() } }
        }
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in dragOffset = value.translation.height }
            .onEnded { value in
                let threshold: CGFloat = 60
                if isExpanded {
                    if value.translation.height > threshold { isExpanded = false }
                } else {
                    if value.translation.height < -threshold { isExpanded = true }
                }
                dragOffset = 0
                if isExpanded && !loadedOnce { Task { await loadFeed() } }
            }
    }

    private var feedList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if isLoading && posts.isEmpty {
                    ProgressView()
                        .padding(.vertical, 40)
                } else if posts.isEmpty {
                    Text("No posts yet. Be the first to add one from the map.")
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
                            onTap: {
                                appState.focusPostId = post.id
                                isExpanded = false
                            }
                        )
                        Divider().background(AppColors.ink.hairline.opacity(0.25))
                            .padding(.horizontal, 16)
                    }
                    if posts.count >= 30 {
                        Button {
                            Task { await loadMore() }
                        } label: {
                            Text(isLoading ? "Loading…" : "Load more")
                                .font(.appCaption)
                                .foregroundStyle(AppColors.accent)
                        }
                        .disabled(isLoading)
                        .padding(.vertical, 16)
                    }
                }
            }
        }
        .refreshable { await loadFeed() }
    }

    private func loadFeed() async {
        isLoading = true
        defer { isLoading = false; loadedOnce = true }
        guard let fetched = try? await CommunityPostService.shared.fetchGlobalFeed() else { return }
        posts = CommunityPost.feedSorted(fetched)
        await loadAuthorNames(for: fetched)
    }

    private func loadMore() async {
        guard let oldest = posts.last?.createdAt else { return }
        isLoading = true
        defer { isLoading = false }
        guard let more = try? await CommunityPostService.shared.fetchGlobalFeed(before: oldest) else { return }
        posts = CommunityPost.feedSorted(posts + more)
        await loadAuthorNames(for: more)
    }

    private func loadAuthorNames(for posts: [CommunityPost]) async {
        let unknown = Set(posts.map { $0.userId }).subtracting(authorNames.keys)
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
                let encodedUrl = URL(string: post.imageUrl)
                    ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
                CachedAsyncImage(url: encodedUrl, contentMode: .fill)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(authorName)
                            .font(.appCaptionBold)
                            .foregroundStyle(AppColors.ink.primary)
                        if let date = post.createdAt {
                            Text(date, style: .relative)
                                .font(.appMonospacedCaption(size: 10, weight: .medium))
                                .foregroundStyle(AppColors.ink.tertiary)
                        }
                        Spacer()
                    }
                    if !post.caption.isEmpty {
                        Text(post.caption)
                            .font(.appCaption)
                            .foregroundStyle(AppColors.ink.secondary)
                            .lineLimit(2)
                    }
                    if let place = post.placeName, !place.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "mappin")
                                .font(.appCaption2)
                            Text(place)
                                .font(.appCaption2)
                        }
                        .foregroundStyle(AppColors.ink.tertiary)
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "heart")
                            .font(.appCaption2)
                        Text("\(post.likeCount)")
                            .font(.appMonospacedCaption(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(AppColors.ink.tertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

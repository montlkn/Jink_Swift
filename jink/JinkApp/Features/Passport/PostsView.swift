import SwiftUI
import Auth
import CoreLocation
import PhotosUI

struct PostsSection: View {
    /// Open the vertical post feed at this index. The destination is declared at
    /// PassportView's top level, not here — a navigationDestination buried in
    /// the scrolling body is what produced the blank-parent artifact.
    let onOpenFeed: (Int) -> Void

    @Environment(AppState.self) private var appState
    private var vm: PassportViewModel { appState.passportVM }
    @State private var postToDelete: CommunityPost? = nil
    /// Opens the same ContributeFlow every other "+" in the app uses.
    @State private var showPhotoPicker = false

    private var totalCount: Int { vm.posts.count }

    private let photoColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    // Split into stored sub-views: the whole screen in one `body` expression
    // exceeded the type-checker's budget.
    var body: some View {
        core
            .modifier(ComposeFlow(showPhotoPicker: $showPhotoPicker, appState: appState, vm: vm))
            .modifier(DeleteDialogs(postToDelete: $postToDelete, vm: vm))
    }

    private var core: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                // Mono caps label like COLLECTED and PAST JINKS (Figma).
                Text("YOUR SPOTS · \(totalCount)")
                    .font(.appMonospacedCaption(size: 10, weight: .black))
                    .tracking(1.5)
                    .foregroundStyle(.tertiary)
                Spacer()
                // Same action as the map's "+": straight to the photo library,
                // then the spot composer.
                Button {
                    showPhotoPicker = true
                } label: {
                    Text("+ ADD")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(AppColors.accent)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Post a spot")
            }
            .padding(.horizontal)

            Group {
                if totalCount == 0 {
                    VStack(spacing: 10) {
                        Text("No spots yet.")
                            .font(.appSubheadline)
                            .foregroundStyle(.secondary)
                        Text("Tap ＋ to pin a place you love: a view, a bench, a rooftop.")
                            .font(.appCaption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .padding(.horizontal, 32)
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        // The user's own posts — Instagram-style square grid.
                        // Lore submissions used to sit above this; they are
                        // contributions, not posts, and now live in the ledger.
                        if !vm.posts.isEmpty {
                            LazyVGrid(columns: photoColumns, spacing: 10) {
                                ForEach(Array(vm.posts.enumerated()), id: \.element.id) { index, post in
                                    Button { onOpenFeed(index) } label: {
                                        PostCard(post: post)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button(role: .destructive) {
                                            postToDelete = post
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
            }
        }
    }
}

/// Tag and who-sees-it on a spot tile (v1.1). Nothing for older posts, which
/// carry neither and read as public.
/// "SUNSET · FRIENDS": the spot's tag and who sees it. Nil when neither is
/// set. Shared by the grid tile and the post page so they always agree.
func spotTagLine(_ post: CommunityPost) -> String? {
    let tag = SpotTag.label(for: post.tag)
    let who: String? = {
        switch post.visibility.flatMap(SpotVisibility.init(rawValue:)) {
        case .onlyMe: return "ONLY ME"
        case .friends: return "FRIENDS"
        default: return nil
        }
    }()
    let parts = [tag?.uppercased(), who].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

/// The tag line as a label on a spot's grid tile (PostCard).
struct SpotBadge: View {
    let post: CommunityPost
    var body: some View {
        if let line = spotTagLine(post) { label(line) }
    }
    private func label(_ line: String) -> some View {
        Text(line)
            .font(.appMonospacedCaption(size: 9, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(AppColors.ink.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(AppColors.paper.card.opacity(0.92), in: Rectangle())
            .padding(6)
            .lineLimit(1)
    }
}

// MARK: - Presentation modifiers

private struct ComposeFlow: ViewModifier {
    @Binding var showPhotoPicker: Bool
    let appState: AppState
    let vm: PassportViewModel
    @Environment(LocationService.self) private var locationService

    // Flat sibling sheets (picker, then composer), same shape as the map's
    // and AR's — not wrapped in ContributeFlow. Presenting the composer as a
    // second sheet nested inside that wrapper raced ContributePickerWrapper's
    // own manual picker.dismiss(animated:) and silently dropped the whole
    // flow the instant a photo was picked.
    /// The photo travels with the sheet (same fix as the map's "+"), so the
    /// composer can't open blank on the first pick of a session.
    @State private var draft: SpotDraft? = nil
    @State private var pickedCoord: CLLocationCoordinate2D? = nil
    @State private var resolvedBuilding: Building? = nil
    @State private var photoItem: PhotosPickerItem? = nil

    func body(content: Content) -> some View {
        content
        // SwiftUI's own picker: the wrapped PHPicker came up blank on the
        // first tap.
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            Task { @MainActor in
                guard let picked = await SpotPhotoLoader.load(item) else { return }
                pickedCoord = picked.location
                // Which way the photo faced, not just the nearest building.
                if let aim = picked.aim {
                    Task {
                        resolvedBuilding = await SpotAimResolver.building(for: aim)
                    }
                }
                // Let the photo picker finish closing first.
                try? await Task.sleep(for: .milliseconds(350))
                draft = SpotDraft(image: picked.image)
            }
        }
        .sheet(item: $draft, onDismiss: {
            pickedCoord = nil
            resolvedBuilding = nil
            Task {
                if let userId = appState.currentUser?.id.uuidString {
                    await vm.load(userId: userId, force: true)
                }
            }
        }) { draft in
            Group {
                if let coord = pickedCoord ?? locationService.location?.coordinate {
                    CommunityPostSheet(
                        image: draft.image,
                        latitude: coord.latitude,
                        longitude: coord.longitude,
                        buildingBin: resolvedBuilding?.bin,
                        buildingAddress: resolvedBuilding?.address
                    )
                    .environment(appState)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                } else {
                    WaitingForFixView(onCancel: { self.draft = nil })
                        .presentationDetents([.large])
                }
            }
        }
    }
}

private struct DeleteDialogs: ViewModifier {
    @Binding var postToDelete: CommunityPost?
    let vm: PassportViewModel

    func body(content: Content) -> some View {
        content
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
                    Task { await vm.deletePost(id: p.id) }
                }
                postToDelete = nil
            }
            Button("Cancel", role: .cancel) { postToDelete = nil }
        }
    }
}

// MARK: - Instagram-style vertical feed over the user's posts

struct CommunityPostFeed: View {
    let posts: [CommunityPost]
    let startIndex: Int

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var postToDelete: CommunityPost? = nil
    private var vm: PassportViewModel { appState.passportVM }

    // Pushed onto the Passport's NavigationStack, so UIKit's own interactive pop
    // drives back — same as every other page here. It used to be a
    // fullScreenCover with a hand-rolled leading-edge DragGesture that offset
    // the whole screen: the drag revealed bare window (the white flash) and the
    // cover then dismissed downward, which is why back felt wrong on this page
    // and nowhere else.
    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: "Posts",
                    count: posts.count,
                    backAction: { dismiss() }
                )

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(posts) { post in
                                CommunityPostPage(post: post, onDeleteRequest: { postToDelete = post })
                                    .id(post.id)
                                Divider()
                                    .background(AppColors.ink.hairline.opacity(0.3))
                                    .padding(.horizontal, 16)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .onAppear {
                        if posts.indices.contains(startIndex) {
                            DispatchQueue.main.async {
                                proxy.scrollTo(posts[startIndex].id, anchor: .top)
                            }
                        }
                    }
                }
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
                        await vm.deletePost(id: p.id)
                        dismiss()
                    }
                }
                postToDelete = nil
            }
            Button("Cancel", role: .cancel) { postToDelete = nil }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
    }
}

struct CommunityPostPage: View {
    let post: CommunityPost
    var onDeleteRequest: () -> Void
    /// Shown above the caption for a feed of other people's posts (e.g. the
    /// map's global POSTS panel). Nil on the Passport's own-posts feed, where
    /// every post is already known to be the viewer's.
    var authorName: String? = nil
    @Environment(AppState.self) private var appState
    @State private var isLiked = false
    @State private var likeCount = 0
    @State private var isTogglingLike = false
    @State private var isEditing = false
    @State private var editCaption = ""
    @State private var editPlaceName = ""
    @State private var editLinkUrl = ""
    @State private var isSaving = false

    /// Open by default: a post's conversation is part of the post.
    @State private var showComments = true
    @State private var comments: [CommunityPostComment] = []
    @State private var commenterNames: [String: String] = [:]
    @State private var commentsLoaded = false
    @State private var draftComment = ""
    @State private var isPostingComment = false
    @State private var confirmReport = false
    @State private var reported = false
    @State private var showLikers = false
    @State private var pendingLikerId: String? = nil
    @State private var addingToList = false
    /// Names picked from the mention list, coloured in the boxes below.
    @State private var commentMentions: Set<String> = []
    @State private var captionMentions: Set<String> = []

    private let accent = AppColors.accent
    private var vm: PassportViewModel { appState.passportVM }
    // Compare UUIDs, not strings: Postgres renders uuid lowercase, UUID.uuidString
    // is uppercase, so string equality is never true.
    private var isOwner: Bool { appState.currentUser?.id == UUID(uuidString: post.userId) }
    private var hasLocation: Bool { post.latitude != nil && post.longitude != nil }

    /// Jump to the spot on the map. The map flies there and opens it; a
    /// Passport page in the way closes itself (RootView).
    private func showOnMap() {
        guard hasLocation else { return }
        guard !FeedSwipeGuard.justSwiped else { return }
        appState.requestedTab = "map"
        appState.focusPostId = post.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {

            let encodedUrl: URL? = URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
            // Square, full width. New posts are cropped to 1:1 at upload, so
            // this crop only bites on older posts. The photo lives in an
            // overlay of a square box so its fill overflow never changes the
            // card's layout, and the content shape keeps that overflow from
            // taking touches: an overflowing photo once sat invisibly over the
            // previous card's Like/Comment row and swallowed every tap.
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay { CachedAsyncImage(url: encodedUrl, contentMode: .fill) }
                .clipShape(Rectangle())
                .contentShape(Rectangle())
                // A spot is a place: tapping it shows where.
                .onTapGesture { showOnMap() }
                .padding(.horizontal, 16)
                .padding(.top, 4)

            if isEditing {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Place name", text: $editPlaceName)
                        .font(.appFootnoteBold)
                        .textFieldStyle(.roundedBorder)
                    MentionTextView(text: $editCaption, confirmed: captionMentions,
                                    placeholder: "Caption", fontSize: 17, maxLines: 6)
                        .padding(8)
                        .background(Color.white, in: Rectangle())
                        .overlay(Rectangle().stroke(AppColors.ink.hairline, lineWidth: 1))
                    MentionSuggestions(text: $editCaption, confirmed: $captionMentions)
                    TextField("Link (optional)", text: $editLinkUrl)
                        .font(.appBody)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Cancel") { isEditing = false }
                            .buttonStyle(.bordered)
                        Spacer()
                        Button("Save") {
                            isSaving = true
                            Task {
                                await vm.updatePost(
                                    id: post.id,
                                    caption: editCaption.trimmingCharacters(in: .whitespacesAndNewlines),
                                    placeName: editPlaceName.trimmingCharacters(in: .whitespacesAndNewlines),
                                    linkUrl: editLinkUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                                )
                                isSaving = false
                                isEditing = false
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isSaving)
                    }
                }
                .padding(.horizontal, 16)
            } else {
                VStack(alignment: .leading, spacing: 10) {

                    // ── Author / timestamp ────────────────────────────
                    HStack(spacing: 6) {
                        if let authorName {
                            Button {
                                appState.presentedProfile = ProfileRoute(id: post.userId)
                            } label: {
                                Text("@" + authorName)
                                    .font(.appFootnoteBold)
                                    .foregroundStyle(AppColors.ink.primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens their Passport")
                            Text("·")
                                .foregroundStyle(.secondary)
                        }
                        if let date = post.createdAt {
                            Text(date, style: .relative)
                                .font(.appMonospacedCaption(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if isOwner {
                            Menu {
                                Button {
                                    editCaption = post.caption
                                    // Names already in the caption show orange.
                                    captionMentions = Set(Mentions.usernames(in: post.caption).map { $0.lowercased() })
                                    editPlaceName = post.placeName ?? ""
                                    editLinkUrl = post.linkUrl ?? ""
                                    isEditing = true
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                                Button(role: .destructive, action: onDeleteRequest) {
                                    Label("Delete", systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.appCaptionBold)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Menu {
                                Button {
                                    appState.presentedProfile = ProfileRoute(id: post.userId)
                                } label: {
                                    Label("View profile", systemImage: "person.crop.circle")
                                }
                                Button(role: .destructive) {
                                    confirmReport = true
                                } label: {
                                    Label(reported ? "Reported" : "Report post", systemImage: "flag")
                                }
                                .disabled(reported)
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.appCaptionBold)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // ── Tag, always shown when the spot has one ──────
                    // The grid tile showed it; the post itself did not, so
                    // the tag vanished the moment you opened the post.
                    if let tagLine = spotTagLine(post) {
                        Text(tagLine)
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(AppColors.accent)
                    }

                    // ── Caption as title; @names open profiles ───────
                    if !post.caption.isEmpty {
                        MentionCaption(text: post.caption)
                    }

                    // ── Place name / link ─────────────────────────────
                    if hasLocation || !(post.placeName ?? "").isEmpty {
                        HStack(spacing: 5) {
                            Button(action: showOnMap) {
                                HStack(spacing: 5) {
                                    Image(systemName: "mappin")
                                        .font(.appCaption2)
                                    Text(post.placeName.flatMap { $0.isEmpty ? nil : $0 } ?? "See on map")
                                        .font(.appCaption)
                                    if hasLocation {
                                        Text("ON MAP ›")
                                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                                            .tracking(1)
                                            .foregroundStyle(accent)
                                    }
                                }
                                .foregroundStyle(.secondary)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!hasLocation)
                            if hasLocation {
                                Spacer(minLength: 8)
                                Button(action: openDirections) {
                                    Image(systemName: "arrow.triangle.turn.up.right.circle")
                                        .font(.appCaption)
                                        .foregroundStyle(AppColors.ink.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if let linkStr = post.linkUrl, !linkStr.isEmpty, let url = URL(string: linkStr) {
                        Link(destination: url) {
                            Text(linkStr)
                                .font(.appCaption)
                                .foregroundStyle(accent)
                                .underline()
                                .lineLimit(1)
                        }
                    }

                    // ── Divider ───────────────────────────────────────
                    Rectangle()
                        .fill(accent.opacity(0.3))
                        .frame(height: 1)

                    // ── Like / Comment row ────────────────────────────
                    HStack(spacing: 18) {
                        // Heart likes; the count opens who liked it.
                        HStack(spacing: 6) {
                            Button(action: toggleLike) {
                                HStack(spacing: 6) {
                                    Image(systemName: isLiked ? "heart.fill" : "heart")
                                        .foregroundStyle(isLiked ? Color.red : AppColors.ink.secondary)
                                    if likeCount == 0 {
                                        Text("Like")
                                            .font(.appMonospacedCaption(size: 12, weight: .semibold))
                                            .foregroundStyle(AppColors.ink.secondary)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .disabled(isTogglingLike)
                            if likeCount > 0 {
                                Button { showLikers = true } label: {
                                    Text("\(likeCount) \(likeCount == 1 ? "like" : "likes")")
                                        .font(.appMonospacedCaption(size: 12, weight: .semibold))
                                        .foregroundStyle(isLiked ? Color.red : AppColors.ink.secondary)
                                        .underline()
                                        .padding(.vertical, 8)
                                        .padding(.horizontal, 4)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel("\(likeCount) likes. Show who liked this.")
                            }
                        }

                        Button(action: toggleComments) {
                            HStack(spacing: 6) {
                                Image(systemName: "text.bubble")
                                    .foregroundStyle(AppColors.ink.secondary)
                                Text(commentsLoaded && !comments.isEmpty ? "\(comments.count)" : "Comment")
                                    .font(.appMonospacedCaption(size: 12, weight: .semibold))
                                    .foregroundStyle(AppColors.ink.secondary)
                            }
                            .contentShape(Rectangle())
                        }

                        // Add this spot to one of your lists.
                        Button { addingToList = true } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "text.badge.plus")
                                    .foregroundStyle(AppColors.ink.secondary)
                                Text("List")
                                    .font(.appMonospacedCaption(size: 12, weight: .semibold))
                                    .foregroundStyle(AppColors.ink.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Add to list")

                        Spacer()
                    }
                    .buttonStyle(.plain)

                    // ── Comments (expand on demand) ───────────────────
                    if showComments {
                        DossierSectionLabel(text: "COMMENTS", tint: AppColors.ink.tertiary)
                            .padding(.top, 4)

                        if commentsLoaded && comments.isEmpty {
                            Text("No comments yet. Be the first.")
                                .font(.appCaption)
                                .foregroundStyle(AppColors.ink.tertiary)
                                .padding(.vertical, 4)
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(comments) { comment in
                                CommunityCommentRow(
                                    comment: comment,
                                    username: commenterNames[comment.userId] ?? "Explorer",
                                    accent: accent,
                                    // Lowercased on both sides: Swift's uuidString is
                                    // uppercase and the database's is not, so the plain
                                    // == never matched and the trash never showed.
                                    canDelete: comment.userId.lowercased() == appState.currentUser?.id.uuidString.lowercased(),
                                    onDelete: {
                                        Task {
                                            // Gone from the list only once the row is gone.
                                            if await CommunityPostService.shared.deleteComment(id: comment.id) {
                                                comments.removeAll { $0.id == comment.id }
                                            }
                                        }
                                    },
                                    onEdit: commentEditor(for: comment),
                                    onOpenProfile: {
                                        appState.presentedProfile = ProfileRoute(id: comment.userId)
                                    }
                                )
                            }
                        }

                        HStack(spacing: 10) {
                            MentionTextView(text: $draftComment, confirmed: commentMentions,
                                            placeholder: "Add a comment…")
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(AppColors.paper.inset, in: Rectangle())
                                .overlay(
                                    Rectangle()
                                        .stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1)
                                )

                            Button {
                                postComment()
                            } label: {
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.system(size: 28))
                                    .foregroundStyle(draftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? AppColors.ink.hairline : accent)
                            }
                            .disabled(draftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isPostingComment)
                        }
                        .padding(.top, 4)
                        MentionSuggestions(text: $draftComment, confirmed: $commentMentions)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .sheet(isPresented: $addingToList) {
            SaveToListSheet(item: .venue(StoredVenue(spot: post)))
                .environment(appState)
        }
        .sheet(isPresented: $showLikers, onDismiss: {
            // Open the liker's page once the sheet is fully gone.
            if let id = pendingLikerId {
                pendingLikerId = nil
                appState.presentedProfile = ProfileRoute(id: id)
            }
        }) {
            LikersView(postId: post.id, onOpenProfile: { id in
                pendingLikerId = id
                showLikers = false
            })
                .environment(appState)
                .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Report this post?", isPresented: $confirmReport, titleVisibility: .visible) {
            Button("Report as inappropriate", role: .destructive) {
                guard appState.requireAccount(toDo: "report posts") else { return }
                Task {
                    try? await CommunityPostService.shared.flagPost(id: post.id)
                    reported = true
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .task {
            likeCount = post.likeCount
            if !commentsLoaded { await loadComments() }
            guard let userId = appState.currentUser?.id.uuidString else { return }
            async let liked = CommunityPostService.shared.hasUserLiked(postId: post.id, userId: userId)
            async let count = CommunityPostService.shared.fetchLikeCount(postId: post.id)
            isLiked = (try? await liked) ?? false
            if let fresh = try? await count { likeCount = fresh }
        }
    }

    private func openDirections() {
        guard let lat = post.latitude, let lng = post.longitude else { return }
        if let url = URL(string: "maps://?daddr=\(lat),\(lng)&dirflg=w") {
            UIApplication.shared.open(url)
        }
    }

    private func toggleLike() {
        guard appState.requireAccount(toDo: "like posts") else { return }
        guard !isTogglingLike, let userId = appState.currentUser?.id.uuidString else { return }
        isTogglingLike = true
        Task {
            if let newLiked = try? await CommunityPostService.shared.toggleLike(postId: post.id, userId: userId) {
                isLiked = newLiked
                likeCount = max(0, likeCount + (newLiked ? 1 : -1))
            }
            isTogglingLike = false
        }
    }

    private func toggleComments() {
        showComments.toggle()
        if showComments && !commentsLoaded {
            Task { await loadComments() }
        }
    }

    private func loadComments() async {
        guard let fetched = try? await CommunityPostService.shared.fetchComments(postId: post.id) else {
            commentsLoaded = true
            return
        }
        comments = fetched
        commentsLoaded = true
        commenterNames = (try? await CommunityPostService.shared.fetchCommenterProfiles(userIds: fetched.map { $0.userId })) ?? [:]
    }

    /// The save action for editing a comment, only for your own.
    private func commentEditor(for comment: CommunityPostComment) -> (@MainActor (String) async -> Bool)? {
        guard comment.userId.lowercased() == appState.currentUser?.id.uuidString.lowercased() else { return nil }
        return { newBody in
            guard let updated = await CommunityPostService.shared.updateComment(id: comment.id, body: newBody) else { return false }
            if let i = comments.firstIndex(where: { $0.id == comment.id }) { comments[i] = updated }
            return true
        }
    }

    private func postComment() {
        let trimmed = draftComment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, appState.requireAccount(toDo: "comment on posts") else { return }
        guard let userId = appState.currentUser?.id.uuidString, !isPostingComment else { return }
        isPostingComment = true
        draftComment = ""
        endEditingEverywhere()
        Task {
            if let comment = try? await CommunityPostService.shared.addComment(postId: post.id, userId: userId, body: trimmed) {
                comments.append(comment)
                // Keyed by the row's id: the database's is lowercase and
                // uuidString is not, so keying by userId never matched and
                // the row read "Explorer" until the next reload.
                if commenterNames[comment.userId] == nil,
                   let names = try? await CommunityPostService.shared.fetchCommenterProfiles(userIds: [comment.userId]) {
                    commenterNames.merge(names) { old, _ in old }
                }
            }
            isPostingComment = false
        }
    }
}

// MARK: - Mentions

/// @usernames in a caption. Same shape as profiles.username
/// (^[a-zA-Z0-9_]{3,20}$) and as the notify_mention trigger on MAIN, so
/// what is drawn as a mention is exactly what notified someone.
enum Mentions {
    static let pattern = try! NSRegularExpression(pattern: "@([A-Za-z0-9_]{3,20})")

    /// Distinct usernames, in order of appearance.
    static func usernames(in text: String) -> [String] {
        let ns = text as NSString
        var seen = Set<String>(), out: [String] = []
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1))
            if seen.insert(name.lowercased()).inserted { out.append(name) }
        }
        return out
    }

    /// The caption with each @name as a link the view intercepts
    /// (`jink-mention:<name>`), bold and in the accent colour.
    static func attributed(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        let ns = text as NSString
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let r = Range(m.range, in: text),
                  let lo = AttributedString.Index(r.lowerBound, within: out),
                  let hi = AttributedString.Index(r.upperBound, within: out) else { continue }
            let name = ns.substring(with: m.range(at: 1))
            out[lo..<hi].link = URL(string: "jink-mention:\(name)")
            out[lo..<hi].swiftUI.foregroundColor = AppColors.accent
        }
        return out
    }

    /// The username a tapped mention link carries, if it is one.
    static func username(from url: URL) -> String? {
        guard url.scheme == "jink-mention" else { return nil }
        let name = String(url.absoluteString.dropFirst("jink-mention:".count))
        return name.isEmpty ? nil : name
    }
}

/// A caption whose @names open that person's profile.
struct MentionCaption: View {
    let text: String
    var font: Font = .appTitle5
    var color: Color = AppColors.ink.primary
    @Environment(AppState.self) private var appState

    var body: some View {
        Text(Mentions.attributed(text))
            .font(font)
            .foregroundStyle(color)
            .tint(AppColors.accent)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { url in
                guard let name = Mentions.username(from: url) else { return .systemAction }
                Task { await appState.open(.profile(username: name)) }
                return .handled
            })
    }
}

/// People to @mention while typing, Instagram style: a list under the field
/// with each person's orb and @username. "@" alone offers everyone, people
/// you follow first; each letter narrows it. Tapping a person finishes the word as
/// "@username " and adds them to `confirmed`, which MentionTextView colours
/// orange so you can see the mention took.
struct MentionSuggestions: View {
    @Binding var text: String
    var confirmed: Binding<Set<String>>? = nil
    @Environment(AppState.self) private var appState
    @State private var people: [PersonRow] = []
    @State private var following: [PersonRow]? = nil

    /// The "@partial" at the end of the text, without the @, or nil.
    private var partial: String? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        let word = text[text.index(after: at)...]
        guard word.count <= 20, word.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
        // "@" must start a word, so an email address is not a mention.
        if at > text.startIndex, !text[text.index(before: at)].isWhitespace { return nil }
        return String(word)
    }

    var body: some View {
        // Always in the hierarchy. It used to be a Group that drew nothing
        // until people had loaded, and a view that draws nothing never runs
        // its .task, so the people never loaded: the list could not start.
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            if partial != nil, !people.isEmpty {
                VStack(spacing: 0) {
                    ForEach(people.prefix(5)) { person in
                        if let name = person.username {
                            Button { complete(with: name) } label: {
                                HStack(spacing: 10) {
                                    MiniOrb(archetype: person.primaryArchetype, size: 28)
                                    Text("@" + name)
                                        .font(.appSubheadlineSemi)
                                        .foregroundStyle(AppColors.ink.primary)
                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if person.id != people.prefix(5).last?.id {
                                Rectangle().fill(AppColors.ink.hairline.opacity(0.4)).frame(height: 1)
                            }
                        }
                    }
                }
                .background(Color.white, in: Rectangle())
                .overlay(Rectangle().stroke(AppColors.ink.hairline, lineWidth: 1))
                .padding(.top, 6)
            }
        }
        .task(id: partial) {
            guard let partial else { people = []; return }
            if !partial.isEmpty {
                try? await Task.sleep(for: .milliseconds(200))  // typing debounce
                guard !Task.isCancelled else { return }
            }
            if let found = await SocialService.shared.mentionCandidates(partial) {
                people = found
                return
            }
            // mention_candidates not on MAIN yet: the older two-step lookup.
            if partial.count < 2 {
                if following == nil, let me = appState.currentUser?.id.uuidString {
                    following = await SocialService.shared.following(of: me)
                }
                let p = partial.lowercased()
                people = (following ?? []).filter { ($0.username ?? "").lowercased().hasPrefix(p) }
            } else {
                try? await Task.sleep(for: .milliseconds(250))  // typing debounce
                guard !Task.isCancelled else { return }
                people = await SocialService.shared.search(partial)
            }
        }
    }

    private func complete(with username: String) {
        guard let at = text.lastIndex(of: "@") else { return }
        text = String(text[..<at]) + "@" + username + " "
        confirmed?.wrappedValue.insert(username.lowercased())
        people = []
    }
}

/// A multi-line text box that shows picked @mentions in orange as you type.
/// SwiftUI's TextField cannot colour part of its text, so this is a
/// UITextView. A name only turns orange once it is in `confirmed` (picked from
/// the list), so a typo stays plain and you can tell it did not link.
struct MentionTextView: UIViewRepresentable {
    @Binding var text: String
    var confirmed: Set<String>
    var placeholder: String
    var fontSize: CGFloat = 16
    var maxLines: Int = 4

    private var baseFont: UIFont {
        UIFont(name: "AtkinsonHyperlegible-Regular", size: fontSize) ?? .systemFont(ofSize: fontSize)
    }
    private var mentionFont: UIFont {
        UIFont(name: "AtkinsonHyperlegible-Bold", size: fontSize) ?? .boldSystemFont(ofSize: fontSize)
    }
    private var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: baseFont, .foregroundColor: UIColor(AppColors.ink.primary)]
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.delegate = context.coordinator
        v.backgroundColor = .clear
        v.isScrollEnabled = false
        v.textContainerInset = .zero
        v.textContainer.lineFragmentPadding = 0
        v.typingAttributes = baseAttributes
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let ph = UILabel()
        ph.text = placeholder
        ph.font = baseFont
        ph.textColor = .placeholderText
        ph.numberOfLines = 0
        ph.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(ph)
        NSLayoutConstraint.activate([
            ph.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            ph.topAnchor.constraint(equalTo: v.topAnchor),
            ph.widthAnchor.constraint(equalTo: v.widthAnchor),
        ])
        context.coordinator.placeholder = ph
        style(v)
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        context.coordinator.parent = self
        // Restyle when the text changed from outside (a picked name, a send
        // that cleared it) or the confirmed set grew.
        if v.text != text || context.coordinator.styledConfirmed != confirmed {
            style(v)
            context.coordinator.styledConfirmed = confirmed
        }
        context.coordinator.placeholder?.isHidden = !text.isEmpty
    }

    /// Re-applies colours, keeping the caret where it was.
    func style(_ v: UITextView) {
        guard v.markedTextRange == nil else { return }  // mid-composition (IME)
        // Changed from outside (a picked name, a cleared box): caret to the end.
        let external = v.text != text
        let selected = v.selectedRange
        let out = NSMutableAttributedString(string: text, attributes: baseAttributes)
        let ns = text as NSString
        for m in Mentions.pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1)).lowercased()
            guard confirmed.contains(name) else { continue }
            out.addAttributes([.foregroundColor: UIColor(AppColors.accent), .font: mentionFont], range: m.range)
        }
        v.attributedText = out
        let loc = external ? ns.length : min(selected.location, ns.length)
        v.selectedRange = NSRange(location: loc, length: external ? 0 : min(selected.length, ns.length - loc))
        v.typingAttributes = baseAttributes  // typing after a mention is plain
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 280
        let fit = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let cap = baseFont.lineHeight * CGFloat(maxLines)
        let scrolls = fit.height > cap
        if uiView.isScrollEnabled != scrolls { uiView.isScrollEnabled = scrolls }
        return CGSize(width: width, height: max(baseFont.lineHeight, min(fit.height, cap)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MentionTextView
        var styledConfirmed: Set<String> = []
        weak var placeholder: UILabel?
        init(_ parent: MentionTextView) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            placeholder?.isHidden = !textView.text.isEmpty
            parent.style(textView)
        }
    }
}

/// Close the keyboard from anywhere (MentionTextView is a UIKit view, so
/// SwiftUI's @FocusState cannot reach it).
@MainActor
func endEditingEverywhere() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

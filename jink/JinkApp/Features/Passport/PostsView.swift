import SwiftUI
import Auth
import CoreLocation

struct PostsSection: View {
    /// Open the vertical post feed at this index. The destination is declared at
    /// PassportView's top level, not here — a navigationDestination buried in
    /// the scrolling body is what produced the blank-parent artifact.
    let onOpenFeed: (Int) -> Void

    @Environment(AppState.self) private var appState
    private var vm: PassportViewModel { appState.passportVM }
    @State private var postToDelete: CommunityPost? = nil
    // Photo-first contribute flow — identical to the map's "+" control:
    // pick a photo, then compose the community post.
    @State private var showPhotoPicker = false
    @State private var showPostCompose = false
    @State private var pickedImage: UIImage? = nil
    @State private var pickedCoord: CLLocationCoordinate2D? = nil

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
            .modifier(ComposeFlow(
                showPhotoPicker: $showPhotoPicker,
                showPostCompose: $showPostCompose,
                pickedImage: $pickedImage,
                pickedCoord: $pickedCoord,
                appState: appState,
                vm: vm
            ))
            .modifier(DeleteDialogs(postToDelete: $postToDelete, vm: vm))
    }

    private var core: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Posts (\(totalCount))")
                    .font(.appTitle4)
                    .fontWeight(.semibold)
                    .foregroundStyle(.black)
                Spacer()
                // Same action as the map's "+": straight to the photo library,
                // then the community-post composer.
                Button {
                    showPhotoPicker = true
                } label: {
                    Image(systemName: "plus")
                        .font(.appHeadline.bold())
                        .foregroundStyle(AppColors.accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add to map")
            }
            .padding(.leading, 20)
            .padding(.trailing, 8)

            Group {
                if totalCount == 0 {
                    VStack(spacing: 10) {
                        Text("No posts yet.")
                            .font(.appSubheadline)
                            .foregroundStyle(.secondary)
                        Text("Tap ＋ to share a photo of a place you've seen.")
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

// MARK: - Presentation modifiers

private struct ComposeFlow: ViewModifier {
    @Binding var showPhotoPicker: Bool
    @Binding var showPostCompose: Bool
    @Binding var pickedImage: UIImage?
    @Binding var pickedCoord: CLLocationCoordinate2D?
    let appState: AppState
    let vm: PassportViewModel
    @Environment(LocationService.self) private var locationService

    func body(content: Content) -> some View {
        content
        .sheet(isPresented: $showPhotoPicker) {
            ContributePickerWrapper(
                onPick: { image, location in
                    pickedImage = image
                    pickedCoord = location
                    showPhotoPicker = false
                    // Let the picker finish dismissing before the composer
                    // presents, same handoff the map control uses.
                    Task {
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        showPostCompose = true
                    }
                },
                onCancel: { showPhotoPicker = false }
            )
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showPostCompose, onDismiss: {
            pickedImage = nil
            pickedCoord = nil
            Task {
                if let userId = appState.currentUser?.id.uuidString {
                    await vm.load(userId: userId, force: true)
                }
            }
        }) {
            if let image = pickedImage {
                // EXIF location first, live location as the fallback — a photo
                // from the library is usually not where the user is standing.
                let live = locationService.location?.coordinate
                CommunityPostSheet(
                    image: image,
                    latitude: pickedCoord?.latitude ?? live?.latitude ?? 0,
                    longitude: pickedCoord?.longitude ?? live?.longitude ?? 0
                )
                .environment(appState)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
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

private struct CommunityPostPage: View {
    let post: CommunityPost
    var onDeleteRequest: () -> Void
    @Environment(AppState.self) private var appState
    @State private var isLiked = false
    @State private var likeCount = 0
    @State private var isTogglingLike = false
    @State private var isEditing = false
    @State private var editCaption = ""
    @State private var editPlaceName = ""
    @State private var editLinkUrl = ""
    @State private var isSaving = false

    private var vm: PassportViewModel { appState.passportVM }
    // Compare UUIDs, not strings: Postgres renders uuid lowercase, UUID.uuidString
    // is uppercase, so string equality is never true.
    private var isOwner: Bool { appState.currentUser?.id == UUID(uuidString: post.userId) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header — place name, like an IG post's location line.
            if let place = post.placeName, !place.isEmpty {
                Text(place)
                    .font(.appFootnoteBold)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
            }

            let encodedUrl: URL? = URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
            CachedAsyncImage(url: encodedUrl, contentMode: .fill)
                .frame(maxWidth: .infinity)
                .frame(height: 280)
                .clipped()
                .background(Color(uiColor: .secondarySystemBackground))
                .padding(.horizontal, 12)

            if isEditing {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Place name", text: $editPlaceName)
                        .font(.appFootnoteBold)
                        .textFieldStyle(.roundedBorder)
                    TextField("Caption", text: $editCaption, axis: .vertical)
                        .font(.appBody)
                        .lineLimit(2...6)
                        .textFieldStyle(.roundedBorder)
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
                // Like row, then caption/link below — IG's action-row-then-caption order.
                HStack(spacing: 14) {
                    Button {
                        guard !isTogglingLike, let userId = appState.currentUser?.id.uuidString else { return }
                        isTogglingLike = true
                        Task {
                            if let newLiked = try? await CommunityPostService.shared.toggleLike(postId: post.id, userId: userId) {
                                isLiked = newLiked
                                likeCount = max(0, likeCount + (newLiked ? 1 : -1))
                            }
                            isTogglingLike = false
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isLiked ? "heart.fill" : "heart")
                                .foregroundStyle(isLiked ? .red : .secondary)
                            if likeCount > 0 {
                                Text("\(likeCount)")
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(isTogglingLike)
                    Spacer()
                    if isOwner {
                        Menu {
                            Button {
                                editCaption = post.caption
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
                                .font(.appHeadline.bold())
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)

                VStack(alignment: .leading, spacing: 4) {
                    if !post.caption.isEmpty {
                        Text(post.caption)
                            .font(.appBody)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let linkStr = post.linkUrl, !linkStr.isEmpty, let url = URL(string: linkStr) {
                        Link(destination: url) {
                            Text(linkStr)
                                .font(.appCaption)
                                .foregroundStyle(AppColors.accent)
                                .underline()
                                .lineLimit(1)
                        }
                    }
                    if let date = post.createdAt {
                        Text(date.formatted(date: .abbreviated, time: .omitted))
                            .font(.appCaption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .task {
            likeCount = post.likeCount
            guard let userId = appState.currentUser?.id.uuidString else { return }
            async let liked = CommunityPostService.shared.hasUserLiked(postId: post.id, userId: userId)
            async let count = CommunityPostService.shared.fetchLikeCount(postId: post.id)
            isLiked = (try? await liked) ?? false
            if let fresh = try? await count { likeCount = fresh }
        }
    }
}

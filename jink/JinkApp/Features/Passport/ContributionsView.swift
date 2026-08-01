import SwiftUI
import Auth
import CoreLocation

struct ContributionsSection: View {
    @Environment(AppState.self) private var appState
    private var vm: PassportViewModel { appState.passportVM }

    @State private var feedStartIndex: Int? = nil
    @State private var contributionToDelete: CommunityPost? = nil
    @State private var selectedLore: LoreContributionService.MyContribution? = nil
    @State private var loreToDelete: LoreContributionService.MyContribution? = nil
    // Photo-first contribute flow — identical to the map's "+" control:
    // pick a photo, then compose the community post.
    @State private var showPhotoPicker = false
    @State private var showPostCompose = false
    @State private var pickedImage: UIImage? = nil
    @State private var pickedCoord: CLLocationCoordinate2D? = nil

    private var totalCount: Int { vm.contributions.count + vm.loreContributions.count }

    private let photoColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    // Split into stored sub-views: the whole screen in one `body` expression
    // exceeded the type-checker's budget.
    var body: some View {
        core
            .modifier(FeedPresentation(vm: vm, feedStartIndex: $feedStartIndex, appState: appState))
            .modifier(ComposeFlow(
                showPhotoPicker: $showPhotoPicker,
                showPostCompose: $showPostCompose,
                pickedImage: $pickedImage,
                pickedCoord: $pickedCoord,
                appState: appState,
                vm: vm
            ))
            .modifier(DeleteDialogs(
                selectedLore: $selectedLore,
                contributionToDelete: $contributionToDelete,
                loreToDelete: $loreToDelete,
                vm: vm
            ))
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
                        // Lore submissions (map contributions)
                        if !vm.loreContributions.isEmpty {
                            VStack(spacing: 10) {
                                ForEach(vm.loreContributions) { item in
                                    Button { selectedLore = item } label: {
                                        LoreContributionRow(item: item)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button(role: .destructive) {
                                            loreToDelete = item
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                        }

                        // Photo contributions — Instagram-style square grid
                        if !vm.contributions.isEmpty {
                            LazyVGrid(columns: photoColumns, spacing: 10) {
                                ForEach(Array(vm.contributions.enumerated()), id: \.element.id) { index, post in
                                    Button { feedStartIndex = index } label: {
                                        ContributionCard(post: post)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button(role: .destructive) {
                                            contributionToDelete = post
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

private struct FeedPresentation: ViewModifier {
    let vm: PassportViewModel
    @Binding var feedStartIndex: Int?
    let appState: AppState

    func body(content: Content) -> some View {
        content.fullScreenCover(item: Binding(
            get: { feedStartIndex.map { FeedIndex(value: $0) } },
            set: { feedStartIndex = $0?.value }
        )) { start in
            CommunityPostFeed(posts: vm.contributions, startIndex: start.value, onDismiss: { feedStartIndex = nil })
                .environment(appState)
        }
    }
}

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
    @Binding var selectedLore: LoreContributionService.MyContribution?
    @Binding var contributionToDelete: CommunityPost?
    @Binding var loreToDelete: LoreContributionService.MyContribution?
    let vm: PassportViewModel

    func body(content: Content) -> some View {
        content
        .sheet(item: $selectedLore) { item in
            LoreContributionEditSheet(item: item)
        }
        .confirmationDialog(
            "Delete this contribution?",
            isPresented: Binding(
                get: { contributionToDelete != nil },
                set: { if !$0 { contributionToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let p = contributionToDelete {
                    Task { await vm.deleteContribution(id: p.id) }
                }
                contributionToDelete = nil
            }
            Button("Cancel", role: .cancel) { contributionToDelete = nil }
        }
        .confirmationDialog(
            "Delete this lore entry?",
            isPresented: Binding(
                get: { loreToDelete != nil },
                set: { if !$0 { loreToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let item = loreToDelete {
                    Task { await vm.deleteLoreContribution(item) }
                }
                loreToDelete = nil
            }
            Button("Cancel", role: .cancel) { loreToDelete = nil }
        } message: {
            Text(loreToDelete?.isPublished == true
                 ? "This is live on the map and will be removed for everyone."
                 : "This removes your submission.")
        }
    }
}

// MARK: - Lore contribution row

private struct LoreContributionRow: View {
    let item: LoreContributionService.MyContribution

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(item.isPublished ? "LIVE" : "PENDING")
                    .font(.appCaption2Bold)
                    .foregroundStyle(item.isPublished ? AppColors.accent : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        (item.isPublished ? AppColors.accent : Color.secondary).opacity(0.12),
                        in: Capsule()
                    )
                if let cat = item.category, !cat.isEmpty {
                    Text(cat.uppercased())
                        .font(.appCaption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }
            Text(item.formattedNarrative)
                .font(.appBody)
                .foregroundStyle(.primary)
                .lineLimit(3)
            if let date = item.createdAt {
                Text(date.formatted(date: .abbreviated, time: .omitted))
                    .font(.appCaption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.paper.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1)
        )
    }
}

// MARK: - Lore contribution edit sheet

private struct LoreContributionEditSheet: View {
    let item: LoreContributionService.MyContribution
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    private var vm: PassportViewModel { appState.passportVM }

    @State private var narrative = ""
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if item.isPublished {
                        Text("Live on the map — edits update it for everyone.")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Pending review — edits update your submission.")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }
                    TextEditor(text: $narrative)
                        .font(.appBody)
                        .frame(minHeight: 260)
                        .padding(8)
                        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
                }
                .padding()
            }
            .navigationTitle("Edit lore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Save") {
                        isSaving = true
                        let text = narrative.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            await vm.updateLoreContribution(item, narrative: text)
                            isSaving = false
                            dismiss()
                        }
                    }
                    .disabled(isSaving || narrative.trimmingCharacters(in: .whitespacesAndNewlines).count < 120)
                }
            }
        }
        .onAppear { narrative = item.formattedNarrative }
    }
}

// MARK: - Instagram-style vertical feed over the user's contributions

private struct FeedIndex: Identifiable { let value: Int; var id: Int { value } }

struct CommunityPostFeed: View {
    let posts: [CommunityPost]
    let startIndex: Int
    let onDismiss: () -> Void

    @Environment(AppState.self) private var appState
    @State private var postToDelete: CommunityPost? = nil
    @State private var dragX: CGFloat = 0
    private var vm: PassportViewModel { appState.passportVM }

    /// This screen is a fullScreenCover, so UIKit's interactive pop gesture never
    /// fires. A narrow leading-edge strip carries the drag instead, which keeps
    /// the vertical ScrollView's gestures untouched.
    private var edgeSwipe: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .onChanged { value in
                dragX = max(0, value.translation.width)
            }
            .onEnded { value in
                let travelled = max(0, value.translation.width)
                let flick = value.predictedEndTranslation.width
                if travelled > 90 || flick > 220 {
                    withAnimation(.easeOut(duration: 0.2)) { dragX = UIScreen.main.bounds.width }
                    onDismiss()
                } else {
                    withAnimation(.interactiveSpring(response: 0.3, dampingFraction: 0.85)) { dragX = 0 }
                }
            }
    }

    var body: some View {
        content
            .offset(x: dragX)
            .overlay(alignment: .leading) {
                Color.clear
                    .frame(width: 28)
                    .contentShape(Rectangle())
                    .gesture(edgeSwipe)
                    .ignoresSafeArea()
            }
    }

    private var content: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: "Contributions",
                    count: posts.count,
                    backAction: onDismiss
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
            "Delete this contribution?",
            isPresented: Binding(
                get: { postToDelete != nil },
                set: { if !$0 { postToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let p = postToDelete {
                    Task {
                        await vm.deleteContribution(id: p.id)
                        onDismiss()
                    }
                }
                postToDelete = nil
            }
            Button("Cancel", role: .cancel) { postToDelete = nil }
        }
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
                                await vm.updateContribution(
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

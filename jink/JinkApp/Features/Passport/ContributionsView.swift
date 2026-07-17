import SwiftUI
import Auth

struct ContributionsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    private var vm: PassportViewModel { appState.passportVM }

    @State private var selectedContribution: CommunityPost? = nil
    @State private var contributionToDelete: CommunityPost? = nil
    @State private var selectedLore: LoreContributionService.MyContribution? = nil
    @State private var loreToDelete: LoreContributionService.MyContribution? = nil

    private var totalCount: Int { vm.contributions.count + vm.loreContributions.count }

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "Contributions",
                count: totalCount,
                backAction: { dismiss() }
            )

            if totalCount == 0 {
                VStack(spacing: 12) {
                    Image(systemName: "camera.badge.plus")
                        .font(.appLargeTitle)
                        .foregroundStyle(.secondary)
                    Text("No contributions yet.")
                        .font(.appBody)
                        .foregroundStyle(.secondary)
                    Text("Scan a building and submit photos or data, or add lore to the map to contribute.")
                        .font(.appCaption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !vm.loreContributions.isEmpty {
                        Section("Lore on the map") {
                            ForEach(vm.loreContributions) { item in
                                Button { selectedLore = item } label: {
                                    LoreContributionRow(item: item)
                                }
                                .buttonStyle(.plain)
                                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        loreToDelete = item
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }

                    if !vm.contributions.isEmpty {
                        Section("Photos") {
                            ForEach(vm.contributions) { post in
                                Button { selectedContribution = post } label: {
                                    ContributionCard(post: post)
                                }
                                .buttonStyle(.plain)
                                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        contributionToDelete = post
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .sheet(item: $selectedContribution) { post in
            ContributionDetailSheet(post: post)
        }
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
        .terminalHeaderScreenChrome()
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
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 14))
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

// MARK: - Contribution Detail Sheet

private struct ContributionDetailSheet: View {
    let post: CommunityPost
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var imageExpanded = false
    @State private var isLiked = false
    @State private var likeCount = 0
    @State private var isTogglingLike = false
    @State private var isEditing = false
    @State private var editCaption = ""
    @State private var editPlaceName = ""
    @State private var isSaving = false

    private var vm: PassportViewModel { appState.passportVM }
    // Compare UUIDs, not strings: Postgres renders uuid lowercase, UUID.uuidString
    // is uppercase, so string equality is never true.
    private var isOwner: Bool { appState.currentUser?.id == UUID(uuidString: post.userId) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    let encodedUrl: URL? = URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
                    CachedAsyncImage(url: encodedUrl, contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .frame(height: 260)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal)
                        .onTapGesture { imageExpanded = true }
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.appCaption)
                                .foregroundStyle(.white)
                                .padding(6)
                                .background(.black.opacity(0.5), in: Circle())
                                .padding(.trailing, 24)
                                .padding(.bottom, 8)
                                .allowsHitTesting(false)
                        }

                    if isEditing {
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("Place name", text: $editPlaceName)
                                .font(.appFootnoteBold)
                                .textFieldStyle(.roundedBorder)
                            TextField("Caption", text: $editCaption, axis: .vertical)
                                .font(.appBody)
                                .lineLimit(2...6)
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
                                            placeName: editPlaceName.trimmingCharacters(in: .whitespacesAndNewlines)
                                        )
                                        isSaving = false
                                        isEditing = false
                                        dismiss()
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(isSaving)
                            }
                        }
                        .padding(.horizontal)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            if let place = post.placeName, !place.isEmpty {
                                Text(place)
                                    .font(.appFootnoteBold)
                                    .foregroundStyle(AppColors.accent)
                            }
                            Text(post.caption.isEmpty ? "Untitled contribution" : post.caption)
                                .font(.appTitle5)
                            if let date = post.createdAt {
                                Text(date.formatted(date: .long, time: .omitted))
                                    .font(.appCaption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal)
                    }

                    // Like button
                    HStack(spacing: 10) {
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
                                Text(likeCount > 0 ? "\(likeCount)" : "Like")
                                    .font(.appSubheadlineSemi)
                                    .foregroundStyle(isLiked ? .red : .secondary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color(.systemGray6), in: Capsule())
                        }
                        .disabled(isTogglingLike)
                        Spacer()
                    }
                    .padding(.horizontal)
                }
                .padding(.vertical)
            }
            .navigationTitle("Contribution")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isOwner && !isEditing {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("Edit") {
                            editCaption = post.caption
                            editPlaceName = post.placeName ?? ""
                            isEditing = true
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $imageExpanded) {
            let encodedUrl: URL? = URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
            FullScreenCachedImageViewer(url: encodedUrl, onDismiss: { imageExpanded = false })
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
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

private struct FullScreenCachedImageViewer: View {
    let url: URL?
    let onDismiss: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            CachedAsyncImage(url: url, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(20)
            }
        }
    }
}

import SwiftUI
import Auth

struct ContributionsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    private var vm: PassportViewModel { appState.passportVM }

    @State private var selectedContribution: CommunityPost? = nil
    @State private var contributionToDelete: CommunityPost? = nil

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "CONTRIBUTIONS",
                status: "\(vm.contributions.count) SUBMITTED",
                backAction: { dismiss() }
            )

            if vm.contributions.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "camera.badge.plus")
                        .font(.appLargeTitle)
                        .foregroundStyle(.secondary)
                    Text("No contributions yet.")
                        .font(.appBody)
                        .foregroundStyle(.secondary)
                    Text("Scan a building and submit photos or data to contribute.")
                        .font(.appCaption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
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
                .listStyle(.plain)
            }
        }
        .sheet(item: $selectedContribution) { post in
            ContributionDetailSheet(post: post)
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
        .terminalHeaderScreenChrome()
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

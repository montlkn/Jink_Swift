import SwiftUI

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
        .terminalHeaderScreenChrome()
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
    }
}

// MARK: - Contribution Detail Sheet

private struct ContributionDetailSheet: View {
    let post: CommunityPost
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    let encodedUrl = URL(string: post.imageUrl) ?? URL(string: post.imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
                    CachedAsyncImage(url: encodedUrl, contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .frame(height: 260)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal)

                    VStack(alignment: .leading, spacing: 6) {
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
    }
}

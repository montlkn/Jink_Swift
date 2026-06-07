import SwiftUI
import Supabase
import Auth
import PostgREST

struct SavedConversationsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var conversations: [SavedConversation] = []
    @State private var isLoading = false

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "ARCHIVED_SESSIONS",
                status: "SYNCED",
                backAction: { dismiss() }
            )

            if isLoading && conversations.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if conversations.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "message")
                        .font(.appLargeTitle)
                        .foregroundStyle(.secondary)
                    Text("No saved conversations yet.")
                        .font(.appBody)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(grouped, id: \.neighborhood) { group in
                            Section {
                                ForEach(group.conversations) { convo in
                                    NavigationLink {
                                        SavedConversationDetailView(conversation: convo)
                                    } label: {
                                        FragmentCard(conversation: convo)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button(role: .destructive) {
                                            delete(convo)
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                }
                            } header: {
                                Text("YOUR \(group.neighborhood.uppercased()) FRAGMENTS")
                                    .font(.appCaptionBold)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 16)
                                    .padding(.bottom, 2)
                            }
                        }
                        Color.clear.frame(height: 24)
                    }
                    .padding(.horizontal, 20)
                }
                .refreshable {
                    await loadConversations()
                }
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .task {
            await loadConversations()
        }
    }

    // MARK: - Grouping

    private var grouped: [(neighborhood: String, conversations: [SavedConversation])] {
        let bucketed = Dictionary(grouping: conversations) { convo -> String in
            if let n = convo.neighborhood, !n.trimmingCharacters(in: .whitespaces).isEmpty {
                return n
            }
            return "Other"
        }
        return bucketed
            .map { (neighborhood: $0.key, conversations: $0.value) }
            .sorted { lhs, rhs in
                let lMax = lhs.conversations.map(\.createdAt).max() ?? .distantPast
                let rMax = rhs.conversations.map(\.createdAt).max() ?? .distantPast
                return lMax > rMax
            }
    }

    // MARK: - Data

    private func loadConversations() async {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        isLoading = true
        do {
            let data: [SavedConversation] = try await SupabaseService.shared.client
                .from("saved_conversations")
                .select()
                .eq("user_id", value: userId)
                .order("created_at", ascending: false)
                .execute()
                .value
            conversations = data
        } catch {
            print("Failed to load conversations:", error)
        }
        isLoading = false
    }

    private func delete(_ convo: SavedConversation) {
        conversations.removeAll { $0.id == convo.id }
        Task {
            _ = try? await SupabaseService.shared.client
                .from("saved_conversations")
                .delete()
                .eq("id", value: convo.id)
                .execute()
            // Phase 4.2 — drop the dog-ear from the map without relaunch.
            await MainActor.run { appState.passportRefreshTrigger += 1 }
        }
    }
}

// MARK: - Fragment Card

private struct FragmentCard: View {
    let conversation: SavedConversation

    private var quote: String {
        if let q = conversation.pullQuote,
           !q.trimmingCharacters(in: .whitespaces).isEmpty {
            return q
        }
        let lastAssistant = conversation.messages
            .reversed()
            .first(where: { $0["role"] == "assistant" })?["content"] ?? ""
        return PullQuoteService.heuristic(from: lastAssistant) ?? "—"
    }

    private var metaLine: String {
        let date = conversation.createdAt.formatted(.dateTime.month(.abbreviated).day())
        if let n = conversation.neighborhood,
           !n.trimmingCharacters(in: .whitespaces).isEmpty {
            return "\(n) · \(date)"
        }
        return date
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "quote.opening")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppColors.accent)
                    .padding(.top, 4)
                Text(quote)
                    .font(.appBody.italic())
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.contextTitle.uppercased())
                    .font(.appCaptionBold)
                    .foregroundStyle(AppColors.accent)
                    .lineLimit(1)
                Text(metaLine)
                    .font(.appMonospacedCaption(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }
}

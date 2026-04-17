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
                List {
                    ForEach(conversations) { convo in
                        NavigationLink(destination: SavedConversationDetailView(conversation: convo)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(convo.contextTitle)
                                    .font(.appHeadlineSM)
                                Text(convo.contextSubtitle)
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                                Text(convo.createdAt, style: .date)
                                    .font(.appMonospacedCaption(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 8)
                        }
                    }
                    .onDelete(perform: delete)
                }
                .listStyle(.plain)
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .task {
            await loadConversations()
        }
    } 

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

    private func delete(at offsets: IndexSet) {
        let toDelete = offsets.map { conversations[$0] }
        conversations.remove(atOffsets: offsets)
        Task {
            for convo in toDelete {
                _ = try? await SupabaseService.shared.client
                    .from("saved_conversations")
                    .delete()
                    .eq("id", value: convo.id)
                    .execute()
            }
        }
    }
}

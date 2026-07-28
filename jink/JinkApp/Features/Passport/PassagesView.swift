import SwiftUI
import Supabase
import Auth
import PostgREST

struct PassagesView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var count: Int = 0

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: "Passages",
                    count: count,
                    backAction: { dismiss() }
                )

                ConvosTabView(count: $count)
                    .environment(appState)
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
    }
}

// MARK: - Convos Tab

private struct ConvosTabView: View {
    @Binding var count: Int
    @Environment(AppState.self) private var appState
    @State private var conversations: [SavedConversation] = []
    @State private var isLoading = false
    @State private var query = ""

    var body: some View {
        Group {
            if isLoading && conversations.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if conversations.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10, pinnedViews: []) {
                        if conversations.count > 5 {
                            PassageSearchField(text: $query)
                                .padding(.bottom, 4)
                        }

                        if filtered.isEmpty {
                            Text("No passage matches “\(query)”.")
                                .font(.appBody)
                                .foregroundStyle(AppColors.ink.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 60)
                        }

                        ForEach(grouped, id: \.neighborhood) { group in
                            Section {
                                ForEach(group.conversations) { convo in
                                    NavigationLink {
                                        SavedConversationDetailView(conversation: convo)
                                    } label: {
                                        PassageCard(conversation: convo)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button(role: .destructive) { delete(convo) } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                }
                            } header: {
                                DossierSectionLabel(text: group.neighborhood.uppercased())
                                    .padding(.top, 18)
                                    .padding(.bottom, 6)
                            }
                        }
                        Color.clear.frame(height: 40)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                }
                .refreshable { await loadConversations() }
            }
        }
        .task { await loadConversations() }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "quote.opening")
                .font(.appLargeTitle)
                .foregroundStyle(AppColors.ink.tertiary)
            Text("Nothing kept here yet.")
                .font(.appBody)
                .foregroundStyle(AppColors.ink.secondary)
            Text("Ask Kit about a building, then keep the answer. It lands here, filed by neighborhood.")
                .font(.appCaption)
                .foregroundStyle(AppColors.ink.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // Search across subject, question and answer so a passage is findable by
    // whatever the user remembers about it.
    private var filtered: [SavedConversation] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return conversations }
        return conversations.filter { convo in
            if convo.contextTitle.lowercased().contains(q) { return true }
            if convo.neighborhood?.lowercased().contains(q) == true { return true }
            return convo.messages.contains { ($0["content"] ?? "").lowercased().contains(q) }
        }
    }

    private var grouped: [(neighborhood: String, conversations: [SavedConversation])] {
        let bucketed = Dictionary(grouping: filtered) { convo -> String in
            if let n = convo.neighborhood, !n.trimmingCharacters(in: .whitespaces).isEmpty {
                return n
            }
            return "Other"
        }
        return bucketed
            .map { (neighborhood: $0.key, conversations: $0.value) }
            .sorted {
                let lMax = $0.conversations.map(\.createdAt).max() ?? .distantPast
                let rMax = $1.conversations.map(\.createdAt).max() ?? .distantPast
                return lMax > rMax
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
            count = data.count
        } catch {
            print("Failed to load conversations:", error)
        }
        isLoading = false
    }

    private func delete(_ convo: SavedConversation) {
        conversations.removeAll { $0.id == convo.id }
        count = conversations.count
        Task {
            _ = try? await SupabaseService.shared.client
                .from("saved_conversations")
                .delete()
                .eq("id", value: convo.id)
                .execute()
            await MainActor.run { appState.passportRefreshTrigger += 1 }
        }
    }
}

// MARK: - Search field

private struct PassageSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.appCaption)
                .foregroundStyle(AppColors.ink.tertiary)
            TextField("Search passages", text: $text)
                .font(.appSubheadline)
                .foregroundStyle(AppColors.ink.primary)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.appCaption)
                        .foregroundStyle(AppColors.ink.tertiary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(AppColors.paper.inset, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1)
        )
    }
}

// MARK: - Passage Card

private struct PassageCard: View {
    let conversation: SavedConversation

    // The subject is the anchor: what the passage is about. The old card buried
    // it under the quote, so the list read as anonymous italics.
    private var subject: String {
        let t = conversation.contextTitle.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "Untitled" : t
    }

    // The question the user actually asked — the thing that makes a saved
    // passage findable later.
    private var question: String? {
        let q = conversation.messages
            .first(where: { $0["role"] == "user" })?["content"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let q, !q.isEmpty else { return nil }
        return q
    }

    private var quote: String {
        if let q = conversation.pullQuote, !q.trimmingCharacters(in: .whitespaces).isEmpty {
            return q
        }
        let lastAssistant = conversation.messages
            .reversed()
            .first(where: { $0["role"] == "assistant" })?["content"] ?? ""
        return PullQuoteService.heuristic(from: lastAssistant) ?? "—"
    }

    private var exchanges: Int {
        conversation.messages.filter { $0["role"] == "user" }.count
    }

    private var dateStr: String {
        conversation.createdAt.formatted(.dateTime.month(.abbreviated).day().year())
    }

    private var kindIcon: String {
        switch conversation.contextType {
        case "lore": return "book.closed"
        case "pin": return "mappin"
        case "aesthetic_profile": return "person.crop.circle"
        default: return "building.2"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Subject line
            HStack(spacing: 8) {
                Image(systemName: kindIcon)
                    .font(.appCaption2)
                    .foregroundStyle(AppColors.accent)
                Text(subject)
                    .font(.appFootnoteBold)
                    .foregroundStyle(AppColors.ink.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.appCaption2)
                    .foregroundStyle(AppColors.ink.tertiary)
            }

            // The question asked
            if let question {
                Text(question)
                    .font(.appSubheadlineSemi)
                    .foregroundStyle(AppColors.ink.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Kit's answer, pulled to one line
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "quote.opening")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppColors.accent)
                    .padding(.top, 3)
                Text(quote)
                    .font(.appCaption)
                    .foregroundStyle(AppColors.ink.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)

            // Meta
            HStack(spacing: 6) {
                Text(dateStr.uppercased())
                Text("·")
                Text(exchanges == 1 ? "1 QUESTION" : "\(exchanges) QUESTIONS")
            }
            .font(.appMonospacedCaption(size: 10))
            .foregroundStyle(AppColors.ink.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dossierCard()
    }
}

import SwiftUI
import CoreLocation
import Supabase

// MARK: - Context

enum AskMoreContext {
    case building(name: String, address: String, year: String?, architect: String?,
                  style: String?, description: String?)
    case lore(title: String, summary: String, source: String?,
              coordinate: CLLocationCoordinate2D?)
    case loreEvent(title: String, summary: String, year: String?, address: String?)
    case raEvent(title: String, venue: String, date: String, lineup: String)
    case plaque(title: String, inscription: String?, subject: String?, year: String?)
    case mapPin(coordinate: CLLocationCoordinate2D, nearbyBuildings: [String], resolvedAddress: String?)

    var contextType: String {
        switch self {
        case .building: return "building"
        case .lore: return "lore"
        case .loreEvent: return "lore_event"
        case .raEvent: return "ra_event"
        case .plaque: return "plaque"
        case .mapPin: return "map_pin"
        }
    }

    var title: String {
        switch self {
        case .building(let name, _, _, _, _, _): return name
        case .lore(let title, _, _, _): return title
        case .loreEvent(let title, _, _, _): return title
        case .raEvent(let title, _, _, _): return title
        case .plaque(let title, _, _, _): return title
        case .mapPin(let coord, _, let resolvedAddress):
            if let addr = resolvedAddress { return addr }
            return String(format: "Pin at %.4f, %.4f", coord.latitude, coord.longitude)
        }
    }

    var subtitle: String {
        switch self {
        case .building(_, let address, _, _, _, _): return address.uppercased()
        case .lore(_, _, let source, _): return (source ?? "LOCATION LORE").uppercased()
        case .loreEvent(_, _, let year, let address):
            let parts = [year, address].compactMap { $0 }
            return parts.joined(separator: " · ").uppercased()
        case .raEvent(_, let venue, let date, _):
            return "\(venue) · \(date)".uppercased()
        case .plaque(_, _, let subject, let year):
            let parts = [subject, year].compactMap { $0 }
            return parts.isEmpty ? "NYC PLAQUE" : parts.joined(separator: " · ").uppercased()
        case .mapPin: return "DROPPED PIN"
        }
    }

    var systemContext: String {
        switch self {
        case .building(let name, let address, let year, let architect, let style, let desc):
            var parts = ["Building: \(name), \(address)."]
            if let y = year { parts.append("Built \(y).") }
            if let a = architect { parts.append("Architect: \(a).") }
            if let s = style { parts.append("Style: \(s).") }
            if let d = desc, !d.isEmpty {
                parts.append(String(d.prefix(300)))
            }
            return parts.joined(separator: " ")
        case .lore(let title, let summary, let source, _):
            let src = source.map { " Source: \($0)." } ?? ""
            return "Location lore: \(title). \(String(summary.prefix(300)))\(src)"
        case .loreEvent(let title, let summary, let year, let address):
            var parts = ["Historical event: \(title)."]
            if let y = year { parts.append(y) }
            if let a = address { parts.append(a) }
            parts.append(String(summary.prefix(300)))
            return parts.joined(separator: " ")
        case .raEvent(let title, let venue, let date, let lineup):
            return "Resident Advisor Event: \(title) at \(venue) on \(date). Lineup: \(lineup). The user is interested in nightlife, electronic music, and the venue's architecture/vibe."
        case .plaque(let title, let inscription, let subject, _):
            var s = "NYC plaque — \(title)."
            if let ins = inscription { s += " Inscription: \(String(ins.prefix(200)))." }
            if let sub = subject { s += " Subject: \(sub)." }
            return s
        case .mapPin(let coord, let nearby, let resolvedAddress):
            var s: String
            if let addr = resolvedAddress {
                s = "The user has dropped a pin at \(addr) (coordinates %.5f, %.5f). Answer questions about this specific location and anything within roughly 400 metres."
                s = String(format: "The user has dropped a pin at \(addr) (coordinates \(coord.latitude), \(coord.longitude)). Answer questions about this specific location and anything within roughly 400 metres.")
            } else {
                s = String(format: "The user has dropped a pin at coordinates %.5f, %.5f in New York City. Answer questions about this specific location and anything within roughly 400 metres of it.", coord.latitude, coord.longitude)
            }
            if !nearby.isEmpty {
                s += " Buildings in the immediate area: \(nearby.joined(separator: "; "))."
            }
            return s
        }
    }
}

// MARK: - Message model

private struct ChatMessage: Identifiable {
    let id = UUID()
    let role: Role
    var text: String
    var isComplete: Bool = false  // true once streaming finishes

    enum Role { case user, assistant }
}

// MARK: - Sheet

struct AskMoreSheet: View {
    let context: AskMoreContext
    @Environment(AppState.self) private var appState

    private static let maxTurns = 6  // 3 user + 3 assistant

    @State private var messages: [ChatMessage] = []  // only completed messages
    @State private var streamingText: String = ""     // live buffer, not in messages array
    @State private var input: String = ""
    @State private var isStreaming = false
    @State private var isReady = false  // defers heavy content until after sheet animation
    @FocusState private var inputFocused: Bool

    // Count assistant turns (each = one full exchange)
    private var assistantTurnCount: Int { messages.filter { $0.role == .assistant }.count }
    private var sessionComplete: Bool { assistantTurnCount >= Self.maxTurns / 2 }

    var body: some View {
        VStack(spacing: 0) {
            // Drag indicator
            Capsule()
                .fill(Color(.systemGray4))
                .frame(width: 36, height: 4)
                .padding(.top, 10)
                .padding(.bottom, 12)

            // Header
            VStack(alignment: .leading, spacing: 3) {
                Text(context.title)
                    .font(.appTitle2)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(context.subtitle)
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.bottom, 14)

            Divider()

            // Message thread
            ScrollView {
                VStack(spacing: 12) {
                    if messages.isEmpty && !isStreaming {
                        VStack(spacing: 8) {
                            Text("Ask anything about this \(contextNoun).")
                                .font(.appBody)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Text("History · Events · People · Architecture · Lore")
                                .font(.appMonospacedCaption(size: 11, weight: .bold))
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(.top, 40)
                        .padding(.horizontal, 32)
                    }
                    // Completed messages — stable, don't rebuild during streaming
                    ForEach(Array(messages.enumerated()), id: \.element.id) { idx, msg in
                        MessageBubble(
                            message: msg,
                            pairedQuestion: msg.role == .assistant && idx > 0 ? messages[idx - 1].text : nil,
                            contextType: context.contextType,
                            contextTitle: context.title,
                            userId: appState.currentUser?.id,
                            onSave: { saveConversation(upTo: idx) }
                        )
                    }
                    // Isolated streaming bubble — only this updates per chunk
                    if isStreaming {
                        StreamingBubble(text: streamingText)
                    }
                    Color.clear.frame(height: 8)
                }
                .padding(.vertical, 16)
            }
            .defaultScrollAnchor(.bottom)

            Divider()

            // Input area
            if sessionComplete {
                Text("That's all for this session.")
                    .font(.appFootnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                HStack(spacing: 10) {
                    TextField("Ask anything…", text: $input, axis: .vertical)
                        .font(.appBody)
                        .lineLimit(1...4)
                        .focused($inputFocused)
                        .disabled(isStreaming || !isReady)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 13))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13)
                                .stroke(Color(.systemGray5), lineWidth: 1)
                        )

                    Button(action: send) {
                        Group {
                            if isStreaming {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.8)
                            } else {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(
                            isStreaming || input.trimmingCharacters(in: .whitespaces).isEmpty
                                ? Color(.systemGray4)
                                : AppColors.accent,
                            in: Circle()
                        )
                    }
                    .disabled(isStreaming || input.trimmingCharacters(in: .whitespaces).isEmpty)
                    .animation(.easeInOut(duration: 0.15), value: isStreaming)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden) // we draw our own
        .task {
            // Wait for sheet animation (~0.35s) before becoming fully interactive
            try? await Task.sleep(nanoseconds: 350_000_000)
            isReady = true
        }
    }

    // MARK: - Helpers

    private var contextNoun: String {
        switch context {
        case .building: return "building"
        case .lore: return "location"
        case .loreEvent: return "event"
        case .raEvent: return "event"
        case .plaque: return "plaque"
        case .mapPin: return "location"
        }
    }

    private func send() {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !isStreaming, !sessionComplete else { return }

        input = ""
        inputFocused = false
        let userMsg = ChatMessage(role: .user, text: trimmed)
        messages.append(userMsg)
        streamingText = ""
        isStreaming = true

        // Build history from completed messages only
        let history = messages.map { ["role": $0.role == .user ? "user" : "assistant", "content": $0.text] }
        let ctx = context.systemContext

        Task {
            var ctx = context.systemContext
            if case .building(let name, _, _, _, _, _) = context {
                if let rag = await GrokService.fetchRAGContext(for: name) {
                    ctx += "\nArchival Landmark Context:\n\(rag)"
                }
            }
            
            await GrokService.streamResponse(
                messages: history,
                contextMessage: ctx,
                onChunk: { chunk in
                    streamingText += chunk
                },
                onComplete: {
                    // Promote streamed text into completed messages array
                    var completed = ChatMessage(role: .assistant, text: streamingText)
                    completed.isComplete = true
                    messages.append(completed)
                    streamingText = ""
                    isStreaming = false
                },
                onError: { errorMsg in
                    var errMsg = ChatMessage(role: .assistant, text: errorMsg)
                    errMsg.isComplete = true
                    messages.append(errMsg)
                    streamingText = ""
                    isStreaming = false
                }
            )
        }
    }

    private func scrollToBottom() {
        // .defaultScrollAnchor(.bottom) handles auto-scroll
    }

    private func saveConversation(upTo index: Int) {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        let segment = Array(messages.prefix(index + 1))
        let msgs = segment.map { ["role": $0.role == .user ? "user" : "assistant", "content": $0.text] }

        let row = SavedConversationRow(
            user_id: userId,
            context_title: context.title,
            context_subtitle: context.subtitle,
            context_type: context.contextType,
            messages: msgs
        )

        Task {
            try? await SupabaseService.shared.client
                .from("saved_conversations")
                .insert(row)
                .execute()
        }
    }
}

private struct SavedConversationRow: Encodable {
    let user_id: String
    let context_title: String
    let context_subtitle: String
    let context_type: String
    let messages: [[String: String]]
}

// MARK: - Streaming Bubble (live, plain text only)

private struct StreamingBubble: View {
    let text: String
    var body: some View {
        HStack(alignment: .top) {
            FormattedResponse(text: text.isEmpty ? "…" : text)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 13))
            Spacer(minLength: 48)
        }
        .padding(.horizontal, 20)
    }
}

// MARK: - Bubble

private struct MessageBubble: View {
    let message: ChatMessage
    var pairedQuestion: String?
    var contextType: String = ""
    var contextTitle: String = ""
    var userId: UUID?
    var onSave: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                if message.role == .user { Spacer(minLength: 48) }

                if message.role == .user {
                    Text(message.text.isEmpty ? "…" : message.text)
                        .font(.appBody)
                        .foregroundStyle(AppColors.accent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(AppColors.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                } else {
                    FormattedResponse(text: message.text)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 13))
                }

                if message.role == .assistant { Spacer(minLength: 48) }
            }

            if message.role == .assistant && message.isComplete {
                MessageActions(
                    text: message.text,
                    question: pairedQuestion ?? "",
                    contextType: contextType,
                    contextTitle: contextTitle,
                    userId: userId,
                    onSave: onSave
                )
                .padding(.leading, 6)
            }
        }
        .padding(.horizontal, 20)
    }
}

// MARK: - Message Actions

private struct MessageActions: View {
    let text: String
    let question: String
    let contextType: String
    let contextTitle: String
    let userId: UUID?
    let onSave: (() -> Void)?
    @State private var feedback: Feedback? = nil
    @State private var copied = false
    @State private var saved = false
    @State private var showShare = false

    enum Feedback { case up, down }

    private func strippedText(_ raw: String) -> String {
        var result = ""
        for line in raw.components(separatedBy: "\n") {
            var l = line
            if l.hasPrefix("## ") { l = String(l.dropFirst(3)) }
            else if l.hasPrefix("# ") { l = String(l.dropFirst(2)) }
            else if l.hasPrefix("- ") { l = String(l.dropFirst(2)) }
            // Strip **bold** markers
            var stripped = ""
            var remaining = l[l.startIndex...]
            while !remaining.isEmpty {
                if let s = remaining.range(of: "**"),
                   let e = remaining[s.upperBound...].range(of: "**") {
                    stripped += remaining[remaining.startIndex..<s.lowerBound]
                    stripped += remaining[s.upperBound..<e.lowerBound]
                    remaining = remaining[e.upperBound...]
                } else {
                    stripped += remaining
                    break
                }
            }
            result += stripped + "\n"
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct FeedbackRow: Encodable {
        let user_id: String?
        let context_type: String
        let context_title: String
        let question: String
        let answer: String
        let feedback: String
    }

    private func logFeedback(_ value: Feedback) {
        let row = FeedbackRow(
            user_id: userId?.uuidString,
            context_type: contextType,
            context_title: contextTitle,
            question: question,
            answer: String(text.prefix(2000)),
            feedback: value == .up ? "up" : "down"
        )
        Task {
            try? await SupabaseService.shared.client
                .from("ask_more_feedback")
                .insert(row)
                .execute()
        }
    }

    var body: some View {
        HStack(spacing: 16) {
            // Copy
            Button {
                UIPasteboard.general.string = strippedText(text)
                copied = true
                Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(copied ? AppColors.accent : Color.primary.opacity(0.3))
                    .animation(.easeInOut(duration: 0.2), value: copied)
            }

            // Share
            Button {
                showShare = true
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Color.primary.opacity(0.3))
            }
            .sheet(isPresented: $showShare) {
                ShareSheet(items: [strippedText(text)])
            }

            // Save Conversation
            Button {
                if !saved {
                    onSave?()
                    saved = true
                }
            } label: {
                Image(systemName: saved ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(saved ? AppColors.accent : Color.primary.opacity(0.3))
            }

            // Thumbs up
            Button {
                feedback = feedback == .up ? nil : .up
                if feedback == .up { logFeedback(.up) }
            } label: {
                Image(systemName: feedback == .up ? "hand.thumbsup.fill" : "hand.thumbsup")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(feedback == .up ? AppColors.accent : Color.primary.opacity(0.3))
            }

            // Thumbs down
            Button {
                feedback = feedback == .down ? nil : .down
                if feedback == .down { logFeedback(.down) }
            } label: {
                Image(systemName: feedback == .down ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(feedback == .down ? Color.red : Color.primary.opacity(0.3))
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Formatted Response

/// Parses lightweight markdown from Grok and renders it with SwiftUI native text.
/// Supports: ## headers, **bold**, - bullet lists, plain paragraphs.
private struct FormattedResponse: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                switch seg {
                case .header(let s):
                    Text(s.uppercased())
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .foregroundStyle(AppColors.accent)
                        .padding(.top, 4)
                case .bullet(let s):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("·")
                            .font(.appBody)
                            .foregroundStyle(AppColors.accent)
                        styledText(s)
                    }
                case .paragraph(let s):
                    styledText(s)
                }
            }
        }
    }

    private enum Segment { case header(String), bullet(String), paragraph(String) }

    private var segments: [Segment] {
        text.components(separatedBy: "\n").compactMap { line in
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.isEmpty { return nil }
            if l.hasPrefix("## ") || l.hasPrefix("# ") {
                return .header(l.drop(while: { $0 == "#" || $0 == " " }).description)
            }
            if l.hasPrefix("- ") || l.hasPrefix("• ") {
                let body = String(l.dropFirst(2))
                return .bullet(body)
            }
            return .paragraph(l)
        }
    }

    /// Renders inline **bold** markers natively.
    private func styledText(_ raw: String) -> Text {
        var result = Text("")
        var remaining = raw[raw.startIndex...]
        while !remaining.isEmpty {
            if let start = remaining.range(of: "**"),
               let end = remaining[start.upperBound...].range(of: "**") {
                let before = String(remaining[remaining.startIndex..<start.lowerBound])
                let bold = String(remaining[start.upperBound..<end.lowerBound])
                if !before.isEmpty { result = result + Text(before).font(.appBody).foregroundStyle(.primary.opacity(0.85)) }
                result = result + Text(bold).font(.appBodyBold).foregroundStyle(.primary)
                remaining = remaining[end.upperBound...]
            } else {
                result = result + Text(String(remaining)).font(.appBody).foregroundStyle(.primary.opacity(0.85))
                break
            }
        }
        return result
    }
}

// MARK: - "Ask More" trigger button (reusable)

struct AskMoreButton: View {
    let context: AskMoreContext
    @Environment(AppState.self) private var appState
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Label("Ask More", systemImage: "sparkles")
                .font(.appSubheadlineSemi)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .foregroundStyle(AppColors.accent)
                .background(AppColors.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
                .overlay(
                    RoundedRectangle(cornerRadius: 13)
                        .stroke(AppColors.accent.opacity(0.25), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $isPresented) {
            AskMoreSheet(context: context)
                .environment(appState)
        }
    }
}

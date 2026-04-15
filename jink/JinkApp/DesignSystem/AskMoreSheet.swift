import SwiftUI
import CoreLocation

// MARK: - Context

enum AskMoreContext {
    case building(name: String, address: String, year: String?, architect: String?,
                  style: String?, description: String?)
    case lore(title: String, summary: String, source: String?,
              coordinate: CLLocationCoordinate2D?)
    case loreEvent(title: String, summary: String, year: String?, address: String?)
    case plaque(title: String, inscription: String?, subject: String?, year: String?)
    case mapPin(coordinate: CLLocationCoordinate2D, nearbyInfo: String?)

    var title: String {
        switch self {
        case .building(let name, _, _, _, _, _): return name
        case .lore(let title, _, _, _): return title
        case .loreEvent(let title, _, _, _): return title
        case .plaque(let title, _, _, _): return title
        case .mapPin(let coord, _):
            return String(format: "%.4f, %.4f", coord.latitude, coord.longitude)
        }
    }

    var subtitle: String {
        switch self {
        case .building(_, let address, _, _, _, _): return address.uppercased()
        case .lore(_, _, let source, _): return (source ?? "LOCATION LORE").uppercased()
        case .loreEvent(_, _, let year, let address):
            let parts = [year, address].compactMap { $0 }
            return parts.joined(separator: " · ").uppercased()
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
        case .plaque(let title, let inscription, let subject, _):
            var s = "NYC plaque — \(title)."
            if let ins = inscription { s += " Inscription: \(String(ins.prefix(200)))." }
            if let sub = subject { s += " Subject: \(sub)." }
            return s
        case .mapPin(let coord, let nearby):
            var s = String(format: "The user has dropped a pin at coordinates %.5f, %.5f in New York City.", coord.latitude, coord.longitude)
            if let n = nearby { s += " \(n)" }
            return s
        }
    }
}

// MARK: - Message model

private struct ChatMessage: Identifiable {
    let id = UUID()
    let role: Role
    var text: String

    enum Role { case user, assistant }
}

// MARK: - Sheet

struct AskMoreSheet: View {
    let context: AskMoreContext

    private static let maxTurns = 6  // 3 user + 3 assistant

    @State private var messages: [ChatMessage] = []
    @State private var input: String = ""
    @State private var isStreaming = false
    @State private var scrollProxy: ScrollViewProxy?
    @FocusState private var inputFocused: Bool

    private var turnCount: Int { messages.count }
    private var sessionComplete: Bool { turnCount >= Self.maxTurns }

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
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(messages) { msg in
                            MessageBubble(message: msg)
                                .id(msg.id)
                        }
                        if messages.isEmpty {
                            Text("Ask anything about this \(contextNoun).")
                                .font(.appBody)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.top, 40)
                                .padding(.horizontal, 32)
                        }
                    }
                    .padding(.vertical, 16)
                }
                .onAppear { scrollProxy = proxy }
            }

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
                        .disabled(isStreaming)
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
    }

    // MARK: - Helpers

    private var contextNoun: String {
        switch context {
        case .building: return "building"
        case .lore: return "location"
        case .loreEvent: return "event"
        case .plaque: return "plaque"
        case .mapPin: return "location"
        }
    }

    private func send() {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !isStreaming, !sessionComplete else { return }

        input = ""
        inputFocused = false
        messages.append(ChatMessage(role: .user, text: trimmed))
        messages.append(ChatMessage(role: .assistant, text: ""))
        isStreaming = true

        scrollToBottom()

        let history = messages.dropLast().map { ["role": $0.role == .user ? "user" : "assistant", "content": $0.text] }
        let ctx = context.systemContext

        Task {
            await GrokService.streamResponse(
                messages: history,
                contextMessage: ctx,
                onChunk: { chunk in
                    if let idx = messages.indices.last {
                        messages[idx].text += chunk
                        scrollToBottom()
                    }
                },
                onComplete: {
                    isStreaming = false
                },
                onError: { errorMsg in
                    if let idx = messages.indices.last {
                        messages[idx].text = errorMsg
                    }
                    isStreaming = false
                }
            )
        }
    }

    private func scrollToBottom() {
        guard let last = messages.last else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            scrollProxy?.scrollTo(last.id, anchor: .bottom)
        }
    }
}

// MARK: - Bubble

private struct MessageBubble: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 60) }

            Text(message.text.isEmpty && message.role == .assistant ? "…" : message.text)
                .font(.appBody)
                .foregroundStyle(message.role == .user ? AppColors.accent : .primary.opacity(0.85))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    message.role == .user
                        ? AppColors.accent.opacity(0.12)
                        : Color(.systemGray6),
                    in: RoundedRectangle(cornerRadius: 13)
                )

            if message.role == .assistant { Spacer(minLength: 60) }
        }
        .padding(.horizontal, 20)
    }
}

// MARK: - "Ask More" trigger button (reusable)

struct AskMoreButton: View {
    let context: AskMoreContext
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
        }
    }
}

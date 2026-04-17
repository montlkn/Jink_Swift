import SwiftUI

struct SavedConversationDetailView: View {
    let conversation: SavedConversation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "ARCHIVED_SESSION",
                status: "FROZEN",
                backAction: { dismiss() }
            )

            // Header
            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.contextTitle)
                    .font(.appTitle2)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(conversation.contextSubtitle)
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(spacing: 12) {
                    ForEach(Array(conversation.messages.enumerated()), id: \.offset) { idx, msgMap in
                        let role = msgMap["role"] ?? "user"
                        let text = msgMap["content"] ?? ""
                        
                        HStack(alignment: .top) {
                            if role == "user" { Spacer(minLength: 48) }
                            
                            if role == "user" {
                                Text(text)
                                    .font(.appBody)
                                    .foregroundStyle(AppColors.accent)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background(AppColors.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                            } else {
                                StaticFormattedResponse(text: text)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 13))
                            }
                            
                            if role != "user" { Spacer(minLength: 48) }
                        }
                        .padding(.horizontal, 20)
                    }
                }
                .padding(.vertical, 16)
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
    }
}

// MARK: - Formatted Response

private struct StaticFormattedResponse: View {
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

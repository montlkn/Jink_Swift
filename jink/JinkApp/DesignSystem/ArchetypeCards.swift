import SwiftUI

// MARK: - Archetype Cards & Rows

struct ArchetypeCardView: View {
    let name: String
    let tagline: String
    let vibes: [String]
    let color: Color
    let score: Double
    let bio: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Circle().fill(.white).frame(width: 12, height: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.uppercased())
                        .font(.appLabel)
                        .kerning(1)
                        .foregroundStyle(.white)
                    Text(String(format: "%.0f%% affinity", score * 100))
                        .font(.appMonospacedCaption(size: 12))
                        .foregroundStyle(.white.opacity(0.8))
                }
                Spacer()
                Image(systemName: "chevron.right").font(.appCaption).foregroundStyle(.white.opacity(0.5))
            }

            Text(bio)
                .font(.appFootnote)
                .lineSpacing(4)
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(.white).frame(width: geo.size.width * score)
                }
                .frame(height: 4)
            }
            .frame(height: 4)
        }
        .padding(20)
        .background(color)
        .cornerRadius(16)
        .padding(.horizontal)
    }
}

struct ArchetypeRowView: View {
    let name: String
    let score: Double
    let color: Color

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Circle().fill(.white).frame(width: 8, height: 8)
                Text(name).font(.appSubheadline).foregroundStyle(.white)
                Spacer()
                Text(String(format: "%.0f%%", score * 100))
                    .font(.appCaptionBold).foregroundStyle(.white)
                Image(systemName: "chevron.right").font(.appCaption2).foregroundStyle(.white.opacity(0.5))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(.white).frame(width: geo.size.width * score)
                }
                .frame(height: 4)
            }
            .frame(height: 4)
        }
        .padding(12)
        .background(color)
        .cornerRadius(8)
    }
}

// MARK: - Layout Metrics

/// Shared layout tokens so archetype surfaces match the rest of the app
/// (PassportView / BuildingInfoView both settle on a 20pt gutter).
enum AppMetrics {
    /// Standard horizontal gutter for full-width content.
    static let hPad: CGFloat = 20
    /// Vertical padding inside a titled section block.
    static let sectionVPad: CGFloat = 18
    /// Gap between a section label and its content.
    static let labelGap: CGFloat = 12
    /// Gap between stacked rows inside a section.
    static let rowGap: CGFloat = 14
    /// Fixed gutter width for numbered/bulleted lists so titles and
    /// descriptions share one alignment edge.
    static let bulletGutter: CGFloat = 24
    /// Trailing breathing room at the bottom of a scroll view.
    static let scrollBottomInset: CGFloat = 48
}

// MARK: - Dash Sanitizing

extension String {
    /// Removes em dashes (and en dashes used as em dashes) from prose so
    /// copy reads with commas or periods instead. Applied at render time so
    /// LLM- and DB-sourced text is covered too.
    var withoutEmDashes: String {
        var s = self

        // Em dash (and horizontal bar) with any surrounding whitespace.
        s = s.replacingOccurrences(
            of: "\\s*[\u{2014}\u{2015}]\\s*",
            with: ", ",
            options: .regularExpression
        )

        // En dash used as an em dash: surrounded by whitespace, or sitting
        // between two letters. Numeric ranges (1920–1930) are left alone.
        s = s.replacingOccurrences(
            of: "\\s+\u{2013}\\s*|\\s*\u{2013}\\s+",
            with: ", ",
            options: .regularExpression
        )
        s = s.replacingOccurrences(
            of: "(?<=[\\p{L}])\u{2013}(?=[\\p{L}])",
            with: ", ",
            options: .regularExpression
        )

        // Tidy up doubled punctuation the substitution can create.
        s = s.replacingOccurrences(of: "\\s*,\\s*,", with: ",", options: .regularExpression)
        s = s.replacingOccurrences(of: ",\\s*([.,;:!?])", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "([.,;:!?])\\s*,\\s*", with: "$1 ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)

        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Collapsible Section

/// Custom collapsible section used by the archetype detail page and sheet.
/// No `DisclosureGroup` chrome: chevron affordance matches the passport's
/// existing collapsible rows.
struct CollapsibleSection<Content: View>: View {
    let label: String
    var trailing: String? = nil
    var alwaysPadContent: Bool = true
    @State private var isExpanded: Bool
    @ViewBuilder var content: () -> Content

    init(
        label: String,
        trailing: String? = nil,
        initiallyExpanded: Bool = false,
        alwaysPadContent: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.label = label
        self.trailing = trailing
        self.alwaysPadContent = alwaysPadContent
        self._isExpanded = State(initialValue: initiallyExpanded)
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Text(label)
                        .font(.appCaptionBold)
                        .kerning(2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let trailing {
                        Text(trailing)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    // Disclosure convention: collapsed points right, expanded
                    // rotates 90 degrees to point down.
                    Image(systemName: "chevron.right")
                        .font(.appCaption2)
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, AppMetrics.hPad)
                .padding(.vertical, AppMetrics.sectionVPad)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                content()
                    .padding(.horizontal, alwaysPadContent ? AppMetrics.hPad : 0)
                    .padding(.bottom, AppMetrics.sectionVPad)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

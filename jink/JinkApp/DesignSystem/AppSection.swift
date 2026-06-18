import SwiftUI

// MARK: - AppSection
//
// A symmetric labelled section container — eyebrow label + body, consistent
// screen-margin insets. Lifted from the bespoke `RawSection` that lived in
// ArchetypeDetailSheet so every surface stacks sections identically instead of
// hand-tuning `.top,20`/`.bottom,4` orphans.
//
// The Dossier (Phase B3) composes its sections on this.

struct AppSection<Content: View>: View {
    let label: String
    /// Optional right-aligned trailing string (a count, score, etc.).
    var trailing: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack {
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
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Inset.screenH)
        .padding(.vertical, Inset.screenV + 4)
    }
}

import SwiftUI

struct RAEventPin: View {
    let event: RAEvent

    /// Measuring face for `.appMicroSemi`. Semibold is synthesised on the
    /// regular cut, so measure on the bold cut to stay on the safe side.
    static var titleFont: UIFont { MapLabelFont.microSemi }

    /// Event pills always carry their name: an icon alone does not say what
    /// is on. They get a wider budget than the other pills, and a name that
    /// still does not fit breaks onto a second line rather than being dropped
    /// or truncated.
    static let maxLabelWidth: CGFloat = 150

    /// On-screen size of an event pill with this label (and an optional
    /// trailing count), nub included. Mirrors the layout in `body` and in
    /// `CulturalEventPin`, so the map's declutter pass reserves the real box.
    static func footprint(label: String, count: Int? = nil) -> CGSize {
        let text = MapPillLabel.wrappedSize(of: label, maxWidth: maxLabelWidth, font: titleFont)
        // `.appMonoCaption` is a fixed-size system face, so no scaling here.
        let countFont = UIFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        let countW = count.map { 5 + MapPillLabel.width(of: "\($0)", font: countFont) } ?? 0
        // glyph 12 + gap 5 + label + count + horizontal padding 16
        let w = 12 + 5 + text.width + countW + 16
        // label + vertical padding 8 + nub 5
        let h = max(text.height, 13) + 8 + 5
        return CGSize(width: w, height: h)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: CulturalEvent.Kind.music.icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppColors.ink.primary)
                // Never dropped and never truncated: a long name wraps to a
                // second line (map label rule, event exception).
                MapPillLabel(
                    text: shortMapLabel(event.title),
                    maxWidth: Self.maxLabelWidth,
                    font: .appMicroSemi,
                    measureFont: Self.titleFont,
                    wraps: true
                )
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(AppColors.paper.card, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppColors.ink.primary.opacity(0.85), lineWidth: 1.75))
            .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 1)

            Triangle()
                .fill(AppColors.paper.card)
                .frame(width: 7, height: 5)
        }
    }
}

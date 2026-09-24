import SwiftUI

struct RAEventPin: View {
    let event: RAEvent

    /// Measuring face for `.appMicroSemi`. Semibold is synthesised on the
    /// regular cut, so measure on the bold cut to stay on the safe side.
    static let titleFont = UIFont(name: "AtkinsonHyperlegible-Bold", size: 10) ?? .boldSystemFont(ofSize: 10)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: CulturalEvent.Kind.music.icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppColors.ink.primary)
                // One line, not two. A two-line pin is a card, and a map full
                // of cards has nowhere left to look.
                // Dropped, never truncated, when it cannot fit (map label rule).
                MapPillLabel(
                    text: shortMapLabel(event.title),
                    font: .appMicroSemi,
                    measureFont: Self.titleFont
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

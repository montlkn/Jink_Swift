import SwiftUI

struct RAEventPin: View {
    let event: RAEvent

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: CulturalEvent.Kind.music.icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppColors.ink.primary)
                // One line, not two. A two-line pin is a card, and a map full
                // of cards has nowhere left to look.
                Text(event.title)
                    .font(.appMicroSemi)
                    .foregroundStyle(AppColors.ink.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: 104, alignment: .leading)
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

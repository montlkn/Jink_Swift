import SwiftUI

// MARK: - StoryMark
//
// The one story pin. Every story layer (lore, wiki, Atlas Obscura, plaques,
// stacks) draws this: a square of paper with an ink edge and hard corners,
// so the map reads as one set of stories, not six pin systems. The orange
// square in the middle is the story; a thumbnail replaces it when there is
// one. Kind lives in the sheet, not in the pin's colour.

struct StoryMark: View {
    var size: CGFloat = 30
    var thumbnailURL: URL? = nil
    /// Forgotten-city entries (demolished, renamed): dashed edge.
    var isGhost: Bool = false
    /// Plaques: an ink square instead of the orange one.
    var isPlaque: Bool = false
    var pointer: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Rectangle()
                    .fill(AppColors.paper.card)
                    .frame(width: size, height: size)
                    .overlay(
                        Rectangle().stroke(
                            AppColors.ink.primary,
                            style: StrokeStyle(lineWidth: 1.5, dash: isGhost ? [3, 2] : [])
                        )
                    )
                    .shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 1)

                if let thumbnailURL {
                    CachedAsyncImage(url: thumbnailURL, contentMode: .fill)
                        .frame(width: size - 5, height: size - 5)
                        .clipShape(Rectangle())
                        .opacity(isGhost ? 0.7 : 1)
                } else if isPlaque {
                    Rectangle()
                        .stroke(AppColors.ink.primary, lineWidth: 1.5)
                        .frame(width: size * 0.32, height: size * 0.32)
                } else {
                    Rectangle()
                        .fill(AppColors.accent.opacity(isGhost ? 0.55 : 1))
                        .frame(width: size * 0.28, height: size * 0.28)
                }
            }
            if pointer {
                Triangle()
                    .fill(AppColors.ink.primary)
                    .frame(width: 8, height: 6)
            }
        }
    }
}

// MARK: - LorePin

struct LorePin: View {
    let item: LoreItem

    /// Kept for the map's cluster composition bar. Stories share one ink.
    static func borderColor(for source: LoreItem.Source) -> Color {
        AppColors.ink.primary
    }

    var body: some View {
        StoryMark(size: 34, thumbnailURL: item.thumbnailURL)
    }
}

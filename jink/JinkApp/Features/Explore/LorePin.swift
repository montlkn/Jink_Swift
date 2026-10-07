import SwiftUI

// MARK: - StoryMark
//
// The one story pin. Every story layer (Jink lore, Wikipedia, plaques,
// stacks) draws this: a square of paper with an ink edge and hard corners,
// so the map reads as one set of stories, not six pin systems. The orange
// square in the middle is the story; a thumbnail replaces it when there is
// one. Kind lives in the sheet, not in the pin's colour.

struct StoryMark: View {
    /// Where the story comes from. Same pin, different mark inside, so the
    /// source still reads at a glance without six pin systems.
    enum Source {
        /// Jink's own lore: the orange square. Wikipedia: W. Plaques: an outlined square.
        case lore
        case wikipedia
        case plaque

        var code: String? {
            switch self {
            case .wikipedia:     return "W"
            case .lore, .plaque: return nil
            }
        }
    }

    var source: Source = .lore
    /// Category icon (crime, ghost, history...) for Jink lore. Shown in place
    /// of the orange square, so the kind of story reads at a glance.
    var glyph: String? = nil
    var size: CGFloat = 24
    var thumbnailURL: URL? = nil
    /// Forgotten-city entries (demolished, renamed): dashed edge.
    var isGhost: Bool = false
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
                        // Source rides the corner when a photo fills the pin.
                        .overlay(alignment: .bottomTrailing) {
                            sourceMark(scale: 0.42, onPhoto: true)
                        }
                } else {
                    sourceMark(scale: 1, onPhoto: false)
                }
            }
            if pointer {
                Triangle()
                    .fill(AppColors.ink.primary)
                    .frame(width: 6, height: 5)
            }
        }
    }

    @ViewBuilder
    private func sourceMark(scale: CGFloat, onPhoto: Bool) -> some View {
        if let glyph, !onPhoto {
            Text(glyph)
                .font(.system(size: size * 0.52))
                .opacity(isGhost ? 0.7 : 1)
        } else if let code = source.code {
            Text(code)
                .font(.appMonospacedCaption(size: onPhoto ? 7 : (code.count > 1 ? 9 : 11), weight: .black))
                .foregroundStyle(AppColors.ink.primary)
                .padding(.horizontal, onPhoto ? 2 : 0)
                .background(onPhoto ? AppColors.paper.card : .clear, in: Rectangle())
        } else if source == .plaque {
            Rectangle()
                .stroke(AppColors.ink.primary, lineWidth: 1.5)
                .frame(width: size * 0.32 * (onPhoto ? 0.8 : 1), height: size * 0.32 * (onPhoto ? 0.8 : 1))
                .background(onPhoto ? AppColors.paper.card : .clear)
        } else {
            Rectangle()
                .fill(AppColors.accent.opacity(isGhost ? 0.55 : 1))
                .frame(width: size * (onPhoto ? 0.2 : 0.28), height: size * (onPhoto ? 0.2 : 0.28))
        }
    }
}

// MARK: - LorePin

struct LorePin: View {
    let item: LoreItem

    /// Source colour for the map's cluster composition bar, so a cluster
    /// still says what it holds. The pin itself stays ink.
    static func borderColor(for source: LoreItem.Source) -> Color {
        switch source {
        case .wikipedia:    return Color(hex: "#C8C8C8")
        case .atlasobscura: return Color(hex: "#C49A3C")
        }
    }

    var body: some View {
        // Map lore items are Wikipedia only; the Atlas Obscura case in
        // LoreItem.Source is legacy and never loaded.
        StoryMark(source: .wikipedia, size: 28, thumbnailURL: item.thumbnailURL)
    }
}

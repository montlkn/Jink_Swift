import SwiftUI

// MARK: - SearchHitPin
//
// The map pin for a non-building search result — lore, plaque, contribution,
// or an Apple-sourced POI.
//
// Every other pin on the map is driven by a locally fetched model row
// (`LoreEvent`, `PlaqueMark`, `CommunityPost`), which is exactly why search
// results went pinless: a hit only rendered if its full row happened to be in
// the lore/plaque fetch radius, and contributions had no repair path at all.
// This pin renders from the `UnifiedHit` itself, so anything in the results
// list is guaranteed to be on the map.
//
// Glyph and tint come from `hit.type`, matching the row glyphs in
// ExploreSearchResultsView so a pin and its list row read as the same object.

/// How loudly a search pin should render. Computed by the map coordinator,
/// which is the only place that knows whether ANYTHING is selected — a pin
/// can't derive "dimmed" from its own `isSelected` alone.
enum SearchPinEmphasis {
    /// Nothing is selected; every pin renders at full strength.
    case normal
    /// This is the tapped pin — larger, heavier ring.
    case selected
    /// Something else is selected; fade back so the selection reads.
    case dimmed
}

struct SearchHitPin: View {
    let hit: UnifiedHit
    var emphasis: SearchPinEmphasis = .normal

    private var isSelected: Bool { emphasis == .selected }

    private var glyph: String {
        switch hit.type {
        case "collected":    return "checkmark"
        case "liked":        return "heart.fill"
        case "want":         return "star.fill"
        case "plaque":       return "seal"
        case "contribution": return "person.crop.circle.badge.plus"
        case "wiki":         return "text.book.closed"
        case "place":        return "leaf"
        case "apple":        return VenueCategory.glyph(for: hit.category)
        case "venue":        return VenueCategory.glyph(for: hit.category)
        default:             return "book.closed"
        }
    }

    private var tint: Color {
        switch hit.type {
        case "collected":    return AppColors.ink.primary
        case "liked":        return AppColors.accent
        case "want":         return Color(hex: "#C49A3C")
        case "plaque":       return Color(hex: "#C49A3C")
        case "contribution": return AppColors.accent
        // Same grey as the Wikipedia map layer's own pins (LorePin).
        case "wiki":         return Color(hex: "#C8C8C8")
        case "place":        return hit.standInPlace?.kind.pinColor ?? AppColors.accent
        case "apple", "venue": return VenueCategory.color(for: hit.category)
        default:             return AppColors.accent
        }
    }

    private var diameter: CGFloat {
        let hasPhoto = hit.photoUrl != nil
        if isSelected { return hasPhoto ? 48 : 40 }
        return hasPhoto ? 40 : 32
    }

    /// A collected building's own sticker cutout, when one has been made.
    @State private var cutout: UIImage? = nil

    var body: some View {
        Group {
            if hit.type == "liked" || hit.type == "want" {
                savedMark
            } else if let cutout {
                // Collected, with a cutout: the sticker itself stands on the
                // map, die-cut edge and all, no box.
                Image(uiImage: cutout)
                    .resizable()
                    .scaledToFit()
                    .frame(width: isSelected ? 56 : 44, height: isSelected ? 56 : 44)
                    .shadow(color: .white, radius: 0.8)
                    .shadow(color: .white, radius: 0.8)
                    .shadow(color: .black.opacity(0.3), radius: 3, x: 0, y: 2)
            } else {
                boxedPin
            }
        }
        // Something else is selected: this one steps back, colour and all.
        .grayscale(emphasis == .dimmed ? 1 : 0)
        .opacity(emphasis == .dimmed ? 0.35 : 1.0)
        .task(id: hit.id) {
            guard hit.type == "collected", let bin = hit.cleanBin else { return }
            cutout = await CutoutService.shared.cached(bin: bin)
        }
    }

    private var boxedPin: some View {
        VStack(spacing: 0) {
            ZStack {
                Rectangle()
                    .fill(.white)
                    .frame(width: diameter, height: diameter)
                    .overlay(
                        Rectangle().stroke(tint, lineWidth: isSelected ? 2.5 : 1.5)
                    )
                    .shadow(color: .black.opacity(0.35), radius: isSelected ? 6 : 4, x: 0, y: 2)

                if let photo = hit.photoUrl, let url = URL(string: photo) {
                    CachedAsyncImage(url: url, contentMode: .fill)
                        .frame(width: diameter - 4, height: diameter - 4)
                        .clipShape(Rectangle())
                        .transition(.opacity)
                } else {
                    Image(systemName: glyph)
                        .font(.system(size: isSelected ? 17 : 14, weight: .medium))
                        .foregroundStyle(tint)
                }
            }

            Triangle()
                .fill(.white)
                .frame(width: 9, height: 6)
                .shadow(color: .black.opacity(0.15), radius: 1, x: 0, y: 1)
        }
    }

    /// Liked and want-to-see: just the heart or the star, no box. Saved mode
    /// with a photo pin for every place was too busy to read.
    private var savedMark: some View {
        let size: CGFloat = isSelected ? 34 : 26
        return Image(systemName: glyph)
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(tint)
            .shadow(color: .white, radius: 1)
            .shadow(color: .white, radius: 1)
            .shadow(color: .black.opacity(0.3), radius: 3, x: 0, y: 2)
            .frame(width: size + 10, height: size + 10)
    }
}

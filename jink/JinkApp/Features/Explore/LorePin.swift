import SwiftUI

// MARK: - LorePin

struct LorePin: View {
    let item: LoreItem

    /// Both sources share the paper body; the source shows on the edge. Atlas
    /// Obscura used to be a near-black disc, which made two pin systems on one
    /// map for no reason a user could name.
    private var pinColor: Color { AppColors.paper.card }

    private var borderColor: Color { Self.borderColor(for: item.source) }

    /// Source edge colour. Shared with the map's cluster composition bar.
    static func borderColor(for source: LoreItem.Source) -> Color {
        switch source {
        case .wikipedia:    return Color(hex: "#C8C8C8")
        case .atlasobscura: return Color(hex: "#C49A3C")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(pinColor)
                    .frame(width: 36, height: 36)
                    .overlay(Circle().stroke(borderColor, lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)

                if let thumbURL = item.thumbnailURL {
                    CachedAsyncImage(url: thumbURL, contentMode: .fill)
                        .frame(width: 32, height: 32)
                        .clipShape(Circle())
                        .transition(.opacity)
                } else {
                    sourceFallback
                }
            }

            Triangle()
                .fill(pinColor)
                .frame(width: 9, height: 6)
                .shadow(color: .black.opacity(0.15), radius: 1, x: 0, y: 1)
        }
    }

    @ViewBuilder
    private var sourceFallback: some View {
        switch item.source {
        case .wikipedia:
            Text("W")
                .font(.appHeadlineSM)
                .foregroundStyle(Color(hex: "#C00000"))
        case .atlasobscura:
            Text("AO")
                .font(.appMonospacedCaption(size: 10, weight: .black))
                .foregroundStyle(Color(hex: "#C49A3C"))
        }
    }
}

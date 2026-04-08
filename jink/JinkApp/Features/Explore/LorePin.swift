import SwiftUI

// MARK: - LorePin

struct LorePin: View {
    let item: LoreItem

    private var pinColor: Color {
        switch item.source {
        case .wikipedia:    return .white
        case .atlasobscura: return Color(hex: "#1A1A1A")
        }
    }

    private var borderColor: Color {
        switch item.source {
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
                    AsyncImage(url: thumbURL) { phase in
                        if let img = phase.image {
                            img.resizable().scaledToFill()
                        } else {
                            sourceFallback
                        }
                    }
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
                .font(.system(size: 16, weight: .black, design: .serif))
                .foregroundStyle(Color(hex: "#C00000"))
        case .atlasobscura:
            Text("AO")
                .font(.system(size: 10, weight: .black, design: .monospaced))
                .foregroundStyle(Color(hex: "#C49A3C"))
        }
    }
}

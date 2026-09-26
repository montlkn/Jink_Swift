import SwiftUI

/// Previews the swipe-to-teach-taste mechanic instead of describing it in
/// prose: one card gets liked (glows, checks), the next dims (passed), on a
/// loop for as long as the view is on screen.
struct SwipeTeachDemo: View {
    let likeColor: Color

    @State private var frontOffset: CGFloat = 0
    @State private var frontRotation: Double = 0
    @State private var frontOpacity: CGFloat = 1
    @State private var showCheck = false

    var body: some View {
        ZStack {
            card(dimmed: true)
                .scaleEffect(0.94)
                .offset(y: 6)

            card(dimmed: false)
                .offset(x: frontOffset)
                .rotationEffect(.degrees(frontRotation))
                .opacity(frontOpacity)
                .overlay(alignment: .topTrailing) {
                    if showCheck {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(likeColor)
                            .padding(6)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
        }
        .frame(height: 76)
        .task { await loop() }
    }

    private func card(dimmed: Bool) -> some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(.thinMaterial)
            .overlay(
                BuildingGlyphView(size: 28, color: dimmed ? Color.secondary.opacity(0.3) : likeColor)
            )
            .frame(width: 64, height: 76)
    }

    private func loop() async {
        while !Task.isCancelled {
            withAnimation(.easeInOut(duration: 0.15)) { showCheck = true }
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                frontOffset = 90
                frontRotation = 12
            }
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard !Task.isCancelled else { return }

            withAnimation(.easeOut(duration: 0.25)) { frontOpacity = 0 }
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }

            showCheck = false
            frontOffset = 0
            frontRotation = 0
            frontOpacity = 1
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
    }
}

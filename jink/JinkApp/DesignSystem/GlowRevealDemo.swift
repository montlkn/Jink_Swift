import SwiftUI

/// Shows "buildings that match you glow" instead of saying it. A grey
/// silhouette ignites with a visible pop into the user's dominant archetype
/// color, keeps breathing so it never reads as a static screenshot, and a
/// dossier card slides up beneath it naming why.
struct GlowRevealDemo: View {
    let aesthetic: AestheticProfile

    @State private var lit = false
    @State private var burstScale: CGFloat = 1.0
    @State private var breathe = false
    @State private var cardOffset: CGFloat = 56
    @State private var cardOpacity: CGFloat = 0

    private var dominant: (name: String, score: Double, color: Color, bio: String) {
        aesthetic.dominant ?? (name: "Classicist", score: 0, color: AppColors.accent, bio: "")
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                // Breathing halo — keeps demonstrating "glowing" instead of
                // freezing on the end state of a one-shot animation.
                Circle()
                    .fill(dominant.color.opacity(lit ? (breathe ? 0.32 : 0.18) : 0))
                    .frame(width: 110, height: 110)
                    .blur(radius: 20)
                    .scaleEffect(breathe ? 1.08 : 0.96)
                    .animation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true), value: breathe)

                BuildingGlyphView(size: 60, color: lit ? dominant.color : Color.secondary.opacity(0.35))
                    .scaleEffect(burstScale)
            }
            .frame(height: 110)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(dominant.name.uppercased())
                        .font(.appMonospacedCaption(size: 11, weight: .bold))
                        .foregroundStyle(dominant.color)
                    Text("· matches you")
                        .font(.appMonospacedCaption(size: 11))
                        .foregroundStyle(.secondary)
                }
                Text(dominant.bio)
                    .font(.appMonospacedCaption(size: 10))
                    .foregroundStyle(.secondary.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .offset(y: cardOffset)
            .opacity(cardOpacity)
        }
        .onAppear(perform: play)
    }

    private func play() {
        // Ignition: visible pop, not a fade.
        withAnimation(.spring(response: 0.32, dampingFraction: 0.45)) {
            lit = true
            burstScale = 1.22
        }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.6).delay(0.2)) {
            burstScale = 1.0
        }
        // Card pulls up right behind the ignition.
        withAnimation(.spring(response: 0.5, dampingFraction: 0.75).delay(0.3)) {
            cardOffset = 0
            cardOpacity = 1
        }
        // Start the breathing loop once the pop has landed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            breathe = true
        }
    }
}

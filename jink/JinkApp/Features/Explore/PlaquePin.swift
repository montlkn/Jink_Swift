import SwiftUI

struct PlaquePin: View {
    let plaque: PlaqueMark

    var body: some View {
        ZStack {
            // Paper body, bronze on the edge — same material as every other
            // pin on the map.
            Circle()
                .fill(AppColors.paper.card)
                .frame(width: 26, height: 26)
                .overlay(Circle().stroke(Color(hex: "#7B5C2E"), lineWidth: 2))
                .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 1)
            Image(systemName: "platter.2.filled.iphone")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(AppColors.ink.primary)
        }
    }
}

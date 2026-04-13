import SwiftUI

struct PlaquePin: View {
    let plaque: PlaqueMark

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(hex: "#7B5C2E"))
                .frame(width: 28, height: 28)
                .shadow(color: .black.opacity(0.25), radius: 3, x: 0, y: 2)
            Image(systemName: "platter.2.filled.iphone")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
        }
    }
}

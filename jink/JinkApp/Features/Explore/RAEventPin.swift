import SwiftUI

struct RAEventPin: View {
    let event: RAEvent

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(Color.black)
                    .frame(width: 32, height: 32)
                    .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1))
                    .shadow(color: .black.opacity(0.5), radius: 4, x: 0, y: 2)

                Image(systemName: "headphones")
                    .font(.appCaptionSemi)
                    .foregroundStyle(.white)
            }
            Triangle()
                .fill(Color.black)
                .frame(width: 8, height: 6)
        }
    }
}

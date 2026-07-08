import SwiftUI

struct RAEventPin: View {
    let event: RAEvent

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "headphones")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                Text(event.title)
                    .font(.appMicroSemi)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: 120, alignment: .leading)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.2), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 4, x: 0, y: 2)

            Triangle()
                .fill(Color.black)
                .frame(width: 7, height: 5)
        }
    }
}

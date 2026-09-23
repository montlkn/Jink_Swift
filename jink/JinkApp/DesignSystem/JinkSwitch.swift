import SwiftUI

/// The app's on/off control. Drawn here instead of using the stock iOS
/// switch: a square-cornered track and knob in the app's accent, matching the
/// terminal look of the settings rows it sits in.
struct JinkSwitch: View {
    @Binding var isOn: Bool

    private let width: CGFloat = 46
    private let height: CGFloat = 26
    private let inset: CGFloat = 3

    var body: some View {
        let knob = height - inset * 2
        ZStack(alignment: isOn ? .trailing : .leading) {
            RoundedRectangle(cornerRadius: 6)
                .fill(isOn ? AppColors.accent : Color.primary.opacity(0.10))
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.white)
                .frame(width: knob, height: knob)
                .shadow(color: .black.opacity(0.15), radius: 1.5, y: 1)
                .padding(inset)
        }
        .frame(width: width, height: height)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isOn)
        .contentShape(Rectangle())
        .onTapGesture {
            isOn.toggle()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

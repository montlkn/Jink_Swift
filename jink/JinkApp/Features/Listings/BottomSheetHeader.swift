import SwiftUI

public struct BottomSheetHeader: View {
    public let title: String
    public var subtitle: String? = nil
    public var showBackButton: Bool = false
    public var backAction: (() -> Void)? = nil
    public var horizontalPadding: CGFloat = 16
    public var backgroundStyle: AnyShapeStyle = AnyShapeStyle(Color(.systemBackground))

    public init(title: String, subtitle: String? = nil, showBackButton: Bool = false, backAction: (() -> Void)? = nil, horizontalPadding: CGFloat = 16, backgroundStyle: AnyShapeStyle = AnyShapeStyle(Color(.systemBackground))) {
        self.title = title
        self.subtitle = subtitle
        self.showBackButton = showBackButton
        self.backAction = backAction
        self.horizontalPadding = horizontalPadding
        self.backgroundStyle = backgroundStyle
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Grabber at top
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.secondary.opacity(0.4))
                .frame(width: 36, height: 4)
                .padding(.top, 8)
                .padding(.bottom, 16)

            HStack(spacing: 12) {
                if showBackButton, let backAction {
                    Button(action: backAction) {
                        Image(systemName: "chevron.left")
                            .font(.headline)
                            .foregroundColor(.primary)
                            .imageScale(.large)
                    }
                    .buttonStyle(PlainButtonStyle())
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundColor(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.bottom, 8)
        }
        .background(backgroundStyle)
    }
}

#Preview {
    VStack(spacing: 0) {
        BottomSheetHeader(title: "DETAILS")
        Divider()
        BottomSheetHeader(title: "DETAILS", subtitle: "Subtitle here")
        Divider()
        BottomSheetHeader(title: "DETAILS", showBackButton: true, backAction: { print("Back tapped") })
        Spacer()
    }
    .background(Color(.systemBackground))
}

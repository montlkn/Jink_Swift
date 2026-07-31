import SwiftUI

struct TerminalHeader: View {
    enum Context {
        case screen
        case sheet
    }

    let title: String
    var count: Int? = nil
    var status: String? = nil
    var backAction: (() -> Void)? = nil
    var rightView: AnyView? = nil
    var context: Context = .screen

    init(
        title: String,
        count: Int? = nil,
        status: String? = nil,
        backAction: (() -> Void)? = nil,
        context: Context = .screen,
        @ViewBuilder rightView: () -> AnyView? = { nil }
    ) {
        self.title = title
        self.count = count
        self.status = status
        self.backAction = backAction
        self.context = context
        self.rightView = rightView()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                if let backAction = backAction {
                    Button(action: backAction) {
                        Image(systemName: "chevron.left")
                            .font(.appHeadline.bold())
                            .foregroundStyle(.primary)
                    }
                }

                Text(title)
                    .font(.appMonospacedCaption(size: 14, weight: .bold))
                    .foregroundStyle(.primary)

                if let count = count {
                    Text("\(count)")
                        .font(.appMonoCaption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let rightView = rightView {
                    rightView
                }
            }

            Divider().background(Color.primary).padding(.top, 4)
        }
        .padding(.horizontal, 16)
        .padding(.top, context == .sheet ? 24 : 8)
        .padding(.bottom, 8)
    }
}

private struct SwipeBackEnablerView: UIViewRepresentable {
    /// Standing in as the pop gesture's delegate (rather than nil-ing it out)
    /// keeps it cooperating with sibling gestures (e.g. horizontal ScrollViews);
    /// a nil delegate let the recognizer fire but dropped that coordination.
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            var responder: UIResponder? = uiView
            while let r = responder {
                if let nav = r as? UINavigationController {
                    guard nav.viewControllers.count > 1 else { break }
                    nav.interactivePopGestureRecognizer?.isEnabled = true
                    nav.interactivePopGestureRecognizer?.delegate = context.coordinator
                    break
                }
                responder = r.next
            }
        }
    }
}

extension View {
    func terminalHeaderScreenChrome() -> some View {
        self
            .toolbar(.hidden, for: .navigationBar)
            .background(SwipeBackEnablerView().frame(width: 0, height: 0))
    }
}

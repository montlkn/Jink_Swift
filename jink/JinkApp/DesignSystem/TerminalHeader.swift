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

    /// How far the fade reaches down over the page.
    static let fadeHeight: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                if let backAction = backAction {
                    Button(action: backAction) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 20, weight: .bold))
                            .frame(minWidth: 32, minHeight: 32, alignment: .leading)
                            .contentShape(Rectangle())
                            .foregroundStyle(.primary)
                    }
                }

                Text(title)
                    // 14pt read as a caption, not a title. 22 gives sheets
                    // and screens a header with some weight.
                    .font(.appMonospacedCaption(size: 22, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                if let count = count {
                    Text("\(count)")
                        .font(.appMonospacedCaption(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let rightView = rightView {
                    rightView
                }
            }

        }
        .padding(.horizontal, 16)
        .padding(.top, context == .sheet ? 28 : 12)
        .padding(.bottom, 12)
        // No hard line under the header. The header itself is solid paper,
        // and a fade from paper to clear hangs below it, over the top of the
        // page, so content scrolling up dissolves into the header instead of
        // being cut off at an edge.
        .background(AppColors.paper.background.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) {
            LinearGradient(
                colors: [AppColors.paper.background, AppColors.paper.background.opacity(0)],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: Self.fadeHeight)
            .offset(y: Self.fadeHeight)
            .allowsHitTesting(false)
        }
        // Draw above the page content that follows it, so the fade lies
        // on top of it.
        .zIndex(1)
    }
}

private struct SwipeBackEnablerView: UIViewRepresentable {
    /// One shared delegate for the pop gesture. A per-view coordinator was
    /// freed when its screen closed, leaving the gesture with no delegate; a
    /// back swipe on the first screen of a stack could then freeze half-way.
    @MainActor
    final class PopDelegate: NSObject, UIGestureRecognizerDelegate {
        static let shared = PopDelegate()

        // Never on the first screen of a stack. Otherwise any swipe the
        // system's edge recognizer accepts goes: the recognizer already only
        // starts at the left edge. Extra rules here (a narrow zone, a
        // sideways-only check) made some back swipes fail, and a failed
        // swipe was delivered as a tap on whatever sat under the finger,
        // opening a sticker on Collected instead of going back.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            // The pop gesture lives on its navigation controller's view, so
            // the right stack is found from the gesture, not stored.
            guard let view = gestureRecognizer.view,
                  let nav = view.next as? UINavigationController else { return false }
            return nav.viewControllers.count > 1
        }

        // Not alongside scrolling: running both at once is what made the
        // swipe feel sticky (the page scrolled while it was being dragged).
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        // Scroll views wait for the edge swipe to fail first. Outside the
        // edge it fails at once, so ordinary scrolling is untouched.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer is UIPanGestureRecognizer
        }
    }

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
                    nav.interactivePopGestureRecognizer?.isEnabled = true
                    nav.interactivePopGestureRecognizer?.delegate = PopDelegate.shared
                    // A touch at the left edge waits to see if it's a back
                    // swipe before anything under it hears about it. If it
                    // is, the tap never happens. Touches elsewhere are not
                    // delayed: the edge recognizer drops them at once.
                    nav.interactivePopGestureRecognizer?.delaysTouchesBegan = true
                    nav.interactivePopGestureRecognizer?.cancelsTouchesInView = true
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

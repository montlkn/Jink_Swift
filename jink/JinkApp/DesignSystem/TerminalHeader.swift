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
        .padding(.bottom, 20)
        // No hard rule under the header: the paper colour fades to clear over
        // the bottom of the header, so content scrolls softly under it.
        .background {
            LinearGradient(
                stops: [
                    .init(color: AppColors.paper.background, location: 0),
                    .init(color: AppColors.paper.background, location: 0.55),
                    .init(color: AppColors.paper.background.opacity(0), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        }
    }
}

private struct SwipeBackEnablerView: UIViewRepresentable {
    /// One shared delegate for the pop gesture. A per-view coordinator was
    /// freed when its screen closed, leaving the gesture with no delegate; a
    /// back swipe on the first screen of a stack could then freeze half-way.
    @MainActor
    final class PopDelegate: NSObject, UIGestureRecognizerDelegate {
        static let shared = PopDelegate()

        // Edge only, rightward, mostly horizontal, and never on the first
        // screen. An unconditional `true` here once let the pop pan start
        // anywhere and starve every button's tap on the screen.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            // The pop gesture lives on its navigation controller's view, so
            // the right stack is found from the gesture, not stored.
            guard let view = gestureRecognizer.view,
                  let nav = view.next as? UINavigationController,
                  nav.viewControllers.count > 1 else { return false }
            guard gestureRecognizer.location(in: view).x < 36 else { return false }
            if let pan = gestureRecognizer as? UIPanGestureRecognizer {
                let v = pan.velocity(in: view)
                return v.x > 0 && abs(v.x) > abs(v.y)
            }
            return true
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

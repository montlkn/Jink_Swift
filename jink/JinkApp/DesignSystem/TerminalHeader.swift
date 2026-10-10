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
    /// Standing in as the pop gesture's delegate (rather than nil-ing it out)
    /// keeps it cooperating with sibling gestures (e.g. horizontal ScrollViews);
    /// a nil delegate let the recognizer fire but dropped that coordination.
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        // Unconditional `true` here removed the screen-edge-only constraint a
        // plain UIScreenEdgePanGestureRecognizer normally enforces on its own,
        // letting the interactive-pop pan begin recognizing from ANY touch
        // ANYWHERE on screen -- not just the left edge. That pan then competed
        // with (and starved) every Button's own tap recognizer on every screen
        // using this modifier: Like, Comment, and Directions all went
        // completely dead, while Menu (a different interaction model entirely)
        // and SwiftUI's own `.simultaneousGesture` weren't subject to that same
        // native gesture-arbitration competition and kept working. Restoring
        // the edge check fixes both — the swipe-to-go-back gesture and every
        // ordinary button on the screen.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let view = gestureRecognizer.view else { return true }
            return gestureRecognizer.location(in: view).x < 24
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

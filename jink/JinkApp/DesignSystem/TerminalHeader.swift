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
                
                Text("ARCHIVE // \(title.uppercased())")
                    .font(.appMonospacedCaption(size: 14, weight: .bold))
                    .foregroundStyle(.primary)
                
                Spacer()
                
                if let rightView = rightView {
                    rightView
                }
            }
            
            HStack {
                if let count = count {
                    Text("RECORDS_FOUND: \(count)")
                }
                Spacer()
                if let status = status {
                    Text("STATUS: \(status.uppercased())")
                }
            }
            .font(.appMonoCaption)
            .foregroundStyle(.secondary)
            
            Divider().background(Color.primary).padding(.top, 4)
        }
        .padding(.horizontal, 16)
        .padding(.top, context == .sheet ? 24 : 8)
        .padding(.bottom, 8)
    }
}

private struct SwipeBackEnablerView: UIViewRepresentable {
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
                    nav.interactivePopGestureRecognizer?.delegate = nil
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

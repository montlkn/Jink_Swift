import SwiftUI

// MARK: - AppHeader
//
// The single header for every Jink surface. Renamed from `TerminalHeader`
// (a name from a previous identity). Mono caption + hairline rule — the
// de-facto house style. Phase A0 decision: keep the clean mono header, add an
// optional `dateline` sub-line for surfaces with a place/date context
// (Dossier, daily featured); corner registration ticks were rejected.
//
// Contexts:
//   .screen — full-screen destination (default top inset)
//   .sheet  — modal; larger top inset to clear the drag indicator
//   .dossier — building/landmark detail; transparent background so it can
//              overlay a full-bleed hero.

struct AppHeader: View {
    enum Context {
        case screen
        case sheet
        case dossier
    }

    let title: String
    var count: Int? = nil
    /// Optional mono sub-line, e.g. "LOWER EAST SIDE · TODAY". Omitted when nil.
    var dateline: String? = nil
    var backAction: (() -> Void)? = nil
    var rightView: AnyView? = nil
    var context: Context = .screen

    init(
        title: String,
        count: Int? = nil,
        // Deprecated: the STATUS line was removed. Accepted-and-ignored so the
        // 20 existing TerminalHeader call sites keep compiling through Phase A;
        // the B1 sweep deletes both this param and the call-site `status:` args.
        status: String? = nil,
        dateline: String? = nil,
        backAction: (() -> Void)? = nil,
        context: Context = .screen,
        @ViewBuilder rightView: () -> AnyView? = { nil }
    ) {
        _ = status
        self.title = title
        self.count = count
        self.dateline = dateline
        self.backAction = backAction
        self.context = context
        self.rightView = rightView()
    }

    private var topInset: CGFloat {
        switch context {
        case .sheet:   return Spacing.xxl   // clear the drag indicator
        case .screen:  return Spacing.s
        case .dossier: return Spacing.s
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs + 2) {
            HStack(spacing: Spacing.m) {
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

            if let dateline = dateline {
                Text(dateline)
                    .font(.appMonospacedCaption(size: 10, weight: .regular))
                    .tracking(1.5)
                    .foregroundStyle(.secondary)
            }

            if context != .dossier {
                Divider().background(Color.primary).padding(.top, Spacing.xs)
            }
        }
        .padding(.horizontal, Inset.screenH)
        .padding(.top, topInset)
        .padding(.bottom, Spacing.s)
    }
}

// MARK: - Swipe-back enabler + screen chrome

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
    /// Hides the nav bar and re-enables the interactive swipe-back gesture for
    /// surfaces that supply their own `AppHeader`.
    func appHeaderScreenChrome() -> some View {
        self
            .toolbar(.hidden, for: .navigationBar)
            .background(SwipeBackEnablerView().frame(width: 0, height: 0))
    }

    /// Back-compat shim for existing call sites. Sweep these to
    /// `appHeaderScreenChrome()` during the B1 header pass, then remove.
    func terminalHeaderScreenChrome() -> some View {
        appHeaderScreenChrome()
    }
}

// MARK: - Back-compat alias
//
// 20 feature files still construct `TerminalHeader(...)`. This alias keeps them
// compiling through Phase A; the B1 header pass rewrites the call sites to
// `AppHeader` and then this alias is removed.
typealias TerminalHeader = AppHeader

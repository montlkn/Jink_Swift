import SwiftUI

// MARK: - AppSurface
//
// Named surface taxonomy. Every screen declares which surface it is instead of
// reinventing chrome (background, corner shape, header inset). Pair with
// `AppHeader` for the matching header context.
//
//   .page    — full-screen destination. Edge-to-edge, system background.
//   .sheet   — modal. Square top corners (stamped feel), system background.
//   .dossier — building/landmark detail. Full-bleed; the hero owns the top,
//              so no extra background chrome is imposed here.

enum AppSurfaceKind {
    case page
    case sheet
    case dossier

    /// The matching header context for this surface.
    var headerContext: AppHeader.Context {
        switch self {
        case .page:    return .screen
        case .sheet:   return .sheet
        case .dossier: return .dossier
        }
    }
}

private struct AppSurfaceModifier: ViewModifier {
    let kind: AppSurfaceKind

    func body(content: Content) -> some View {
        switch kind {
        case .page:
            content
                .background(Color(.systemBackground).ignoresSafeArea())
        case .sheet:
            content
                .background(Color(.systemBackground).ignoresSafeArea())
                // Square top corners — the stamped/archive register, not the
                // default rounded sheet. Applied to the presentation in B4 via
                // .kitSheet(); here we keep the fill consistent.
        case .dossier:
            content
        }
    }
}

extension View {
    func appSurface(_ kind: AppSurfaceKind) -> some View {
        modifier(AppSurfaceModifier(kind: kind))
    }
}

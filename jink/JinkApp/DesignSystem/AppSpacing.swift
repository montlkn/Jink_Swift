import CoreGraphics

// MARK: - AppSpacing
//
// Single source of truth for spacing. Replaces magic-number paddings across
// the app. Rule: no raw integer padding in Features/ — reach for a token.
//
// Usage:
//   .padding(Spacing.l)
//   .padding(.horizontal, Inset.screenH)
//   VStack(spacing: Spacing.m) { … }
//   RoundedRectangle(cornerRadius: Radius.card)

enum Spacing {
    static let xs:   CGFloat = 4
    static let s:    CGFloat = 8
    static let m:    CGFloat = 12
    static let l:    CGFloat = 16
    static let xl:   CGFloat = 20
    static let xxl:  CGFloat = 28
    static let xxxl: CGFloat = 40
}

enum Radius {
    static let card: CGFloat = 12
    static let pill: CGFloat = 999
    static let hero: CGFloat = 0   // square hero = archive/plate feel
}

enum Inset {
    /// Standard screen horizontal margin — every surface's content left/right edge.
    static let screenH:    CGFloat = 20
    /// Standard screen vertical margin.
    static let screenV:    CGFloat = 16
    /// Gap between major sections in a scroll.
    static let sectionGap: CGFloat = 24
    /// Vertical padding inside a list/ledger row.
    static let rowV:       CGFloat = 12
}

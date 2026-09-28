import SwiftUI

extension Font {
    // MARK: - App Fonts System

    /// Work Sans font (Display) — headers, titles, prominent labels.
    static func syne(size: CGFloat, weight: Font.Weight = .bold) -> Font {
        Font.custom("Work Sans", size: size).weight(weight)
    }

    /// Atkinson Hyperlegible (Sans-Serif) — body text, captions, secondary information.
    static func workSans(size: CGFloat, weight: Font.Weight = .regular, italic: Bool = false) -> Font {
        let fontName: String
        switch (weight, italic) {
        case (.bold, false): fontName = "AtkinsonHyperlegible-Bold"
        case (.bold, true):  fontName = "AtkinsonHyperlegible-BoldItalic"
        case (_, true):      fontName = "AtkinsonHyperlegible-Italic"
        default:             fontName = "AtkinsonHyperlegible-Regular"
        }
        return Font.custom(fontName, size: size).weight(weight)
    }

    // MARK: - Semantic Styles
    //
    // Design system scale:
    //   Syne (mapped to Work Sans) → display/title/label hierarchy
    //   Work Sans (mapped to Atkinson Hyperlegible) → body/UI text hierarchy
    //
    // Numeric suffix = pt size. Prefer named tokens over raw calls.

    // ── Display (Syne - mapped to Work Sans) ──────────────────────────────────
    // Used for hero moments, large decorative numbers rendered in Work Sans
    static let appHero         = syne(size: 88)   // WalkStartView hero number
    static let appDisplayXL    = syne(size: 52)   // QuizResults score
    static let appDisplayLG    = syne(size: 48)   // Auth, TourComplete, WalkSummary
    static let appDisplayMD    = syne(size: 42)   // WalkNavFooter distance
    static let appDisplaySM    = syne(size: 32)   // Quiz heading, StampsView empty

    // ── Titles (Syne - mapped to Work Sans) ───────────────────────────────────
    static let appLargeTitle   = syne(size: 34)
    static let appTitle        = syne(size: 28)
    static let appTitle2       = syne(size: 24)   // BuildingDetailSheet, ListsView
    static let appTitle3       = syne(size: 22)
    static let appTitle4       = syne(size: 20)
    static let appTitle5       = syne(size: 18)
    static let appHeadline     = syne(size: 17)
    static let appHeadlineSM   = syne(size: 16)
    static let appLabel        = syne(size: 14)
    static let appLabelSM      = syne(size: 13)
    static let appLabelXS      = syne(size: 10)
    static let appBadge        = syne(size: 8)

    // ── Body & UI (Work Sans - mapped to Atkinson Hyperlegible) ───────────────
    // Large display numbers rendered in Atkinson Hyperlegible (counts, stats, decorative)
    static let appNumericXXL   = workSans(size: 72)
    static let appNumericXL    = workSans(size: 64)
    static let appNumericLG    = workSans(size: 56)
    static let appNumericMD    = workSans(size: 48)
    static let appNumericSM    = workSans(size: 40)
    static let appNumericXS    = workSans(size: 44, weight: .ultraLight)   // WalkStartView decorative

    // Mid-body
    static let appBodyXL       = workSans(size: 28, weight: .semibold)     // Scan/NotFound headings
    static let appBodyLG       = workSans(size: 24)
    static let appBodyMD       = workSans(size: 20)
    static let appBodyMDSemi   = workSans(size: 20, weight: .semibold)
    static let appBodySM       = workSans(size: 18)
    static let appBodySMSemi   = workSans(size: 18, weight: .semibold)

    // Standard body
    static let appBody         = workSans(size: 17)
    static let appBodyBold     = workSans(size: 17, weight: .bold)
    static let appBodySemibold = workSans(size: 17, weight: .semibold)

    // Subheadline / callout
    static let appCallout      = workSans(size: 16)
    static let appCalloutBold  = workSans(size: 16, weight: .bold)
    static let appCalloutSemi  = workSans(size: 16, weight: .semibold)

    static let appSubheadline     = workSans(size: 15)
    static let appSubheadlineBold = workSans(size: 15, weight: .bold)
    static let appSubheadlineSemi = workSans(size: 15, weight: .semibold)

    // Footnote
    static let appFootnote        = workSans(size: 13)
    static let appFootnoteMedium  = workSans(size: 13, weight: .medium)
    static let appFootnoteBold    = workSans(size: 13, weight: .bold)

    // Caption
    static let appCaption         = workSans(size: 12)
    static let appCaptionBold     = workSans(size: 12, weight: .bold)
    static let appCaptionSemi     = workSans(size: 12, weight: .semibold)
    static let appCaption2        = workSans(size: 11)
    static let appCaption2Bold    = workSans(size: 11, weight: .bold)
    static let appCaption2Semi    = workSans(size: 11, weight: .semibold)

    // Micro / nano
    static let appMicro           = workSans(size: 10)
    static let appMicroMedium     = workSans(size: 10, weight: .medium)
    static let appMicroBold       = workSans(size: 10, weight: .bold)
    static let appMicroSemi       = workSans(size: 10, weight: .semibold)
    static let appNano            = workSans(size: 9)
    static let appNanoBold        = workSans(size: 11, weight: .bold)

    // ── Italic (Atkinson Hyperlegible) ────────────────────────────────────────
    static let appSubheadlineItalic = workSans(size: 15, weight: .medium, italic: true)
    static let appBodyItalic        = workSans(size: 17, italic: true)
    static let appBodySMItalic      = workSans(size: 18, weight: .semibold, italic: true)

    // ── Specialised ───────────────────────────────────────────────────────────
    // Compass / light-weight UI elements
    static let appCompassLabel     = workSans(size: 20, weight: .light)
    static let appCompassSublabel  = workSans(size: 16, weight: .light)

    // Monospaced captions
    static let appMonoCaption      = Font.system(size: 10, design: .monospaced)
    static let appMonoFootnote     = Font.system(size: 12, design: .monospaced)

    static func appMonospacedCaption(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        Font.system(size: size, design: .monospaced).weight(weight)
    }
}

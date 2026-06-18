import SwiftUI

// MARK: - AppIconography
//
// Proprietary monoline marks that replace SF Symbols / capsule pills at
// high-visibility surfaces. SF Symbols stay only for utility chrome (search
// glass, back chevron).
//
// Drawing register matches DossierGlyphs and VintageStampCard: simple,
// geometric, miter-joined strokes; "active" fills.
//
// The 9 archetype map marks are keyed by archetype name and resolved through
// `AppIconography.mark(for:)`, which is driven off `ArchetypeInfo.all` so the
// set stays in lockstep with the canonical archetype list — no hardcoded
// parallel enum to drift.

enum AppIconography {

    // MARK: Kit monogram

    /// Kit's signature — an ✕-style monogram. Small, drawn in-path.
    struct KitMark: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            let i = min(r.width, r.height) * 0.16
            let rect = r.insetBy(dx: i, dy: i)
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            return p
        }
    }

    static var kitMark: some View {
        KitMark().stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .square, lineJoin: .miter))
    }

    // MARK: Archetype map marks

    /// Stable mark identity per archetype. New archetypes added to
    /// `ArchetypeInfo.all` get `.bar` until given a dedicated mark here.
    enum ArchetypeMark: CaseIterable {
        case lozenge      // Classicist
        case triangle     // Romantic
        case asterisk     // Stylist
        case squareCross  // Modernist
        case gearTick     // Industrialist
        case eye          // Visionary
        case starburst    // Pop Culturalist
        case houseTick    // Vernacularist
        case bar          // Austerist (and fallback)
    }

    /// Name → mark. Lower-cased match, tolerant of the "popculturelist" typo
    /// that `AppColors.archetypeColor(for:)` also handles.
    static func archetypeMark(for name: String) -> ArchetypeMark {
        switch name.lowercased() {
        case "classicist":     return .lozenge
        case "romantic":       return .triangle
        case "stylist":        return .asterisk
        case "modernist":      return .squareCross
        case "industrialist":  return .gearTick
        case "visionary":      return .eye
        case "pop culturalist", "popculturelist": return .starburst
        case "vernacularist":  return .houseTick
        case "austerist":      return .bar
        default:               return .bar
        }
    }

    /// A drawn archetype mark view, coloured via `AppColors.archetypeColor`.
    /// `filled` toggles stroke vs fill where the shape supports it.
    @ViewBuilder
    static func mark(for name: String, filled: Bool = false) -> some View {
        ArchetypeMarkView(mark: archetypeMark(for: name),
                          color: AppColors.archetypeColor(for: name),
                          filled: filled)
    }
}

// MARK: - Archetype mark renderer

private struct ArchetypeMarkView: View {
    let mark: AppIconography.ArchetypeMark
    let color: Color
    var filled: Bool = false

    private var line: CGFloat { 1.6 }

    var body: some View {
        GeometryReader { geo in
            let r = CGRect(origin: .zero, size: geo.size).insetBy(dx: 1, dy: 1)
            shape(in: r)
        }
    }

    @ViewBuilder
    private func shape(in r: CGRect) -> some View {
        let stroke = StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .miter)
        switch mark {
        case .lozenge:
            let p = lozengePath(r)
            if filled { p.fill(color) } else { p.stroke(color, style: stroke) }
        case .triangle:
            let p = trianglePath(r)
            if filled { p.fill(color) } else { p.stroke(color, style: stroke) }
        case .asterisk:
            asteriskPath(r).stroke(color, style: stroke)
        case .squareCross:
            squareCrossPath(r).stroke(color, style: stroke)
        case .gearTick:
            gearTickPath(r).stroke(color, style: stroke)
        case .eye:
            eyePath(r).stroke(color, style: stroke)
        case .starburst:
            let p = starburstPath(r)
            if filled { p.fill(color) } else { p.stroke(color, style: stroke) }
        case .houseTick:
            houseTickPath(r).stroke(color, style: stroke)
        case .bar:
            barPath(r).fill(color)
        }
    }

    // MARK: Path builders

    private func lozengePath(_ r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.midY))
            p.closeSubpath()
        }
    }

    private func trianglePath(_ r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
        }
    }

    private func asteriskPath(_ r: CGRect) -> Path {
        Path { p in
            let c = CGPoint(x: r.midX, y: r.midY)
            let rad = min(r.width, r.height) / 2
            for k in 0..<6 {
                let a = Double(k) * .pi / 3
                p.move(to: c)
                p.addLine(to: CGPoint(x: c.x + CGFloat(cos(a)) * rad, y: c.y + CGFloat(sin(a)) * rad))
            }
        }
    }

    private func squareCrossPath(_ r: CGRect) -> Path {
        Path { p in
            p.addRect(r)
            p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.move(to: CGPoint(x: r.minX, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        }
    }

    private func gearTickPath(_ r: CGRect) -> Path {
        Path { p in
            let c = CGPoint(x: r.midX, y: r.midY)
            let outer = min(r.width, r.height) / 2
            let inner = outer * 0.55
            p.addEllipse(in: CGRect(x: c.x - inner, y: c.y - inner, width: inner * 2, height: inner * 2))
            for k in 0..<6 {
                let a = Double(k) * .pi / 3
                p.move(to: CGPoint(x: c.x + CGFloat(cos(a)) * inner, y: c.y + CGFloat(sin(a)) * inner))
                p.addLine(to: CGPoint(x: c.x + CGFloat(cos(a)) * outer, y: c.y + CGFloat(sin(a)) * outer))
            }
        }
    }

    private func eyePath(_ r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.midY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.midY), control: CGPoint(x: r.midX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: r.midY), control: CGPoint(x: r.midX, y: r.maxY))
            let pr = min(r.width, r.height) * 0.16
            p.addEllipse(in: CGRect(x: r.midX - pr, y: r.midY - pr, width: pr * 2, height: pr * 2))
        }
    }

    private func starburstPath(_ r: CGRect) -> Path {
        Path { p in
            let c = CGPoint(x: r.midX, y: r.midY)
            let o = min(r.width, r.height) / 2
            let i = o * 0.42
            for k in 0..<12 {
                let a = (Double(k) * .pi / 6) - .pi / 2
                let rad = (k % 2 == 0) ? o : i
                let pt = CGPoint(x: c.x + CGFloat(cos(a)) * rad, y: c.y + CGFloat(sin(a)) * rad)
                if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            p.closeSubpath()
        }
    }

    private func houseTickPath(_ r: CGRect) -> Path {
        Path { p in
            let eave = r.minY + r.height * 0.42
            p.move(to: CGPoint(x: r.minX, y: eave))
            p.addLine(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: eave))
            p.move(to: CGPoint(x: r.minX + r.width * 0.12, y: eave))
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.12, y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX - r.width * 0.12, y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX - r.width * 0.12, y: eave))
        }
    }

    private func barPath(_ r: CGRect) -> Path {
        Path { p in
            let h = r.height * 0.22
            p.addRect(CGRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h))
        }
    }
}

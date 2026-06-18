import SwiftUI

// MARK: - AppTexture
//
// Small opinionated primitives that make Jink read as "printed, not rendered" —
// the difference between a stock iOS app with a custom font and Jink.

// MARK: Paper grain

private struct PaperGrainOverlay: View {
    var opacity: Double = 0.018

    var body: some View {
        Canvas { ctx, size in
            // Deterministic sparse speckle — cheap, printed-paper feel.
            var rng = SystemRandomNumberGenerator()
            let dots = Int(size.width * size.height / 90)
            for _ in 0..<dots {
                let x = Double.random(in: 0...size.width, using: &rng)
                let y = Double.random(in: 0...size.height, using: &rng)
                let s = Double.random(in: 0.5...1.2, using: &rng)
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: s, height: s)),
                         with: .color(.primary))
            }
        }
        .opacity(opacity)
        .allowsHitTesting(false)
        .blendMode(.multiply)
    }
}

// MARK: Archive divider

/// A hairline rule with tiny end ticks — replaces `Divider()` on Jink surfaces.
struct ArchiveDivider: View {
    var color: Color = .primary
    var opacity: Double = 0.85

    var body: some View {
        GeometryReader { geo in
            Path { p in
                let y = geo.size.height / 2
                p.move(to: CGPoint(x: 0, y: y))
                p.addLine(to: CGPoint(x: geo.size.width, y: y))
                // end ticks
                p.move(to: CGPoint(x: 0, y: y - 2)); p.addLine(to: CGPoint(x: 0, y: y + 2))
                p.move(to: CGPoint(x: geo.size.width, y: y - 2)); p.addLine(to: CGPoint(x: geo.size.width, y: y + 2))
            }
            .stroke(color.opacity(opacity), style: StrokeStyle(lineWidth: 0.5, lineCap: .square))
        }
        .frame(height: 4)
    }
}

// MARK: Terminal frame (corner crop marks)

private struct TerminalFrameOverlay: View {
    var len: CGFloat = 8
    var weight: CGFloat = 1
    var color: Color = .primary
    var opacity: Double = 0.5

    var body: some View {
        GeometryReader { geo in
            let r = CGRect(origin: .zero, size: geo.size)
            Path { p in
                // top-leading
                p.move(to: CGPoint(x: r.minX, y: r.minY + len)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + len, y: r.minY))
                // top-trailing
                p.move(to: CGPoint(x: r.maxX - len, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + len))
                // bottom-leading
                p.move(to: CGPoint(x: r.minX, y: r.maxY - len)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX + len, y: r.maxY))
                // bottom-trailing
                p.move(to: CGPoint(x: r.maxX - len, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - len))
            }
            .stroke(color.opacity(opacity), style: StrokeStyle(lineWidth: weight, lineJoin: .miter))
        }
        .allowsHitTesting(false)
    }
}

// MARK: Modifiers

extension View {
    /// Subtle printed-paper speckle overlay.
    func paperGrain(opacity: Double = 0.018) -> some View {
        overlay(PaperGrainOverlay(opacity: opacity))
    }

    /// Film-registration corner crops around a hero card / framed region.
    func terminalFrame(len: CGFloat = 8) -> some View {
        overlay(TerminalFrameOverlay(len: len))
    }

    /// Clips the view to the postage-stamp perforated edge.
    func stampPerforation(perforationRadius: CGFloat = 4.5, inset: CGFloat = 5) -> some View {
        clipShape(PerforatedStampShape(perforationRadius: perforationRadius, inset: inset))
    }
}

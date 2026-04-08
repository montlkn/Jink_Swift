import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

/// A shared, pre-generated procedural noise texture for realistic paper grain.
private let sharedNoiseImage: Image = {
    let filter = CIFilter.randomGenerator()
    let colorSpace = CGColorSpaceCreateDeviceGray()
    let rect = CGRect(x: 0, y: 0, width: 256, height: 256)
    let context = CIContext(options: [.workingColorSpace: colorSpace])
    let cgImage = context.createCGImage(filter.outputImage!, from: rect)!
    return Image(decorative: cgImage, scale: 1, orientation: .up)
}()

/// Victorian-era postage stamp card with Japanese kamon-inspired medallion symbols.
struct VintageStampCard: View {
    let title: String
    let rarity: StampRarity
    let iconName: String
    let size: CGSize

    private var tiltDegrees: Double {
        let seed = title.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return (Double(seed % 100) / 100.0 - 0.5) * 3.0
    }

    var body: some View {
        ZStack {
            paperColor
            
            // The Printed Content
            frameLayer
                .compositingGroup()
                // Reduced blur for better legibility (simulates very subtle ink spread)
                .blur(radius: 0.3) 
                .opacity(0.92)
                .blendMode(.multiply)
                
            // Wear & Scuff Overlay: Randomly fades parts of the ink
            wearOverlay
            
            grainOverlay
        }
        // Frayed/Ripped Edge Mask: Adds irregularity to the classic perforated shape
        .mask(
            FrayedPerforatedShape(
                perforationRadius: size.width < 140 ? 4.0 : 5.5,
                seed: UInt64(title.unicodeScalars.reduce(0) { $0 + Int($1.value) })
            )
        )
        .rotationEffect(.degrees(tiltDegrees))
        .frame(width: size.width, height: size.height)
    }

    // MARK: - Colors

    var paperColor: Color {
        switch rarity {
        case .common:    return Color(red: 0.945, green: 0.918, blue: 0.873)
        case .rare:      return Color(red: 0.930, green: 0.895, blue: 0.845)
        case .epic:      return Color(red: 0.912, green: 0.912, blue: 0.922)
        case .legendary: return Color(red: 0.940, green: 0.912, blue: 0.825)
        }
    }

    var frameColor: Color {
        switch rarity {
        case .common:    return Color(red: 0.545, green: 0.200, blue: 0.235)
        case .rare:      return Color(red: 0.498, green: 0.310, blue: 0.130)
        case .epic:      return Color(red: 0.430, green: 0.430, blue: 0.450)
        case .legendary: return Color(red: 0.560, green: 0.470, blue: 0.180)
        }
    }

    var inkColor: Color { Color(red: 0.18, green: 0.16, blue: 0.16) } // Slightly more contrast for legibility

    // MARK: - Overlays

    private var grainOverlay: some View {
        sharedNoiseImage
            .resizable(resizingMode: .tile)
            .blendMode(.multiply)
            .opacity(0.12) // Slightly increased for texture without losing detail
    }
    
    /// Large, low-opacity scuff marks to simulate areas where ink has worn off
    private var wearOverlay: some View {
        Canvas { context, size in
            var rng = SeededRNG(seed: UInt64(title.unicodeScalars.reduce(42) { $0 &+ UInt64($1.value) }))
            let scuffCount = 8
            for _ in 0..<scuffCount {
                let x = rng.next() * size.width
                let y = rng.next() * size.height
                let w = rng.next() * size.width * 0.4 + 10
                let h = rng.next() * size.height * 0.3 + 5
                let rot = rng.next() * 360
                
                var path = Path()
                path.addEllipse(in: CGRect(x: -w/2, y: -h/2, width: w, height: h))
                
                var ctx = context
                ctx.translateBy(x: x, y: y)
                ctx.rotate(by: Angle.degrees(rot))
                ctx.fill(path, with: .color(paperColor.opacity(0.25)))
            }
        }
        .blendMode(.destinationOut) // "Erase" ink where scuffs are
        .compositingGroup()
    }

    // MARK: - Frame Layer

    private var frameLayer: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let isSmall = w < 140

            let margin: CGFloat    = isSmall ? 6 : 9
            let borderW: CGFloat   = isSmall ? 11 : 17
            let frameOuter = CGRect(x: margin, y: margin,
                                    width: w - margin * 2, height: h - margin * 2)
            let frameInner = frameOuter.insetBy(dx: borderW, dy: borderW)
            let medallionD: CGFloat = frameInner.width * 0.86
            let medallionR  = medallionD / 2
            let cx = w / 2
            let cy = h / 2 - (isSmall ? 4 : 6)
            
            var rng = SeededRNG(seed: UInt64(title.unicodeScalars.reduce(7) { $0 &+ UInt64($1.value) }))
            let offsetX = (rng.next() - 0.5) * 1.5 // Reduced for sharper look
            let offsetY = (rng.next() - 0.5) * 1.5

            ZStack {
                // ── Flooded border band ──────────────────────────────────────
                Canvas { ctx, _ in
                    var band = Path()
                    band.addRect(frameOuter)
                    band.addRect(frameInner)
                    ctx.fill(band, with: .color(frameColor), style: FillStyle(eoFill: true))
                    ctx.stroke(Path(frameInner),
                               with: .color(paperColor.opacity(0.35)),
                               lineWidth: isSmall ? 0.6 : 0.9)
                }

                // ── Corner crosshatch blocks ──────────────────────────────────
                Canvas { ctx, _ in
                    let sq: CGFloat = isSmall ? 8 : 12
                    let corners: [CGPoint] = [
                        CGPoint(x: frameOuter.minX,      y: frameOuter.minY),
                        CGPoint(x: frameOuter.maxX - sq, y: frameOuter.minY),
                        CGPoint(x: frameOuter.minX,      y: frameOuter.maxY - sq),
                        CGPoint(x: frameOuter.maxX - sq, y: frameOuter.maxY - sq),
                    ]
                    let spacing: CGFloat = isSmall ? 1.8 : 2.6
                    for c in corners {
                        let r = CGRect(x: c.x, y: c.y, width: sq, height: sq)
                        ctx.fill(Path(r), with: .color(paperColor.opacity(0.22)))
                        var step: CGFloat = 0
                        while step <= sq {
                            var hLine = Path()
                            hLine.move(to: CGPoint(x: c.x, y: c.y + step))
                            hLine.addLine(to: CGPoint(x: c.x + sq, y: c.y + step))
                            var vLine = Path()
                            vLine.move(to: CGPoint(x: c.x + step, y: c.y))
                            vLine.addLine(to: CGPoint(x: c.x + step, y: c.y + sq))
                            ctx.stroke(hLine, with: .color(paperColor.opacity(0.45)), lineWidth: 0.5)
                            ctx.stroke(vLine, with: .color(paperColor.opacity(0.45)), lineWidth: 0.5)
                            step += spacing
                        }
                        ctx.stroke(Path(r), with: .color(paperColor.opacity(0.35)), lineWidth: 0.6)
                    }
                }

                // ── Mid-edge scroll squares ───────────────────────────────────
                Canvas { ctx, _ in
                    let sq: CGFloat = isSmall ? 10 : 15
                    let mids: [CGPoint] = [
                        CGPoint(x: frameOuter.midX - sq/2, y: frameOuter.minY),
                        CGPoint(x: frameOuter.midX - sq/2, y: frameOuter.maxY - sq),
                        CGPoint(x: frameOuter.minX,        y: frameOuter.midY - sq/2),
                        CGPoint(x: frameOuter.maxX - sq,   y: frameOuter.midY - sq/2),
                    ]
                    for origin in mids {
                        let r = CGRect(x: origin.x, y: origin.y, width: sq, height: sq)
                        ctx.fill(Path(r), with: .color(frameColor))
                        let cr = sq * 0.26
                        let oval = CGRect(x: r.midX - cr, y: r.midY - cr, width: cr*2, height: cr*2)
                        ctx.stroke(Path(ellipseIn: oval),
                                   with: .color(paperColor.opacity(0.45)),
                                   lineWidth: isSmall ? 0.6 : 0.9)
                    }
                }

                // ── Inner ruled line ──────────────────────────────────────────
                Canvas { ctx, _ in
                    let inset: CGFloat = isSmall ? 2.5 : 4
                    ctx.stroke(Path(frameInner.insetBy(dx: inset, dy: inset)),
                               with: .color(frameColor.opacity(0.4)),
                               lineWidth: isSmall ? 0.6 : 0.8)
                }

                // ── Medallion ─────────────────────────────────────────────────
                ZStack {
                    Circle()
                        .fill(inkColor)
                        .frame(width: medallionD, height: medallionD)

                    Circle()
                        .fill(paperColor)
                        .frame(width: medallionD - (isSmall ? 4 : 6),
                               height: medallionD - (isSmall ? 4 : 6))

                    KamonSymbol(iconName: iconName, rarity: rarity, inkColor: inkColor)
                        .frame(width: medallionD * 0.58, height: medallionD * 0.58)
                        .overlay {
                            // Intaglio horizontal line pattern
                            Canvas { ctx, size in
                                let step: CGFloat = isSmall ? 1.8 : 2.4 // Increased step for better legibility
                                var y: CGFloat = 0
                                while y < size.height {
                                    var path = Path()
                                    path.move(to: CGPoint(x: 0, y: y))
                                    path.addLine(to: CGPoint(x: size.width, y: y))
                                    ctx.stroke(path, with: .color(.black), lineWidth: isSmall ? 0.5 : 0.7)
                                    y += step
                                }
                            }
                            .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                        .clipShape(Circle())

                    Circle()
                        .stroke(inkColor.opacity(0.6),
                                style: StrokeStyle(lineWidth: isSmall ? 0.6 : 0.9,
                                                  dash: [isSmall ? 1.5 : 2.5, isSmall ? 1.5 : 2.0]))
                        .frame(width: medallionD - (isSmall ? 7 : 11),
                               height: medallionD - (isSmall ? 7 : 11))
                }
                .position(x: cx, y: cy)
                .offset(x: offsetX, y: offsetY)

                // ── Arc texts ─────────────────────────────────────────────────
                arcText(
                    text: "POSTAGE & REVENUE",
                    radius: medallionR + (isSmall ? 5 : 8),
                    fontSize: isSmall ? 5.2 : 7.2,
                    startAngle: -155, endAngle: -25,
                    center: CGPoint(x: cx, y: cy)
                )
                arcText(
                    text: title.uppercased(),
                    radius: medallionR + (isSmall ? 5 : 8),
                    fontSize: isSmall ? 5.2 : 7.2,
                    startAngle: 25, endAngle: 155,
                    center: CGPoint(x: cx, y: cy)
                )
            }
        }
    }

    // MARK: - Arc Text

    private func arcText(
        text: String,
        radius: CGFloat,
        fontSize: CGFloat,
        startAngle: Double,
        endAngle: Double,
        center: CGPoint
    ) -> some View {
        let chars = Array(text)
        guard !chars.isEmpty else { return AnyView(EmptyView()) }
        let step = (endAngle - startAngle) / Double(max(chars.count - 1, 1))
        return AnyView(ZStack {
            ForEach(Array(chars.enumerated()), id: \.offset) { i, char in
                let deg = startAngle + step * Double(i)
                let rad = deg * .pi / 180
                Text(String(char))
                    .font(.system(size: fontSize, weight: .black, design: .serif)) // Black weight for better legibility
                    .foregroundStyle(inkColor)
                    .rotationEffect(.degrees(deg + 90))
                    .position(x: center.x + radius * cos(rad),
                              y: center.y + radius * sin(rad))
            }
        })
    }
}

// MARK: - Architectural Symbol

struct KamonSymbol: View {
    let iconName: String
    let rarity: StampRarity
    let inkColor: Color

    var body: some View {
        Canvas { ctx, size in
            let cx = size.width / 2
            let cy = size.height / 2
            let r = min(cx, cy) * 0.88
            if rarity == .legendary {
                drawCathedralFacade(ctx: ctx, cx: cx, cy: cy, r: r)
                return
            }
            switch symbolType {
            case .keystone:     drawKeystone(ctx: ctx, cx: cx, cy: cy, r: r)
            case .colonnade:    drawColonnade(ctx: ctx, cx: cx, cy: cy, r: r)
            case .spire:        drawSpire(ctx: ctx, cx: cx, cy: cy, r: r)
            case .roseWindow:   drawRoseWindow(ctx: ctx, cx: cx, cy: cy, r: r)
            case .dome:         drawDome(ctx: ctx, cx: cx, cy: cy, r: r)
            case .compassRose:  drawCompassRose(ctx: ctx, cx: cx, cy: cy, r: r)
            case .oculus:       drawOculus(ctx: ctx, cx: cx, cy: cy, r: r)
            case .grid:         drawGrid(ctx: ctx, cx: cx, cy: cy, r: r)
            }
        }
    }

    private enum SymbolType {
        case keystone, colonnade, spire, roseWindow, dome, compassRose, oculus, grid
    }

    private var symbolType: SymbolType {
        let n = iconName.lowercased()
        if n.contains("camera") || n.contains("viewfinder") || n.contains("first") || n.contains("scan") { return .keystone }
        if n.contains("walk") || n.contains("figure") || n.contains("travel") { return .colonnade }
        if n.contains("flame") || n.contains("streak") { return .spire }
        if n.contains("eye") || n.contains("style") || n.contains("explorer") { return .roseWindow }
        if n.contains("star") || n.contains("collection") || n.contains("champion") { return .dome }
        if n.contains("flag") || n.contains("milestone") { return .compassRose }
        if n.contains("sun") || n.contains("horizon") || n.contains("dawn") { return .oculus }
        return .grid
    }

    private func fill(_ ctx: GraphicsContext, _ path: Path) { ctx.fill(path, with: .color(inkColor)) }
    private func stroke(_ ctx: GraphicsContext, _ path: Path, lw: CGFloat) { ctx.stroke(path, with: .color(inkColor), lineWidth: lw) }

    private func drawKeystone(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let lw = r * 0.14
        var arch = Path()
        arch.addArc(center: CGPoint(x: cx, y: cy + r * 0.15), radius: r * 0.70, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        arch.addLine(to: CGPoint(x: cx + r * 0.70, y: cy + r * 0.65))
        arch.move(to: CGPoint(x: cx - r * 0.70, y: cy + r * 0.15))
        arch.addLine(to: CGPoint(x: cx - r * 0.70, y: cy + r * 0.65))
        stroke(ctx, arch, lw: lw)
        var stone = Path()
        let kw = r * 0.22
        stone.move(to: CGPoint(x: cx, y: cy - r * 0.50))
        stone.addLine(to: CGPoint(x: cx - kw * 0.6, y: cy - r * 0.20))
        stone.addLine(to: CGPoint(x: cx + kw * 0.6, y: cy - r * 0.20))
        stone.closeSubpath()
        fill(ctx, stone)
        var base = Path()
        base.move(to: CGPoint(x: cx - r * 0.82, y: cy + r * 0.65))
        base.addLine(to: CGPoint(x: cx + r * 0.82, y: cy + r * 0.65))
        stroke(ctx, base, lw: lw * 0.8)
    }

    private func drawColonnade(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let cols = 4
        let colW = r * 0.13
        let colH = r * 1.10
        let spacing = r * 0.38
        let startX = cx - spacing * CGFloat(cols - 1) / 2
        let baseY = cy + r * 0.62
        let capH = r * 0.10
        for i in 0..<cols {
            let x = startX + CGFloat(i) * spacing
            var shaft = Path(); shaft.addRect(CGRect(x: x - colW/2, y: baseY - colH, width: colW, height: colH - capH)); fill(ctx, shaft)
            var cap = Path(); cap.addRect(CGRect(x: x - colW, y: baseY - colH, width: colW * 2, height: capH)); fill(ctx, cap)
            var base = Path(); base.addRect(CGRect(x: x - colW, y: baseY - capH, width: colW * 2, height: capH)); fill(ctx, base)
        }
        var beam = Path(); beam.addRect(CGRect(x: cx - r * 0.82, y: baseY - colH - capH, width: r * 1.64, height: capH * 1.2)); fill(ctx, beam)
        var sty = Path(); sty.move(to: CGPoint(x: cx - r * 0.85, y: baseY)); sty.addLine(to: CGPoint(x: cx + r * 0.85, y: baseY)); stroke(ctx, sty, lw: r * 0.12)
    }

    private func drawSpire(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let lw = r * 0.10
        var spire = Path(); spire.move(to: CGPoint(x: cx, y: cy - r)); spire.addLine(to: CGPoint(x: cx - r * 0.28, y: cy + r * 0.70)); spire.addLine(to: CGPoint(x: cx + r * 0.28, y: cy + r * 0.70)); spire.closeSubpath(); fill(ctx, spire)
        var cross = Path(); cross.move(to: CGPoint(x: cx - r * 0.45, y: cy - r * 0.10)); cross.addLine(to: CGPoint(x: cx + r * 0.45, y: cy - r * 0.10)); stroke(ctx, cross, lw: lw * 1.4)
    }

    private func drawRoseWindow(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let petalCount = 8
        var outerRing = Path(); outerRing.addEllipse(in: CGRect(x: cx-r, y: cy-r, width: r*2, height: r*2)); outerRing.addEllipse(in: CGRect(x: cx-r*0.88, y: cy-r*0.88, width: r*1.76, height: r*1.76)); ctx.fill(outerRing, with: .color(inkColor), style: FillStyle(eoFill: true))
        for i in 0..<petalCount {
            let angle = Double(i) * (360.0 / Double(petalCount)) * .pi / 180.0
            let px = cx + CGFloat(cos(angle)) * r * 0.58; let py = cy + CGFloat(sin(angle)) * r * 0.58; let petalR = r * 0.22
            var petal = Path(); petal.addEllipse(in: CGRect(x: px - petalR, y: py - petalR, width: petalR*2, height: petalR*2)); fill(ctx, petal)
        }
        for i in 0..<petalCount {
            let angle = Double(i) * (360.0 / Double(petalCount)) * .pi / 180.0
            var spoke = Path(); spoke.move(to: CGPoint(x: cx + CGFloat(cos(angle)) * r * 0.22, y: cy + CGFloat(sin(angle)) * r * 0.22)); spoke.addLine(to: CGPoint(x: cx + CGFloat(cos(angle)) * r * 0.36, y: cy + CGFloat(sin(angle)) * r * 0.36)); stroke(ctx, spoke, lw: r * 0.07)
        }
        var hub = Path(); hub.addEllipse(in: CGRect(x: cx - r*0.20, y: cy - r*0.20, width: r*0.40, height: r*0.40)); fill(ctx, hub)
    }

    private func drawDome(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let lw = r * 0.09
        var dome = Path(); dome.move(to: CGPoint(x: cx - r * 0.78, y: cy + r * 0.10)); dome.addArc(center: CGPoint(x: cx, y: cy + r * 0.10), radius: r * 0.78, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false); dome.closeSubpath(); fill(ctx, dome)
        var drum = Path(); drum.addRect(CGRect(x: cx - r * 0.65, y: cy + r * 0.10, width: r * 1.30, height: r * 0.22)); fill(ctx, drum)
        var axis = Path(); axis.move(to: CGPoint(x: cx, y: cy - r * 0.72)); axis.addLine(to: CGPoint(x: cx, y: cy + r * 0.32)); stroke(ctx, axis, lw: lw * 0.6)
        var lantern = Path(); lantern.addEllipse(in: CGRect(x: cx - r*0.10, y: cy - r*0.82, width: r*0.20, height: r*0.20)); fill(ctx, lantern)
        var base = Path(); base.move(to: CGPoint(x: cx - r * 0.88, y: cy + r * 0.32)); base.addLine(to: CGPoint(x: cx + r * 0.88, y: cy + r * 0.32)); stroke(ctx, base, lw: lw * 1.2)
    }

    private func drawCompassRose(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        var star = Path()
        for i in 0..<16 {
            let angle = Double(i) * (360.0 / 16.0) * .pi / 180.0 - .pi / 2; let dist: CGFloat = i % 2 == 0 ? r * 0.92 : r * 0.42; let pt = CGPoint(x: cx + CGFloat(cos(angle)) * dist, y: cy + CGFloat(sin(angle)) * dist)
            i == 0 ? star.move(to: pt) : star.addLine(to: pt)
        }
        star.closeSubpath(); fill(ctx, star)
        var inner = Path(); inner.addEllipse(in: CGRect(x: cx - r*0.26, y: cy - r*0.26, width: r*0.52, height: r*0.52)); inner.addEllipse(in: CGRect(x: cx - r*0.12, y: cy - r*0.12, width: r*0.24, height: r*0.24)); ctx.fill(inner, with: .color(inkColor), style: FillStyle(eoFill: true))
        var dot = Path(); dot.addEllipse(in: CGRect(x: cx - r*0.06, y: cy - r*0.06, width: r*0.12, height: r*0.12)); fill(ctx, dot)
    }

    private func drawOculus(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let innerR = r * 0.52; var ring = Path(); ring.addEllipse(in: CGRect(x: cx-r, y: cy-r, width: r*2, height: r*2)); ring.addEllipse(in: CGRect(x: cx-innerR, y: cy-innerR, width: innerR*2, height: innerR*2)); ctx.fill(ring, with: .color(inkColor), style: FillStyle(eoFill: true))
    }

    private func drawGrid(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let lw = r * 0.08; let lines = 3; let step = r * 1.6 / CGFloat(lines + 1); let left = cx - r * 0.80; let right = cx + r * 0.80; let top = cy - r * 0.80; let bottom = cy + r * 0.80
        for i in 1...lines {
            let offset = -r * 0.80 + step * CGFloat(i)
            var h = Path(); h.move(to: CGPoint(x: left, y: cy + offset)); h.addLine(to: CGPoint(x: right, y: cy + offset)); stroke(ctx, h, lw: lw)
            var v = Path(); v.move(to: CGPoint(x: cx + offset, y: top)); v.addLine(to: CGPoint(x: cx + offset, y: bottom)); stroke(ctx, v, lw: lw)
        }
        var border = Path(); border.addRect(CGRect(x: left, y: top, width: right - left, height: bottom - top)); stroke(ctx, border, lw: lw * 1.4)
    }

    private func drawCathedralFacade(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let lw = r * 0.07; let baseY = cy + r * 0.90; let facadeW = r * 1.60; let facadeH = r * 1.70
        let towerW = r * 0.30; let towerH = r * 1.50
        for side: CGFloat in [-1, 1] {
            let tx = cx + side * (facadeW / 2 - towerW / 2)
            var tower = Path(); tower.addRect(CGRect(x: tx - towerW/2, y: baseY - towerH, width: towerW, height: towerH)); fill(ctx, tower)
            var spire = Path(); spire.move(to: CGPoint(x: tx, y: baseY - towerH - r * 0.28)); spire.addLine(to: CGPoint(x: tx - towerW * 0.55, y: baseY - towerH)); spire.addLine(to: CGPoint(x: tx + towerW * 0.55, y: baseY - towerH)); spire.closeSubpath(); fill(ctx, spire)
            for row in 0..<2 {
                var win = Path(); let wy = baseY - towerH * 0.35 - CGFloat(row) * towerH * 0.30; win.addRect(CGRect(x: tx - towerW*0.22, y: wy - r*0.08, width: towerW*0.44, height: r*0.16)); ctx.stroke(win, with: .color(inkColor), lineWidth: lw)
            }
        }
        let naveW = facadeW - towerW * 2; var nave = Path(); nave.addRect(CGRect(x: cx - naveW/2, y: baseY - facadeH * 0.72, width: naveW, height: facadeH * 0.72)); fill(ctx, nave)
        var portalGroup = Path(); portalGroup.addRect(CGRect(x: cx - naveW/2, y: baseY - facadeH * 0.72, width: naveW, height: facadeH * 0.72)); let archW = naveW * 0.52; let archH = naveW * 0.70; let archBase = baseY - r * 0.04
        let archCx1 = cx - archW * 0.25; let archCx2 = cx + archW * 0.25; let archR = archW * 0.65
        portalGroup.addArc(center: CGPoint(x: archCx1, y: archBase - archH * 0.30), radius: archR, startAngle: .degrees(30), endAngle: .degrees(150), clockwise: true)
        portalGroup.addArc(center: CGPoint(x: archCx2, y: archBase - archH * 0.30), radius: archR, startAngle: .degrees(30), endAngle: .degrees(150), clockwise: false)
        ctx.fill(portalGroup, with: .color(inkColor), style: FillStyle(eoFill: true))
        let roseY = cy - r * 0.22; let roseR = r * 0.22
        for i in 0..<8 {
            let angle = Double(i) * 45.0 * .pi / 180.0; let px = cx + CGFloat(cos(angle)) * roseR * 0.62; let py = roseY + CGFloat(sin(angle)) * roseR * 0.62; var petal = Path(); petal.addEllipse(in: CGRect(x: px - roseR*0.28, y: py - roseR*0.28, width: roseR*0.56, height: roseR*0.56)); fill(ctx, petal)
        }
        var roseHub = Path(); roseHub.addEllipse(in: CGRect(x: cx - roseR*0.22, y: roseY - roseR*0.22, width: roseR*0.44, height: roseR*0.44)); fill(ctx, roseHub)
        var roseRing = Path(); roseRing.addEllipse(in: CGRect(x: cx - roseR, y: roseY - roseR, width: roseR*2, height: roseR*2)); ctx.stroke(roseRing, with: .color(inkColor), lineWidth: lw * 1.2)
    }
}

// MARK: - Frayed Shape

/// Perforated stamp shape with microscopic random variations along the edge to simulate frayed/worn paper fibers.
struct FrayedPerforatedShape: Shape {
    var perforationRadius: CGFloat
    var seed: UInt64
    
    func path(in rect: CGRect) -> Path {
        let baseShape = PerforatedStampShape(perforationRadius: perforationRadius)
        let base = baseShape.path(in: rect)
        
        var frayedPath = Path()
        var rng = SeededRNG(seed: seed)
        
        base.forEach { element in
            switch element {
            case .move(let to): frayedPath.move(to: to)
            case .line(let to): addFrayedLine(from: frayedPath.currentPoint ?? .zero, to: to, into: &frayedPath, rng: &rng)
            case .curve(let to, _, _): addFrayedLine(from: frayedPath.currentPoint ?? .zero, to: to, into: &frayedPath, rng: &rng)
            case .quadCurve(let to, _): addFrayedLine(from: frayedPath.currentPoint ?? .zero, to: to, into: &frayedPath, rng: &rng)
            case .closeSubpath: frayedPath.closeSubpath()
            }
        }
        return frayedPath
    }
    
    private func addFrayedLine(from: CGPoint, to: CGPoint, into path: inout Path, rng: inout SeededRNG) {
        let dist = sqrt(pow(to.x - from.x, 2) + pow(to.y - from.y, 2))
        let segments = max(1, Int(dist / 1.5))
        for i in 1...segments {
            let t = CGFloat(i) / CGFloat(segments)
            let x = from.x + (to.x - from.x) * t
            let y = from.y + (to.y - from.y) * t
            let jitter = (rng.next() - 0.5) * 1.2
            let rip = rng.next() < 0.05 ? (rng.next() * 2.0) : 0
            path.addLine(to: CGPoint(x: x + jitter + rip, y: y + jitter + rip))
        }
    }
}

// MARK: - Seeded RNG

private struct SeededRNG {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((state >> 33)) / CGFloat(UInt32.max)
    }
}

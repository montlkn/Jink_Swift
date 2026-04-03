import SwiftUI

/// Victorian-era postage stamp card with Japanese kamon-inspired medallion symbols.
/// Matches classic British "Postage & Revenue" intaglio printing:
/// - Flooded ink border band with corner crosshatch blocks and mid-edge scroll squares
/// - Large central medallion with geometric kamon symbol in ink on paper
/// - Bold serif arc text: "POSTAGE & REVENUE" top, stamp title bottom
/// - Perforated scallop border
struct VintageStampCard: View {
    let title: String
    let rarity: StampRarity
    let iconName: String    // used for kamon symbol selection
    let size: CGSize

    private var tiltDegrees: Double {
        let seed = title.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return (Double(seed % 100) / 100.0 - 0.5) * 3.0
    }

    var body: some View {
        ZStack {
            paperColor
            frameLayer
            grainOverlay
        }
        .clipShape(PerforatedStampShape(perforationRadius: size.width < 140 ? 4.0 : 5.5))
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

    var inkColor: Color { Color.black }

    // MARK: - Grain

    private var grainOverlay: some View {
        Canvas { context, size in
            var rng = SeededRNG(seed: UInt64(title.unicodeScalars.reduce(7) { $0 &+ UInt64($1.value) }))
            let count = Int(size.width * size.height / 14)
            for _ in 0..<count {
                let x = rng.next() * size.width
                let y = rng.next() * size.height
                let r = rng.next() * 0.8 + 0.2
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                             with: .color(.black.opacity(0.05)))
            }
        }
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

            ZStack {
                // ── Flooded border band ──────────────────────────────────────
                Canvas { ctx, _ in
                    var band = Path()
                    band.addRect(frameOuter)
                    band.addRect(frameInner)
                    ctx.fill(band, with: .color(frameColor), style: FillStyle(eoFill: true))
                    ctx.stroke(Path(frameInner),
                               with: .color(paperColor.opacity(0.3)),
                               lineWidth: isSmall ? 0.5 : 0.8)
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
                            ctx.stroke(hLine, with: .color(paperColor.opacity(0.45)), lineWidth: 0.4)
                            ctx.stroke(vLine, with: .color(paperColor.opacity(0.45)), lineWidth: 0.4)
                            step += spacing
                        }
                        ctx.stroke(Path(r), with: .color(paperColor.opacity(0.35)), lineWidth: 0.5)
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
                                   lineWidth: isSmall ? 0.5 : 0.8)
                    }
                }

                // ── Inner ruled line ──────────────────────────────────────────
                Canvas { ctx, _ in
                    let inset: CGFloat = isSmall ? 2.5 : 4
                    ctx.stroke(Path(frameInner.insetBy(dx: inset, dy: inset)),
                               with: .color(frameColor.opacity(0.35)),
                               lineWidth: isSmall ? 0.5 : 0.7)
                }

                // ── Medallion ─────────────────────────────────────────────────
                ZStack {
                    // Outer ink ring
                    Circle()
                        .fill(inkColor)
                        .frame(width: medallionD, height: medallionD)

                    // Inner paper field
                    Circle()
                        .fill(paperColor)
                        .frame(width: medallionD - (isSmall ? 4 : 6),
                               height: medallionD - (isSmall ? 4 : 6))

                    // Kamon symbol
                    KamonSymbol(iconName: iconName, rarity: rarity, inkColor: inkColor)
                        .frame(width: medallionD * 0.58, height: medallionD * 0.58)
                        .clipShape(Circle())

                    // Dotted inner ring
                    Circle()
                        .stroke(inkColor.opacity(0.55),
                                style: StrokeStyle(lineWidth: isSmall ? 0.5 : 0.8,
                                                  dash: [isSmall ? 1.5 : 2.5, isSmall ? 1.5 : 2.0]))
                        .frame(width: medallionD - (isSmall ? 7 : 11),
                               height: medallionD - (isSmall ? 7 : 11))
                }
                .position(x: cx, y: cy)

                // ── Arc texts ─────────────────────────────────────────────────
                arcText(
                    text: "POSTAGE & REVENUE",
                    radius: medallionR + (isSmall ? 5 : 8),
                    fontSize: isSmall ? 5.0 : 7.0,
                    startAngle: -155, endAngle: -25,
                    center: CGPoint(x: cx, y: cy)
                )
                arcText(
                    text: title.uppercased(),
                    radius: medallionR + (isSmall ? 5 : 8),
                    fontSize: isSmall ? 5.0 : 7.0,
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
                    .font(.system(size: fontSize, weight: .bold, design: .serif))
                    .foregroundStyle(Color.black)
                    .rotationEffect(.degrees(deg + 90))
                    .position(x: center.x + radius * cos(rad),
                              y: center.y + radius * sin(rad))
            }
        })
    }
}

// MARK: - Architectural Symbol

/// Architecturally-inspired geometric symbols. Symbol type matches stamp theme.
/// Complexity scales with rarity: Common = simple, Legendary = cathedral facade.
struct KamonSymbol: View {
    let iconName: String
    let rarity: StampRarity
    let inkColor: Color

    var body: some View {
        Canvas { ctx, size in
            let cx = size.width / 2
            let cy = size.height / 2
            let r = min(cx, cy) * 0.88

            // Legendary always draws cathedral facade regardless of slug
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

    private func fill(_ ctx: GraphicsContext, _ path: Path) {
        ctx.fill(path, with: .color(inkColor))
    }
    private func stroke(_ ctx: GraphicsContext, _ path: Path, lw: CGFloat) {
        ctx.stroke(path, with: .color(inkColor), lineWidth: lw)
    }

    // ── Common: Keystone arch — single bold arch shape ─────────────────────
    private func drawKeystone(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let lw = r * 0.14
        // Semicircular arch
        var arch = Path()
        arch.addArc(center: CGPoint(x: cx, y: cy + r * 0.15),
                    radius: r * 0.70, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        arch.addLine(to: CGPoint(x: cx + r * 0.70, y: cy + r * 0.65))
        arch.move(to: CGPoint(x: cx - r * 0.70, y: cy + r * 0.15))
        arch.addLine(to: CGPoint(x: cx - r * 0.70, y: cy + r * 0.65))
        stroke(ctx, arch, lw: lw)
        // Keystone wedge at crown
        var stone = Path()
        let kw = r * 0.22
        stone.move(to: CGPoint(x: cx, y: cy - r * 0.50))
        stone.addLine(to: CGPoint(x: cx - kw * 0.6, y: cy - r * 0.20))
        stone.addLine(to: CGPoint(x: cx + kw * 0.6, y: cy - r * 0.20))
        stone.closeSubpath()
        fill(ctx, stone)
        // Base line
        var base = Path()
        base.move(to: CGPoint(x: cx - r * 0.82, y: cy + r * 0.65))
        base.addLine(to: CGPoint(x: cx + r * 0.82, y: cy + r * 0.65))
        stroke(ctx, base, lw: lw * 0.8)
    }

    // ── Rare: Colonnade — 4 columns with base + cap ────────────────────────
    private func drawColonnade(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let cols = 4
        let colW = r * 0.13
        let colH = r * 1.10
        let spacing = r * 0.38
        let startX = cx - spacing * CGFloat(cols - 1) / 2
        let baseY = cy + r * 0.62
        let capH = r * 0.10
        let lw = r * 0.06

        for i in 0..<cols {
            let x = startX + CGFloat(i) * spacing
            // Shaft
            var shaft = Path()
            shaft.addRect(CGRect(x: x - colW/2, y: baseY - colH, width: colW, height: colH - capH))
            fill(ctx, shaft)
            // Capital (wider top)
            var cap = Path()
            cap.addRect(CGRect(x: x - colW, y: baseY - colH, width: colW * 2, height: capH))
            fill(ctx, cap)
            // Base (wider bottom)
            var base = Path()
            base.addRect(CGRect(x: x - colW, y: baseY - capH, width: colW * 2, height: capH))
            fill(ctx, base)
        }
        // Entablature beam across top
        var beam = Path()
        beam.addRect(CGRect(x: cx - r * 0.82, y: baseY - colH - capH, width: r * 1.64, height: capH * 1.2))
        fill(ctx, beam)
        // Stylobate base line
        var sty = Path()
        sty.move(to: CGPoint(x: cx - r * 0.85, y: baseY))
        sty.addLine(to: CGPoint(x: cx + r * 0.85, y: baseY))
        stroke(ctx, sty, lw: lw * 2)
    }

    // ── Common: Spire — gothic pointed form with one cross-bar ────────────
    private func drawSpire(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let lw = r * 0.10
        // Spire body
        var spire = Path()
        spire.move(to: CGPoint(x: cx, y: cy - r))
        spire.addLine(to: CGPoint(x: cx - r * 0.28, y: cy + r * 0.70))
        spire.addLine(to: CGPoint(x: cx + r * 0.28, y: cy + r * 0.70))
        spire.closeSubpath()
        fill(ctx, spire)
        // Cross-bar
        var cross = Path()
        cross.move(to: CGPoint(x: cx - r * 0.45, y: cy - r * 0.10))
        cross.addLine(to: CGPoint(x: cx + r * 0.45, y: cy - r * 0.10))
        stroke(ctx, cross, lw: lw * 1.4)
    }

    // ── Epic: Rose Window — radial petals + outer ring + inner hub ─────────
    private func drawRoseWindow(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let petalCount = 8
        let lw = r * 0.07

        // Outer ring
        var outerRing = Path()
        outerRing.addEllipse(in: CGRect(x: cx-r, y: cy-r, width: r*2, height: r*2))
        outerRing.addEllipse(in: CGRect(x: cx-r*0.88, y: cy-r*0.88, width: r*1.76, height: r*1.76))
        ctx.fill(outerRing, with: .color(inkColor), style: FillStyle(eoFill: true))

        // Radial petals
        for i in 0..<petalCount {
            let angle = Double(i) * (360.0 / Double(petalCount)) * .pi / 180.0
            let px = cx + CGFloat(cos(angle)) * r * 0.58
            let py = cy + CGFloat(sin(angle)) * r * 0.58
            let petalR = r * 0.22
            var petal = Path()
            petal.addEllipse(in: CGRect(x: px - petalR, y: py - petalR, width: petalR*2, height: petalR*2))
            fill(ctx, petal)
        }

        // Spoke lines
        for i in 0..<petalCount {
            let angle = Double(i) * (360.0 / Double(petalCount)) * .pi / 180.0
            var spoke = Path()
            spoke.move(to: CGPoint(x: cx + CGFloat(cos(angle)) * r * 0.22,
                                   y: cy + CGFloat(sin(angle)) * r * 0.22))
            spoke.addLine(to: CGPoint(x: cx + CGFloat(cos(angle)) * r * 0.36,
                                      y: cy + CGFloat(sin(angle)) * r * 0.36))
            stroke(ctx, spoke, lw: lw)
        }

        // Inner hub
        var hub = Path()
        hub.addEllipse(in: CGRect(x: cx - r*0.20, y: cy - r*0.20, width: r*0.40, height: r*0.40))
        fill(ctx, hub)
    }

    // ── Rare: Dome — hemisphere arc + vertical axis + lantern cap ──────────
    private func drawDome(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let lw = r * 0.09

        // Dome arc (filled semicircle)
        var dome = Path()
        dome.move(to: CGPoint(x: cx - r * 0.78, y: cy + r * 0.10))
        dome.addArc(center: CGPoint(x: cx, y: cy + r * 0.10),
                    radius: r * 0.78, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        dome.closeSubpath()
        fill(ctx, dome)

        // Drum rectangle below dome
        var drum = Path()
        drum.addRect(CGRect(x: cx - r * 0.65, y: cy + r * 0.10, width: r * 1.30, height: r * 0.22))
        fill(ctx, drum)

        // Central vertical axis
        var axis = Path()
        axis.move(to: CGPoint(x: cx, y: cy - r * 0.72))
        axis.addLine(to: CGPoint(x: cx, y: cy + r * 0.32))
        stroke(ctx, axis, lw: lw * 0.6)

        // Lantern cap circle at apex
        var lantern = Path()
        lantern.addEllipse(in: CGRect(x: cx - r*0.10, y: cy - r*0.82, width: r*0.20, height: r*0.20))
        fill(ctx, lantern)

        // Base line
        var base = Path()
        base.move(to: CGPoint(x: cx - r * 0.88, y: cy + r * 0.32))
        base.addLine(to: CGPoint(x: cx + r * 0.88, y: cy + r * 0.32))
        stroke(ctx, base, lw: lw * 1.2)
    }

    // ── Epic: Compass Rose — 8-point star + inner circle ──────────────────
    private func drawCompassRose(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        // 8-point star: alternate long and short points
        var star = Path()
        for i in 0..<16 {
            let angle = Double(i) * (360.0 / 16.0) * .pi / 180.0 - .pi / 2
            let dist: CGFloat = i % 2 == 0 ? r * 0.92 : r * 0.42
            let pt = CGPoint(x: cx + CGFloat(cos(angle)) * dist,
                             y: cy + CGFloat(sin(angle)) * dist)
            i == 0 ? star.move(to: pt) : star.addLine(to: pt)
        }
        star.closeSubpath()
        fill(ctx, star)

        // Inner circle cutout
        var inner = Path()
        inner.addEllipse(in: CGRect(x: cx - r*0.26, y: cy - r*0.26, width: r*0.52, height: r*0.52))
        inner.addEllipse(in: CGRect(x: cx - r*0.12, y: cy - r*0.12, width: r*0.24, height: r*0.24))
        ctx.fill(inner, with: .color(inkColor), style: FillStyle(eoFill: true))

        // Centre dot
        var dot = Path()
        dot.addEllipse(in: CGRect(x: cx - r*0.06, y: cy - r*0.06, width: r*0.12, height: r*0.12))
        fill(ctx, dot)
    }

    // ── Common: Oculus — thick ring (Pantheon oculus) ─────────────────────
    private func drawOculus(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let innerR = r * 0.52
        var ring = Path()
        ring.addEllipse(in: CGRect(x: cx-r, y: cy-r, width: r*2, height: r*2))
        ring.addEllipse(in: CGRect(x: cx-innerR, y: cy-innerR, width: innerR*2, height: innerR*2))
        ctx.fill(ring, with: .color(inkColor), style: FillStyle(eoFill: true))
    }

    // ── Common: Grid — architectural plan grid ────────────────────────────
    private func drawGrid(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let lw = r * 0.08
        let lines = 3
        let step = r * 1.6 / CGFloat(lines + 1)
        let left = cx - r * 0.80
        let right = cx + r * 0.80
        let top = cy - r * 0.80
        let bottom = cy + r * 0.80

        for i in 1...lines {
            let offset = -r * 0.80 + step * CGFloat(i)
            var h = Path()
            h.move(to: CGPoint(x: left, y: cy + offset))
            h.addLine(to: CGPoint(x: right, y: cy + offset))
            stroke(ctx, h, lw: lw)
            var v = Path()
            v.move(to: CGPoint(x: cx + offset, y: top))
            v.addLine(to: CGPoint(x: cx + offset, y: bottom))
            stroke(ctx, v, lw: lw)
        }
        // Outer border
        var border = Path()
        border.addRect(CGRect(x: left, y: top, width: right - left, height: bottom - top))
        stroke(ctx, border, lw: lw * 1.4)
    }

    // ── Legendary: Cathedral Facade ───────────────────────────────────────
    private func drawCathedralFacade(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let lw = r * 0.07
        let baseY = cy + r * 0.90
        let facadeW = r * 1.60
        let facadeH = r * 1.70

        // Two flanking towers
        let towerW = r * 0.30
        let towerH = r * 1.50
        for side: CGFloat in [-1, 1] {
            let tx = cx + side * (facadeW / 2 - towerW / 2)
            // Tower body
            var tower = Path()
            tower.addRect(CGRect(x: tx - towerW/2, y: baseY - towerH, width: towerW, height: towerH))
            fill(ctx, tower)
            // Tower spire
            var spire = Path()
            spire.move(to: CGPoint(x: tx, y: baseY - towerH - r * 0.28))
            spire.addLine(to: CGPoint(x: tx - towerW * 0.55, y: baseY - towerH))
            spire.addLine(to: CGPoint(x: tx + towerW * 0.55, y: baseY - towerH))
            spire.closeSubpath()
            fill(ctx, spire)
            // Tower windows (2 small rects)
            for row in 0..<2 {
                var win = Path()
                let wy = baseY - towerH * 0.35 - CGFloat(row) * towerH * 0.30
                win.addRect(CGRect(x: tx - towerW*0.22, y: wy - r*0.08, width: towerW*0.44, height: r*0.16))
                ctx.fill(win, with: .color(inkColor.opacity(0.0)))
                ctx.stroke(win, with: .color(inkColor), lineWidth: lw)
            }
        }

        // Central nave body
        let naveW = facadeW - towerW * 2
        var nave = Path()
        nave.addRect(CGRect(x: cx - naveW/2, y: baseY - facadeH * 0.72, width: naveW, height: facadeH * 0.72))
        fill(ctx, nave)

        // Central pointed arch portal (cut out of nave with eo-fill)
        var portalGroup = Path()
        portalGroup.addRect(CGRect(x: cx - naveW/2, y: baseY - facadeH * 0.72, width: naveW, height: facadeH * 0.72))
        let archW = naveW * 0.52
        let archH = naveW * 0.70
        let archBase = baseY - r * 0.04
        // pointed arch = two overlapping circles
        let archCx1 = cx - archW * 0.25
        let archCx2 = cx + archW * 0.25
        let archR = archW * 0.65
        portalGroup.addArc(center: CGPoint(x: archCx1, y: archBase - archH * 0.30),
                           radius: archR, startAngle: .degrees(30), endAngle: .degrees(150), clockwise: true)
        portalGroup.addArc(center: CGPoint(x: archCx2, y: archBase - archH * 0.30),
                           radius: archR, startAngle: .degrees(30), endAngle: .degrees(150), clockwise: false)
        ctx.fill(portalGroup, with: .color(inkColor), style: FillStyle(eoFill: true))

        // Rose window above portal
        let roseY = cy - r * 0.22
        let roseR = r * 0.22
        for i in 0..<8 {
            let angle = Double(i) * 45.0 * .pi / 180.0
            let px = cx + CGFloat(cos(angle)) * roseR * 0.62
            let py = roseY + CGFloat(sin(angle)) * roseR * 0.62
            var petal = Path()
            petal.addEllipse(in: CGRect(x: px - roseR*0.28, y: py - roseR*0.28, width: roseR*0.56, height: roseR*0.56))
            fill(ctx, petal)
        }
        var roseHub = Path()
        roseHub.addEllipse(in: CGRect(x: cx - roseR*0.22, y: roseY - roseR*0.22, width: roseR*0.44, height: roseR*0.44))
        fill(ctx, roseHub)
        var roseRing = Path()
        roseRing.addEllipse(in: CGRect(x: cx - roseR, y: roseY - roseR, width: roseR*2, height: roseR*2))
        ctx.stroke(roseRing, with: .color(inkColor), lineWidth: lw * 1.2)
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

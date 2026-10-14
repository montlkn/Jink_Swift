import SceneKit
import UIKit
import SwiftUI

/// Billboard mini-card for one building in the AR overlay. World-anchored by
/// the overlay controller to the building's facade; the node itself only knows
/// how to render and how to express the trust state (confident vs dimmed).
enum ARBuildingLabelNode {

    static let nodeNamePrefix = "bldglabel:"

    /// Cards are textured at a fixed pixel size and the plane is scaled with
    /// distance so the label reads at roughly constant screen size.
    private static let screenFraction: CGFloat = 0.16
    /// Floor on apparent width so close buildings still get a legible card,
    /// and a ceiling so a 10m building doesn't fill the screen.
    // 1.2, not 4.5: the old floor was sized for across-the-street, so
    // standing at a building the card was metres wide and filled the screen.
    private static let minWidthM: CGFloat = 1.2
    private static let maxWidthM: CGFloat = 18.0

    static func make(
        bin: String,
        title: String,
        subtitle: String?,
        aesthetic: String?,
        distanceM: Double,
        confidence: Double
    ) -> SCNNode {
        let accent = UIColor(AppColors.archetypeColor(for: aesthetic ?? ""))
        let image = renderCard(
            title: title,
            subtitle: subtitle,
            distanceM: distanceM,
            confidence: confidence,
            accent: accent
        )

        let widthM = min(maxWidthM, max(minWidthM, CGFloat(distanceM) * screenFraction))
        let aspect = image.size.height / image.size.width
        let plane = SCNPlane(width: widthM, height: widthM * aspect)
        let material = SCNMaterial()
        material.diffuse.contents = image
        material.isDoubleSided = true
        material.lightingModel = .constant
        // Don't let the transparent texture margins write depth / z-fight.
        material.writesToDepthBuffer = false
        plane.materials = [material]

        let node = SCNNode(geometry: plane)
        node.name = nodeNamePrefix + bin
        let billboard = SCNBillboardConstraint()
        billboard.freeAxes = .all
        node.constraints = [billboard]
        // Always render on top of the camera image, never z-fight geometry.
        node.renderingOrder = 100
        return node
    }

    /// Small pin for a building that isn't showing its full card: a dot in
    /// the archetype colour. It carries the same node name as a card, so a tap
    /// on it selects the building. The texture has clear margins so the tap
    /// target is bigger than the dot you see.
    static func makeDot(bin: String, aesthetic: String?, distanceM: Double) -> SCNNode {
        let accent = UIColor(AppColors.archetypeColor(for: aesthetic ?? ""))
        let image = dotImage(accent: accent)
        let widthM = min(dotMaxWidthM, max(dotMinWidthM, CGFloat(distanceM) * dotScreenFraction))
        let plane = SCNPlane(width: widthM, height: widthM)
        let material = SCNMaterial()
        material.diffuse.contents = image
        material.isDoubleSided = true
        material.lightingModel = .constant
        material.writesToDepthBuffer = false
        plane.materials = [material]

        let node = SCNNode(geometry: plane)
        node.name = nodeNamePrefix + bin
        let billboard = SCNBillboardConstraint()
        billboard.freeAxes = .all
        node.constraints = [billboard]
        node.renderingOrder = 100
        return node
    }

    private static let dotScreenFraction: CGFloat = 0.05
    private static let dotMinWidthM: CGFloat = 0.4
    private static let dotMaxWidthM: CGFloat = 7.0

    /// Only touched from the main actor (the overlay controller).
    nonisolated(unsafe) private static var dotCache: [UIColor: UIImage] = [:]

    private static func dotImage(accent: UIColor) -> UIImage {
        if let hit = dotCache[accent] { return hit }
        let size = CGSize(width: 96, height: 96)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            let cg = ctx.cgContext
            let ring = CGRect(x: 30, y: 30, width: 36, height: 36)
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 2), blur: 6,
                         color: UIColor.black.withAlphaComponent(0.4).cgColor)
            UIColor.white.setFill()
            cg.fillEllipse(in: ring)
            cg.restoreGState()
            UIColor.black.setStroke()
            cg.setLineWidth(3)
            cg.strokeEllipse(in: ring.insetBy(dx: 1.5, dy: 1.5))
            accent.setFill()
            cg.fillEllipse(in: ring.insetBy(dx: 9, dy: 9))
        }
        dotCache[accent] = image
        return image
    }

    static func bin(fromNodeName name: String?) -> String? {
        guard let name, name.hasPrefix(nodeNamePrefix) else { return nil }
        return String(name.dropFirst(nodeNamePrefix.count))
    }

    /// Trust-state presentation: dimmed cards signal "approximate — don't
    /// fully believe the registration".
    /// Fades to the trust opacity instead of snapping. Trust can cross the
    /// confident line several times a second, and a hard 1.0/0.5 switch read
    /// as the pins flickering.
    static func apply(trustOpacity node: SCNNode, confident: Bool) {
        let target: CGFloat = confident ? 1.0 : 0.5
        guard abs(node.opacity - target) > 0.01 else { return }
        let key = "trustFade"
        if let running = node.value(forKey: key) as? CGFloat, running == target,
           node.action(forKey: key) != nil { return }
        node.setValue(target, forKey: key)
        let fade = SCNAction.fadeOpacity(to: target, duration: 0.4)
        fade.timingMode = .easeInEaseOut
        node.runAction(fade, forKey: key)
    }

    // MARK: - Texture

    /// Mini-card: white ground, black hairline stroke, black NAME, one grey
    /// metadata line (simplified address when it adds information), and a
    /// footer of distance + registration confidence (accent-coloured). A small
    /// tail at the bottom pins the card to the anchored facade.
    private static func renderCard(
        title: String,
        subtitle: String?,
        distanceM: Double,
        confidence: Double,
        accent: UIColor
    ) -> UIImage {
        let name = title.uppercased()
        // Round feet to the nearest 5 so the number doesn't jitter frame to
        // frame as the AR distance wobbles.
        let feet = (distanceM * 3.28084 / 5).rounded() * 5
        // Under ~15 ft you're at it; "0 FT" read as a bug.
        let distText = feet < 15 ? "HERE" : "\(Int(feet)) FT"
        let confText = "\(Int((confidence * 100).rounded()))%"

        let ink = UIColor.black
        let inkSoft = UIColor.black.withAlphaComponent(0.55)

        let nameFont = UIFont.monospacedSystemFont(ofSize: 48, weight: .bold)
        let subFont = UIFont.monospacedSystemFont(ofSize: 32, weight: .medium)
        let metaFont = UIFont.monospacedSystemFont(ofSize: 32, weight: .semibold)

        let nameAttrs: [NSAttributedString.Key: Any] = [.font: nameFont, .foregroundColor: ink]
        let subAttrs: [NSAttributedString.Key: Any] = [.font: subFont, .foregroundColor: inkSoft]
        let distAttrs: [NSAttributedString.Key: Any] = [.font: metaFont, .foregroundColor: inkSoft]
        let confAttrs: [NSAttributedString.Key: Any] = [.font: metaFont, .foregroundColor: accent]

        let nameSize = (name as NSString).size(withAttributes: nameAttrs)
        let subSize = subtitle.map { ($0 as NSString).size(withAttributes: subAttrs) }
        let distSize = (distText as NSString).size(withAttributes: distAttrs)
        let confSize = (confText as NSString).size(withAttributes: confAttrs)
        let metaGap: CGFloat = 26      // gap between distance and confidence
        let dotR: CGFloat = 7          // archetype dot in the footer
        let metaWidth = distSize.width + metaGap + dotR * 2 + metaGap + confSize.width

        let padding = CGSize(width: 44, height: 30)
        let lineGap: CGFloat = 8
        let tailHeight: CGFloat = 30
        let tailW: CGFloat = 34
        let strokeW: CGFloat = 4
        let shadowPad: CGFloat = 24

        var cardW = max(nameSize.width, max(subSize?.width ?? 0, metaWidth)) + padding.width * 2
        cardW = max(cardW, 220)
        var cardH = nameSize.height + lineGap + distSize.height + padding.height * 2
        if let s = subSize { cardH += s.height + lineGap }

        let size = CGSize(
            width: cardW + shadowPad * 2,
            height: cardH + tailHeight + shadowPad * 2
        )

        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let cardRect = CGRect(x: shadowPad, y: shadowPad, width: cardW, height: cardH)
            let radius: CGFloat = 22

            let cx = cardRect.midX
            let tailTop = cardRect.maxY
            let tail = UIBezierPath()
            tail.move(to: CGPoint(x: cx - tailW / 2, y: tailTop - 1))
            tail.addLine(to: CGPoint(x: cx + tailW / 2, y: tailTop - 1))
            tail.addLine(to: CGPoint(x: cx, y: tailTop + tailHeight))
            tail.close()

            let body = UIBezierPath(roundedRect: cardRect, cornerRadius: radius)

            // 1. Fill card + tail together with a soft shadow for depth.
            cg.saveGState()
            cg.setShadow(
                offset: CGSize(width: 0, height: 6),
                blur: 18,
                color: UIColor.black.withAlphaComponent(0.35).cgColor
            )
            let combined = UIBezierPath()
            combined.append(body)
            combined.append(tail)
            UIColor.white.setFill()
            combined.fill()
            cg.restoreGState()

            // 2. Stroke the card body, 3. re-fill the tail so the bottom edge
            // of the stroke doesn't cut across it, 4. stroke the tail's two
            // slanted edges only — reads as one continuous outline.
            body.lineWidth = strokeW
            ink.setStroke()
            body.stroke()
            UIColor.white.setFill()
            tail.fill()
            let tailEdges = UIBezierPath()
            tailEdges.move(to: CGPoint(x: cx - tailW / 2, y: tailTop - strokeW / 2))
            tailEdges.addLine(to: CGPoint(x: cx, y: tailTop + tailHeight))
            tailEdges.addLine(to: CGPoint(x: cx + tailW / 2, y: tailTop - strokeW / 2))
            tailEdges.lineWidth = strokeW
            tailEdges.lineJoinStyle = .round
            ink.setStroke()
            tailEdges.stroke()

            // Text.
            var y = cardRect.minY + padding.height
            (name as NSString).draw(
                at: CGPoint(x: cardRect.minX + padding.width, y: y),
                withAttributes: nameAttrs
            )
            y += nameSize.height + lineGap
            if let subtitle, let subSize {
                (subtitle as NSString).draw(
                    at: CGPoint(x: cardRect.minX + padding.width, y: y),
                    withAttributes: subAttrs
                )
                y += subSize.height + lineGap
            }

            // Footer: distance · archetype dot · confidence.
            var x = cardRect.minX + padding.width
            (distText as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: distAttrs)
            x += distSize.width + metaGap
            let dotY = y + distSize.height / 2
            accent.setFill()
            UIBezierPath(ovalIn: CGRect(x: x, y: dotY - dotR, width: dotR * 2, height: dotR * 2)).fill()
            x += dotR * 2 + metaGap
            (confText as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: confAttrs)
        }
    }
}

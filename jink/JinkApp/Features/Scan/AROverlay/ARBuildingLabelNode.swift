import SceneKit
import UIKit
import SwiftUI

/// Billboard name card for one building in the AR overlay. World-anchored by
/// the overlay controller to the building's facade; the node itself only knows
/// how to render and how to express the trust state (confident vs dimmed).
enum ARBuildingLabelNode {

    static let nodeNamePrefix = "bldglabel:"

    /// Cards are textured at a fixed pixel size and the plane is scaled with
    /// distance so the label reads at roughly constant screen size
    /// (~0.19 rad of horizontal FOV — large enough to feel like AR, not a
    /// floating tag).
    private static let screenFraction: CGFloat = 0.19
    /// Floor on apparent width so close buildings still get a substantial
    /// card, and a ceiling so a 10m building doesn't fill the screen.
    private static let minWidthM: CGFloat = 5.5
    private static let maxWidthM: CGFloat = 22.0

    static func make(
        bin: String,
        title: String,
        aesthetic: String?,
        distanceM: Double
    ) -> SCNNode {
        let accent = UIColor(AppColors.archetypeColor(for: aesthetic ?? ""))
        let image = renderCard(title: title, distanceM: distanceM, accent: accent)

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

    static func bin(fromNodeName name: String?) -> String? {
        guard let name, name.hasPrefix(nodeNamePrefix) else { return nil }
        return String(name.dropFirst(nodeNamePrefix.count))
    }

    /// Trust-state presentation: dimmed cards signal "approximate — don't
    /// fully believe the registration".
    static func apply(trustOpacity node: SCNNode, confident: Bool) {
        node.opacity = confident ? 1.0 : 0.45
    }

    // MARK: - Texture

    /// Two-line card: building NAME on top, distance in feet below, an
    /// archetype-accent rule, a soft drop shadow for depth, and a small tail
    /// at the bottom so the card reads as pinned to the facade below it rather
    /// than floating.
    private static func renderCard(
        title: String,
        distanceM: Double,
        accent: UIColor
    ) -> UIImage {
        let name = title.uppercased()
        // Round feet to the nearest 5 so the number doesn't jitter frame to
        // frame as the AR distance wobbles.
        let feet = (distanceM * 3.28084 / 5).rounded() * 5
        let distText = "\(Int(feet)) FT"

        let nameFont = UIFont.monospacedSystemFont(ofSize: 52, weight: .bold)
        let distFont = UIFont.monospacedSystemFont(ofSize: 38, weight: .semibold)

        let nameAttrs: [NSAttributedString.Key: Any] = [
            .font: nameFont, .foregroundColor: UIColor.white
        ]
        let distAttrs: [NSAttributedString.Key: Any] = [
            .font: distFont, .foregroundColor: accent
        ]

        let nameSize = (name as NSString).size(withAttributes: nameAttrs)
        let distSize = (distText as NSString).size(withAttributes: distAttrs)

        let padding = CGSize(width: 52, height: 34)
        let lineGap: CGFloat = 10
        let tailHeight: CGFloat = 34
        let shadowPad: CGFloat = 28   // room for the drop shadow on all sides

        let cardW = max(nameSize.width, distSize.width) + padding.width * 2
        let cardH = nameSize.height + lineGap + distSize.height + padding.height * 2

        let size = CGSize(
            width: cardW + shadowPad * 2,
            height: cardH + tailHeight + shadowPad * 2
        )

        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let cardRect = CGRect(x: shadowPad, y: shadowPad, width: cardW, height: cardH)
            let radius = cardRect.height / 2.4

            // Tail: a small downward triangle from the card's bottom centre,
            // pointing at the anchored facade.
            let tailW: CGFloat = 30
            let cx = cardRect.midX
            let tailTop = cardRect.maxY - 2
            let tail = UIBezierPath()
            tail.move(to: CGPoint(x: cx - tailW / 2, y: tailTop))
            tail.addLine(to: CGPoint(x: cx + tailW / 2, y: tailTop))
            tail.addLine(to: CGPoint(x: cx, y: tailTop + tailHeight))
            tail.close()

            let body = UIBezierPath(roundedRect: cardRect, cornerRadius: radius)
            body.append(tail)

            // Drop shadow for depth against the camera feed.
            cg.saveGState()
            cg.setShadow(
                offset: CGSize(width: 0, height: 8),
                blur: 22,
                color: UIColor.black.withAlphaComponent(0.55).cgColor
            )
            UIColor.black.withAlphaComponent(0.82).setFill()
            body.fill()
            cg.restoreGState()

            // Accent hairline border for the archetype read.
            body.lineWidth = 4
            accent.withAlphaComponent(0.9).setStroke()
            body.stroke()

            // Text.
            let nameY = cardRect.minY + padding.height
            (name as NSString).draw(
                at: CGPoint(x: cardRect.minX + padding.width, y: nameY),
                withAttributes: nameAttrs
            )
            // Thin accent rule between the two lines.
            let ruleY = nameY + nameSize.height + lineGap / 2
            let rule = UIBezierPath()
            rule.move(to: CGPoint(x: cardRect.minX + padding.width, y: ruleY))
            rule.addLine(to: CGPoint(x: cardRect.maxX - padding.width, y: ruleY))
            rule.lineWidth = 2
            accent.withAlphaComponent(0.5).setStroke()
            rule.stroke()

            let distY = ruleY + lineGap / 2
            (distText as NSString).draw(
                at: CGPoint(x: cardRect.minX + padding.width, y: distY),
                withAttributes: distAttrs
            )
        }
    }
}

import SceneKit
import UIKit
import SwiftUI

/// Billboard name pill for one building in the AR overlay. World-anchored by
/// the overlay controller; the node itself only knows how to render and how
/// to express the trust state (confident vs dimmed).
enum ARBuildingLabelNode {

    static let nodeNamePrefix = "bldglabel:"

    /// Pills are textured at a fixed pixel size and the plane is scaled with
    /// distance so the label reads at roughly constant screen size
    /// (~0.13 rad of horizontal FOV).
    private static let screenFraction: CGFloat = 0.13

    static func make(
        bin: String,
        title: String,
        aesthetic: String?,
        distanceM: Double
    ) -> SCNNode {
        let accent = UIColor(AppColors.archetypeColor(for: aesthetic ?? ""))
        let image = renderPill(title: title, distanceM: distanceM, accent: accent)

        let widthM = max(3.5, distanceM * screenFraction)
        let aspect = image.size.height / image.size.width
        let plane = SCNPlane(width: widthM, height: widthM * aspect)
        plane.cornerRadius = plane.height / 2
        let material = SCNMaterial()
        material.diffuse.contents = image
        material.isDoubleSided = true
        material.lightingModel = .constant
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

    /// Trust-state presentation: dimmed labels signal "approximate — don't
    /// fully believe the registration".
    static func apply(trustOpacity node: SCNNode, confident: Bool) {
        node.opacity = confident ? 1.0 : 0.45
    }

    // MARK: - Texture

    private static func renderPill(
        title: String,
        distanceM: Double,
        accent: UIColor
    ) -> UIImage {
        let text = "\(title.uppercased())  \(Int(distanceM))M"
        let font = UIFont.monospacedSystemFont(ofSize: 44, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.white
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let padding = CGSize(width: 44, height: 26)
        let size = CGSize(width: textSize.width + padding.width * 2,
                          height: textSize.height + padding.height * 2)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            let rect = CGRect(origin: .zero, size: size)
            let pill = UIBezierPath(roundedRect: rect, cornerRadius: size.height / 2)
            UIColor.black.withAlphaComponent(0.72).setFill()
            pill.fill()
            pill.lineWidth = 5
            accent.setStroke()
            pill.stroke()
            (text as NSString).draw(
                at: CGPoint(x: padding.width, y: padding.height),
                withAttributes: attrs
            )
        }
    }
}

import SwiftUI
import UIKit

/// The building mark used on the map.
///
/// A circle is the mark every map app uses for "a thing is here" and a square
/// reads as a placeholder; neither says *building*. This is the drawn tenement
/// silhouette from the design set, so the archive's own layer is identifiable
/// at a glance without asking colour to carry the distinction.
///
/// The source icon carries stoop steps as 0.1px hairlines in a 24-unit box.
/// Those are kept in the design file but stripped from the map asset — at an
/// 11pt pin they resolve to a smudge, and a smudge reads as a rendering fault
/// rather than as detail.
enum BuildingGlyph {
    static let assetName = "building_pin"

    /// Tinted, size-specific raster for CALayer contents. `MKAnnotationView`s
    /// live in a reuse pool and reconfigure constantly, so this is cached:
    /// re-rendering a template image per pin per pass showed up as scroll jank.
    private static let cache = NSCache<NSString, UIImage>()

    static func image(size: CGFloat, color: UIColor) -> UIImage? {
        let key = "\(Int(size * 100))_\(color.hashValue)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let base = UIImage(named: assetName)?.withRenderingMode(.alwaysTemplate) else { return nil }

        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let rendered = UIGraphicsImageRenderer(size: rect.size).image { _ in
            color.set()
            base.draw(in: rect)
        }
        cache.setObject(rendered, forKey: key)
        return rendered
    }
}

/// SwiftUI face of the same mark, so the hosted pills and the CALayer dots can
/// never drift apart.
struct BuildingGlyphView: View {
    var size: CGFloat
    var color: Color

    var body: some View {
        Image(BuildingGlyph.assetName)
            .resizable()
            .renderingMode(.template)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .foregroundStyle(color)
    }
}

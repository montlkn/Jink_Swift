import SwiftUI
import UIKit
import MapKit

/// "You are here, facing this way": an orange arrowhead with a white edge,
/// in place of the system's blue dot. Points up; the caller rotates it.
struct HeadingArrowShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY - r.height * 0.28))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

struct HeadingArrow: View {
    /// Degrees clockwise from the top of the view.
    var rotation: Double
    var size: CGFloat = 22

    var body: some View {
        HeadingArrowShape()
            .fill(AppColors.accent)
            .overlay(HeadingArrowShape().stroke(.white, lineWidth: 2))
            .frame(width: size * 0.8, height: size)
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .rotationEffect(.degrees(rotation))
            .animation(.easeOut(duration: 0.2), value: rotation)
    }
}

/// The same arrow for MKMapView's user location. Rotation is set from
/// outside: compass heading minus the map's own rotation.
final class HeadingArrowAnnotationView: MKAnnotationView {
    static let reuseID = "HeadingArrow"
    private let arrow = CAShapeLayer()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 26, height: 26)
        // The layer fills the view so it rotates about the centre.
        arrow.frame = bounds
        let r = CGRect(x: 4.5, y: 2, width: 17, height: 22)
        arrow.path = HeadingArrowShape().path(in: r).cgPath
        arrow.fillColor = UIColor(AppColors.accent).cgColor
        arrow.strokeColor = UIColor.white.cgColor
        arrow.lineWidth = 2
        arrow.lineJoin = .round
        arrow.shadowColor = UIColor.black.cgColor
        arrow.shadowOpacity = 0.25
        arrow.shadowRadius = 2
        arrow.shadowOffset = CGSize(width: 0, height: 1)
        layer.addSublayer(arrow)
        canShowCallout = false
        displayPriority = .required
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Rotates the arrow layer, not the view: MapKit owns the view's
    /// transform and may reset it.
    func setRotation(_ degrees: Double) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        arrow.setAffineTransform(CGAffineTransform(rotationAngle: degrees * .pi / 180))
        CATransaction.commit()
    }
}

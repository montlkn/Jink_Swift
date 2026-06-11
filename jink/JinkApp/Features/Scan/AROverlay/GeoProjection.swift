import Foundation
import CoreLocation
import simd

/// Pure math for placing geo-referenced points into an ARKit world-tracking
/// session whose `worldAlignment == .gravityAndHeading`.
///
/// Coordinate model:
/// - ENU ("east-north-up") offsets are computed with an equirectangular
///   approximation around a reference coordinate. Error is sub-centimetre at
///   the ≤300m ranges the overlay works at — no need for full geodesy.
/// - With `.gravityAndHeading`, ARKit's world axes are gravity-aligned and
///   north-aligned at session start: +X = east, +Y = up, −Z = north.
///   So an ENU offset (e, n) from the camera's geo position maps to a world
///   offset of (e, ·, −n) from the camera's world position.
///
/// The registration quality of everything built on this is bounded by how
/// well ARKit's north agrees with true north (it seeds from the compass),
/// which is exactly what the Phase 0 spike measures in the field.
enum GeoProjection {

    private static let earthRadiusM = 6_371_000.0

    /// Metres east/north from `reference` to `target`.
    static func enuOffset(
        from reference: CLLocationCoordinate2D,
        to target: CLLocationCoordinate2D
    ) -> (east: Double, north: Double) {
        let latRad = reference.latitude * .pi / 180
        let dLat = (target.latitude - reference.latitude) * .pi / 180
        let dLng = (target.longitude - reference.longitude) * .pi / 180
        return (east: dLng * cos(latRad) * earthRadiusM,
                north: dLat * earthRadiusM)
    }

    /// ARKit world position for a geo target, given where the camera is right
    /// now in both spaces. `groundOffsetY` is the world-space y of the ground
    /// relative to the camera (camera is held ~1.5m above the pavement, so
    /// ground ≈ cameraY − 1.5). `altitudeAboveGround` lifts the point up the
    /// building face.
    static func worldPosition(
        target: CLLocationCoordinate2D,
        cameraGeo: CLLocationCoordinate2D,
        cameraWorld: SIMD3<Float>,
        altitudeAboveGround: Double,
        cameraHeightAboveGround: Double = 1.5
    ) -> SIMD3<Float> {
        let (east, north) = enuOffset(from: cameraGeo, to: target)
        return SIMD3<Float>(
            cameraWorld.x + Float(east),
            cameraWorld.y + Float(altitudeAboveGround - cameraHeightAboveGround),
            cameraWorld.z - Float(north)
        )
    }

    /// Where on the building face to hang a label. Roughly 60% of the way up
    /// for low/mid-rise so it reads as "on the building", capped so towers
    /// don't push labels out of a street-level camera's view.
    static func labelAltitude(heightRoofM: Double?) -> Double {
        guard let h = heightRoofM, h > 0 else { return 12 }
        return min(h * 0.6, 25)
    }
}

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
        cameraHeightAboveGround: Double = 1.5,
        northCorrectionDeg: Double = 0
    ) -> SIMD3<Float> {
        var (east, north) = enuOffset(from: cameraGeo, to: target)
        // Rotate the ENU offset so a target at true bearing β lands at
        // AR-frame bearing β − correction: this is how a wrong session-start
        // north (ARKit's axes rotated vs true) is compensated at placement.
        if northCorrectionDeg != 0 {
            let c = northCorrectionDeg * .pi / 180
            let e2 = east * cos(c) - north * sin(c)
            let n2 = east * sin(c) + north * cos(c)
            east = e2; north = n2
        }
        return SIMD3<Float>(
            cameraWorld.x + Float(east),
            cameraWorld.y + Float(altitudeAboveGround - cameraHeightAboveGround),
            cameraWorld.z - Float(north)
        )
    }

    /// Where on the building face to hang a label. Kept close to the user's
    /// natural sightline: field feedback was that facade-fraction placement
    /// (h*0.35, 12° clamp) still floated cards uncomfortably high. A quarter
    /// of the face capped low, with an ~8° elevation clamp, keeps cards a
    /// storey or two up — pinned to the building without craning.
    static func labelAltitude(heightRoofM: Double?, distanceM: Double) -> Double {
        var alt: Double
        if let h = heightRoofM, h > 0 {
            alt = min(h * 0.25, 9)
        } else {
            alt = 3.5
        }
        // Never above ~8° up from the camera: at 30m that's ~5.7m, at 100m ~15.6m.
        let maxByAngle = 1.5 + tan(8 * Double.pi / 180) * max(distanceM, 0)
        alt = min(alt, maxByAngle)
        return max(alt, 2.5)
    }

    // MARK: - Facade projection

    /// The point on a building's footprint that faces the user, plus that
    /// edge's outward normal bearing.
    ///
    /// Anchoring labels at the footprint centroid puts them 30–50m back inside
    /// deep Manhattan blocks — the pill floats onto a neighbour. The facade
    /// point is the closest point on the polygon boundary to the user: the
    /// actual wall you're looking at.
    struct Facade {
        let coordinate: CLLocationCoordinate2D
        /// Compass bearing (0–360, 0=N) of the facade's outward normal — the
        /// direction the wall faces. nil when there's no usable edge.
        let outwardBearing: Double?
    }

    /// Closest point on the footprint boundary to `from`. Works in local ENU
    /// metres (accurate at these ranges) then converts back. Returns the
    /// centroid as a graceful fallback when there are no usable rings (the
    /// centroid-only candidate path).
    static func nearestFacade(
        rings: [[CLLocationCoordinate2D]],
        centroid: CLLocationCoordinate2D,
        from user: CLLocationCoordinate2D
    ) -> Facade {
        var best: (e: Double, n: Double, dist2: Double, normalBearing: Double?)? = nil

        for ring in rings where ring.count >= 2 {
            // Ensure we treat the ring as closed even if the last point isn't
            // a repeat of the first.
            let closed = (ring.first!.latitude == ring.last!.latitude
                          && ring.first!.longitude == ring.last!.longitude)
            let count = closed ? ring.count - 1 : ring.count
            guard count >= 2 else { continue }

            // ENU of every vertex relative to the user.
            let pts = ring.map { enuOffset(from: user, to: $0) }
            for i in 0..<count {
                let a = pts[i]
                let b = pts[(i + 1) % ring.count]
                let (px, py, _) = closestPointOnSegment(a: a, b: b)
                let dist2 = px * px + py * py
                if best == nil || dist2 < best!.dist2 {
                    best = (px, py, dist2, edgeOutwardBearing(a: a, b: b))
                }
            }
        }

        guard let b = best else {
            return Facade(coordinate: centroid, outwardBearing: nil)
        }
        return Facade(
            coordinate: coordinate(fromENU: (b.e, b.n), reference: user),
            outwardBearing: b.normalBearing
        )
    }

    /// Closest point on segment a→b to the origin (the user), plus the clamp
    /// parameter t. All in ENU metres.
    private static func closestPointOnSegment(
        a: (east: Double, north: Double),
        b: (east: Double, north: Double)
    ) -> (east: Double, north: Double, t: Double) {
        let dx = b.east - a.east
        let dy = b.north - a.north
        let len2 = dx * dx + dy * dy
        guard len2 > 1e-9 else { return (a.east, a.north, 0) }
        // Project origin onto the line, clamp to the segment.
        var t = -(a.east * dx + a.north * dy) / len2
        t = max(0, min(1, t))
        return (a.east + t * dx, a.north + t * dy, t)
    }

    /// Outward-facing normal bearing of edge a→b, picked as whichever of the
    /// two perpendiculars points away from the polygon interior — approximated
    /// as the one pointing toward the user (origin), since the user stands
    /// outside the building.
    private static func edgeOutwardBearing(
        a: (east: Double, north: Double),
        b: (east: Double, north: Double)
    ) -> Double? {
        let dx = b.east - a.east
        let dy = b.north - a.north
        guard dx * dx + dy * dy > 1e-9 else { return nil }
        // Two perpendiculars to the edge.
        var nx = -dy, ny = dx
        // Mid-point of the edge; user is at origin, so the vector mid→user is
        // (-midx, -midy). The outward normal points the same side as the user.
        let midx = (a.east + b.east) / 2
        let midy = (a.north + b.north) / 2
        if nx * (-midx) + ny * (-midy) < 0 { nx = -nx; ny = -ny }
        var bearing = atan2(nx, ny) * 180 / .pi   // east=x, north=y → compass
        if bearing < 0 { bearing += 360 }
        return bearing
    }

    /// Inverse of `enuOffset`: ENU metres back to a coordinate.
    private static func coordinate(
        fromENU enu: (east: Double, north: Double),
        reference: CLLocationCoordinate2D
    ) -> CLLocationCoordinate2D {
        let latRad = reference.latitude * .pi / 180
        let dLat = (enu.north / earthRadiusM) * 180 / .pi
        let dLng = (enu.east / (earthRadiusM * cos(latRad))) * 180 / .pi
        return CLLocationCoordinate2D(
            latitude: reference.latitude + dLat,
            longitude: reference.longitude + dLng
        )
    }

    // MARK: - Plan-view occlusion (shared by the AR overlay + the map picker)

    /// One footprint pre-projected into ENU metres relative to the user, ready
    /// for the sightline test. `facadeDistance` is the distance to the nearest
    /// wall (cheap "can this even be in front" reject); `rings` are the polygon
    /// outlines in ENU.
    struct Occluder {
        let bin: String
        let facadeDistance: Double
        let rings: [[(east: Double, north: Double)]]
    }

    /// Build the occluder set from footprints, projected relative to `user`.
    /// Only footprints with rings and within `maxDistanceM` of their nearest
    /// wall are kept — anything farther can't stand between the user and a
    /// nearer target. Pass EVERY nearby footprint (labelable or not) so
    /// anonymous buildings still block what's behind them.
    static func occluders(
        from footprints: [FootprintBuilding],
        user: CLLocationCoordinate2D,
        maxDistanceM: Double
    ) -> [Occluder] {
        var out: [Occluder] = []
        for fp in footprints where !fp.rings.isEmpty {
            let facadeCoord = nearestFacade(rings: fp.rings, centroid: fp.centroid, from: user).coordinate
            let (fe, fn) = enuOffset(from: user, to: facadeCoord)
            let fdist = (fe * fe + fn * fn).squareRoot()
            guard fdist <= maxDistanceM else { continue }
            let rings = fp.rings.map { ring in ring.map { enuOffset(from: user, to: $0) } }
            out.append(Occluder(bin: fp.bin, facadeDistance: fdist, rings: rings))
        }
        return out
    }

    /// True when another, nearer footprint crosses the user→target sightline.
    /// The user sits at ENU origin; `target` is the candidate's facade point in
    /// ENU. A footprint sharing `selfBin` is skipped (a building never occludes
    /// itself — the sightline grazes its own front wall).
    static func isOccluded(
        target: (east: Double, north: Double),
        targetDistance: Double,
        selfBin: String,
        occluders: [Occluder]
    ) -> Bool {
        for occ in occluders where occ.bin != selfBin {
            // A wall already farther than the target can't stand in front of it.
            guard occ.facadeDistance < targetDistance + 10 else { continue }
            for ring in occ.rings {
                guard ring.count > 1 else { continue }
                for i in 0..<(ring.count - 1) {
                    if segmentsIntersect((0, 0), target, ring[i], ring[i + 1]),
                       let t = intersectionParameter((0, 0), target, ring[i], ring[i + 1]),
                       t * targetDistance < targetDistance - 5 {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Do segments a→b and c→d cross? Standard CCW cross-product test.
    static func segmentsIntersect(
        _ a: (Double, Double), _ b: (Double, Double),
        _ c: (Double, Double), _ d: (Double, Double)
    ) -> Bool {
        func cross(_ o: (Double, Double), _ p: (Double, Double), _ q: (Double, Double)) -> Double {
            (p.0 - o.0) * (q.1 - o.1) - (p.1 - o.1) * (q.0 - o.0)
        }
        let d1 = cross(c, d, a), d2 = cross(c, d, b)
        let d3 = cross(a, b, c), d4 = cross(a, b, d)
        return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0))
            && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
    }

    /// Parameter t along a→b (0..1) where segment cd crosses it, nil if parallel.
    static func intersectionParameter(
        _ a: (Double, Double), _ b: (Double, Double),
        _ c: (Double, Double), _ d: (Double, Double)
    ) -> Double? {
        let r = (b.0 - a.0, b.1 - a.1)
        let s = (d.0 - c.0, d.1 - c.1)
        let denom = r.0 * s.1 - r.1 * s.0
        guard abs(denom) > 1e-12 else { return nil }
        let t = ((c.0 - a.0) * s.1 - (c.1 - a.1) * s.0) / denom
        return t
    }
}

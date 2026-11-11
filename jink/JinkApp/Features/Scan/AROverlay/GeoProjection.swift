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
        /// The user's (drifted) fix falls inside this footprint.
        var containsOrigin: Bool { rings.contains { GeoProjection.contains($0, (0, 0)) } }
    }

    /// Even-odd point-in-polygon in ENU metres.
    static func contains(_ ring: [(east: Double, north: Double)], _ p: (Double, Double)) -> Bool {
        guard ring.count >= 3 else { return false }
        var inside = false
        var j = ring.count - 1
        for i in 0..<ring.count {
            let a = ring[i], b = ring[j]
            if (a.north > p.1) != (b.north > p.1),
               p.0 < (b.east - a.east) * (p.1 - a.north) / (b.north - a.north) + a.east {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    /// Can the user see any part of this building inside the field of view?
    ///
    /// Casts sight lines across the part of the outline that falls inside the
    /// view, nearest the centre first, and returns the first one that reaches
    /// the building without crossing a nearer footprint. One point per
    /// building (the old test) failed whenever GPS drift moved that point:
    /// across the street, a few metres of error put it behind a neighbour or
    /// out of view while most of the facade was plainly visible.
    ///
    /// `rings` are the target's outline in ENU around the user. Returns the
    /// bearing of the winning sight line, the distance to the wall along it,
    /// and how far off the view centre it is.
    static func visibility(
        rings: [[(east: Double, north: Double)]],
        selfBin: String,
        heading: Double,
        halfFOV: Double,
        maxDistance: Double,
        occluders: [Occluder]
    ) -> (bearing: Double, distance: Double, offAxis: Double)? {
        let pts = rings.flatMap { $0 }
        guard !pts.isEmpty else { return nil }
        // Fix inside the footprint: the user is standing at this building.
        if rings.contains(where: { GeoProjection.contains($0, (0, 0)) }) {
            return (heading, 5, 0)
        }
        func rel(_ p: (east: Double, north: Double)) -> Double {
            var b = atan2(p.east, p.north) * 180 / .pi - heading
            b = b.truncatingRemainder(dividingBy: 360)
            if b > 180 { b -= 360 } else if b <= -180 { b += 360 }
            return b
        }
        let rels = pts.map(rel)
        guard let lo = rels.min(), let hi = rels.max(), hi - lo < 180 else { return nil }
        let a = max(lo, -halfFOV), b = min(hi, halfFOV)
        guard a <= b else { return nil }
        // Samples across the visible span, the one nearest centre first.
        let centre = min(max(0, a), b)
        var samples = [centre, (a + b) / 2, a + (b - a) * 0.15, b - (b - a) * 0.15, a, b]
        samples.sort { abs($0) < abs($1) }

        for r in samples {
            let bearing = heading + r
            let rad = bearing * .pi / 180
            let far = (sin(rad) * (maxDistance + 40), cos(rad) * (maxDistance + 40))
            // First wall of the target along this line.
            var hit: Double? = nil
            for ring in rings where ring.count > 1 {
                for i in 0..<ring.count {
                    let p = ring[i], q = ring[(i + 1) % ring.count]
                    if segmentsIntersect((0, 0), far, p, q),
                       let t = intersectionParameter((0, 0), far, p, q) {
                        let d = t * (maxDistance + 40)
                        hit = min(hit ?? d, d)
                    }
                }
            }
            guard let d = hit, d <= maxDistance else { continue }
            let end = (sin(rad) * d, cos(rad) * d)
            if !isOccluded(target: end, targetDistance: d, selfBin: selfBin, occluders: occluders) {
                var out = bearing.truncatingRemainder(dividingBy: 360)
                if out < 0 { out += 360 }
                return (out, d, abs(r))
            }
        }
        return nil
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

    /// The building the sight line along `heading` lands on: the first
    /// footprint wall it crosses, or the footprint the user is standing in.
    ///
    /// This is the answer to "what am I pointed at". Picking the nearest PIN
    /// to the screen centre could not give it: two neighbours on one
    /// blockfront both pin near their shared party wall, and a building you
    /// stand right against has no pin at all, so its neighbour won.
    static func firstHit(
        heading: Double,
        maxDistance: Double,
        occluders: [Occluder]
    ) -> (bin: String, distance: Double)? {
        if let inside = occluders.first(where: { $0.containsOrigin }) { return (inside.bin, 0) }
        let rad = heading * .pi / 180
        let far = (sin(rad) * maxDistance, cos(rad) * maxDistance)
        var best: (bin: String, distance: Double)? = nil
        for occ in occluders where occ.facadeDistance <= (best?.distance ?? maxDistance) {
            for ring in occ.rings where ring.count > 1 {
                for i in 0..<ring.count {
                    let p = ring[i], q = ring[(i + 1) % ring.count]
                    guard segmentsIntersect((0, 0), far, p, q),
                          let t = intersectionParameter((0, 0), far, p, q) else { continue }
                    let d = t * maxDistance
                    if d < (best?.distance ?? .infinity) { best = (occ.bin, d) }
                }
            }
        }
        return best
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
            // GPS drift often puts the user inside the building beside them.
            // They are really on the street, so that one can't block the view.
            if occ.containsOrigin { continue }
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

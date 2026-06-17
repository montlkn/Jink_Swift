import Foundation
import ARKit
import SceneKit
import CoreLocation
import UIKit

/// One building the overlay can label: footprint geometry + the display
/// metadata joined from the buildings cache.
struct OverlayCandidate: Identifiable {
    let footprint: FootprintBuilding
    /// What the pill says — real building name when known, else address.
    let displayName: String
    /// True when `displayName` is an actual name (drives label priority).
    let hasRealName: Bool
    let aesthetic: String?
    let address: String?

    var id: String { footprint.bin }
    var bin: String { footprint.bin }
}

extension OverlayCandidate: Hashable {
    static func == (lhs: OverlayCandidate, rhs: OverlayCandidate) -> Bool { lhs.bin == rhs.bin }
    func hash(into hasher: inout Hasher) { hasher.combine(bin) }
}

/// Honest registration state — drives label presentation and fallback UX.
/// Never show confident labels the geometry can't back up.
enum OverlayTrust: Equatable {
    case confident
    /// Heading hasn't settled yet (ARKit still converging, or the compass is
    /// uncalibrated near steel/water). Labels HIDDEN — placing them now is the
    /// 180°-off-across-the-river failure. Resolves once heading is trustworthy.
    case calibrating(String)
    /// Labels shown dimmed; hint the user toward the picker.
    case degraded(String)
    /// Labels hidden entirely; picker is the product.
    case fallback(String)

    /// Only `.confident` and `.degraded` ever paint pills. A heading we can't
    /// trust means every pill's screen position is wrong, so calibrating and
    /// fallback both suppress labels entirely.
    var showsLabels: Bool {
        switch self {
        case .confident, .degraded: return true
        case .calibrating, .fallback: return false
        }
    }
    var isConfident: Bool { self == .confident }
}

/// The live AR label engine. Owns the world-tracking session
/// (`.gravityAndHeading`, no plane detection, no ARGeoTracking/VPS) and a
/// SceneKit node per visible building label.
///
/// Placement model:
/// - World positions are computed ONCE per anchor epoch from (camera world
///   transform, GPS fix) via `GeoProjection`, then ARKit keeps them glued.
///   We re-anchor everything only when the GPS fix has corrected by >8m —
///   never per-frame from raw GPS (that's what makes labels jitter).
/// - Every `refreshInterval` we re-decide WHICH labels are visible:
///   distance ≤ `maxLabelDistance`, bearing within `halfFOV` of the camera,
///   not occluded by a nearer footprint (2D plan-view ray test), priority
///   (named > nearest), angular declutter, capped at `maxVisibleLabels`.
@MainActor
@Observable
final class ARBuildingOverlayController: NSObject {

    private(set) var trust: OverlayTrust = .fallback("STARTING")
    private(set) var visibleLabelCount = 0
    private(set) var arHeadingDegrees: Double? = nil
    private(set) var worldTrackingNormal = false

    /// Fired when the user taps a label.
    var onSelect: ((OverlayCandidate) -> Void)?

    let session = ARSession()
    private weak var scnView: ARSCNView?
    private var labelRoot: SCNNode?
    private var locationService: LocationService?
    private var running = false

    private var candidates: [OverlayCandidate] = []
    private var candidatesByBin: [String: OverlayCandidate] = [:]
    /// Every footprint near the user, including ones too anonymous to label
    /// (no name, no address). They never get a pill but they DO occlude — a
    /// blank warehouse still hides the building behind it. Without this the
    /// occlusion test only saw labelable buildings and let far targets show
    /// through anonymous near ones.
    private var occluderFootprints: [FootprintBuilding] = []

    /// World positions cached per anchor epoch.
    private var cachedWorldPositions: [String: SCNVector3] = [:]
    /// Facade point (closest wall to the user) per candidate, cached per anchor
    /// epoch — depends only on user position, which is fixed within an epoch.
    private var cachedFacades: [String: GeoProjection.Facade] = [:]
    private var anchorGPS: CLLocation?
    private var shownNodes: [String: SCNNode] = [:]

    // Tuning. Street-level identification range. 120m covers what you can
    // actually read down a NYC street/avenue; 150m reached across the East
    // River and labeled buildings a block behind the user (Transmitter Park
    // field test). Paired with the first-wall occlusion gate below, not relied
    // on alone.
    private let maxLabelDistanceM = 120.0
    private let halfFOVDegrees = 50.0
    /// Bigger AR cards mean fewer fit on screen before they stack.
    private let maxVisibleLabels = 5
    /// Min bearing separation between two shown labels — the larger cards span
    /// ~12° of FOV, so 13° keeps them from overlapping.
    private let minLabelSeparationDegrees = 13.0
    /// Cull buildings we're looking at the back of: when the facade we'd label
    /// faces more than this far away from the user's sightline, it's a rear
    /// wall hidden behind the building's own bulk.
    private let maxFacadeAwayDegrees = 75.0
    private let reAnchorThresholdM = 8.0
    /// ARKit needs a beat after `run` for `.gravityAndHeading` to settle its
    /// north. Until tracking has been `.normal` for this long we stay in
    /// `.calibrating` and show no labels.
    private let headingSettleSeconds: TimeInterval = 1.5
    private let refreshInterval: TimeInterval = 0.5
    private var lastRefreshTime: TimeInterval = 0
    /// Timestamp tracking is first continuously `.normal`; nil whenever we're
    /// not in normal tracking. Drives the settling window.
    private var trackingNormalSince: TimeInterval? = nil
    /// Delegate frames arrive at 60Hz on ARKit's queue; hop to the main
    /// actor at most 10Hz — heading/trust don't need more, and per-frame
    /// MainActor tasks starve the UI. (Atomic-enough single Double, same
    /// pattern as ARScanController's frame throttle.)
    nonisolated(unsafe) private var lastMainHopTime: TimeInterval = 0

    // MARK: - Lifecycle

    func attach(to view: ARSCNView) {
        scnView = view
        view.session = session
        view.automaticallyUpdatesLighting = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        view.addGestureRecognizer(tap)
    }

    func configure(locationService: LocationService) {
        self.locationService = locationService
    }

    func start() {
        guard !running else { return }
        running = true
        session.delegate = self
        let cfg = ARWorldTrackingConfiguration()
        cfg.planeDetection = []
        cfg.worldAlignment = .gravityAndHeading
        session.run(cfg, options: [.removeExistingAnchors, .resetTracking])
    }

    func stop() {
        guard running else { return }
        session.pause()
        running = false
        clearAllNodes()
        anchorGPS = nil
        cachedWorldPositions = [:]
        trackingNormalSince = nil
        // Clear any compass override we were feeding.
        locationService?.updateARKitHeading(nil)
    }

    /// Raw camera frame at the moment of selection — becomes the scan photo
    /// the user can opt into saving. Reads the ARKit pixel buffer directly
    /// (not `scnView.snapshot()`) so the label pills never get baked in.
    func snapshot() -> UIImage? {
        guard let frame = session.currentFrame else { return nil }
        let ciImage = CIImage(cvPixelBuffer: frame.capturedImage)
        let oriented = ciImage.oriented(.right)
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cg = context.createCGImage(oriented, from: oriented.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// `occluders` is every footprint near the user (labelable or not); pass
    /// the full tile set so anonymous buildings still block what's behind them.
    func setCandidates(_ new: [OverlayCandidate], occluders: [FootprintBuilding] = []) {
        candidates = new
        candidatesByBin = Dictionary(uniqueKeysWithValues: new.map { ($0.bin, $0) })
        occluderFootprints = occluders
        // Force re-anchor + re-place on next frame.
        anchorGPS = nil
        cachedWorldPositions = [:]
        cachedFacades = [:]
        clearAllNodes()
    }

    // MARK: - Trust

    private func computeTrust(gps: CLLocation?, now: TimeInterval) -> OverlayTrust {
        guard worldTrackingNormal else { return .fallback("TRACKING") }
        guard let gps else { return .fallback("NO GPS") }
        guard !candidates.isEmpty else { return .fallback("NO DATA") }
        let acc = gps.horizontalAccuracy

        // Settling: even with normal tracking, ARKit's gravityAndHeading north
        // needs a beat to converge. Don't paint pills onto a heading that's
        // still swinging — that's the across-the-river ghost.
        if let since = trackingNormalSince, now - since < headingSettleSeconds {
            return .calibrating("ALIGNING")
        }

        // The independent heading-quality signal. The ARKit↔compass delta below
        // CANNOT catch the worst case: near steel/water a cold compass is biased
        // (e.g. 180° off) AND ARKit seeds its north from that same compass, so
        // the two AGREE on a wrong value. headingAccuracy (when bad) is the only
        // tell. `needsCompassCalibration` is >15° or invalid (see LocationService
        // — the LIC courthouse case reported 13° while truly ~50° off).
        if locationService?.needsCompassCalibration == true {
            return .calibrating("COMPASS — SWEEP PHONE IN A FIGURE-8")
        }

        var delta: Double? = nil
        if let ar = arHeadingDegrees, let compass = locationService?.smoothedHeading {
            var d = abs(ar - compass)
            if d > 180 { d = 360 - d }
            delta = d
        }

        if acc > 50 { return .fallback("GPS \(Int(acc))M") }
        // A >60° ARKit↔compass split means one of them is badly wrong and we
        // can't tell which — hide labels rather than dim them. (Was fallback;
        // kept hiding, now via calibrating so the copy points at the fix.)
        if let d = delta, d > 60 { return .calibrating("COMPASS — SWEEP PHONE IN A FIGURE-8") }
        if acc > 35 { return .degraded("GPS \(Int(acc))M") }
        // >30° split: previously shown dimmed. A 30°+ heading error throws a
        // 120m-distant label ~60m sideways — onto the wrong building. Hide.
        if let d = delta, d > 30 { return .calibrating("COMPASS Δ\(Int(d))° — SWEEP TO RE-ALIGN") }
        return .confident
    }

    // MARK: - Placement

    private func refreshPlacement(frame: ARFrame) {
        guard let ls = locationService else { return }
        let gps = ls.smoothedLocation ?? ls.location

        trust = computeTrust(gps: gps, now: frame.timestamp)
        guard trust.showsLabels, let gps else {
            labelRoot?.isHidden = true
            visibleLabelCount = 0
            return
        }
        labelRoot?.isHidden = false

        let cam = frame.camera.transform.columns.3
        let cameraWorld = SIMD3<Float>(cam.x, cam.y, cam.z)

        // Re-anchor epoch: first placement, or GPS corrected by >8m. Heading is
        // deliberately NOT a re-anchor trigger: world positions come purely from
        // GPS→ENU mapped onto ARKit's gravityAndHeading axes (see
        // GeoProjection.worldPosition — no heading term), so re-seeding with the
        // same GPS reproduces identical positions. A wrong session-start north
        // rotates the whole world frame and can't be corrected by re-anchoring;
        // it's handled upstream by the calibrating gate, which withholds labels
        // until heading is trustworthy and ARKit has refined its north.
        if anchorGPS == nil || anchorGPS!.distance(from: gps) > reAnchorThresholdM {
            anchorGPS = gps
            cachedWorldPositions = [:]
            cachedFacades = [:]
            for c in candidates {
                // Anchor at the wall facing the user, not the centroid buried
                // mid-block. Falls back to centroid for ring-less candidates.
                let facade = GeoProjection.nearestFacade(
                    rings: c.footprint.rings,
                    centroid: c.footprint.centroid,
                    from: gps.coordinate
                )
                cachedFacades[c.bin] = facade
                cachedWorldPositions[c.bin] = SCNVector3(GeoProjection.worldPosition(
                    target: facade.coordinate,
                    cameraGeo: gps.coordinate,
                    cameraWorld: cameraWorld,
                    altitudeAboveGround: GeoProjection.labelAltitude(heightRoofM: c.footprint.heightM)
                ))
            }
            // Anchors moved — rebuild shown nodes from scratch.
            clearAllNodes()
        }

        guard let camHeading = arHeadingDegrees else { return }

        // ENU of every candidate relative to the user, plus polygon rings in
        // ENU for the occlusion test (only buildings near enough to matter).
        struct Placed {
            let candidate: OverlayCandidate
            let east: Double
            let north: Double
            let distance: Double
            let bearing: Double
        }
        var inRange: [Placed] = []

        // Occluder set: EVERY footprint near the user, not just labelable
        // candidates. An anonymous building (no name/address) is dropped from
        // `candidates` upstream but must still block what's behind it. Falls
        // back to the labelable set when no occluder tiles were supplied (the
        // centroid-only path, where rings are empty anyway).
        let occluderSource = occluderFootprints.isEmpty
            ? candidates.map(\.footprint)
            : occluderFootprints
        var occluders: [(bin: String, facadeDistance: Double, rings: [[(Double, Double)]])] = []
        for fp in occluderSource where !fp.rings.isEmpty {
            let facadeCoord = GeoProjection.nearestFacade(
                rings: fp.rings, centroid: fp.centroid, from: gps.coordinate
            ).coordinate
            let (fe, fn) = GeoProjection.enuOffset(from: gps.coordinate, to: facadeCoord)
            let fdist = (fe * fe + fn * fn).squareRoot()
            guard fdist <= maxLabelDistanceM + 30 else { continue }
            let rings = fp.rings.map { ring in
                ring.map { GeoProjection.enuOffset(from: gps.coordinate, to: $0) }
            }
            occluders.append((bin: fp.bin, facadeDistance: fdist, rings: rings))
        }

        for c in candidates {
            // Distance/bearing are measured to the facade point so the number
            // matches the wall the user sees and FOV gating is honest.
            let facade = cachedFacades[c.bin]
            let target = facade?.coordinate ?? c.footprint.centroid
            let (e, n) = GeoProjection.enuOffset(from: gps.coordinate, to: target)
            let dist = (e * e + n * n).squareRoot()

            guard dist <= maxLabelDistanceM, dist > 5 else { continue }
            var bearing = atan2(e, n) * 180 / .pi
            if bearing < 0 { bearing += 360 }
            var diff = abs(bearing - camHeading)
            if diff > 180 { diff = 360 - diff }
            guard diff <= halfFOVDegrees else { continue }

            // Back-face cull: if the facade we'd label points away from the
            // user's sightline, we're looking at the building's far wall —
            // it's hidden behind the building's own bulk.
            if let outward = facade?.outwardBearing {
                // The user looks toward the building along `bearing`; the wall
                // should face roughly back at the user (outward ≈ bearing+180).
                var faceAway = abs(outward - bearing)
                if faceAway > 180 { faceAway = 360 - faceAway }
                // faceAway ≈ 180 means the wall faces the user (good);
                // ≈ 0 means it faces the same way we look (rear wall).
                if (180 - faceAway) > maxFacadeAwayDegrees { continue }
            }

            inRange.append(Placed(candidate: c, east: e, north: n, distance: dist, bearing: bearing))
        }

        // Occlusion: a candidate is hidden when ANOTHER, nearer footprint
        // crosses the user→facade sightline. The candidate's own rings are
        // skipped by identity (the facade point sits on its own front wall, so
        // the sightline grazes — not crosses — its own footprint).
        func isOccluded(_ p: Placed) -> Bool {
            let target = (p.east, p.north)
            for occ in occluders where occ.bin != p.candidate.bin {
                // Cheap reject: a building whose nearest wall is already farther
                // than our candidate's wall can't stand between us and it.
                // Facade distances are tight, so a small slack suffices.
                guard occ.facadeDistance < p.distance + 10 else { continue }
                for ring in occ.rings {
                    guard ring.count > 1 else { continue }
                    for i in 0..<(ring.count - 1) {
                        if segmentsIntersect((0, 0), target, ring[i], ring[i + 1]),
                           let t = intersectionParameter((0, 0), target, ring[i], ring[i + 1]),
                           t * p.distance < p.distance - 5 {
                            return true
                        }
                    }
                }
            }
            return false
        }

        // Priority: named buildings, then nearest; angular declutter; cap.
        let prioritized = inRange
            .filter { !isOccluded($0) }
            .sorted {
                if $0.candidate.hasRealName != $1.candidate.hasRealName {
                    return $0.candidate.hasRealName
                }
                return $0.distance < $1.distance
            }

        var chosen: [Placed] = []
        for p in prioritized {
            guard chosen.count < maxVisibleLabels else { break }
            let separated = chosen.allSatisfy {
                var d = abs($0.bearing - p.bearing)
                if d > 180 { d = 360 - d }
                return d >= minLabelSeparationDegrees
            }
            if separated { chosen.append(p) }
        }

        applyVisibleSet(chosen.map { ($0.candidate, $0.distance) })
    }

    private func applyVisibleSet(_ visible: [(OverlayCandidate, Double)]) {
        guard let view = scnView else { return }
        if labelRoot == nil {
            let root = SCNNode()
            view.scene.rootNode.addChildNode(root)
            labelRoot = root
        }
        guard let root = labelRoot else { return }

        let visibleBins = Set(visible.map { $0.0.bin })
        for (bin, node) in shownNodes where !visibleBins.contains(bin) {
            node.removeFromParentNode()
            shownNodes[bin] = nil
        }
        for (candidate, distance) in visible {
            if shownNodes[candidate.bin] == nil,
               let world = cachedWorldPositions[candidate.bin] {
                let node = ARBuildingLabelNode.make(
                    bin: candidate.bin,
                    title: candidate.displayName,
                    aesthetic: candidate.aesthetic,
                    distanceM: distance
                )
                node.position = world
                root.addChildNode(node)
                shownNodes[candidate.bin] = node
            }
        }
        for node in shownNodes.values {
            ARBuildingLabelNode.apply(trustOpacity: node, confident: trust.isConfident)
        }
        visibleLabelCount = shownNodes.count
    }

    private func clearAllNodes() {
        for node in shownNodes.values { node.removeFromParentNode() }
        shownNodes = [:]
        visibleLabelCount = 0
    }

    // MARK: - Tap

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard let view = scnView else { return }
        let point = gesture.location(in: view)
        let hits = view.hitTest(point, options: [.boundingBoxOnly: true])
        for hit in hits {
            if let bin = ARBuildingLabelNode.bin(fromNodeName: hit.node.name),
               let candidate = candidatesByBin[bin] {
                onSelect?(candidate)
                return
            }
        }
    }

    // MARK: - 2D segment math (plan-view occlusion)

    private func segmentsIntersect(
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
    private func intersectionParameter(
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

// MARK: - ARSessionDelegate

extension ARBuildingOverlayController: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard frame.timestamp - lastMainHopTime >= 0.1 else { return }
        lastMainHopTime = frame.timestamp

        // Yaw→compass conversion (gravityAndHeading: yaw=0 → north).
        let yaw = Double(frame.camera.eulerAngles.y)
        var headingDeg = (-yaw * 180.0 / .pi).truncatingRemainder(dividingBy: 360)
        if headingDeg < 0 { headingDeg += 360 }

        let normal: Bool = {
            if case .normal = frame.camera.trackingState { return true }
            return false
        }()

        let timestamp = frame.timestamp
        Task { @MainActor [headingDeg, normal, timestamp] in
            self.arHeadingDegrees = headingDeg
            self.worldTrackingNormal = normal
            // Track the start of a continuous-normal run for the settling gate.
            // Any drop out of normal resets the clock so we re-settle.
            if normal {
                if self.trackingNormalSince == nil { self.trackingNormalSince = timestamp }
            } else {
                self.trackingNormalSince = nil
            }
            // Keep the app-wide compass override alive (LocationService uses
            // it for everything heading-dependent, same as the old scan path).
            self.locationService?.updateARKitHeading(normal ? headingDeg : nil)

            if timestamp - self.lastRefreshTime >= self.refreshInterval {
                self.lastRefreshTime = timestamp
                if let current = self.session.currentFrame {
                    self.refreshPlacement(frame: current)
                }
            }
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        Task { @MainActor in
            print("[AROverlay] session failed: \(error)")
            self.trust = .fallback("AR FAILED")
        }
    }
}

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

    /// One-line card metadata: the street address when the card's title is a
    /// real name (when the title IS the address there's nothing to add).
    /// Simplified to the part before the first comma — borough/zip is noise
    /// when you're standing in front of the building.
    var subtitleLine: String? {
        guard hasRealName, let address, !address.isEmpty else { return nil }
        return address.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) }
    }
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
    /// True when at least one occluder footprint carries real polygon rings.
    /// When false we're on the centroid-only fallback (footprint tiles missing
    /// for this area): occlusion is impossible and distances are to block
    /// centroids, so we never claim `.confident` — see `computeTrust`.
    private var hasFootprints = false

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
    /// Labeling band. Narrower than the camera's ~65° H FOV on purpose: the
    /// question is "what am I pointed AT", not "everything in frame". A wide
    /// band stacks a label on every building across the street. The map picker
    /// keeps a wider forward sector for its "what's around me" job.
    private let halfFOVDegrees = 34.0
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
    /// MainActor tasks starve the UI. (Atomic-enough single Double.)
    nonisolated(unsafe) private var lastMainHopTime: TimeInterval = 0

    // MARK: North self-healing (compass↔ARKit fusion)
    //
    // `.gravityAndHeading` seeds north from the compass once at session start
    // and never revisits it — a bad seed used to persist for the whole session,
    // masked only by the calibrating gate (which is why the surface felt like
    // it was "constantly recalibrating": the delta never shrank). Instead we
    // maintain a slow correction angle from the smoothed compass and rotate
    // label placement by it, so a wrong session north heals in a few seconds.
    /// Committed correction: true heading ≈ ARKit heading + this.
    private(set) var northCorrectionDeg: Double = 0
    /// EMA target the correction converges toward before committing.
    private var pendingCorrectionDeg: Double = 0
    private var hasPendingCorrection = false
    /// Recent raw compass−ARKit deltas (timestamp, signed degrees) — the
    /// correction only moves while these are stable, rejecting magnetometer
    /// spikes from passing trucks / subway grates.
    private var recentDeltaSamples: [(t: TimeInterval, d: Double)] = []
    private let correctionEMAAlpha = 0.05
    private let correctionCommitThresholdDeg = 3.0
    private let deltaStabilityWindowSeconds: TimeInterval = 2.0
    private let deltaStabilitySpreadDeg = 10.0
    /// Sustained-bad-compass timer: `needsCompassCalibration` must hold this
    /// long before we blank labels — brief accuracy dips shouldn't wipe the UI.
    private var compassBadSince: TimeInterval? = nil
    private let compassBadGraceSeconds: TimeInterval = 8.0

    /// ARKit heading with the committed north correction applied — the value
    /// all placement/visibility math should trust.
    var correctedARHeading: Double? {
        arHeadingDegrees.map { normalizeDeg($0 + northCorrectionDeg) }
    }

    private func normalizeDeg(_ a: Double) -> Double {
        var v = a.truncatingRemainder(dividingBy: 360)
        if v < 0 { v += 360 }
        return v
    }

    /// Signed shortest angular difference a−b in (−180, 180].
    private func signedDelta(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    /// Feed one 10Hz heading observation into the correction estimator.
    private func updateNorthCorrection(now: TimeInterval) {
        guard worldTrackingNormal,
              let ar = arHeadingDegrees,
              let ls = locationService,
              !ls.needsCompassCalibration,
              let since = trackingNormalSince, now - since >= headingSettleSeconds
        else {
            recentDeltaSamples.removeAll(keepingCapacity: true)
            return
        }
        let raw = signedDelta(ls.smoothedHeading, ar)
        recentDeltaSamples.append((now, raw))
        recentDeltaSamples.removeAll { now - $0.t > deltaStabilityWindowSeconds }
        guard let first = recentDeltaSamples.first,
              now - first.t >= deltaStabilityWindowSeconds * 0.75 else { return }
        // Spread around the newest sample (all deltas are near each other when
        // stable, so signed distance to the latest is wrap-safe).
        let spread = recentDeltaSamples
            .map { abs(signedDelta($0.d, raw)) }
            .max() ?? 0
        guard spread < deltaStabilitySpreadDeg else { return }

        if !hasPendingCorrection {
            pendingCorrectionDeg = northCorrectionDeg
            hasPendingCorrection = true
        }
        pendingCorrectionDeg += correctionEMAAlpha * signedDelta(raw, pendingCorrectionDeg)
        if abs(signedDelta(pendingCorrectionDeg, northCorrectionDeg)) > correctionCommitThresholdDeg {
            northCorrectionDeg = pendingCorrectionDeg
            // Rotate the whole label frame: force a re-anchor epoch (cheap —
            // recomputes ≤ a few dozen cached positions, rebuilds ≤5 nodes).
            anchorGPS = nil
            print(String(format: "[AROverlay] north correction committed: %+.1f°", northCorrectionDeg))
        }
    }

    // MARK: - Lifecycle

    func attach(to view: ARSCNView) {
        scnView = view
        view.session = session
        view.delegate = self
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
        resetHeadingEstimation()
        if geoModeEnabled {
            startGeoSession()
        } else {
            let cfg = ARWorldTrackingConfiguration()
            cfg.planeDetection = []
            cfg.worldAlignment = .gravityAndHeading
            session.run(cfg, options: [.removeExistingAnchors, .resetTracking])
        }
    }

    func stop() {
        guard running else { return }
        session.pause()
        running = false
        clearAllNodes()
        clearGeoAnchors()
        anchorGPS = nil
        cachedWorldPositions = [:]
        trackingNormalSince = nil
        resetHeadingEstimation()
        // Clear any compass override we were feeding.
        locationService?.updateARKitHeading(nil)
    }

    /// A fresh session means a fresh ARKit north — start estimating over.
    private func resetHeadingEstimation() {
        northCorrectionDeg = 0
        pendingCorrectionDeg = 0
        hasPendingCorrection = false
        recentDeltaSamples.removeAll()
        compassBadSince = nil
    }

    /// Deep-copies the current camera pixel buffer the instant it's called.
    /// ARKit recycles `capturedImage` buffers from a small pool, so holding the
    /// original past the frame is unsafe — copying both bi-planar YCbCr planes
    /// (~a few ms) freezes the exact frame the user saw at tap time. Reads the
    /// ARKit buffer directly (not `scnView.snapshot()`) so pills aren't baked in.
    func captureFrame() -> CVPixelBuffer? {
        guard let source = session.currentFrame?.capturedImage else { return nil }
        var copy: CVPixelBuffer?
        CVPixelBufferCreate(
            nil,
            CVPixelBufferGetWidth(source),
            CVPixelBufferGetHeight(source),
            CVPixelBufferGetPixelFormatType(source),
            CVBufferCopyAttachments(source, .shouldPropagate),
            &copy
        )
        guard let copy else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(copy, [])
        for plane in 0..<CVPixelBufferGetPlaneCount(source) {
            guard let src = CVPixelBufferGetBaseAddressOfPlane(source, plane),
                  let dst = CVPixelBufferGetBaseAddressOfPlane(copy, plane) else { continue }
            let srcStride = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
            let dstStride = CVPixelBufferGetBytesPerRowOfPlane(copy, plane)
            let height = CVPixelBufferGetHeightOfPlane(source, plane)
            if srcStride == dstStride {
                memcpy(dst, src, srcStride * height)
            } else {
                for row in 0..<height {
                    memcpy(dst + row * dstStride, src + row * srcStride, min(srcStride, dstStride))
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(copy, [])
        CVPixelBufferUnlockBaseAddress(source, .readOnly)
        CVBufferPropagateAttachments(source, copy)
        return copy
    }

    /// Shared across captures — building a CIContext per shot was a visible
    /// main-thread hitch in the old `snapshot()` path.
    nonisolated(unsafe) private static let photoContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Converts a captured buffer to a display-oriented UIImage off the main
    /// actor. Portrait sessions need `.right`; landscape follows the interface.
    func renderPhoto(from buffer: CVPixelBuffer) async -> UIImage? {
        let orientation: CGImagePropertyOrientation
        switch scnView?.window?.windowScene?.interfaceOrientation {
        case .landscapeLeft: orientation = .down
        case .landscapeRight: orientation = .up
        case .portraitUpsideDown: orientation = .left
        default: orientation = .right
        }
        return await Task.detached(priority: .userInitiated) {
            let oriented = CIImage(cvPixelBuffer: buffer).oriented(orientation)
            guard let cg = Self.photoContext.createCGImage(oriented, from: oriented.extent) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }

    /// `occluders` is every footprint near the user (labelable or not); pass
    /// the full tile set so anonymous buildings still block what's behind them.
    func setCandidates(_ new: [OverlayCandidate], occluders: [FootprintBuilding] = []) {
        candidates = new
        candidatesByBin = Dictionary(uniqueKeysWithValues: new.map { ($0.bin, $0) })
        occluderFootprints = occluders
        // Real geometry present only if some footprint has rings. In the
        // centroid-only fallback both `occluders` and the candidates' own
        // footprints are ring-less.
        hasFootprints = occluders.contains { !$0.rings.isEmpty }
            || new.contains { !$0.footprint.rings.isEmpty }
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
            // Persistence gate: brief accuracy dips used to blank the whole
            // surface instantly; only hide labels when the compass has been
            // bad for a sustained stretch.
            if compassBadSince == nil { compassBadSince = now }
            if now - compassBadSince! > compassBadGraceSeconds {
                return .calibrating("COMPASS — SWEEP PHONE IN A FIGURE-8")
            }
        } else {
            compassBadSince = nil
        }

        // Delta measured against the CORRECTED heading: once the north
        // correction has healed a bad session start, the gate stops re-firing.
        var delta: Double? = nil
        if let ar = correctedARHeading, let compass = locationService?.smoothedHeading {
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
        // 30–60° split: the correction loop is actively converging on it —
        // show dimmed instead of blanking while it heals.
        if let d = delta, d > 30 { return .degraded("ALIGNING Δ\(Int(d))°") }
        // Centroid-only fallback (footprint tiles missing for this area): no
        // occlusion possible and distances are to block centroids, so labels
        // can land on the building behind the one you're facing. Never claim
        // confidence — render dimmed and point at the picker.
        if !hasFootprints { return .degraded("APPROX — NO FOOTPRINTS") }
        return .confident
    }

    // MARK: - Placement

    private func refreshPlacement(frame: ARFrame) {
        // Geo mode: VPS owns placement via ARGeoAnchors — none of the
        // GPS/heading math below applies. Trust mirrors localization state.
        if geoModeEnabled {
            if geoLocalized {
                placeGeoAnchorsIfNeeded()
                trust = .confident
            } else {
                trust = .calibrating("GEO — \(geoStatusText)")
            }
            visibleLabelCount = geoNodes.count
            return
        }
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

        // Re-anchor epoch: first placement, GPS corrected by >8m, or a new
        // north correction was committed (which nils anchorGPS). World
        // positions come from GPS→ENU rotated by `northCorrectionDeg` onto
        // ARKit's axes: the correction is how a wrong session-start north
        // heals — see `updateNorthCorrection`.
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
                let (fe, fn) = GeoProjection.enuOffset(from: gps.coordinate, to: facade.coordinate)
                let facadeDist = (fe * fe + fn * fn).squareRoot()
                cachedWorldPositions[c.bin] = SCNVector3(GeoProjection.worldPosition(
                    target: facade.coordinate,
                    cameraGeo: gps.coordinate,
                    cameraWorld: cameraWorld,
                    altitudeAboveGround: GeoProjection.labelAltitude(
                        heightRoofM: c.footprint.heightM,
                        distanceM: facadeDist
                    ),
                    northCorrectionDeg: northCorrectionDeg
                ))
            }
            // Anchors moved — rebuild shown nodes from scratch.
            clearAllNodes()
        }

        guard let camHeading = correctedARHeading else { return }

        // ENU of every candidate relative to the user, plus polygon rings in
        // ENU for the occlusion test (only buildings near enough to matter).
        struct Placed {
            let candidate: OverlayCandidate
            let east: Double
            let north: Double
            let distance: Double
            let bearing: Double
            /// How far off the camera's sightline this candidate sits (deg).
            let bearingOff: Double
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
        let occluders = GeoProjection.occluders(
            from: occluderSource,
            user: gps.coordinate,
            maxDistanceM: maxLabelDistanceM + 30
        )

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

            inRange.append(Placed(candidate: c, east: e, north: n, distance: dist, bearing: bearing, bearingOff: diff))
        }

        // Occlusion: a candidate is hidden when ANOTHER, nearer footprint
        // crosses the user→facade sightline. Shared with the map picker so
        // both agree on "what's in front". No-op in the ring-less fallback
        // (occluders empty) — honesty is enforced upstream by the trust gate.
        func isOccluded(_ p: Placed) -> Bool {
            GeoProjection.isOccluded(
                target: (p.east, p.north),
                targetDistance: p.distance,
                selfBin: p.candidate.bin,
                occluders: occluders
            )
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

        // Dominant-target pass: when the user is clearly pointed at ONE
        // building — the nearest is well-centred and much closer than the next
        // — show just it (plus anything nearer still). Stops a far building
        // across the street from getting a co-equal label when you're standing
        // right in front of something. Only trusted with real footprints.
        let gpsAcc = gps.horizontalAccuracy
        func confidence(_ p: Placed, dominant: Bool = false) -> Double {
            registrationConfidence(
                bearingOffDeg: p.bearingOff,
                distanceM: p.distance,
                gpsAccuracy: gpsAcc,
                dominant: dominant
            )
        }

        let nearestFirst = prioritized.sorted { $0.distance < $1.distance }
        if hasFootprints, let lead = nearestFirst.first,
           bearingDelta(lead.bearing, camHeading) <= 12 {
            let next = nearestFirst.first { $0.candidate.bin != lead.candidate.bin }
            let dominates = next.map { lead.distance / $0.distance < 0.6 } ?? true
            if dominates {
                applyVisibleSet([(lead.candidate, lead.distance, confidence(lead, dominant: true))])
                return
            }
        }

        var chosen: [Placed] = []
        for p in prioritized {
            guard chosen.count < maxVisibleLabels else { break }
            let separated = chosen.allSatisfy {
                bearingDelta($0.bearing, p.bearing) >= minLabelSeparationDegrees
            }
            if separated { chosen.append(p) }
        }

        applyVisibleSet(chosen.map { ($0.candidate, $0.distance, confidence($0)) })
    }

    /// Honest-ish registration confidence for one shown label, derived from
    /// the same signals the trust gate uses: footprint geometry available,
    /// how centred the candidate is in the sightline, its distance, GPS
    /// accuracy, and the current trust band. Deliberately capped below 100% —
    /// this is dead reckoning, not recognition.
    private func registrationConfidence(
        bearingOffDeg: Double,
        distanceM: Double,
        gpsAccuracy: Double,
        dominant: Bool
    ) -> Double {
        var conf = hasFootprints ? 0.92 : 0.55
        conf -= (bearingOffDeg / halfFOVDegrees) * 0.15
        conf -= min(distanceM / maxLabelDistanceM, 1) * 0.12
        if gpsAccuracy > 20 { conf -= 0.08 }
        if case .degraded = trust { conf -= 0.15 }
        if dominant { conf += 0.04 }
        return min(max(conf, 0.25), 0.97)
    }

    private func applyVisibleSet(_ visible: [(OverlayCandidate, Double, Double)]) {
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
        for (candidate, distance, confidence) in visible {
            if shownNodes[candidate.bin] == nil,
               let world = cachedWorldPositions[candidate.bin] {
                let node = ARBuildingLabelNode.make(
                    bin: candidate.bin,
                    title: candidate.displayName,
                    subtitle: candidate.subtitleLine,
                    aesthetic: candidate.aesthetic,
                    distanceM: distance,
                    confidence: confidence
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

    /// Scale-pulse the label for `bin` so the selection card visibly
    /// corresponds to a building. No-op when the label isn't shown.
    func highlight(bin: String) {
        guard let node = shownNodes[bin] ?? geoNodes[bin] else { return }
        let up = SCNAction.scale(to: 1.18, duration: 0.12)
        up.timingMode = .easeOut
        let down = SCNAction.scale(to: 1.0, duration: 0.18)
        down.timingMode = .easeInEaseOut
        node.runAction(.sequence([up, down]))
    }

    // MARK: - ARGeoTracking experiment (DBG-only)
    //
    // Field-comparison mode: Apple's VPS owns north and position, so labels
    // should lock to facades with none of the compass fusion above. Scoped as
    // an experiment — no coaching UI, no fallback polish. Toggled from the
    // debug HUD; restarts the session.

    private(set) var geoModeEnabled = false
    private(set) var geoStatusText = "OFF"
    private(set) var geoLocalized = false
    private var geoAnchorBins: [UUID: String] = [:]
    private var geoNodes: [String: SCNNode] = [:]
    private var geoAnchorsPlaced = false

    var geoTrackingSupported: Bool { ARGeoTrackingConfiguration.isSupported }

    func setGeoMode(_ on: Bool) {
        guard geoModeEnabled != on else { return }
        geoModeEnabled = on
        guard running else { return }
        session.pause()
        clearAllNodes()
        clearGeoAnchors()
        anchorGPS = nil
        cachedWorldPositions = [:]
        cachedFacades = [:]
        trackingNormalSince = nil
        resetHeadingEstimation()
        if on {
            startGeoSession()
        } else {
            geoStatusText = "OFF"
            let cfg = ARWorldTrackingConfiguration()
            cfg.planeDetection = []
            cfg.worldAlignment = .gravityAndHeading
            session.run(cfg, options: [.removeExistingAnchors, .resetTracking])
        }
    }

    private func startGeoSession() {
        guard ARGeoTrackingConfiguration.isSupported else {
            geoStatusText = "UNSUPPORTED DEVICE"
            geoModeEnabled = false
            let cfg = ARWorldTrackingConfiguration()
            cfg.planeDetection = []
            cfg.worldAlignment = .gravityAndHeading
            session.run(cfg, options: [.removeExistingAnchors, .resetTracking])
            return
        }
        geoStatusText = "CHECKING COVERAGE"
        session.run(ARGeoTrackingConfiguration(), options: [.removeExistingAnchors, .resetTracking])
        ARGeoTrackingConfiguration.checkAvailability { [weak self] available, _ in
            Task { @MainActor in
                guard let self, self.geoModeEnabled else { return }
                if !available { self.geoStatusText = "NO VPS COVERAGE HERE" }
            }
        }
    }

    private func clearGeoAnchors() {
        for (uuid, _) in geoAnchorBins {
            if let anchor = session.currentFrame?.anchors.first(where: { $0.identifier == uuid }) {
                session.remove(anchor: anchor)
            }
        }
        for node in geoNodes.values { node.removeFromParentNode() }
        geoAnchorBins = [:]
        geoNodes = [:]
        geoAnchorsPlaced = false
    }

    /// Once localized, drop one ARGeoAnchor per nearby labelable candidate at
    /// its facade point; VPS keeps them glued from then on.
    private func placeGeoAnchorsIfNeeded() {
        guard geoModeEnabled, !geoAnchorsPlaced, !candidates.isEmpty,
              let gps = locationService?.smoothedLocation ?? locationService?.location else { return }
        geoAnchorsPlaced = true
        let nearby = candidates
            .map { c -> (OverlayCandidate, GeoProjection.Facade, Double) in
                let facade = GeoProjection.nearestFacade(
                    rings: c.footprint.rings,
                    centroid: c.footprint.centroid,
                    from: gps.coordinate
                )
                let (e, n) = GeoProjection.enuOffset(from: gps.coordinate, to: facade.coordinate)
                return (c, facade, (e * e + n * n).squareRoot())
            }
            .filter { $0.2 <= maxLabelDistanceM && $0.2 > 5 }
            .sorted { $0.2 < $1.2 }
            .prefix(8)
        for (c, facade, dist) in nearby {
            let anchor = ARGeoAnchor(coordinate: facade.coordinate)
            geoAnchorBins[anchor.identifier] = c.bin
            session.add(anchor: anchor)
            // Node is attached in renderer(_:didAdd:for:); pre-build it here
            // so the delegate only has to parent it.
            let node = ARBuildingLabelNode.make(
                bin: c.bin,
                title: c.displayName,
                subtitle: c.subtitleLine,
                aesthetic: c.aesthetic,
                distanceM: dist,
                // VPS owns registration in geo mode — flat high confidence.
                confidence: 0.9
            )
            // Geo anchors resolve to ground level; lift the label up the face.
            node.position = SCNVector3(
                0,
                Float(GeoProjection.labelAltitude(heightRoofM: c.footprint.heightM, distanceM: dist)),
                0
            )
            geoNodes[c.bin] = node
        }
        visibleLabelCount = geoNodes.count
        print("[AROverlay] geo mode placed \(geoNodes.count) anchors")
    }

    // MARK: - Bearing math

    /// Absolute smallest angle (0–180) between two compass bearings.
    private func bearingDelta(_ a: Double, _ b: Double) -> Double {
        var d = abs(a - b)
        if d > 180 { d = 360 - d }
        return d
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
            self.updateNorthCorrection(now: timestamp)

            if timestamp - self.lastRefreshTime >= self.refreshInterval {
                self.lastRefreshTime = timestamp
                if let current = self.session.currentFrame {
                    self.refreshPlacement(frame: current)
                }
            }
        }
    }

    nonisolated func session(_ session: ARSession, didChange geoTrackingStatus: ARGeoTrackingStatus) {
        let state = geoTrackingStatus.state
        let reason = geoTrackingStatus.stateReason
        Task { @MainActor in
            guard self.geoModeEnabled else { return }
            self.geoLocalized = (state == .localized)
            switch state {
            case .localized: self.geoStatusText = "LOCALIZED"
            case .localizing: self.geoStatusText = "LOCALIZING — AIM AT BUILDINGS"
            case .initializing: self.geoStatusText = "INITIALIZING"
            case .notAvailable: self.geoStatusText = "NOT AVAILABLE"
            @unknown default: self.geoStatusText = "UNKNOWN"
            }
            if reason != .none {
                print("[AROverlay] geo state=\(state.rawValue) reason=\(reason.rawValue)")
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

// MARK: - ARSCNViewDelegate (geo-anchor node attachment)

extension ARBuildingOverlayController: ARSCNViewDelegate {
    nonisolated func renderer(_ renderer: SCNSceneRenderer, didAdd node: SCNNode, for anchor: ARAnchor) {
        guard anchor is ARGeoAnchor else { return }
        let id = anchor.identifier
        Task { @MainActor in
            guard let bin = self.geoAnchorBins[id],
                  let label = self.geoNodes[bin] else { return }
            node.addChildNode(label)
        }
    }
}

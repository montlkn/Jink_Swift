import Foundation
import ARKit
import SceneKit
import CoreLocation
import UIKit
import SwiftUI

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
    /// True once the session was paused for sitting untouched and still. The
    /// scan view shows a tap-to-resume layer while this is set.
    private(set) var idlePaused = false
    /// ARKit clock of the last tap or real camera movement. nil = restamp on
    /// the next frame hop.
    private var lastActivityAt: TimeInterval?
    private var lastActivityHeading: Double?
    private let idlePauseSeconds: TimeInterval = 180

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

    /// Camera-INDEPENDENT local offset per candidate, cached per anchor epoch.
    /// A node's world position is `cameraWorld(now) + cachedLocalOffset[bin]`,
    /// recomputed every frame in `reRegisterNodes` so ARKit VIO drift (which
    /// lives entirely in the live camera term) is cancelled instead of baked
    /// into a stale weld. Depends only on (anchorGPS, facade, northCorrection,
    /// altitude) — all fixed within an epoch.
    private var cachedLocalOffset: [String: SCNVector3] = [:]
    /// Facade point (closest wall to the user) per candidate, cached per anchor
    /// epoch — depends only on user position, which is fixed within an epoch.
    private var cachedFacades: [String: GeoProjection.Facade] = [:]
    private var anchorGPS: CLLocation?
    private var shownNodes: [String: SCNNode] = [:]

    // MARK: Continuous re-registration (VIO-drift cancel)
    //
    // Nodes are re-based to `cameraWorld(now) + cachedLocalOffset` every 10Hz
    // hop and eased in with a hysteresis deadband, so a stationary node stays
    // bit-frozen while a drifting camera pose is quietly corrected. A
    // stationarity gate disables it while the user actually walks, so ARKit's
    // own world-hold supplies true parallax until the >8m re-anchor re-seeds.
    /// EMA gain per hop (~10Hz → τ ≈ 0.45s).
    private let reRegisterLerpK: Float = 0.2
    /// Ceiling on a single re-registration step (≈2 m/s at 10Hz).
    private let reRegisterMaxStepM: Float = 0.2
    /// Hysteresis: a settled node only starts tracking again past ENTER, and
    /// re-locks once error drops under EXIT. Keeps a still node perfectly still.
    private let reRegisterDeadbandEnterM: Float = 0.08
    private let reRegisterDeadbandExitM: Float = 0.02
    /// Below this camera speed we treat the user as stationary and cancel drift.
    private let stationarySpeedMPS = 0.12
    private var lastCamWorld: SIMD3<Float>? = nil
    private var lastCamTime: TimeInterval = 0
    /// Per-bin lock flag for the deadband hysteresis.
    private var nodeSettled: [String: Bool] = [:]

    // MARK: Visible-set stability
    /// The bin currently held by the dominant-target pass, for its hysteresis.
    private var lastDominantBin: String? = nil

    // MARK: Steady focus (reference strip)
    //
    // The pins carry no image, so "am I pointed at the right building?" has no
    // answer in the viewfinder. The UI answers it with a photo — but a photo
    // that re-fetched every time the dominant pin flickered would be worse
    // than none, so what the UI observes is not `lastDominantBin`. It is a
    // deliberately sticky version of it: a bin has to hold focus for
    // `focusDwellSeconds` before it is published, and once published it is
    // only released after `focusReleaseSeconds` of absence. Brief flips
    // straight back to the same bin therefore change nothing at all.
    private(set) var focusedCandidate: OverlayCandidate? = nil
    private var focusPendingBin: String? = nil
    private var focusPendingSince: TimeInterval = 0
    private var focusLastSeen: TimeInterval = 0
    private let focusDwellSeconds: TimeInterval = 0.9
    /// A label within this many degrees of the crosshair counts as what the
    /// user is pointed at, for the photo strip.
    private let focusMaxOffDegrees = 12.0
    private let focusReleaseSeconds: TimeInterval = 1.6

    // MARK: Focus footprint outline
    //
    // The geometric half of the "which building is that?" answer: the focused
    // building's actual footprint, drawn on the ground in its archetype
    // colour. A photo says what it looks like; this says which shape in front
    // of you it is — the thing a floating name can never do. Driven by the
    // same debounced focus as the reference strip, so it appears and leaves
    // once rather than blinking with every dominance flip.
    private var outlineNode: SCNNode?
    private var outlineBin: String?
    /// Ground-level, camera-independent offset of the outline's anchor
    /// (the footprint centroid), re-based exactly like a label node.
    private var outlineLocalOffset: SCNVector3?
    /// Consecutive refreshes a shown bin has been absent from the visible set.
    private var missCounts: [String: Int] = [:]
    /// Misses required before a node is actually removed (×refreshInterval).
    private let removalMissThreshold = 2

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
    private let headingSettleSeconds: TimeInterval = 0.8
    private let refreshInterval: TimeInterval = 0.5
    private var lastRefreshTime: TimeInterval = 0
    /// Timestamp tracking is first continuously `.normal`; nil whenever we're
    /// not in normal tracking. Drives the settling window.
    private var trackingNormalSince: TimeInterval? = nil
    /// Timestamp tracking most recently dropped out of `.normal`. A brief dip
    /// (< `trackingDipGraceSeconds`) is tolerated without nilling the settle
    /// clock — ARKit world-north is continuous within a session, so a one-frame
    /// `.limited(.relocalizing/.excessiveMotion)` shouldn't blank labels for a
    /// full re-settle. Only a sustained loss counts.
    private var trackingLimitedSince: TimeInterval? = nil
    private let trackingDipGraceSeconds: TimeInterval = 0.5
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
    private let correctionCommitThresholdDeg = 5.0
    private let deltaStabilityWindowSeconds: TimeInterval = 2.0
    private let deltaStabilitySpreadDeg = 10.0
    /// Once a correction commits, hold off re-committing for this long unless the
    /// error is large — stops the free-running EMA from re-committing every few
    /// seconds on steady-state compass↔ARKit wander (the standing-still drift).
    private let correctionRefractorySeconds: TimeInterval = 5.0
    /// A pending error above this bypasses the refractory, so a genuinely bad
    /// (~30°) session-start north still heals fast.
    private let correctionLargeErrorBypassDeg = 10.0
    private var lastCommitTime: TimeInterval? = nil
    /// Sustained-bad-compass timer: `needsCompassCalibration` must hold this
    /// long before we blank labels — brief accuracy dips shouldn't wipe the UI.
    private var compassBadSince: TimeInterval? = nil
    private let compassBadGraceSeconds: TimeInterval = 8.0
    /// Sustained heading-split (ARKit↔compass > 60°) timer. A momentary spike
    /// dims labels (degraded) rather than hiding them; only a split held past
    /// `deltaHideGraceSeconds` hides. 50/60 hysteresis keeps it from toggling.
    private var deltaBadSince: TimeInterval? = nil
    private let deltaHideGraceSeconds: TimeInterval = 2.5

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
        let err = abs(signedDelta(pendingCorrectionDeg, northCorrectionDeg))
        let refractoryOK = lastCommitTime.map { now - $0 >= correctionRefractorySeconds } ?? true
        let bigError = err > correctionLargeErrorBypassDeg
        if err > correctionCommitThresholdDeg, refractoryOK || bigError {
            northCorrectionDeg = pendingCorrectionDeg
            lastCommitTime = now
            // Force a fresh stability window before the next commit can fire.
            recentDeltaSamples.removeAll(keepingCapacity: true)
            // Rotate the label frame IN PLACE: recompute the cached offsets and
            // let `reRegisterNodes` glide the ≤5 shown nodes. No re-anchor, no
            // teardown — that blink was the old churn.
            if let user = anchorGPS?.coordinate { rebuildCachedOffsets(user: user) }
            print(String(format: "[AROverlay] north correction committed: %+.1f°", northCorrectionDeg))
        }
    }

    // MARK: - Lifecycle

    func attach(to view: ARSCNView) {
        scnView = view
        view.session = session
        view.delegate = self
        // Labels use constant-lit materials, so light estimation buys nothing.
        // The rest are per-frame render costs with no effect on registration:
        // tracking and label placement run off the ARKit pose, not the view.
        view.automaticallyUpdatesLighting = false
        view.preferredFramesPerSecond = 30
        view.antialiasingMode = .none
        view.rendersCameraGrain = false
        view.rendersMotionBlur = false
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        view.addGestureRecognizer(tap)
    }

    func configure(locationService: LocationService) {
        self.locationService = locationService
    }

    func start() {
        guard !running else { return }
        running = true
        idlePaused = false
        lastActivityAt = nil
        lastActivityHeading = nil
        session.delegate = self
        resetHeadingEstimation()
        // Geo (VPS) is the default and we retry it on every entry; a prior
        // session may have fallen back to world tracking, so re-arm geo here.
        // `startGeoSession` auto-falls-back when VPS is unsupported/unavailable.
        geoModeEnabled = true
        geoLocalized = false
        geoSessionStartedAt = nil
        geoCoverageConfirmed = false
        startGeoSession()
    }

    /// Pause after a long stretch of no taps and no camera movement, so a phone
    /// left pointed at a building stops burning camera, tracking and GPU.
    /// Resuming goes through the normal `start()`, so registration is rebuilt
    /// the same way as a fresh entry to the tab.
    private func pauseForIdle() {
        stop()
        idlePaused = true
    }

    func resumeFromIdle() {
        guard idlePaused else { return }
        start()
    }

    func noteInteraction() { lastActivityAt = nil }

    func stop() {
        guard running else { return }
        idlePaused = false
        session.pause()
        running = false
        clearAllNodes()
        clearGeoAnchors()
        anchorGPS = nil
        cachedLocalOffset = [:]
        lastCamWorld = nil
        trackingNormalSince = nil
        trackingLimitedSince = nil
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
        deltaBadSince = nil
        lastCommitTime = nil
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
        let old = candidatesByBin
        candidates = new
        candidatesByBin = Dictionary(uniqueKeysWithValues: new.map { ($0.bin, $0) })
        occluderFootprints = occluders
        // Real geometry present only if some footprint has rings. In the
        // centroid-only fallback both `occluders` and the candidates' own
        // footprints are ring-less.
        hasFootprints = occluders.contains { !$0.rings.isEmpty }
            || new.contains { !$0.footprint.rings.isEmpty }
        // Diff, never wipe. This used to clear every pin and geo anchor on
        // each call, and it is called on every ~40m of walking and again when
        // names arrive, so labels vanished mid-walk and (in geo mode) stayed
        // gone until the next localized placement. Now only a label whose
        // building left the set, or whose text changed, is torn down; the
        // per-refresh visibility pass re-adds whatever should be showing.
        let stale = Set(shownNodes.keys).union(geoNodes.keys).filter { bin in
            guard let n = candidatesByBin[bin], let o = old[bin] else { return true }
            return n.displayName != o.displayName || n.aesthetic != o.aesthetic
                || n.subtitleLine != o.subtitleLine
        }
        for bin in stale {
            removeBridgeNode(bin)
            removeGeoNode(bin)
        }
        if let f = focusedCandidate {
            focusedCandidate = candidatesByBin[f.bin]
            if focusedCandidate == nil { rebuildFocusOutline() }
        }
        // Offsets for any new bins, against the current anchor. Unchanged
        // bins get identical offsets, so their nodes do not move.
        if let user = anchorGPS?.coordinate { rebuildCachedOffsets(user: user) }
        visibleLabelCount = shownNodes.count + geoNodes.count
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
        // A >60° ARKit↔compass split means one of them is badly wrong. Rather
        // than blink labels the instant a magnetometer spike crosses 60, dim
        // them (degraded) and only HIDE once the split has held for a grace.
        // 50/60 hysteresis stops the on/dim/off strobe at a sustained ~60° bias.
        if let d = delta {
            if d > 60 {
                if deltaBadSince == nil { deltaBadSince = now }
                if now - deltaBadSince! > deltaHideGraceSeconds {
                    return .calibrating("COMPASS — SWEEP PHONE IN A FIGURE-8")
                }
                return .degraded("ALIGNING Δ\(Int(d))°")
            } else if d < 50 {
                deltaBadSince = nil
            }
            // 50–60: latch — leave deltaBadSince as-is.
        }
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
        // Geo mode, LOCALIZED: VPS owns placement via ARGeoAnchors — drift-free.
        // The first time we localize, clear the bridge world-tracking nodes so we
        // don't render both. None of the GPS/heading math below applies.
        //
        // Both modes share the visibility pass below (range, FOV, occlusion,
        // declutter), so the geo labels follow where you point. Geo used to
        // anchor the 8 nearest buildings ONCE at localization and never
        // revisit them: turn around, or face past those 8, and the view stayed
        // empty until a tab switch restarted the session.
        let geoActive = geoModeEnabled && geoLocalized
        if geoActive {
            // Hand-off: the bridge's world-placed pins give way to geo anchors.
            if !shownNodes.isEmpty { for bin in Array(shownNodes.keys) { removeBridgeNode(bin) } }
        } else if !geoNodes.isEmpty {
            // Localization lost: geo anchors stop tracking, the bridge resumes.
            for bin in Array(geoNodes.keys) { removeGeoNode(bin) }
        }
        // Geo mode, NOT yet localized: VPS localization takes a few seconds, and
        // making the user wait for it is the "nothing shows up" complaint. The
        // geo config runs ordinary world tracking meanwhile, so fall through to
        // the GPS/heading placement engine and show pins near-instantly. Once
        // `geoLocalized` flips (branch above), we hand off to the drift-free geo
        // anchors. No early return here — this is the bridge.
        guard let ls = locationService else { return }
        let gps = ls.smoothedLocation ?? ls.location

        trust = geoActive ? .confident : computeTrust(gps: gps, now: frame.timestamp)
        guard trust.showsLabels, let gps else {
            labelRoot?.isHidden = true
            visibleLabelCount = 0
            return
        }
        labelRoot?.isHidden = false

        let cam = frame.camera.transform.columns.3
        let cameraWorld = SIMD3<Float>(cam.x, cam.y, cam.z)

        // Re-anchor epoch: first placement or GPS corrected by >8m. A committed
        // north correction rebuilds the cached offsets in place (no epoch reset,
        // no teardown), so the ≤5 shown nodes glide to the rotated frame instead
        // of blinking — see `updateNorthCorrection`.
        if anchorGPS == nil || anchorGPS!.distance(from: gps) > reAnchorThresholdM {
            anchorGPS = gps
            rebuildCachedOffsets(user: gps.coordinate)
            // Nodes are NOT torn down here: `reRegisterNodes` eases survivors to
            // the new offsets and `applyVisibleSet` adds/removes by diff.
        }

        // Everything below decides/places against the FROZEN anchor fix, not the
        // live one: node offsets were baked from `anchorGPS`, so judging
        // distance/bearing/occlusion from that same origin keeps the visible set
        // as stable as the glued nodes. Only heading stays live (aiming).
        guard let anchor = anchorGPS else { return }
        // Localized VPS heading is already true north; the compass fusion
        // correction only exists to heal world tracking's seeded north.
        guard let camHeading = geoActive ? arHeadingDegrees : correctedARHeading else { return }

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
            user: anchor.coordinate,
            maxDistanceM: maxLabelDistanceM + 30
        )

        for c in candidates {
            // Distance/bearing are measured to the facade point so the number
            // matches the wall the user sees and FOV gating is honest.
            let facade = cachedFacades[c.bin]
            let target = facade?.coordinate ?? c.footprint.centroid
            let (e, n) = GeoProjection.enuOffset(from: anchor.coordinate, to: target)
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
        let gpsAcc = anchor.horizontalAccuracy
        func confidence(_ p: Placed, dominant: Bool = false) -> Double {
            registrationConfidence(
                bearingOffDeg: p.bearingOff,
                distanceM: p.distance,
                gpsAccuracy: gpsAcc,
                dominant: dominant
            )
        }

        let nearestFirst = prioritized.sorted { $0.distance < $1.distance }
        if hasFootprints, let lead = nearestFirst.first {
            let next = nearestFirst.first { $0.candidate.bin != lead.candidate.bin }
            // Hysteresis: enter dominant at 12°/0.60, but once locked onto a bin
            // only leave past 16°/0.72 — so 1–2° hand-shake yaw (the live term
            // that survives the frozen-anchor switch) can't flip one-vs-many.
            let staying = (lastDominantBin == lead.candidate.bin)
            let angleGate = staying ? 16.0 : 12.0
            let ratioGate = staying ? 0.72 : 0.60
            let centred = bearingDelta(lead.bearing, camHeading) <= angleGate
            let dominates = next.map { lead.distance / $0.distance < ratioGate } ?? true
            if centred && dominates {
                lastDominantBin = lead.candidate.bin
                updateFocus(bin: lead.candidate.bin)
                let one = [(lead.candidate, lead.distance, confidence(lead, dominant: true))]
                if geoActive { applyGeoVisibleSet(one, user: anchor.coordinate) }
                else { applyVisibleSet(one, cameraWorld: cameraWorld) }
                return
            }
        }
        lastDominantBin = nil

        var chosen: [Placed] = []
        for p in prioritized {
            guard chosen.count < maxVisibleLabels else { break }
            let separated = chosen.allSatisfy {
                bearingDelta($0.bearing, p.bearing) >= minLabelSeparationDegrees
            }
            if separated { chosen.append(p) }
        }

        // The photo strip follows the label nearest the crosshair. It used to
        // follow only the dominant pass (one building centred AND under 60%
        // of the next one's distance), which a Midtown street of adjacent
        // buildings at similar range almost never satisfies, so the photo
        // essentially never appeared.
        let centred = chosen.min { $0.bearingOff < $1.bearingOff }
        updateFocus(bin: centred.flatMap { $0.bearingOff <= focusMaxOffDegrees ? $0.candidate.bin : nil })

        let visible = chosen.map { ($0.candidate, $0.distance, confidence($0)) }
        if geoActive { applyGeoVisibleSet(visible, user: anchor.coordinate) }
        else { applyVisibleSet(visible, cameraWorld: cameraWorld) }
    }

    /// Debounce the dominant bin into a publishable focus. Entry costs a
    /// dwell, exit costs a grace period, and re-entry inside the grace period
    /// is free — the three rules that keep a thumbnail from strobing while the
    /// user pans across a block.
    private func updateFocus(bin: String?) {
        let now = CACurrentMediaTime()

        guard let bin else {
            // Hold the current focus through a brief loss of dominance.
            if focusedCandidate != nil, now - focusLastSeen < focusReleaseSeconds { return }
            focusedCandidate = nil
            focusPendingBin = nil
            rebuildFocusOutline()
            return
        }

        focusLastSeen = now

        // Already published and unchanged: nothing to do.
        if focusedCandidate?.bin == bin { return }

        if focusPendingBin != bin {
            focusPendingBin = bin
            focusPendingSince = now
            return
        }
        if now - focusPendingSince >= focusDwellSeconds {
            focusedCandidate = candidatesByBin[bin]
            rebuildFocusOutline()
        }
    }

    /// Draw (or clear) the ground outline for the currently focused building.
    ///
    /// Vertices are expressed relative to the footprint centroid, so the whole
    /// ring is one node with one offset — it re-registers against VIO drift
    /// through the same path as a label instead of needing per-vertex
    /// bookkeeping.
    private func rebuildFocusOutline() {
        let target = focusedCandidate
        guard outlineBin != target?.bin else { return }

        outlineNode?.removeFromParentNode()
        outlineNode = nil
        outlineBin = target?.bin
        outlineLocalOffset = nil

        guard let target,
              let user = anchorGPS?.coordinate,
              let root = labelRoot,
              let ring = target.footprint.rings.first,
              ring.count >= 3
        else { return }

        let centroid = target.footprint.centroid
        var vertices: [SCNVector3] = ring.map { coord in
            let (e, n) = GeoProjection.enuOffset(from: centroid, to: coord)
            // Same north correction the labels get, applied about the centroid.
            var east = e, north = n
            if northCorrectionDeg != 0 {
                let c = northCorrectionDeg * .pi / 180
                let e2 = east * cos(c) - north * sin(c)
                let n2 = east * sin(c) + north * cos(c)
                east = e2; north = n2
            }
            return SCNVector3(Float(east), 0, -Float(north))
        }
        // Close the loop only if the source ring doesn't already.
        if let first = vertices.first, let last = vertices.last,
           abs(first.x - last.x) > 0.01 || abs(first.z - last.z) > 0.01 {
            vertices.append(first)
        }

        var indices: [Int32] = []
        for i in 0..<(vertices.count - 1) {
            indices.append(Int32(i))
            indices.append(Int32(i + 1))
        }

        let source = SCNGeometrySource(vertices: vertices)
        let element = SCNGeometryElement(indices: indices, primitiveType: .line)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(AppColors.archetypeColor(for: target.aesthetic ?? ""))
        material.lightingModel = .constant
        material.isDoubleSided = true
        // The outline is a claim about the ground, so it must not paint over
        // the building it is outlining — but it also can't z-fight the camera
        // feed, which has no depth. Constant shading + no depth writes keeps
        // it a clean line on top of the video.
        material.writesToDepthBuffer = false
        geometry.materials = [material]

        let node = SCNNode(geometry: geometry)
        node.renderingOrder = 99   // under the labels, which sit at 100
        node.opacity = 0
        outlineLocalOffset = SCNVector3(GeoProjection.worldPosition(
            target: centroid,
            cameraGeo: user,
            cameraWorld: SIMD3<Float>(repeating: 0),
            altitudeAboveGround: 0,
            northCorrectionDeg: northCorrectionDeg
        ))
        if let off = outlineLocalOffset, let cam = lastCamWorld {
            node.position = SCNVector3(cam.x + off.x, cam.y + off.y, cam.z + off.z)
        }
        root.addChildNode(node)
        outlineNode = node

        // Fade in rather than pop: the outline lands under a building the user
        // is already looking at, and an instant hard line reads as a glitch.
        let fade = SCNAction.fadeOpacity(to: 0.85, duration: 0.3)
        fade.timingMode = .easeOut
        node.runAction(fade)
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

    private func applyVisibleSet(_ visible: [(OverlayCandidate, Double, Double)],
                                 cameraWorld: SIMD3<Float>) {
        guard let view = scnView else { return }
        if labelRoot == nil {
            let root = SCNNode()
            view.scene.rootNode.addChildNode(root)
            labelRoot = root
        }
        guard let root = labelRoot else { return }

        // Removal debounce: pop in fast, fade out reluctantly. A bin must be
        // absent for `removalMissThreshold` consecutive refreshes before its
        // node is torn down, so a single boundary-straddling refresh (an FOV /
        // occlusion / separation edge) can't blink a pill out.
        let visibleBins = Set(visible.map { $0.0.bin })
        for (bin, node) in shownNodes where !visibleBins.contains(bin) {
            let misses = (missCounts[bin] ?? 0) + 1
            if misses >= removalMissThreshold {
                node.removeFromParentNode()
                shownNodes[bin] = nil
                missCounts[bin] = nil
                nodeSettled[bin] = nil
            } else {
                missCounts[bin] = misses
            }
        }
        for bin in visibleBins { missCounts[bin] = nil }   // present ⇒ reset

        for (candidate, distance, confidence) in visible {
            if shownNodes[candidate.bin] == nil,
               let off = cachedLocalOffset[candidate.bin] {
                let node = ARBuildingLabelNode.make(
                    bin: candidate.bin,
                    title: candidate.displayName,
                    subtitle: candidate.subtitleLine,
                    aesthetic: candidate.aesthetic,
                    distanceM: distance,
                    confidence: confidence
                )
                // Spawn at the live-camera-based world position and mark it
                // settled; `reRegisterNodes` keeps it locked from here.
                node.position = SCNVector3(cameraWorld.x + off.x,
                                           cameraWorld.y + off.y,
                                           cameraWorld.z + off.z)
                nodeSettled[candidate.bin] = true
                root.addChildNode(node)
                shownNodes[candidate.bin] = node
            }
        }
        for node in shownNodes.values {
            ARBuildingLabelNode.apply(trustOpacity: node, confident: trust.isConfident)
        }
        visibleLabelCount = shownNodes.count
    }

    /// Recompute the camera-independent local offset (and facade) for every
    /// candidate against the frozen anchor fix. Called on a re-anchor epoch and
    /// whenever a north correction commits (rotates the whole frame in place).
    private func rebuildCachedOffsets(user: CLLocationCoordinate2D) {
        cachedFacades = [:]
        cachedLocalOffset = [:]
        for c in candidates {
            // Anchor at the wall facing the user, not the centroid buried
            // mid-block. Falls back to centroid for ring-less candidates.
            let facade = GeoProjection.nearestFacade(
                rings: c.footprint.rings,
                centroid: c.footprint.centroid,
                from: user
            )
            cachedFacades[c.bin] = facade
            let (fe, fn) = GeoProjection.enuOffset(from: user, to: facade.coordinate)
            let facadeDist = (fe * fe + fn * fn).squareRoot()
            // Zero camera origin → the returned vector is the pure world offset
            // (east', altOffset, −north') independent of where the camera is.
            cachedLocalOffset[c.bin] = SCNVector3(GeoProjection.worldPosition(
                target: facade.coordinate,
                cameraGeo: user,
                cameraWorld: SIMD3<Float>(repeating: 0),
                altitudeAboveGround: GeoProjection.labelAltitude(
                    heightRoofM: c.footprint.heightM,
                    distanceM: facadeDist
                ),
                northCorrectionDeg: northCorrectionDeg
            ))
        }
    }

    /// Continuous soft re-registration — the drift cancel. Runs every 10Hz hop:
    /// re-base each shown node to `cameraWorld(now) + cachedLocalOffset` and
    /// ease it in with a hysteresis deadband, so accumulated VIO pose drift
    /// (which lives entirely in the live camera term) is corrected while a truly
    /// still node stays bit-frozen. Skipped while the camera is actually moving
    /// so ARKit's world-hold supplies real parallax until the >8m re-anchor.
    private func reRegisterNodes(cameraWorld cw: SIMD3<Float>, now: TimeInterval) {
        guard !geoModeEnabled, trust.showsLabels, anchorGPS != nil, !shownNodes.isEmpty else {
            lastCamWorld = cw; lastCamTime = now; return
        }
        var stationary = true
        if let prev = lastCamWorld, now > lastCamTime {
            let dx = cw.x - prev.x, dy = cw.y - prev.y, dz = cw.z - prev.z
            let d = (dx * dx + dy * dy + dz * dz).squareRoot()
            stationary = Double(d) / (now - lastCamTime) < stationarySpeedMPS
        }
        lastCamWorld = cw; lastCamTime = now
        guard stationary else { return }

        for (bin, node) in shownNodes {
            guard let off = cachedLocalOffset[bin] else { continue }
            let tx = cw.x + off.x, ty = cw.y + off.y, tz = cw.z + off.z
            let ex = tx - node.position.x, ey = ty - node.position.y, ez = tz - node.position.z
            let dist = (ex * ex + ey * ey + ez * ez).squareRoot()
            if nodeSettled[bin] == true {
                if dist < reRegisterDeadbandEnterM { continue }   // stay locked
                nodeSettled[bin] = false
            }
            if dist < reRegisterDeadbandExitM { nodeSettled[bin] = true; continue }
            var sx = ex * reRegisterLerpK, sy = ey * reRegisterLerpK, sz = ez * reRegisterLerpK
            let sl = (sx * sx + sy * sy + sz * sz).squareRoot()
            if sl > reRegisterMaxStepM { let k = reRegisterMaxStepM / sl; sx *= k; sy *= k; sz *= k }
            node.position = SCNVector3(node.position.x + sx,
                                       node.position.y + sy,
                                       node.position.z + sz)
        }

        // The outline rides the same correction. No deadband: it is one node
        // and a ground line that lags its building is worse than one that
        // tracks continuously.
        if let node = outlineNode, let off = outlineLocalOffset {
            let tx = cw.x + off.x, ty = cw.y + off.y, tz = cw.z + off.z
            node.position = SCNVector3(
                node.position.x + (tx - node.position.x) * reRegisterLerpK,
                node.position.y + (ty - node.position.y) * reRegisterLerpK,
                node.position.z + (tz - node.position.z) * reRegisterLerpK
            )
        }
    }

    private func removeBridgeNode(_ bin: String) {
        shownNodes[bin]?.removeFromParentNode()
        shownNodes[bin] = nil
        missCounts[bin] = nil
        nodeSettled[bin] = nil
    }

    private func clearAllNodes() {
        outlineNode?.removeFromParentNode()
        outlineNode = nil
        outlineBin = nil
        outlineLocalOffset = nil
        focusedCandidate = nil
        focusPendingBin = nil
        for node in shownNodes.values { node.removeFromParentNode() }
        shownNodes = [:]
        nodeSettled = [:]
        missCounts = [:]
        lastDominantBin = nil
        visibleLabelCount = 0
    }

    // MARK: - Tap

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        noteInteraction()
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

    private(set) var geoModeEnabled = true
    private(set) var geoStatusText = "OFF"
    private(set) var geoLocalized = false
    /// Apple confirmed VPS coverage here. While true, a slow localization is
    /// never abandoned: the world-tracking fallback was killing geo at 15s in
    /// steel-heavy blocks (Chrysler) where the compass bridge is suppressed and
    /// VPS would have localized a few seconds later, leaving no pins at all.
    private var geoCoverageConfirmed = false
    private var geoAnchorBins: [UUID: String] = [:]
    private var geoNodes: [String: SCNNode] = [:]
    private var geoAnchorsByBin: [String: ARGeoAnchor] = [:]
    private var geoMissCounts: [String: Int] = [:]
    /// First frame timestamp (ARKit clock) after the geo session started. Drives
    /// the localization-timeout auto-fallback so a session that never localizes
    /// (indoors, poor coverage) drops to world tracking instead of stranding the
    /// user on "LOCALIZING".
    private var geoSessionStartedAt: TimeInterval? = nil
    private let geoLocalizeTimeoutSeconds: TimeInterval = 15.0

    var geoTrackingSupported: Bool { ARGeoTrackingConfiguration.isSupported }

    func setGeoMode(_ on: Bool) {
        guard geoModeEnabled != on else { return }
        geoModeEnabled = on
        guard running else { return }
        session.pause()
        clearAllNodes()
        clearGeoAnchors()
        anchorGPS = nil
        cachedLocalOffset = [:]
        cachedFacades = [:]
        lastCamWorld = nil
        trackingNormalSince = nil
        trackingLimitedSince = nil
        resetHeadingEstimation()
        if on {
            startGeoSession()
        } else {
            geoStatusText = "OFF"
            let cfg = ARWorldTrackingConfiguration()
            cfg.planeDetection = []
            cfg.isLightEstimationEnabled = false
            cfg.worldAlignment = .gravityAndHeading
            session.run(cfg, options: [.removeExistingAnchors, .resetTracking])
        }
    }

    private func startGeoSession() {
        guard ARGeoTrackingConfiguration.isSupported else {
            fallbackToWorldTracking(status: "UNSUPPORTED DEVICE")
            return
        }
        geoStatusText = "CHECKING COVERAGE"
        geoSessionStartedAt = nil   // stamped off the first frame in the delegate
        let geoCfg = ARGeoTrackingConfiguration()
        geoCfg.isLightEstimationEnabled = false
        session.run(geoCfg, options: [.removeExistingAnchors, .resetTracking])
        // Informational only: even with no VPS coverage the geo config still
        // runs ordinary world tracking, and the bridge below shows pins from the
        // GPS/heading engine immediately. We only hard-switch configs when the
        // device can't run geo at all (isSupported == false), above.
        ARGeoTrackingConfiguration.checkAvailability { [weak self] available, _ in
            Task { @MainActor in
                guard let self, self.geoModeEnabled else { return }
                if available {
                    self.geoCoverageConfirmed = true
                } else {
                    self.geoStatusText = "NO VPS COVERAGE"
                }
            }
        }
    }

    /// Downgrade from geo (VPS) to the world-tracking fusion engine. Geo is the
    /// default, but on unsupported devices, no VPS coverage, or a localization
    /// that never completes we silently fall back so the user still gets pins.
    /// The existing trust/placement engine takes over unchanged from here.
    private func fallbackToWorldTracking(status: String) {
        guard geoModeEnabled, running else { return }
        print("[AROverlay] geo → world-tracking fallback: \(status)")
        geoModeEnabled = false
        geoLocalized = false
        geoStatusText = status
        geoSessionStartedAt = nil
        clearGeoAnchors()
        clearAllNodes()
        anchorGPS = nil
        cachedLocalOffset = [:]
        cachedFacades = [:]
        trackingNormalSince = nil
        trackingLimitedSince = nil
        resetHeadingEstimation()
        let cfg = ARWorldTrackingConfiguration()
        cfg.planeDetection = []
        cfg.isLightEstimationEnabled = false
        cfg.worldAlignment = .gravityAndHeading
        session.run(cfg, options: [.removeExistingAnchors, .resetTracking])
    }

    private func clearGeoAnchors() {
        for bin in Array(geoAnchorsByBin.keys) { removeGeoNode(bin) }
        for node in geoNodes.values { node.removeFromParentNode() }
        geoAnchorBins = [:]
        geoAnchorsByBin = [:]
        geoNodes = [:]
        geoMissCounts = [:]
    }

    private func removeGeoNode(_ bin: String) {
        if let anchor = geoAnchorsByBin[bin] {
            session.remove(anchor: anchor)
            geoAnchorBins[anchor.identifier] = nil
        }
        geoAnchorsByBin[bin] = nil
        geoNodes[bin]?.removeFromParentNode()
        geoNodes[bin] = nil
        geoMissCounts[bin] = nil
    }

    /// Geo-mode twin of `applyVisibleSet`: same visible set, placed as
    /// ARGeoAnchors at each facade so VPS keeps them glued. Adds anchors for
    /// newly visible buildings and retires ones absent for
    /// `removalMissThreshold` refreshes, so pins follow the camera.
    private func applyGeoVisibleSet(_ visible: [(OverlayCandidate, Double, Double)],
                                    user: CLLocationCoordinate2D) {
        let want = Set(visible.map { $0.0.bin })
        for bin in Array(geoNodes.keys) where !want.contains(bin) {
            let misses = (geoMissCounts[bin] ?? 0) + 1
            if misses >= removalMissThreshold { removeGeoNode(bin) } else { geoMissCounts[bin] = misses }
        }
        for bin in want { geoMissCounts[bin] = nil }

        for (c, dist, _) in visible where geoNodes[c.bin] == nil {
            let facade = cachedFacades[c.bin] ?? GeoProjection.nearestFacade(
                rings: c.footprint.rings, centroid: c.footprint.centroid, from: user
            )
            let anchor = ARGeoAnchor(coordinate: facade.coordinate)
            geoAnchorBins[anchor.identifier] = c.bin
            geoAnchorsByBin[c.bin] = anchor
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
            session.add(anchor: anchor)
        }
        visibleLabelCount = geoNodes.count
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
            // Idle auto-pause. Movement counts as activity, so only a phone
            // held still and untouched for the full window pauses.
            var moved = self.lastActivityAt == nil
            if let h = self.lastActivityHeading, self.bearingDelta(h, headingDeg) > 8 { moved = true }
            if moved {
                self.lastActivityAt = timestamp
                self.lastActivityHeading = headingDeg
            } else if let last = self.lastActivityAt,
                      timestamp - last > self.idlePauseSeconds {
                self.pauseForIdle()
                return
            }
            // Geo localization safety net: the bridge (world placement while VPS
            // localizes) should paint pins within ~1s. If we're STILL not
            // localized AND still showing nothing after the timeout, geo's own
            // tracking isn't producing a trustworthy heading here — hard-switch
            // to a dedicated world-tracking config as a last resort. Never fires
            // during normal VPS localization, since that shows bridge pins.
            if self.geoModeEnabled {
                if self.geoSessionStartedAt == nil { self.geoSessionStartedAt = timestamp }
                if !self.geoLocalized, !self.trust.showsLabels,
                   !self.geoCoverageConfirmed,
                   let s = self.geoSessionStartedAt,
                   timestamp - s > self.geoLocalizeTimeoutSeconds {
                    self.fallbackToWorldTracking(status: "GEO TIMEOUT")
                }
            }
            // Tracking-dip debounce: a brief `.limited` blip (fast pan, momentary
            // relocalize) no longer nils the settle clock or blanks labels — that
            // re-armed the full settle every dip and read as "wait forever /
            // reopen the app". Only a loss sustained past the grace counts; the
            // ORIGINAL settle stamp is preserved across a blip since ARKit
            // world-north is continuous within a session.
            if normal {
                self.trackingLimitedSince = nil
                self.worldTrackingNormal = true
                if self.trackingNormalSince == nil { self.trackingNormalSince = timestamp }
            } else {
                if self.trackingLimitedSince == nil { self.trackingLimitedSince = timestamp }
                if timestamp - self.trackingLimitedSince! >= self.trackingDipGraceSeconds {
                    self.worldTrackingNormal = false
                    self.trackingNormalSince = nil   // genuine loss → re-settle on recovery
                }
                // within grace: keep worldTrackingNormal + settle stamp intact
            }
            // Keep the app-wide compass override alive (LocationService uses
            // it for everything heading-dependent, same as the old scan path).
            self.locationService?.updateARKitHeading(self.worldTrackingNormal ? headingDeg : nil)
            self.updateNorthCorrection(now: timestamp)

            // Continuous re-registration runs every hop (~10Hz), independent of
            // the 0.5s visibility refresh — it's the cheap drift-cancel over ≤5
            // nodes. Must run AFTER updateNorthCorrection so a same-tick commit's
            // rebuilt offsets are the glide target.
            if let cam = self.session.currentFrame?.camera.transform.columns.3 {
                self.reRegisterNodes(cameraWorld: SIMD3<Float>(cam.x, cam.y, cam.z), now: timestamp)
            }

            if timestamp - self.lastRefreshTime >= self.refreshInterval {
                self.lastRefreshTime = timestamp
                if let current = self.session.currentFrame {
                    self.refreshPlacement(frame: current)
                }
            } else if !self.trust.showsLabels,
                      let since = self.trackingNormalSince,
                      timestamp - since >= self.headingSettleSeconds,
                      let current = self.session.currentFrame {
                // Settle just elapsed — paint immediately instead of waiting up
                // to 0.5s for the next tick. Self-limiting: this flips
                // trust.showsLabels true, so following hops fall through.
                self.lastRefreshTime = timestamp
                self.refreshPlacement(frame: current)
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

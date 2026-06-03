import Foundation
import UIKit
import CoreLocation
import MapKit

enum ImmersiveScanState: Equatable {
    case idle
    case coneOfVision(lat: Double, lng: Double, bearing: Double)
    case processingImage
    case databaseSearch
    case matchFound(match: ScanMatch)
    case error
}

@Observable
final class ScanViewModel {
    var immersiveState: ImmersiveScanState = .idle
    var isScanning = false
    var scanResult: ScanAPIResponse? = nil
    var errorMessage: String? = nil
    var showResult = false
    
    // New state properties
    var loadingMessage = ""
    var notFound = false
    var scanPhoto: UIImage? = nil
    var showRetryButton = false
    var showPicker = false
    var showMapPicker = false
    var pickerMatches: [ScanMatch] = []
    var detectedPOI: String? = nil
    /// CLIP perception from the most recent scan — passed to Grok for grounded lore.
    var scanPerception: GrokContext.PerceptionAttributes? = nil

    /// Tap-to-pick (Phase 13). Normalised 0..1 image coords from ARCameraView.
    /// Cleared after each scan submit so a stale tap doesn't leak into the next.
    var tapPoint: CGPoint? = nil
    /// Opacity of the on-screen ring indicator. Toggled by ScanView.
    var tapRingOpacity: Double = 0
    /// Pre-computed mask from the segmentation overlay (AR path). When set,
    /// the shutter-time Vision call is skipped entirely — faster, no timeout.
    var precomputedTapMask: ScanTapMask? = nil
    /// ARKit-derived metric depth at the tap pixel (metres). Submitted as
    /// `tap_depth_m` so the backend back-projects the tap to the correct
    /// real-world distance instead of assuming flat ground at eye height.
    var tapDepthM: Float? = nil

    let locationService: LocationService

    init(locationService: LocationService) {
        self.locationService = locationService
    }

    func scan(
        image: UIImage,
        userId: String,
        appState: AppState? = nil,
        isUltraWide: Bool = false,
        arGeoLocation: CLLocation? = nil,
        arHeading: Double? = nil,
        tapRay: ARScanController.TapRay? = nil
    ) async {
        // Phase 12: prefer the ARKit geo-anchored pose when ARScanController
        // has reached `.localized` (claimed accuracy ~5m in NYC). Falls back
        // to the Phase 10/11 CoreLocation + median-smoothed chain otherwise.
        let location: CLLocation
        let poseSource: String
        let poseAge: Double
        let poseHeading: Double
        if let ar = arGeoLocation {
            location = ar
            poseSource = "arkit_geo"
            poseAge = Date().timeIntervalSince(ar.timestamp)
            poseHeading = arHeading ?? locationService.compassBearing
        } else {
            guard let pose = await locationService.scanReadyLocation() else {
                errorMessage = "Waiting for GPS…"
                return
            }
            location = pose.location
            poseSource = pose.source.rawValue
            poseAge = pose.ageSeconds
            // Even without ARKit geo localization, ARKit's heading is more
            // reliable than the compass when world tracking is .normal.
            poseHeading = arHeading ?? locationService.compassBearing
        }

        // Compass-vs-ARKit divergence: if both are present and disagree by
        // >30°, the compass is almost certainly off (magnetic interference).
        // Telemetry only — surfacing a calibration UI is a separate concern.
        let compassRaw = locationService.compassBearing
        let compassAcc = locationService.headingAccuracy
        if let ar = arHeading {
            let delta = min(abs(ar - compassRaw), 360 - abs(ar - compassRaw))
            if delta > 30 {
                print("[ScanViewModel] ⚠ compass/AR divergence: compass=\(Int(compassRaw))° ar=\(Int(ar))° delta=\(Int(delta))° acc=\(Int(compassAcc))°")
            }
        }

        self.scanPhoto = image
        isScanning = true
        errorMessage = nil
        notFound = false
        showRetryButton = false
        showPicker = false
        showMapPicker = false
        pickerMatches = []
        loadingMessage = "Calibrating environmental sensors..."

        let bearing = poseHeading
        let pitch = locationService.devicePitch
        let lat = location.coordinate.latitude
        let lng = location.coordinate.longitude

        let gpsAccuracy = location.horizontalAccuracy

        // Telemetry: correlate poor real-world accuracy back to which
        // pose path produced the scan (live / smoothed / smoothed5p /
        // stale / arkit_geo). Read in PostHog as `scan_location_quality`.
        PostHogService.shared.capture("scan_location_quality", properties: [
            "horizontal_accuracy": gpsAccuracy,
            "heading_accuracy": locationService.headingAccuracy,
            "fresh_seconds": poseAge,
            "gps_source": poseSource,
            "needs_calibration": locationService.needsCompassCalibration
        ])

        self.immersiveState = .coneOfVision(lat: lat, lng: lng, bearing: bearing)

        // Progress is driven by the actual network call, not a scripted timeline.
        // We advance to .processingImage immediately so the UI doesn't feel
        // frozen, and surface the retry button only if the request stalls
        // past 15s.
        await MainActor.run { self.immersiveState = .processingImage }
        let immersiveTask = Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            if Task.isCancelled { return }
            await MainActor.run { self.showRetryButton = true }
        }

        // Pre-scan POI lookup: MapKit landmark within 30m → strong identity
        // prior for the backend. 1s deadline so it never blocks the scan.
        let poiTask = Task { await nearbyPOIName(location: location, radius: 30) }
        let poiDeadline = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            poiTask.cancel()
        }

        // Apple Vision OCR pre-pass: extract any signage / street numbers
        // visible in the photo so the backend can widen retrieval beyond
        // the cone when the compass is unreliable. ~150ms on iPhone 17;
        // 500ms hard deadline so it never blocks the scan request.
        let ocrTask = Task { await ScanOCRService.extractText(image: image) }
        let ocrDeadline = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            ocrTask.cancel()
        }

        let nearestPOI = await poiTask.value
        poiDeadline.cancel()
        let ocrHints = await ocrTask.value
        ocrDeadline.cancel()
        if !ocrHints.isEmpty {
            print("[ScanViewModel] OCR extracted \(ocrHints.count) string(s): \(ocrHints.prefix(8))")
        }

        // Tenant POI lookup: feed OCR phrases through MapKit. When a
        // multi-word phrase resolves to exactly one POI within 40m, we
        // know which tenant the user is pointing at — backend then finds
        // the building whose footprint contains that pin. 1s hard deadline.
        let ocrPOIMatch: ScanPOIService.OCRPOIMatch? = await ScanPOIService.matchOCRTenants(
            ocrHints: ocrHints,
            near: location
        )
        if let m = ocrPOIMatch {
            print("[ScanViewModel] OCR-POI match: \(m.name) at \(m.distanceFromUserM.rounded())m")
        }

        // Phase 13 — tap-to-pick: prefer the pre-computed mask from the AR
        // segmentation overlay (instant). Fall back to shutter-time Vision
        // with a 1.5s budget for the AVFoundation path.
        let snappedTap = tapPoint
        let precomputed = precomputedTapMask
        let snappedDepth = tapDepthM
        tapPoint = nil
        precomputedTapMask = nil
        tapDepthM = nil
        var tapMask: ScanTapMask? = precomputed
        if tapMask == nil, let tap = snappedTap {
            let maskTask = Task { await ScanTapMaskService.generateMask(image: image, tapPoint: tap) }
            let deadline = Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                maskTask.cancel()
            }
            tapMask = await maskTask.value
            deadline.cancel()
        }

        do {
            let result = try await ScanAPIService.shared.scan(
                image: image,
                lat: lat,
                lng: lng,
                bearing: bearing,
                pitch: pitch,
                gpsAccuracy: gpsAccuracy,
                headingAccuracy: locationService.headingAccuracy,
                userId: userId,
                isUltraWide: isUltraWide,
                tapPoint: snappedTap,
                tapMask: tapMask,
                tapDepthM: snappedDepth,
                nearestPOI: nearestPOI,
                gpsSource: poseSource,
                ocrHints: ocrHints,
                tapRay: tapRay,
                ocrPOIMatch: ocrPOIMatch
            )

            immersiveTask.cancel()

            if let perf = result.performance {
                print("[ScanViewModel] ⏱ \(perf.summary)")
            }

            // Backend pose gate: pitch outside ±60° or weak GPS. Surface a
            // terminal-style instruction and re-arm the scanner without
            // pushing to the picker.
            if result.error == "pose_rejected" {
                PostHogService.shared.capture("scan_pose_rejected", properties: [
                    "reason": result.reason ?? "unknown",
                    "pitch": pitch, "gps_accuracy": gpsAccuracy
                ])
                let msg = result.message ?? "// HOLD PHONE UPRIGHT // POINT AT BUILDING"
                await MainActor.run {
                    self.errorMessage = msg
                    self.immersiveState = .idle
                }
                isScanning = false
                return
            }

            await ProgressService.shared.logScanTelemetry(userId: userId, method: "api", result: result, gpsAccuracy: gpsAccuracy)

            // Compass + OCR quality telemetry. Pairs with the backend's
            // `scan_compass_quality` log line so we can correlate iOS-side
            // heading state with backend OCR widening outcomes.
            PostHogService.shared.capture("scan_compass_quality", properties: [
                "heading_accuracy": compassAcc,
                "needs_calibration": locationService.needsCompassCalibration,
                "compass_ar_divergence_deg": arHeading.map { ar -> Double in
                    let d = abs(ar - compassRaw)
                    return min(d, 360 - d)
                } as Any,
                "ocr_token_count": ocrHints.count,
                "top_1_confidence": result.topMatch?.confidence ?? 0,
                "verified": result.verified
            ])

            if result.verified {
                let topMatch = result.topMatch
                // Backend returns confidence on a 0–100 scale (e.g. 60.4 for an
                // auto-confirm). Default 100 here so a missing topMatch doesn't
                // accidentally trip the picker.
                let confidence = topMatch?.confidence ?? 100
                // Picker is the primary disambig UX, not a fallback. Show it
                // whenever the server flags it OR top-1 confidence < 70, so the
                // user can tap the right building on the map rather than getting
                // a maybe-wrong auto-confirm. (Server-side bail uses 20 as a
                // floor; this 70 ceiling is the "let the user decide" line.)
                let needsPicker = result.showPicker == true || confidence < 70.0

                let bin = topMatch?.bin ?? ""
                let perf = result.performance
                PostHogService.shared.capture("scan_completed", properties: [
                    "method": "api", "building_bin": bin, "confidence": confidence,
                    "total_ms": perf?.totalMs as Any, "clip_ms": perf?.clipMs as Any,
                    "num_candidates": perf?.numCandidates as Any,
                    "needs_picker": needsPicker,
                    // Phase 13: track tap-to-pick adoption + effectiveness so
                    // we know whether the overlay is actually disambiguating
                    // anything in practice. `tap_used` = user tapped; `tap_with_mask` =
                    // we sent a real mask (not just a point); `tap_path` lets us
                    // tell pre-computed (AR overlay) from shutter-time fallback.
                    "tap_used": snappedTap != nil,
                    "tap_with_mask": (tapMask?.maskBytes.isEmpty == false),
                    "tap_path": precomputed != nil ? "ar_overlay" : (snappedTap != nil ? "shutter_vision" : "none"),
                    // Two-point world ray (ARKit geo-anchored). Compass-free
                    // building selection — present when ARKit was .localized
                    // at shutter and the raycast hit something.
                    "tap_ray_sent": tapRay != nil,
                    "tap_ray_distance_m": tapRay?.distanceM as Any,
                    "ocr_poi_sent": ocrPOIMatch != nil,
                    "ocr_poi_name": ocrPOIMatch?.name as Any
                ])
                self.scanResult = result
                self.scanPerception = result.perception

                if needsPicker {
                    // Prefer the map picker whenever candidates carry footprint
                    // geometry — it's a more tactile disambig. Fall back to the
                    // legacy list picker when footprints are absent.
                    let mapCandidates = Array(result.matches.prefix(5))
                    let hasFootprints = mapCandidates.contains { $0.footprintGeoJson != nil }
                    self.pickerMatches = mapCandidates
                    await MainActor.run { self.immersiveState = .idle }
                    if hasFootprints {
                        self.showMapPicker = true
                    } else {
                        self.showPicker = true
                    }
                } else {
                    await detectNearbyPOI(userLocation: location, gpsAccuracy: gpsAccuracy)
                    if let match = topMatch {
                        // Prime the building cache so BuildingInfoView opens instantly
                        let placeholder = Building.placeholder(
                            bin: match.bin, bbl: match.bbl,
                            name: match.name ?? "", address: match.address ?? "",
                            latitude: match.latitude, longitude: match.longitude,
                            style: match.style, yearBuilt: match.yearBuilt,
                            architect: match.architect, materials: match.materials
                        )
                        BuildingCacheService.shared.prime(placeholder)
                        await MainActor.run { self.immersiveState = .matchFound(match: match) }
                        try? await Task.sleep(nanoseconds: 800_000_000)
                    }
                    self.showResult = true
                    await MainActor.run { self.immersiveState = .idle }
                }
            } else {
                print("[ScanViewModel] Scan successful but no buildings found in cone.")
                PostHogService.shared.capture("scan_failed", properties: ["reason": "no_match_in_cone"])
                self.scanResult = result
                self.notFound = true
                await MainActor.run { self.immersiveState = .idle }
            }
        } catch {
            print("[ScanViewModel] Scan API Error: \(error)")
            immersiveTask.cancel()
            await MainActor.run { self.immersiveState = .error }
            try? await Task.sleep(nanoseconds: 1_000_000_000) // briefly show error state if needed
            await MainActor.run { self.immersiveState = .idle }
            PostHogService.shared.capture("scan_failed", properties: ["reason": error.localizedDescription])
            errorMessage = error.userMessage
            // Do NOT set notFound = true here, so we stay on ScanView and show the error toast
        }
        
        isScanning = false
    }

    /// Called by BuildingInfoView after the user has dwelled on the result without disputing it.
    func processScanMatch(match: ScanMatch?, userId: String, appState: AppState?) async {
        await ProgressService.shared.processScan(userId: userId, match: match)
        if let appState {
            await MainActor.run { appState.passportRefreshTrigger += 1 }
            await appState.refreshAestheticProfile()
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func handleVerifiedScan(result: ScanAPIResponse, userId: String, subtype: String, appState: AppState? = nil) async {
        let topMatch = result.topMatch
        // Note: pure scans do NOT insert aesthetic events — only verified triggers
        // (likes, dislikes, dwell, walk scans) should affect the archetype profile.

        // Trigger real-time progress updates (Achievements, Stamps, Streaks)
        await ProgressService.shared.processScan(userId: userId, match: topMatch)

        // Photo upload is gated by user consent in BuildingInfoView's photo banner.
        // confirmScan() is called there when the user taps "Save".

        // Trigger passport refresh
        if let appState {
            await MainActor.run { appState.passportRefreshTrigger += 1 }
            await appState.refreshAestheticProfile()
        }

        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Look up nearby POI (e.g. a business the user is standing inside).
    /// Uses GPS accuracy as an indoor signal: worse accuracy = wider search radius.
    private func detectNearbyPOI(userLocation: CLLocation, gpsAccuracy: Double) async {
        let isLikelyIndoors = gpsAccuracy > 20
        let searchRadius: Double = isLikelyIndoors ? 40 : 25
        let matchRadius: Double = isLikelyIndoors ? 30 : 15

        let req = MKLocalSearch.Request()
        req.pointOfInterestFilter = .includingAll
        req.region = MKCoordinateRegion(
            center: userLocation.coordinate,
            latitudinalMeters: searchRadius,
            longitudinalMeters: searchRadius
        )
        req.resultTypes = .pointOfInterest

        guard let results = try? await MKLocalSearch(request: req).start() else { return }
        let poi = results.mapItems.first { item in
            let poiLocation = CLLocation(latitude: item.placemark.coordinate.latitude,
                                         longitude: item.placemark.coordinate.longitude)
            return userLocation.distance(from: poiLocation) <= matchRadius
        }
        if let name = poi?.name {
            await MainActor.run { self.detectedPOI = name }
        }
    }

    /// Returns the name of the nearest MapKit POI within `radius` metres, or nil.
    /// Extracted for pre-scan use (detectNearbyPOI runs post-confirm for UI display).
    private func nearbyPOIName(location: CLLocation, radius: Double) async -> String? {
        let req = MKLocalSearch.Request()
        req.pointOfInterestFilter = .includingAll
        req.region = MKCoordinateRegion(
            center: location.coordinate,
            latitudinalMeters: radius * 2,
            longitudinalMeters: radius * 2
        )
        req.resultTypes = .pointOfInterest
        guard let results = try? await MKLocalSearch(request: req).start() else { return nil }
        return results.mapItems.first { item in
            let poiLoc = CLLocation(latitude: item.placemark.coordinate.latitude,
                                    longitude: item.placemark.coordinate.longitude)
            return location.distance(from: poiLoc) <= radius
        }?.name
    }

    /// Check if a building is within the scan cone (±30°, 40m)
    func isInScanCone(buildingLat: Double, buildingLng: Double) -> Bool {
        guard let location = locationService.location else { return false }

        let buildingLocation = CLLocation(latitude: buildingLat, longitude: buildingLng)
        let distance = location.distance(from: buildingLocation)
        guard distance <= 40 else { return false } // Increased from 20m for GPS drift

        let bearing = locationService.compassBearing
        let angleToBldg = location.coordinate.bearing(to: CLLocationCoordinate2D(latitude: buildingLat, longitude: buildingLng))
        let diff = abs(bearing - angleToBldg).truncatingRemainder(dividingBy: 360)
        let normalizedDiff = min(diff, 360 - diff)
        return normalizedDiff <= 30
    }
}


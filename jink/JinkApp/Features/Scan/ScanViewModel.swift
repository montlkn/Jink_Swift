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

    let locationService: LocationService

    init(locationService: LocationService) {
        self.locationService = locationService
    }

    func scan(image: UIImage, userId: String, appState: AppState? = nil, isUltraWide: Bool = false) async {
        // Phase 10: ask LocationService for the best pose it can produce
        // within 2s, with BestForNavigation accuracy boost. Falls back
        // gracefully to the median-smoothed point if the live fix is stale.
        guard let pose = await locationService.scanReadyLocation() else {
            errorMessage = "Waiting for GPS…"
            return
        }
        let location = pose.location

        self.scanPhoto = image
        isScanning = true
        errorMessage = nil
        notFound = false
        showRetryButton = false
        showPicker = false
        showMapPicker = false
        pickerMatches = []
        loadingMessage = "Calibrating environmental sensors..."

        let bearing = locationService.compassBearing
        let pitch = locationService.devicePitch
        let lat = location.coordinate.latitude
        let lng = location.coordinate.longitude

        let gpsAccuracy = location.horizontalAccuracy

        // Telemetry: lets us correlate poor real-world accuracy back to
        // which smoothing branch was used. Read in PostHog as
        // `scan_location_quality` to track median accuracy over time.
        PostHogService.shared.capture("scan_location_quality", properties: [
            "horizontal_accuracy": gpsAccuracy,
            "heading_accuracy": locationService.headingAccuracy,
            "fresh_seconds": pose.ageSeconds,
            "gps_source": pose.source.rawValue,
            "needs_calibration": locationService.needsCompassCalibration
        ])

        self.immersiveState = .coneOfVision(lat: lat, lng: lng, bearing: bearing)

        let immersiveTask = Task {
            // State 1: Cone of vision (0 - 1.5s)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if Task.isCancelled { return }
            await MainActor.run { self.immersiveState = .processingImage }
            
            // State 2: Processing Image / CLIP extraction (1.5 - 3.5s)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            await MainActor.run { self.immersiveState = .databaseSearch }
            
            // State 3: Database Search (> 3.5s)
            try? await Task.sleep(nanoseconds: 11_500_000_000)
            if Task.isCancelled { return }
            await MainActor.run { self.showRetryButton = true }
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
                isUltraWide: isUltraWide
            )

            immersiveTask.cancel()

            if let perf = result.performance {
                print("[ScanViewModel] ⏱ \(perf.summary)")
            }

            await ProgressService.shared.logScanTelemetry(userId: userId, method: "api", result: result, gpsAccuracy: gpsAccuracy)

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
                    "needs_picker": needsPicker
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


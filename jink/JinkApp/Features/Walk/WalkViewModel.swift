import Foundation
import UIKit
import CoreLocation
import MapKit
import Supabase
import SwiftUI

// MARK: - BuildingStop

struct BuildingStop: Identifiable {
    let id: String        // bin ?? bbl ?? coord  for Identifiable
    let bin: String?
    let bbl: String?
    let name: String
    let address: String?
    let style: String?
    let description: String?
    let primaryAesthetic: String?
    let secondaryAesthetic: String?
    var matchedAesthetic: String? // Mutated during score sorting to store the win reason
    let latitude: Double
    let longitude: Double
    /// Discovery-route provenance. `.building` stops keep the camera-verify
    /// path; lore/wiki stops complete on proximity alone. Defaults keep every
    /// legacy init site compiling unchanged.
    var sourceKind: RouteStopSource = .building
    var imageURL: URL? = nil
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var displayName: String {
        (name.isEmpty || name == "0") ? (address ?? "Unknown Address") : name
    }
}

// MARK: - Collection safe subscript

private extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - WalkCompletionStats

struct WalkCompletionStats {
    let walkId: String?
    let xpEarned: Int
    let visitedCount: Int
    let totalCount: Int
    let visitedIds: Set<String>
    let distanceKm: Double?
    let durationMinutes: Int?
    let buildings: [BuildingStop]
}

// MARK: - WalkViewModel

@Observable
final class WalkViewModel {
    /// Auto-complete any walk that was active when the app was killed
    static func cleanUpOrphanedWalk() {
        guard let walkId = UserDefaults.standard.string(forKey: "active_walk_id"),
              let userId = UserDefaults.standard.string(forKey: "active_walk_user_id") else { return }
        print("[WalkViewModel] Found orphaned walk \(walkId) — auto-completing")
        UserDefaults.standard.removeObject(forKey: "active_walk_id")
        UserDefaults.standard.removeObject(forKey: "active_walk_user_id")
        Task {
            do {
                try await SupabaseService.shared.client
                    .from("walks")
                    .update(["ended_at": AnyJSON.string(ISO8601DateFormatter().string(from: Date()))])
                    .eq("id", value: walkId)
                    .execute()
                await ProgressService.shared.processWalk(userId: userId)
                print("[WalkViewModel] Orphaned walk \(walkId) auto-completed")
            } catch {
                print("[WalkViewModel] Failed to clean up orphaned walk: \(error)")
            }
        }
    }

    var walkId: String? = nil
    var isWalkActive = false
    var isCompleting = false
    var routeCoordinates: [CLLocationCoordinate2D] = []
    var xpEarned: Int? = nil
    var showXPSummary = false
    var completionStats: WalkCompletionStats? = nil
    var errorMessage: String? = nil

    /// The mood the user picked from the Kit orb prompt, if any.
    /// Read by the constellation ranker and Grok prompt builders downstream
    /// via MoodInterpreter.bias(for:). Nil when the jink was started without
    /// a mood seed (e.g. internal callers that bypass the orb flow).
    var seededMood: JinkMood? = nil
    
    // Verification State
    var isVerifying = false
    var showInsights = false
    var showARProximity = false
    var verifiedBuildingDetail: ScanMatch? = nil
    var verificationLoadingMessage = ""
    var verificationSucceeded = false

    // Navigation state
    var buildings: [BuildingStop] = []
    var currentBuildingIndex: Int = 0
    var visitedBuildingIds: Set<String> = []
    var walkXP: Int = 0
    /// Non-building stops already completed by proximity — guards the
    /// distance-driven auto-complete against double-firing.
    var proximityCompletedStopIds: Set<String> = []

    // XP-gated map reveal state
    var mapRevealedForStopId: String? = nil
    var mapSnapshotImage: UIImage? = nil
    var isMapRevealing: Bool = false
    var mapRevealError: String? = nil

    // Apple Maps route state
    var currentRoute: WalkingRoute? = nil
    var currentStepIndex: Int = 0
    var currentRouteInstruction: String? {
        // When close to the stop, use compass-bearing for precise directions
        if let dist = distanceToCurrentStop, dist < 150,
           let bearing = bearingToCurrentStop {
            let heading = userHeading
            var relative = bearing - heading
            if relative < 0 { relative += 360 }
            if relative > 360 { relative -= 360 }
            return closeRangeDirection(relativeBearing: relative, distanceFeet: dist * 3.28084)
        }
        // Farther away: use Apple Maps route steps
        guard let route = currentRoute, currentStepIndex < route.steps.count else { return nil }
        return route.steps[currentStepIndex].instruction
    }

    /// Converts a relative bearing (0-360, 0 = straight ahead) to human-readable clock-position text
    private func closeRangeDirection(relativeBearing: Double, distanceFeet: Double) -> String {
        let distText = distanceFeet < 300 ? "\(Int(distanceFeet)) ft" : String(format: "%.1f mi", distanceFeet / 5280)
        let clock: String
        switch relativeBearing {
        case 0..<15, 345..<360:   clock = "Straight ahead"
        case 15..<45:             clock = "Slightly right (1 o'clock)"
        case 45..<75:             clock = "To your right (2 o'clock)"
        case 75..<105:            clock = "Hard right (3 o'clock)"
        case 105..<135:           clock = "Behind right (4 o'clock)"
        case 135..<165:           clock = "Behind left (5 o'clock)"
        case 165..<195:           clock = "Behind you"
        case 195..<225:           clock = "Behind left (7 o'clock)"
        case 225..<255:           clock = "Hard left (9 o'clock)"
        case 255..<285:           clock = "To your left (10 o'clock)"
        case 285..<315:           clock = "Slightly left (11 o'clock)"
        case 315..<345:           clock = "Slightly left (11 o'clock)"
        default:                  clock = "Ahead"
        }
        return "\(clock) — \(distText)"
    }
    
    // Gemini AI insight state
    var currentStopInsight: String? = nil
    var isFetchingInsight = false
    var userDominantArchetype: String = "Classicist"

    private let locationService: LocationService
    private var locationObservation: Task<Void, Never>? = nil
    private var walkStartTime: Date? = nil
    private var insightCache: [String: String] = [:]

    init(locationService: LocationService) {
        self.locationService = locationService
    }

    // MARK: - Computed navigation helpers

    var currentStop: BuildingStop? { buildings[safe: currentBuildingIndex] }

    var currentLocation: CLLocationCoordinate2D? { locationService.location?.coordinate }

    var userHeading: Double { locationService.compassBearing }

    var distanceToCurrentStop: Double? {
        guard let loc = currentLocation, let stop = currentStop else { return nil }
        return loc.distance(to: stop.coordinate)
    }

    var bearingToCurrentStop: Double? {
        guard let loc = currentLocation, let stop = currentStop else { return nil }
        return loc.bearing(to: stop.coordinate)
    }

    var progressFraction: Double {
        Double(visitedBuildingIds.count) / Double(max(buildings.count, 1))
    }

    var distanceString: String {
        // Prefer Apple Maps route distance when available
        if let route = currentRoute {
            return Self.formatDistance(route.distance)
        }
        guard let d = distanceToCurrentStop else { return "" }
        return Self.formatDistance(d)
    }

    var etaString: String {
        // Prefer Apple Maps ETA when available
        if let route = currentRoute {
            let minutes = max(1, Int(route.expectedTravelTime / 60))
            return "\(minutes) min"
        }
        guard let d = distanceToCurrentStop else { return "" }
        let minutes = max(1, Int(d / 80)) // ~80 m/min walking pace
        return "\(minutes) min"
    }

    var stopIndexString: String {
        guard !buildings.isEmpty else { return "" }
        return "\(currentBuildingIndex + 1) of \(buildings.count)"
    }

    // MARK: - Formatting helpers

    static func formatDistance(_ meters: Double) -> String {
        let feet = meters * 3.28084
        if feet < 1000 {
            return "\(Int(feet.rounded())) ft"
        }
        let miles = meters * 0.000621371
        return String(format: "%.1f mi", miles)
    }

    // MARK: - Live Activity state

    var currentActivityState: WalkActivityState {
        WalkActivityState(
            buildingName: currentStop?.name ?? "Next stop",
            distanceString: distanceString,
            etaString: etaString,
            bearingToBuilding: bearingToCurrentStop ?? 0,
            userHeading: userHeading,
            verifiedCount: visitedBuildingIds.count,
            walkXP: walkXP
        )
    }

    // MARK: - Visit / Skip

    func verifyWithImage(_ image: UIImage, userId: String) async {
        guard let location = locationService.location else {
            errorMessage = "Waiting for GPS¦"
            return
        }

        isVerifying = true
        errorMessage = nil
        verificationLoadingMessage = "Analyzing architecture..."

        let bearing = locationService.compassBearing
        let pitch = locationService.devicePitch
        let lat = location.coordinate.latitude
        let lng = location.coordinate.longitude
        let gpsAccuracy = location.horizontalAccuracy

        do {
            let result = try await ScanAPIService.shared.scan(
                image: image,
                lat: lat,
                lng: lng,
                bearing: bearing,
                pitch: pitch,
                gpsAccuracy: gpsAccuracy,
                userId: userId
            )

            if let match = result.topMatch, let stop = currentStop, matchesStop(match: match, stop: stop) {
                // Success: Verified the correct building
                if let wId = walkId {
                    // Only insert walk_seen_points if not already recorded for this stop
                    let buildingId = stop.bbl ?? stop.bin ?? stop.id
                    let existingCount = (try? await SupabaseService.shared.client
                        .from("walk_seen_points")
                        .select("id", head: true, count: .exact)
                        .eq("walk_id", value: wId)
                        .eq("building_id", value: buildingId)
                        .execute()
                        .count) ?? 0
                    if existingCount == 0 {
                        let seenPayload: [String: AnyJSON] = [
                            "walk_id": .string(wId),
                            "building_id": .string(buildingId),
                            "lat": .double(lat),
                            "lng": .double(lng),
                            "scanned": .bool(true),
                            "timestamp": .string(ISO8601DateFormatter().string(from: Date()))
                        ]
                        _ = try? await SupabaseService.shared.client
                            .from("walk_seen_points")
                            .insert(seenPayload)
                            .execute()
                    }
                }
                // Award XP and record in scans table (handles deduplication)
                await ProgressService.shared.processScan(userId: userId, match: match)
                self.verificationSucceeded = true
                self.verifiedBuildingDetail = match
                self.showInsights = true
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            } else if result.verified {
                errorMessage = "Found \(result.topMatch?.name ?? "a different building"). Keep looking for \(currentStop?.name ?? "the destination")!"
            } else {
                errorMessage = "Building not recognized. Try getting closer or a clearer angle."
            }
        } catch is CancellationError {
            // Task was cancelled (e.g. view dismissed mid-scan) — not a user-visible error
        } catch {
            errorMessage = error.userMessage
        }

        isVerifying = false
    }

    /// Called when ScanView (used as walk verify screen) returns a match.
    /// Checks if the match corresponds to the current stop and triggers the insights flow.
    func handleWalkVerification(match: ScanMatch, userId: String) async {
        guard let stop = currentStop else { return }
        if matchesStop(match: match, stop: stop) {
            if let wId = walkId, let location = locationService.location {
                let buildingId = stop.bbl ?? stop.bin ?? stop.id
                let existingCount = (try? await SupabaseService.shared.client
                    .from("walk_seen_points")
                    .select("id", head: true, count: .exact)
                    .eq("walk_id", value: wId)
                    .eq("building_id", value: buildingId)
                    .execute()
                    .count) ?? 0
                if existingCount == 0 {
                    let seenPayload: [String: AnyJSON] = [
                        "walk_id": .string(wId),
                        "building_id": .string(buildingId),
                        "lat": .double(location.coordinate.latitude),
                        "lng": .double(location.coordinate.longitude),
                        "scanned": .bool(true),
                        "timestamp": .string(ISO8601DateFormatter().string(from: Date()))
                    ]
                    _ = try? await SupabaseService.shared.client
                        .from("walk_seen_points")
                        .insert(seenPayload)
                        .execute()
                }
            }
            await ProgressService.shared.processScan(userId: userId, match: match)
            verificationSucceeded = true
            verifiedBuildingDetail = match
            showInsights = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else {
            errorMessage = "Found \(match.name ?? "a different building"). Keep looking for \(stop.displayName)!"
        }
    }

    func visitBuilding() {
        guard let stop = currentStop else { return }
        visitedBuildingIds.insert(stop.id)
        verificationSucceeded = false
        walkXP += 25
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        advanceBuilding()
        Task { await WalkLiveActivityService.shared.update(state: currentActivityState) }
    }

    /// Bank server-side XP for a non-building stop the user walked up to. No
    /// camera verify — arrival IS the proof, and there's no scan row to earn
    /// through. Returns true when this arrival was newly banked; the caller
    /// then runs the visit celebration (which calls `visitBuilding()` and
    /// advances — deliberately NOT done here to avoid a double advance).
    @discardableResult
    func completeProximityStop(userId: String) -> Bool {
        guard let stop = currentStop,
              stop.sourceKind != .building,
              !proximityCompletedStopIds.contains(stop.id),
              !visitedBuildingIds.contains(stop.id) else { return false }
        proximityCompletedStopIds.insert(stop.id)
        if !userId.isEmpty {
            Task { await ProgressService.shared.awardXP(userId: userId, amount: 25, reason: "route_stop") }
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        return true
    }

    func skipBuilding() {
        advanceBuilding()
        Task { await WalkLiveActivityService.shared.update(state: currentActivityState) }
    }

    func undoSkipBuilding() {
        if currentBuildingIndex > 0 {
            currentBuildingIndex -= 1
            currentStepIndex = 0
            
            // If they visited it before skipping, un-visit it so they can do it again if they want,
            // or we could just leave it. Let's let them go back to it.
            if let stop = currentStop {
                visitedBuildingIds.remove(stop.id)
            }
            
            Task { await requestRouteToCurrentStop() }
            Task { await WalkLiveActivityService.shared.update(state: currentActivityState) }
        }
    }

    private func advanceBuilding() {
        if currentBuildingIndex < buildings.count - 1 {
            currentBuildingIndex += 1
            currentStepIndex = 0
            // Reset map reveal for new stop
            mapRevealedForStopId = nil
            mapRevealError = nil
            // Check cache before clearing so there's no flash of empty state
            if let stop = currentStop, let cached = insightCache[stop.id] {
                currentStopInsight = cached
            } else {
                currentStopInsight = nil
            }
            Task { await requestRouteToCurrentStop() }
            Task { await fetchInsightForCurrentStop() }
        }
    }

    // MARK: - Gemini Insights

    func fetchInsightForCurrentStop() async {
        guard let stop = currentStop else { return }
        // Lore/wiki stops carry their own writeup — a Grok "architectural
        // detail" line about a non-building would be ungrounded.
        guard stop.sourceKind == .building else { return }

        // Return cached insight immediately  no API call needed
        if let cached = insightCache[stop.id] {
            await MainActor.run {
                self.currentStopInsight = cached
                self.isFetchingInsight = false
            }
            return
        }

        await MainActor.run {
            self.isFetchingInsight = true
        }

        let archetype = userDominantArchetype
        let prompt = """
        You are a formal, knowledgeable architectural reference.
        Write exactly ONE sentence (max 15 words) noting a specific architectural detail of this building.
        Building: \(stop.name)
        Style: \(stop.style ?? "Unknown")
        Primary aesthetic: \(stop.primaryAesthetic ?? stop.matchedAesthetic ?? "Unknown")
        The user's dominant aesthetic preference is: \(archetype)
        Focus on: one specific detail to observe that connects to \(archetype) principles.
        Be precise and factual. No superlatives, no informal language, no exclamation marks. End with a period.
        """

        if let aiResponse = await GrokService.generate(prompt: prompt, maxTokens: 40, temperature: 0.4) {
            await MainActor.run {
                self.insightCache[stop.id] = aiResponse
                self.currentStopInsight = aiResponse
                self.isFetchingInsight = false
            }
        } else {
            await MainActor.run { self.isFetchingInsight = false }
        }
    }

    // MARK: - XP Map Reveal

    @MainActor
    func revealMap(userId: String) async {
        guard let stop = currentStop else { return }
        guard mapRevealedForStopId != stop.id, !isMapRevealing else { return }

        isMapRevealing = true
        mapRevealError = nil
        defer { isMapRevealing = false }

        let success = await ProgressService.shared.deductXP(userId: userId, amount: 25, reason: "map_reveal")
        guard success else {
            mapRevealError = "Not enough XP (need 25)"
            return
        }

        // Snapshot options
        let options = MKMapSnapshotter.Options()
        options.size = CGSize(width: 380, height: 280)
        options.mapType = .mutedStandard
        options.pointOfInterestFilter = .excludingAll

        // Calculate region to fit both user and building
        if let userLoc = currentLocation {
            let uCoord = userLoc
            let sCoord = stop.coordinate
            
            let minLat = min(uCoord.latitude, sCoord.latitude)
            let maxLat = max(uCoord.latitude, sCoord.latitude)
            let minLng = min(uCoord.longitude, sCoord.longitude)
            let maxLng = max(uCoord.longitude, sCoord.longitude)
            
            let center = CLLocationCoordinate2D(
                latitude: (minLat + maxLat) / 2.0,
                longitude: (minLng + maxLng) / 2.0
            )
            // Add padding (at least 2x the distance)
            let latDelta = Swift.max(abs(maxLat - minLat) * 2.2, 0.003)
            let lngDelta = Swift.max(abs(maxLng - minLng) * 2.2, 0.003)
            options.region = MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lngDelta))
        } else {
            options.region = MKCoordinateRegion(center: stop.coordinate, span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004))
        }

        let snapshotter = MKMapSnapshotter(options: options)
        do {
            let snapshot = try await snapshotter.start()
            let baseImage = applyNolliFilter(to: snapshot.image)
            
            // Draw markers onto the static image
            let renderer = UIGraphicsImageRenderer(size: options.size)
            let finalImage = renderer.image { context in
                baseImage.draw(at: .zero)
                
                // Building point
                let sPoint = snapshot.point(for: stop.coordinate)
                context.cgContext.setFillColor(AppColors.accent.cgColor ?? UIColor.systemOrange.cgColor)
                context.cgContext.fillEllipse(in: CGRect(x: sPoint.x - 6, y: sPoint.y - 6, width: 12, height: 12))
                context.cgContext.setStrokeColor(UIColor.white.cgColor)
                context.cgContext.strokeEllipse(in: CGRect(x: sPoint.x - 7, y: sPoint.y - 7, width: 14, height: 14))

                // User point with bearing arrow
                if let userLoc = currentLocation {
                    let uPoint = snapshot.point(for: userLoc)
                    context.cgContext.saveGState()
                    context.cgContext.translateBy(x: uPoint.x, y: uPoint.y)
                    context.cgContext.rotate(by: CGFloat((userHeading - 90) * .pi / 180.0))
                    
                    // Draw a simple arrow head
                    let path = UIBezierPath()
                    path.move(to: CGPoint(x: 10, y: 0))
                    path.addLine(to: CGPoint(x: -8, y: -6))
                    path.addLine(to: CGPoint(x: -4, y: 0))
                    path.addLine(to: CGPoint(x: -8, y: 6))
                    path.close()
                    
                    UIColor.systemBlue.setFill()
                    path.fill()
                    context.cgContext.restoreGState()
                }
            }
            
            mapSnapshotImage = finalImage
            mapRevealedForStopId = stop.id
        } catch {
            mapRevealError = "Couldn't load map"
            print("[WalkViewModel] Map snapshot failed: \(error)")
        }
    }

    private func applyNolliFilter(to image: UIImage) -> UIImage {
        guard let ciImage = CIImage(image: image) else { return image }
        let desaturated = ciImage.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 0.0,
            kCIInputContrastKey: 1.25,
            kCIInputBrightnessKey: -0.05
        ])
        let sepia = desaturated.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: 0.25])
        let context = CIContext()
        guard let cgImage = context.createCGImage(sepia, from: sepia.extent) else { return image }
        return UIImage(cgImage: cgImage)
    }

    // MARK: - Apple Maps Route

    func requestRouteToCurrentStop() async {
        guard let loc = currentLocation, let stop = currentStop else { return }
        do {
            let route = try await AppleMapsDirectionsService.shared.requestWalkingRoute(
                from: loc,
                to: stop.coordinate
            )
            await MainActor.run {
                self.currentRoute = route
                self.currentStepIndex = 0
            }
            print("[WalkViewModel]  Apple Maps route: \(route.steps.count) steps, \(Self.formatDistance(route.distance))")
        } catch {
            print("[WalkViewModel]  Apple Maps route failed, using fallback: \(error.localizedDescription)")
            await MainActor.run { self.currentRoute = nil }
        }
    }

    /// Advance to the next route step when the user passes a step's endpoint
    func advanceRouteStepIfNeeded() {
        guard let route = currentRoute, let loc = currentLocation else { return }
        guard currentStepIndex < route.steps.count else { return }
        let step = route.steps[currentStepIndex]
        // If step has polyline, check distance to its last coordinate
        if let endpoint = step.polylineCoordinates.last {
            let dist = loc.distance(to: endpoint)
            if dist < 20 && currentStepIndex < route.steps.count - 1 {
                currentStepIndex += 1
            }
        }
    }

    // MARK: - Walk lifecycle

    func startWalk(routeType: WalkRouteType, userId: String, durationMinutes: Int = 30, includeVisited: Bool = false) async {
        errorMessage = nil
        do {
            struct WalkRow: Decodable { let id: String }
            let loc = locationService.location
            var xpMultiplier = 1.0
            if durationMinutes >= 10 && durationMinutes < 15 {
                xpMultiplier = 1.25
            } else if durationMinutes >= 15 && durationMinutes < 30 {
                xpMultiplier = 1.5
            } else if durationMinutes >= 30 && durationMinutes < 40 {
                xpMultiplier = 1.0
            } else if durationMinutes >= 40 && durationMinutes < 60 {
                xpMultiplier = 2.0
            } else if durationMinutes >= 60 && durationMinutes < 70 {
                xpMultiplier = 1.25
            } else if durationMinutes >= 70 && durationMinutes < 80 {
                xpMultiplier = 1.0
            } else if durationMinutes >= 80 {
                xpMultiplier = 2.0
            }

            var params: [String: AnyJSON] = [
                "user_id": .string(userId),
                "started_at": .string(ISO8601DateFormatter().string(from: Date())),
                "route_tier": .string(routeType.rawValue),
                "route_xp_multiplier": .double(xpMultiplier),
            ]
            if let loc {
                params["origin_lat"] = .double(loc.coordinate.latitude)
                params["origin_lng"] = .double(loc.coordinate.longitude)
            }
            let row: WalkRow = try await SupabaseService.shared.client
                .from("walks")
                .insert(params)
                .select("id")
                .single()
                .execute()
                .value

            walkId = row.id
            isWalkActive = true
            routeCoordinates = []
            walkXP = 0
            visitedBuildingIds = []
            UserDefaults.standard.set(row.id, forKey: "active_walk_id")
            UserDefaults.standard.set(userId, forKey: "active_walk_user_id")
            PostHogService.shared.capture("walk_started", properties: ["route_type": routeType.rawValue, "duration_minutes": durationMinutes])
            currentBuildingIndex = 0
            walkStartTime = Date()

            if let loc = locationService.location {
                routeCoordinates.append(loc.coordinate)
            }

            var pastVisited: Set<String> = []
            if !includeVisited {
                struct ScanRow: Decodable { let confirmedBin: String?; enum CodingKeys: String, CodingKey { case confirmedBin = "confirmed_bin" } }
                if let rows = try? await SupabaseService.shared.buildingsClient.from("scans").select("confirmed_bin").eq("user_id", value: userId).not("confirmed_bin", operator: .is, value: "null").execute().value as [ScanRow] {
                    pastVisited = Set(rows.compactMap(\.confirmedBin).filter { !$0.isEmpty }.map { $0.replacingOccurrences(of: ".0", with: "") })
                }
            }

            // Fetch real buildings by proximity, rank by aesthetic; expand radius if needed
            let buildingCount = max(3, min(12, durationMinutes / 7))
            // Walking pace ~80m/min, half duration = one-way range
            let baseRadius = min(2.0, max(0.3, Double(durationMinutes) * 80.0 / 2.0 / 1000.0))
            // Max expand to 1.5× the requested walk time — beyond that the result is misleading
            let maxRadius = min(2.0, Double(durationMinutes) * 80.0 * 1.5 / 1000.0)
            var expansionRadii = [baseRadius, min(baseRadius * 2, maxRadius)]
            expansionRadii = expansionRadii.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
            if let coord = locationService.location?.coordinate {
                let userProfile = await fetchUserAestheticProfile(userId: userId) ?? [:]
                for radius in expansionRadii {
                    let rawStops = await fetchNearbyBuildings(coordinate: coord, count: buildingCount * 3, radiusKm: radius)
                    guard !rawStops.isEmpty else { continue }
                    let eligibleStops = includeVisited ? rawStops : rawStops.filter {
                        let cleanBin = ($0.bin ?? "").replacingOccurrences(of: ".0", with: "")
                        let cleanBbl = ($0.bbl ?? "").replacingOccurrences(of: ".0", with: "")
                        return !pastVisited.contains(cleanBin) && !pastVisited.contains(cleanBbl)
                    }
                    let sortedStops = eligibleStops.isEmpty ? rawStops : eligibleStops
                    let scoredStops = sortedStops.map { stop -> (BuildingStop, Double) in
                        var mutableStop = stop
                        let score = aestheticScore(stop: &mutableStop, userProfile: userProfile)
                        return (mutableStop, score)
                    }
                    buildings = JourneyArcService.sequence(
                        candidates: scoredStops,
                        count: buildingCount,
                        origin: coord
                    )
                    if !buildings.isEmpty { break }
                }
            }
            if buildings.isEmpty {
                if let coord = locationService.location?.coordinate {
                    let nearest = await fetchNearbyBuildings(coordinate: coord, count: 1, radiusKm: 2.0)
                    if let stop = nearest.first {
                        let distM = coord.distance(to: stop.coordinate)
                        // Minimum duration where maxRadius (duration×80×1.5/1000) covers this distance
                        let rawMins = Int((distM / (80.0 * 1.5)).rounded(.up))
                        let roundedMins = max(5, ((rawMins + 4) / 5) * 5)
                        errorMessage = "No buildings within range. Try a \(roundedMins)-min jink to reach \(stop.displayName)."
                    } else {
                        errorMessage = "No buildings found near you."
                    }
                } else {
                    errorMessage = "No buildings found near you."
                }
                isWalkActive = false
                return
            }

            startTrackingLocation()

            // Request Apple Maps walking route to first stop
            await requestRouteToCurrentStop()
            
            // Generate Gemini insight for first stop
            await fetchInsightForCurrentStop()

            // Dynamic Island Live Activity
            let initialState = WalkActivityState(
                buildingName: buildings.first?.name ?? "First stop",
                distanceString: "",
                etaString: "",
                bearingToBuilding: 0,
                userHeading: 0,
                verifiedCount: 0,
                walkXP: 0
            )
            WalkLiveActivityService.shared.start(
                walkId: row.id,
                totalBuildings: buildings.count,
                initialState: initialState
            )
        } catch {
            errorMessage = error.userMessage
        }
    }

    /// Start a walk over a preset, already-ordered stop list (Kit's discovery
    /// route). Skips candidate generation/aesthetic scoring entirely — the
    /// route was sequenced upstream. Everything downstream (nav, XP,
    /// completion) runs the normal walk machinery.
    func startCustomWalk(stops: [RouteStop], userId: String) async {
        errorMessage = nil
        guard !stops.isEmpty else {
            errorMessage = "No stops to walk."
            return
        }
        do {
            struct WalkRow: Decodable { let id: String }
            func insertWalk(tier: String) async throws -> WalkRow {
                var params: [String: AnyJSON] = [
                    "user_id": .string(userId),
                    "started_at": .string(ISO8601DateFormatter().string(from: Date())),
                    "route_tier": .string(tier),
                    "route_xp_multiplier": .double(1.0),
                ]
                if let loc = locationService.location {
                    params["origin_lat"] = .double(loc.coordinate.latitude)
                    params["origin_lng"] = .double(loc.coordinate.longitude)
                }
                return try await SupabaseService.shared.client
                    .from("walks")
                    .insert(params)
                    .select("id")
                    .single()
                    .execute()
                    .value
            }
            // "discovery" may violate a route_tier check constraint the app
            // can't see — fall back to a known-good tier rather than dying.
            let row: WalkRow
            do {
                row = try await insertWalk(tier: "discovery")
            } catch {
                print("[WalkViewModel] startCustomWalk: discovery tier insert failed (\(error)) — retrying as behavioral")
                row = try await insertWalk(tier: "behavioral")
            }

            walkId = row.id
            isWalkActive = true
            routeCoordinates = []
            walkXP = 0
            visitedBuildingIds = []
            proximityCompletedStopIds = []
            currentBuildingIndex = 0
            walkStartTime = Date()
            UserDefaults.standard.set(row.id, forKey: "active_walk_id")
            UserDefaults.standard.set(userId, forKey: "active_walk_user_id")
            PostHogService.shared.capture("walk_started", properties: ["route_type": "discovery", "stop_count": stops.count])
            if let loc = locationService.location {
                routeCoordinates.append(loc.coordinate)
            }

            buildings = stops.map { stop in
                BuildingStop(
                    id: stop.id,
                    bin: stop.bin,
                    bbl: stop.bbl,
                    name: stop.title,
                    address: stop.address,
                    style: nil,
                    description: stop.writeup,
                    primaryAesthetic: stop.primaryAesthetic,
                    secondaryAesthetic: nil,
                    matchedAesthetic: nil,
                    latitude: stop.latitude,
                    longitude: stop.longitude,
                    sourceKind: stop.source,
                    imageURL: stop.imageURL
                )
            }

            startTrackingLocation()
            await requestRouteToCurrentStop()
            await fetchInsightForCurrentStop()

            let initialState = WalkActivityState(
                buildingName: buildings.first?.name ?? "First stop",
                distanceString: "",
                etaString: "",
                bearingToBuilding: 0,
                userHeading: 0,
                verifiedCount: 0,
                walkXP: 0
            )
            WalkLiveActivityService.shared.start(
                walkId: row.id,
                totalBuildings: buildings.count,
                initialState: initialState
            )
        } catch {
            errorMessage = error.userMessage
        }
    }

    func completeWalk(userId: String, appState: AppState? = nil) async {
        guard let walkId else { return }
        isCompleting = true
        defer { isCompleting = false }

        let params: [String: AnyJSON] = [
            "p_user_id": .string(userId),
            "p_walk_id": .string(walkId),
            "p_completed_at": .string(ISO8601DateFormatter().string(from: Date()))
        ]
        struct CompleteWalkResult: Decodable {
            let totalXp: Int?
            enum CodingKeys: String, CodingKey { case totalXp = "total_xp" }
        }
        let rpcResult = try? await SupabaseService.shared.client
            .rpc("complete_walk_session", params: params)
            .execute()
            .value as CompleteWalkResult

        let totalXP = rpcResult?.totalXp ?? (walkXP + 100)
        xpEarned = totalXP

        // Calculate real duration and distance
        let duration = walkStartTime.map { Int(Date().timeIntervalSince($0) / 60) }
        let distance: Double? = routeCoordinates.count > 1
            ? zip(routeCoordinates, routeCoordinates.dropFirst())
                .reduce(0.0) { $0 + $1.0.distance(to: $1.1) } / 1000.0
            : nil

        // Count verified scans during this walk from buildings DB
        var verifiedScanCount = 0
        if let walkStart = walkStartTime {
            let fmt = ISO8601DateFormatter()
            struct ScanBin: Decodable { let confirmed_bin: String? }
            let scanRows: [ScanBin] = (try? await SupabaseService.shared.buildingsClient
                .from("scans")
                .select("confirmed_bin")
                .eq("user_id", value: userId)
                .gte("created_at", value: fmt.string(from: walkStart))
                .lte("created_at", value: fmt.string(from: Date()))
                .not("confirmed_bin", operator: .is, value: "null")
                .neq("confirmed_bin", value: "")
                .neq("confirmed_bin", value: "0")
                .execute()
                .value) ?? []
            verifiedScanCount = Set(scanRows.compactMap(\.confirmed_bin)).count
        }

        // Persist distance and scan_count to the walk record
        do {
            var update: [String: AnyJSON] = ["scan_count": .integer(verifiedScanCount)]
            if let distanceKm = distance { update["distance_km"] = .double(distanceKm) }
            _ = try await SupabaseService.shared.client
                .from("walks")
                .update(update)
                .eq("id", value: walkId)
                .execute()
        } catch {
            print("[WalkViewModel] Walk record update failed for \(walkId): \(error)")
            PostHogService.shared.capture("walk_distance_write_failed", properties: ["walk_id": walkId, "error": error.localizedDescription])
        }
        
        // Trigger real-time progress updates (Streaks, Achievements, Algo)
        await ProgressService.shared.processWalk(userId: userId)

        // Trigger passport refresh
        if let appState {
            await MainActor.run { appState.passportRefreshTrigger += 1 }
        }

        completionStats = WalkCompletionStats(
            walkId: walkId,
            xpEarned: totalXP,
            visitedCount: visitedBuildingIds.count,
            totalCount: buildings.count,
            visitedIds: visitedBuildingIds,
            distanceKm: distance,
            durationMinutes: duration,
            buildings: buildings
        )
        isWalkActive = false
        self.walkId = nil
        UserDefaults.standard.removeObject(forKey: "active_walk_id")
        UserDefaults.standard.removeObject(forKey: "active_walk_user_id")
        stopTrackingLocation()
        WalkLiveActivityService.shared.end()
        PostHogService.shared.capture("walk_completed", properties: [
            "buildings_visited": visitedBuildingIds.count,
            "distance_km": distance ?? 0,
            "xp_earned": totalXP
        ])
        showXPSummary = true
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
    }

    /// Quit banks the XP accrued so far — a partial jink still counts.
    /// `userId` nil (legacy callers without a session) skips the award.
    func cancelWalk(userId: String? = nil) {
        if let id = walkId {
            let accruedXP = walkXP
            Task {
                try? await SupabaseService.shared.client
                    .from("walks")
                    .update(["ended_at": AnyJSON.string(ISO8601DateFormatter().string(from: Date()))])
                    .eq("id", value: id)
                    .execute()
                if let userId, accruedXP > 0 {
                    await ProgressService.shared.awardXP(userId: userId, amount: accruedXP, reason: "walk_partial")
                    await ProgressService.shared.processWalk(userId: userId)
                }
            }
        }
        isWalkActive = false
        walkId = nil
        buildings.removeAll()
        visitedBuildingIds.removeAll()
        routeCoordinates.removeAll()
        currentBuildingIndex = 0
        UserDefaults.standard.removeObject(forKey: "active_walk_id")
        UserDefaults.standard.removeObject(forKey: "active_walk_user_id")
        stopTrackingLocation()
        WalkLiveActivityService.shared.end()
    }

    // MARK: - Location tracking

    private func startTrackingLocation() {
        locationObservation = Task { [weak self] in
            while !Task.isCancelled {
                guard let self = self, self.isWalkActive else { break }
                
                if let loc = self.locationService.location {
                    await MainActor.run {
                        self.routeCoordinates.append(loc.coordinate)
                        self.advanceRouteStepIfNeeded()
                    }
                }
                await WalkLiveActivityService.shared.update(state: self.currentActivityState)
                
                // Sleep for 2 seconds for responsive distance updates
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func stopTrackingLocation() {
        locationObservation?.cancel()
        locationObservation = nil
    }

    // MARK: - Stop matching (BIN preferred, BBL fallback)

    private func matchesStop(match: ScanMatch, stop: BuildingStop) -> Bool {
        if !match.bin.isEmpty, let stopBin = stop.bin, !stopBin.isEmpty {
            return match.bin == stopBin
        }
        if let bbl = match.bbl, !bbl.isEmpty, let stopBbl = stop.bbl, !stopBbl.isEmpty {
            return bbl == stopBbl
        }
        return false
    }

    // MARK: - Aesthetic ranking

    private func fetchUserAestheticProfile(userId: String) async -> [String: Double]? {
        struct ProfileResult: Decodable {
            let aestheticVector: [String: Double]?
            enum CodingKeys: String, CodingKey { case aestheticVector = "aesthetic_vector" }
        }
        let result = try? await SupabaseService.shared.client
            .rpc("get_user_aesthetic_profile", params: ["p_user_id": AnyJSON.string(userId)])
            .execute()
            .value as ProfileResult
        return result?.aestheticVector
    }

    private func aestheticScore(stop: inout BuildingStop, userProfile: [String: Double]) -> Double {
        var bestScore: Double = 0.0
        var bestReason: String? = nil

        if let primary = stop.primaryAesthetic?.lowercased(), let score = userProfile[primary], score > 0 {
            bestScore = score
            bestReason = stop.primaryAesthetic
        }

        if let secondary = stop.secondaryAesthetic?.lowercased(), let score = userProfile[secondary], score > bestScore {
            bestScore = score
            bestReason = stop.secondaryAesthetic
        }

        if bestScore == 0.0 {
            // Fallback to style string match proxy if aesthetics are missing
            let style = (stop.style ?? "").lowercased()
            if let score = userProfile[style], score > 0 {
                bestScore = score
                bestReason = stop.style
            }
        }

        stop.matchedAesthetic = bestReason
        return bestScore
    }

    // MARK: - Fetch nearby buildings from Supabase

    func fetchNearbyBuildings(coordinate: CLLocationCoordinate2D, count: Int, radiusKm: Double = 2.0) async -> [BuildingStop] {
        struct BuildingRow: Decodable {
            let bin: String?
            let bbl: String?
            let building_name: String?
            let address: String?
            let style: String?
            let storytelling: String?
            let primary_aesthetic: String?
            let secondary_aesthetic: String?
            let geocoded_lat: String?
            let geocoded_lng: String?
        }

        let lat = coordinate.latitude
        let lng = coordinate.longitude
        print("[WalkViewModel] Fetching buildings near \(lat), \(lng) count=\(count)")

        do {
            let params: [String: AnyJSON] = [
                "lat": .double(lat),
                "lng": .double(lng),
                "radius_km": .double(radiusKm),
                "max_results": .integer(count)
            ]
            let rows: [BuildingRow] = try await SupabaseService.shared.buildingsClient
                .rpc("nearby_buildings", params: params)
                .execute()
                .value

            let stops = rows.compactMap { row -> BuildingStop? in
                guard let bLat = row.geocoded_lat.flatMap(Double.init),
                      let bLng = row.geocoded_lng.flatMap(Double.init) else { return nil }
                let bin = row.bin.flatMap { $0.isEmpty ? nil : $0 }
                let bbl = row.bbl.flatMap { $0.isEmpty ? nil : $0 }
                return BuildingStop(
                    id: bin ?? bbl ?? "\(bLat),\(bLng)",
                    bin: bin,
                    bbl: bbl,
                    name: row.building_name ?? "",
                    address: row.address,
                    style: row.style,
                    description: row.storytelling,
                    primaryAesthetic: row.primary_aesthetic,
                    secondaryAesthetic: row.secondary_aesthetic,
                    matchedAesthetic: nil,
                    latitude: bLat,
                    longitude: bLng
                )
            }

            print("[WalkViewModel]  Returning \(stops.count) building stops")
            return stops
        } catch {
            print("[WalkViewModel]  fetchNearbyBuildings failed: \(error)")
            return []
        }
    }

}

import SwiftUI
import ARKit
import SceneKit
import CoreLocation
import Supabase

/// Phase 0 spike: the smallest possible test of whether GPS + ARKit
/// `.gravityAndHeading` can register building labels onto real buildings.
/// Draws floating name pills for nearby buildings (from the existing
/// `nearby_buildings` RPC — centroids only, no footprints) over the live
/// camera, plus a HUD with the numbers that decide the architecture:
/// GPS accuracy, compass-vs-ARKit heading delta, world-tracking state.
///
/// Field protocol: at ~5 spots, note whether labels sit on the correct
/// buildings or are rotated off by N degrees, and whether they drift.
/// This gates the full overlay engine (see plan).
struct ARLabelSpikeView: View {
    @Environment(LocationService.self) private var locationService
    @Environment(\.dismiss) private var dismiss
    @State private var controller = ARLabelSpikeController()

    var body: some View {
        ZStack {
            ARLabelSpikeContainer(controller: controller)
                .ignoresSafeArea()

            VStack {
                hud
                Spacer()
                controlsRow
            }
        }
        .onAppear {
            locationService.startUpdating()
            controller.start()
        }
        .onDisappear {
            controller.stop()
        }
    }

    private var hud: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("AR_LABEL_SPIKE")
                    .font(.appCaption)
                    .foregroundStyle(AppColors.accent)
                Spacer()
                Button(action: { dismiss() }) {
                    Image(systemName: "xmark")
                        .font(.appCaption)
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(.black.opacity(0.5), in: Circle())
                }
            }

            let gpsAcc = locationService.location?.horizontalAccuracy ?? -1
            let compass = locationService.smoothedHeading
            let ar = controller.arHeadingDegrees
            let delta = ar.map { d -> Double in
                var v = abs(d - compass); if v > 180 { v = 360 - v }; return v
            }

            Group {
                Text("GPS_ACC: \(gpsAcc >= 0 ? String(format: "%.1fm", gpsAcc) : "—")")
                Text("COMPASS: \(String(format: "%.0f°", compass))  ARKIT: \(ar.map { String(format: "%.0f°", $0) } ?? "—")  Δ: \(delta.map { String(format: "%.0f°", $0) } ?? "—")")
                Text("TRACKING: \(controller.trackingStateLabel)")
                Text("LABELS: \(controller.placedLabelCount)  \(controller.statusText)")
                if let tapped = controller.lastTappedName {
                    Text("TAPPED: \(tapped)")
                        .foregroundStyle(AppColors.accent)
                }
            }
            .font(.appCaption)
            .foregroundStyle(.white)
        }
        .padding(12)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var controlsRow: some View {
        HStack(spacing: 12) {
            Button(action: { Task { await controller.placeLabels(using: locationService) } }) {
                Text(controller.placedLabelCount == 0 ? "PLACE LABELS" : "RE-PLACE")
                    .font(.appSubheadlineSemi)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(AppColors.accent, in: Capsule())
            }
            .disabled(!controller.canPlace(using: locationService))
            .opacity(controller.canPlace(using: locationService) ? 1 : 0.4)
        }
        .padding(.bottom, 32)
    }
}

// MARK: - UIViewRepresentable

private struct ARLabelSpikeContainer: UIViewRepresentable {
    let controller: ARLabelSpikeController

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        controller.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

// MARK: - Controller

@MainActor
@Observable
final class ARLabelSpikeController: NSObject {

    private(set) var arHeadingDegrees: Double? = nil
    private(set) var trackingStateLabel = "initializing"
    private(set) var placedLabelCount = 0
    private(set) var statusText = ""
    private(set) var lastTappedName: String? = nil

    private weak var scnView: ARSCNView?
    private let session = ARSession()
    private var trackingNormal = false
    private var running = false
    private var labelRootNode: SCNNode?

    /// Spike fetch parameters. Real engine derives these from config; the
    /// spike just needs "enough labels to judge registration".
    private let fetchRadiusKm = 0.3
    private let maxLabelDistanceM = 200.0
    private let maxLabels = 8

    private struct SpikeBuilding {
        let bin: String
        let name: String
        let coordinate: CLLocationCoordinate2D
        let distanceM: Double
    }

    func attach(to view: ARSCNView) {
        scnView = view
        view.session = session
        view.automaticallyUpdatesLighting = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        view.addGestureRecognizer(tap)
    }

    func start() {
        guard !running else { return }
        running = true
        session.delegate = self
        let cfg = ARWorldTrackingConfiguration()
        cfg.planeDetection = []
        cfg.worldAlignment = .gravityAndHeading
        session.run(cfg, options: [.removeExistingAnchors, .resetTracking])
        statusText = "// waiting for tracking + gps"
    }

    func stop() {
        guard running else { return }
        session.pause()
        running = false
    }

    func canPlace(using locationService: LocationService) -> Bool {
        trackingNormal && locationService.location != nil
    }

    /// Fetch nearby buildings and hang label nodes in ARKit world space.
    /// Anchored once from the GPS fix at placement time — ARKit keeps them
    /// glued thereafter (re-place manually to test GPS-correction behaviour).
    func placeLabels(using locationService: LocationService) async {
        guard let frame = session.currentFrame else {
            statusText = "// no AR frame yet"
            return
        }
        guard let gps = locationService.smoothedLocation ?? locationService.location else {
            statusText = "// no gps fix"
            return
        }

        statusText = "// fetching buildings…"
        let buildings = await fetchNearbyBuildings(around: gps.coordinate)
        guard !buildings.isEmpty else {
            statusText = "// rpc returned nothing usable"
            return
        }

        // Reset previous placement.
        labelRootNode?.removeFromParentNode()
        let root = SCNNode()
        labelRootNode = root
        scnView?.scene.rootNode.addChildNode(root)

        let cam = frame.camera.transform.columns.3
        let cameraWorld = SIMD3<Float>(cam.x, cam.y, cam.z)

        for building in buildings {
            let world = GeoProjection.worldPosition(
                target: building.coordinate,
                cameraGeo: gps.coordinate,
                cameraWorld: cameraWorld,
                altitudeAboveGround: GeoProjection.labelAltitude(heightRoofM: nil)
            )
            let node = Self.makeLabelNode(
                name: building.name,
                distanceM: building.distanceM,
                bin: building.bin
            )
            node.position = SCNVector3(world.x, world.y, world.z)
            root.addChildNode(node)
        }

        placedLabelCount = buildings.count
        statusText = String(format: "// placed @ gps_acc=%.0fm", gps.horizontalAccuracy)
        print("[arSpike] placed \(buildings.count) labels gps_acc=\(String(format: "%.1f", gps.horizontalAccuracy))m heading_ar=\(arHeadingDegrees.map { String(format: "%.1f", $0) } ?? "nil") compass=\(String(format: "%.1f", locationService.smoothedHeading))")
    }

    // MARK: Fetch

    private func fetchNearbyBuildings(around coord: CLLocationCoordinate2D) async -> [SpikeBuilding] {
        struct Row: Decodable {
            let bin: String?
            let building_name: String?
            let address: String?
            let geocoded_lat: String?
            let geocoded_lng: String?
        }
        do {
            let params: [String: AnyJSON] = [
                "lat": .double(coord.latitude),
                "lng": .double(coord.longitude),
                "radius_km": .double(fetchRadiusKm),
                "max_results": .integer(150)
            ]
            let rows: [Row] = try await SupabaseService.shared.buildingsClient
                .rpc("nearby_buildings", params: params)
                .execute()
                .value

            let candidates = rows.compactMap { row -> SpikeBuilding? in
                guard let bin = row.bin,
                      let lat = row.geocoded_lat.flatMap(Double.init),
                      let lng = row.geocoded_lng.flatMap(Double.init) else { return nil }
                // Spike judges registration against buildings the tester can
                // recognise — named buildings only.
                guard let name = row.building_name, !name.isEmpty, name != "0" else { return nil }
                let c = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                let d = coord.distance(to: c)
                guard d <= maxLabelDistanceM else { return nil }
                return SpikeBuilding(bin: bin, name: name, coordinate: c, distanceM: d)
            }
            return Array(candidates.sorted { $0.distanceM < $1.distanceM }.prefix(maxLabels))
        } catch {
            print("[arSpike] nearby_buildings fetch failed: \(error)")
            return []
        }
    }

    // MARK: Label node

    private static func makeLabelNode(name: String, distanceM: Double, bin: String) -> SCNNode {
        let image = renderPill(name: name, distanceM: distanceM)
        // Plane width scales with distance so the pill reads at roughly
        // constant screen size: ~0.14 rad of horizontal FOV.
        let widthM = max(4.0, distanceM * 0.14)
        let aspect = image.size.height / image.size.width
        let plane = SCNPlane(width: widthM, height: widthM * aspect)
        plane.cornerRadius = plane.height / 2
        let material = SCNMaterial()
        material.diffuse.contents = image
        material.isDoubleSided = true
        material.lightingModel = .constant
        plane.materials = [material]

        let node = SCNNode(geometry: plane)
        node.name = "label:\(bin):\(name)"
        let billboard = SCNBillboardConstraint()
        billboard.freeAxes = .all
        node.constraints = [billboard]
        return node
    }

    private static func renderPill(name: String, distanceM: Double) -> UIImage {
        let text = "\(name.uppercased())  \(Int(distanceM))M"
        let font = UIFont.monospacedSystemFont(ofSize: 44, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.white
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let padding = CGSize(width: 44, height: 26)
        let size = CGSize(width: textSize.width + padding.width * 2,
                          height: textSize.height + padding.height * 2)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            let pill = UIBezierPath(roundedRect: rect, cornerRadius: size.height / 2)
            UIColor.black.withAlphaComponent(0.72).setFill()
            pill.fill()
            pill.lineWidth = 4
            UIColor(AppColors.accent).setStroke()
            pill.stroke()
            (text as NSString).draw(
                at: CGPoint(x: padding.width, y: padding.height),
                withAttributes: attrs
            )
        }
    }

    // MARK: Tap

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard let view = scnView else { return }
        let point = gesture.location(in: view)
        let hits = view.hitTest(point, options: [.boundingBoxOnly: true])
        guard let hit = hits.first(where: { $0.node.name?.hasPrefix("label:") == true }),
              let nodeName = hit.node.name else { return }
        let parts = nodeName.split(separator: ":", maxSplits: 2).map(String.init)
        lastTappedName = parts.count == 3 ? parts[2] : nodeName
        print("[arSpike] tapped \(nodeName)")
    }
}

// MARK: - ARSessionDelegate

extension ARLabelSpikeController: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // Same yaw→compass conversion as the production heading override:
        // with .gravityAndHeading, yaw=0 → north, so heading = −yaw.
        let yaw = Double(frame.camera.eulerAngles.y)
        var headingDeg = (-yaw * 180.0 / .pi).truncatingRemainder(dividingBy: 360)
        if headingDeg < 0 { headingDeg += 360 }

        let normal: Bool = {
            if case .normal = frame.camera.trackingState { return true }
            return false
        }()
        let label: String = {
            switch frame.camera.trackingState {
            case .normal: return "normal"
            case .notAvailable: return "not_available"
            case .limited(let reason): return "limited(\(reason))"
            }
        }()

        Task { @MainActor [headingDeg, normal, label] in
            self.arHeadingDegrees = headingDeg
            self.trackingNormal = normal
            self.trackingStateLabel = label
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        Task { @MainActor in
            self.statusText = "// session failed"
            print("[arSpike] session failed: \(error)")
        }
    }
}

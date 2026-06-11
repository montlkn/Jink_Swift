import SwiftUI
import ARKit
import CoreLocation
import Auth

/// The live AR scan surface: building name pills registered onto the real
/// buildings in camera view. Tap a pill → building detail. Identification is
/// fully on-device (footprint tiles + GPS + ARKit heading) — no backend on
/// the critical path.
struct ARScanOverlayView: View {
    @Environment(LocationService.self) private var locationService
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var vm = ScanOverlayViewModel()
    @State private var controller = ARBuildingOverlayController()
    @State private var selected: OverlayCandidate? = nil
    @State private var showDebugHUD = false
    @State private var capturedPhoto: UIImage? = nil
    @State private var currentScanId: String? = nil
    @State private var showPicker = false

    var body: some View {
        NavigationStack {
            ZStack {
                AROverlayContainer(controller: controller)
                    .ignoresSafeArea()

                VStack {
                    topBar
                    if showDebugHUD { debugHUD }
                    Spacer()
                    trustBanner
                    pickerAffordance
                }
            }
            .sheet(isPresented: $showPicker) {
                LocalBuildingPickerView(
                    candidates: vm.candidates,
                    userLocation: (locationService.smoothedLocation ?? locationService.location)?.coordinate,
                    headingDegrees: controller.arHeadingDegrees ?? locationService.smoothedHeading,
                    onPick: { candidate in
                        showPicker = false
                        handleSelect(candidate, method: "map_picker")
                    }
                )
                .presentationDetents([.large])
            }
            .navigationDestination(item: $selected) { candidate in
                BuildingInfoView(
                    bin: candidate.bin,
                    name: candidate.displayName,
                    address: candidate.address ?? "",
                    latitude: candidate.footprint.centroid.latitude,
                    longitude: candidate.footprint.centroid.longitude,
                    preloadedBuilding: BuildingCacheService.shared.cachedBuilding(for: candidate.bin),
                    fromScan: true,
                    scanMatch: ScanMatch(
                        bin: candidate.bin,
                        name: candidate.hasRealName ? candidate.displayName : nil,
                        address: candidate.address,
                        latitude: candidate.footprint.centroid.latitude,
                        longitude: candidate.footprint.centroid.longitude
                    ),
                    scanPhoto: capturedPhoto,
                    scanId: currentScanId,
                    confirmedBin: candidate.bin
                )
            }
        }
        .onAppear {
            locationService.startUpdating()
            controller.configure(locationService: locationService)
            controller.onSelect = { candidate in handleSelect(candidate) }
            controller.start()
            Task {
                await vm.loadCandidates(locationService: locationService)
                controller.setCandidates(vm.candidates)
            }
        }
        .onDisappear {
            controller.stop()
        }
    }

    /// Tap on a label = the identification. Snapshot the frame (for the
    /// opt-in photo banner), write the scan row instantly (passport/XP read
    /// it), then push the result.
    private func handleSelect(_ candidate: OverlayCandidate, method: String = "ar_label") {
        capturedPhoto = controller.snapshot()
        let scanId = UUID().uuidString
        currentScanId = scanId

        let loc = locationService.smoothedLocation ?? locationService.location
        let userId = appState.currentUser?.id.uuidString
        let bearing = controller.arHeadingDegrees ?? locationService.smoothedHeading
        let candidateCount = vm.candidates.count
        Task {
            await ScanRecordService.shared.recordConfirmedScan(
                scanId: scanId,
                userId: userId,
                bin: candidate.bin,
                gpsLat: loc?.coordinate.latitude ?? candidate.footprint.centroid.latitude,
                gpsLng: loc?.coordinate.longitude ?? candidate.footprint.centroid.longitude,
                gpsAccuracy: loc?.horizontalAccuracy,
                compassBearing: bearing,
                phonePitch: locationService.devicePitch,
                verificationMethod: method,
                numCandidates: candidateCount
            )
        }
        selected = candidate
    }

    private var topBar: some View {
        HStack {
            Button(action: { dismiss() }) {
                Image(systemName: "xmark")
                    .font(.appCaption)
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(.black.opacity(0.5), in: Circle())
            }
            Spacer()
            Button(action: { showDebugHUD.toggle() }) {
                Text("DBG")
                    .font(.appCaption)
                    .foregroundStyle(showDebugHUD ? AppColors.accent : .white.opacity(0.6))
                    .padding(10)
                    .background(.black.opacity(0.5), in: Circle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var debugHUD: some View {
        VStack(alignment: .leading, spacing: 3) {
            let gpsAcc = locationService.location?.horizontalAccuracy ?? -1
            let compass = locationService.smoothedHeading
            let ar = controller.arHeadingDegrees
            Text("GPS_ACC: \(gpsAcc >= 0 ? String(format: "%.1fm", gpsAcc) : "—")")
            Text("COMPASS: \(String(format: "%.0f°", compass))  ARKIT: \(ar.map { String(format: "%.0f°", $0) } ?? "—")")
            Text("TRACKING: \(controller.worldTrackingNormal ? "normal" : "not_normal")")
            Text("CANDIDATES: \(vm.candidates.count)  VISIBLE: \(controller.visibleLabelCount)")
            Text("TRUST: \(trustLabel)")
            if vm.isLoading { Text("// loading footprints…") }
        }
        .font(.appCaption)
        .foregroundStyle(.white)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 16)
    }

    private var trustLabel: String {
        switch controller.trust {
        case .confident: return "confident"
        case .degraded(let r): return "degraded(\(r))"
        case .fallback(let r): return "fallback(\(r))"
        }
    }

    @ViewBuilder
    private var trustBanner: some View {
        switch controller.trust {
        case .confident:
            EmptyView()
        case .degraded:
            Text("// ALIGNMENT UNCERTAIN — LABELS APPROXIMATE")
                .font(.appCaption)
                .foregroundStyle(.white)
                .padding(10)
                .background(.black.opacity(0.7), in: Capsule())
                .padding(.bottom, 24)
        case .fallback(let reason):
            VStack(spacing: 10) {
                Text("// CAN'T REGISTER LABELS — \(reason)")
                    .font(.appCaption)
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(.black.opacity(0.7), in: Capsule())
                Button(action: { showPicker = true }) {
                    Text("PICK FROM MAP")
                        .font(.appSubheadlineSemi)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(AppColors.accent, in: Capsule())
                }
                .disabled(vm.candidates.isEmpty)
            }
            .padding(.bottom, 16)
        }
    }

    /// Always-available escape hatch — even with confident labels, the
    /// building you want may be occluded or unnamed.
    @ViewBuilder
    private var pickerAffordance: some View {
        if controller.trust.showsLabels {
            Button(action: { showPicker = true }) {
                Text("NOT SEEING IT? // MAP")
                    .font(.appCaption)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.black.opacity(0.5), in: Capsule())
            }
            .disabled(vm.candidates.isEmpty)
            .padding(.bottom, 20)
        }
    }
}

// MARK: - View model

@MainActor
@Observable
final class ScanOverlayViewModel {
    private(set) var candidates: [OverlayCandidate] = []
    private(set) var isLoading = false

    /// Footprint tiles (geometry) joined with the buildings grid cache
    /// (names, addresses, archetypes). Buildings with neither a name nor an
    /// address can't be labeled meaningfully and are dropped — they remain
    /// reachable through the map picker.
    func loadCandidates(locationService: LocationService) async {
        guard let loc = locationService.smoothedLocation ?? locationService.location else { return }
        isLoading = true
        defer { isLoading = false }

        let coord = loc.coordinate
        async let tilesFetch = ScanFootprintService.shared.buildings(around: coord)
        if GPSGridCacheService.shared.shouldRefresh(lat: coord.latitude, lng: coord.longitude) {
            await GPSGridCacheService.shared.initialize(lat: coord.latitude, lng: coord.longitude)
        }
        var tiles = await tilesFetch

        // Tiles not generated/reachable yet → degrade to centroid-only
        // candidates from the buildings grid cache (nearby_buildings RPC).
        // Labels still register; occlusion and footprint outlines are off
        // until the tile set exists.
        if tiles.isEmpty {
            tiles = GPSGridCacheService.shared.allBuildings.compactMap { b in
                guard let lat = b.latitude, let lng = b.longitude, !b.bin.isEmpty else { return nil }
                return FootprintBuilding(
                    bin: b.bin,
                    name: b.name,
                    heightM: nil,
                    centroid: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                    rings: []
                )
            }
            print("[AROverlay] tiles empty — centroid fallback with \(tiles.count) cached buildings")
        }

        candidates = tiles.compactMap { fp in
            let cached = GPSGridCacheService.shared.findByBIN(fp.bin)
            let realName: String? = {
                if let n = cached?.name, !n.isEmpty, n != "0" { return n }
                if let n = fp.name, !n.isEmpty, n != "0" { return n }
                return nil
            }()
            let address = cached?.address
            guard let display = realName ?? address, !display.isEmpty else { return nil }
            return OverlayCandidate(
                footprint: fp,
                displayName: display,
                hasRealName: realName != nil,
                aesthetic: cached?.primaryAesthetic,
                address: address
            )
        }
        print("[AROverlay] candidates=\(candidates.count) (tiles=\(tiles.count)) around \(coord.latitude),\(coord.longitude)")
    }
}

// MARK: - Container

private struct AROverlayContainer: UIViewRepresentable {
    let controller: ARBuildingOverlayController

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        controller.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

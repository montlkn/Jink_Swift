import SwiftUI
import ARKit
import CoreLocation
import Auth

/// The live AR scan surface: building name pills registered onto the real
/// buildings in camera view. Tap a pill → building detail. Identification is
/// fully on-device (footprint tiles + GPS + ARKit heading) — no backend on
/// the critical path.
struct ARScanOverlayView: View {
    /// Hide the close button when hosted as a tab (nothing to dismiss to);
    /// shown when presented modally (the walk/verify covers).
    var showDismissButton: Bool = true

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
    /// Community mode — OFF by default keeps the surface clean (pure labeling).
    /// ON turns a capture into a community "find" pinned to the map, exactly as
    /// the shutter flow's lightbulb did before the AR merge.
    @State private var communityMode = false
    @State private var communityPhoto: UIImage? = nil
    @State private var showCommunityPost = false
    @State private var showCoach = false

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
                    if communityMode { communityAffordance }
                    pickerAffordance
                }

                if showCoach {
                    SpotlightCoachOverlay(
                        surfaceKey: "scan",
                        steps: [
                            CoachStep(icon: "viewfinder", title: "Point and read",
                                      body: "Aim at a building. Jink labels what it sees in real time — no shutter needed. Tap a label to confirm and log it to your passport."),
                            CoachStep(icon: "hand.tap.fill", title: "Not sure? Tap to pick",
                                      body: "If the label's on the wrong building, use the picker to choose the right one from what's nearby."),
                            CoachStep(icon: "lightbulb", title: "Community finds",
                                      body: "Flip on community mode to pin a photo of something worth sharing to the map for everyone.")
                        ],
                        isPresented: $showCoach
                    )
                }
            }
            .onAppear {
                if showDismissButton == false, SpotlightCoachOverlay.shouldShow("scan") {
                    showCoach = true
                }
            }
            .sheet(isPresented: $showPicker) {
                LocalBuildingPickerView(
                    candidates: vm.candidates,
                    userLocation: (locationService.smoothedLocation ?? locationService.location)?.coordinate,
                    headingDegrees: controller.arHeadingDegrees ?? locationService.smoothedHeading,
                    occluderFootprints: vm.occluderFootprints,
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
            .sheet(isPresented: $showCommunityPost) {
                if let image = communityPhoto,
                   let loc = locationService.smoothedLocation ?? locationService.location {
                    CommunityPostSheet(
                        image: image,
                        latitude: loc.coordinate.latitude,
                        longitude: loc.coordinate.longitude
                    )
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                }
            }
        }
        .onAppear {
            locationService.startUpdating()
            controller.configure(locationService: locationService)
            controller.onSelect = { candidate in handleSelect(candidate) }
            controller.start()
            Task {
                await vm.loadCandidates(locationService: locationService)
                controller.setCandidates(vm.candidates, occluders: vm.occluderFootprints)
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
        // Guard against a fast double-tap: a second tap before navigation would
        // write a duplicate `scans` row (flipping the XP dedup's count>1 gate
        // and denying legitimate XP) and push the dossier twice.
        guard selected == nil else { return }
        // Instant tactile confirmation — the tap registers before the push.
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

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
            if showDismissButton {
                Button(action: { dismiss() }) {
                    Image(systemName: "xmark")
                        .font(.appCaption)
                        .foregroundStyle(.white)
                        .padding(10)
                        .background(.black.opacity(0.5), in: Circle())
                }
            }
            Spacer()
            Button(action: {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                    communityMode.toggle()
                }
            }) {
                Image(systemName: communityMode ? "lightbulb.fill" : "lightbulb")
                    .font(.appCaption)
                    .foregroundStyle(communityMode ? AppColors.accent : .white.opacity(0.6))
                    .padding(10)
                    .background(communityMode ? AppColors.accent.opacity(0.2) : .black.opacity(0.5), in: Circle())
                    .overlay(Circle().stroke(communityMode ? AppColors.accent.opacity(0.6) : .white.opacity(0.0), lineWidth: 1))
            }
            .accessibilityLabel(communityMode ? "Exit community mode" : "Community mode")
            .accessibilityHint("Toggle between labeling buildings and posting community finds")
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
        case .calibrating(let r): return "calibrating(\(r))"
        case .degraded(let r): return "degraded(\(r))"
        case .fallback(let r): return "fallback(\(r))"
        }
    }

    @ViewBuilder
    private var trustBanner: some View {
        switch controller.trust {
        case .confident:
            EmptyView()
        case .calibrating(let reason):
            // Labels are withheld while heading settles — tell the user what's
            // happening and how to speed it up, plus the map escape hatch.
            VStack(spacing: 10) {
                Text("// CALIBRATING — \(reason)")
                    .font(.appCaption)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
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

    /// Shown only in community mode. Captures the current frame and opens the
    /// post-compose sheet, pinning the find to the user's current location.
    private var communityAffordance: some View {
        Button(action: {
            communityPhoto = controller.snapshot()
            if communityPhoto != nil { showCommunityPost = true }
        }) {
            Label("POST A FIND TO THE MAP", systemImage: "lightbulb.fill")
                .font(.appSubheadlineSemi)
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .background(AppColors.accent, in: Capsule())
        }
        .padding(.bottom, 12)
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
    /// Every footprint tile near the user, before the labelable filter. Used
    /// as the occluder set so anonymous buildings still block what's behind.
    private(set) var occluderFootprints: [FootprintBuilding] = []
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

        // Keep the full tile set (with rings) for occlusion; candidates below
        // is the labelable subset only.
        occluderFootprints = tiles.filter { !$0.rings.isEmpty }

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

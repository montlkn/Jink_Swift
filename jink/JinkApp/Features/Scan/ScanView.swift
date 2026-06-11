import Auth
import Supabase
import SwiftUI
import AVFoundation
import UIKit
import CoreLocation
import MapKit
import ARKit

struct ScanView: View {
    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    @Environment(\.dismiss) private var dismiss
    @State private var vm: ScanViewModel
    @State private var capturedImage: UIImage? = nil
    @State private var profileLoaded = false
    @State private var useUltraWide = false
    @State private var communityMode = false
    /// Phase 0 spike: AR label registration field test (see AROverlay/ARLabelSpikeView).
    @State private var showARSpike = false
    @State private var showCommunityPost = false
    @State private var cameraPermission: AVAuthorizationStatus = .notDetermined
    @State private var vmConfigured = false
    /// AR-backed camera, used when ARWorldTrackingConfiguration is supported.
    /// Falls through to AVFoundation otherwise. The controller exposes a
    /// geo-tracking status the view-model reads at submit time so we can
    /// prefer the ARKit pose when `.localized`.
    @State private var arController = ARScanController()

    var showDismissButton: Bool = false
    /// When set, a successful scan match calls this closure instead of navigating to BuildingInfoView.
    /// Used by the walk verify flow to route the result back to WalkViewModel.
    var onVerified: ((ScanMatch) -> Void)? = nil

    init(showDismissButton: Bool = false, onVerified: ((ScanMatch) -> Void)? = nil) {
        self.showDismissButton = showDismissButton
        self.onVerified = onVerified
        // vm initialized in onAppear after environment is set
        _vm = State(initialValue: ScanViewModel(locationService: LocationService()))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if cameraPermission == .denied || cameraPermission == .restricted {
                    // Camera permission denied overlay
                    VStack(spacing: 16) {
                        Image(systemName: "camera.fill")
                            .font(.appNumericMD)
                            .foregroundStyle(.secondary)
                        Text("Camera access needed")
                            .font(.appHeadline)
                        Text("Jink needs the camera to scan buildings. Open Settings to allow it.")
                            .font(.appSubheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                        Button("Open settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppColors.accent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
                } else {
                // Camera preview — ARKit when available, AVFoundation
                // fallback otherwise. ARKit gives us a geo-anchored pose
                // for free; the AVFoundation path still works fine for
                // users on devices without ARWorldTracking (rare on
                // current iPhones) or with the AR session failing.
                if ARWorldTrackingConfiguration.isSupported {
                    ARCameraView(
                        controller: arController,
                        onCapture: handleCapture,
                        onTap: handleTap,
                        onTapMask: { pt, mask in vm.precomputedTapMask = mask },
                        onTapDepth: { depth in vm.tapDepthM = depth }
                    )
                    .ignoresSafeArea()
                } else {
                    // AVFoundation fallback — no segmentation overlay.
                    // Tap is handled inside CameraUIView via
                    // AVCaptureVideoPreviewLayer.captureDevicePointConverted,
                    // which gives us a true 0..1 image-space coordinate
                    // regardless of aspect-fill, FOV, or zoom lens.
                    CameraPreviewView(
                        onCapture: handleCapture,
                        useUltraWide: useUltraWide,
                        onTap: { pt in handleTap(pt) }
                    )
                    .ignoresSafeArea()
                }

                // Focus reticle — shown on both AR and AVFoundation paths
                if vm.tapPoint != nil {
                    GeometryReader { geo in
                        if let tap = vm.tapPoint {
                            FocusReticleView()
                                .position(x: tap.x * geo.size.width, y: tap.y * geo.size.height)
                                .opacity(vm.tapRingOpacity)
                                .allowsHitTesting(false)
                        }
                    }
                }

                cameraGuide

                // UI overlay
                VStack {
                    if showDismissButton {
                        HStack {
                            Button(action: { dismiss() }) {
                                Image(systemName: "xmark")
                                    .font(.appTitle3.bold())
                                    .foregroundStyle(.white)
                                    .padding(14)
                                    .background(.black.opacity(0.4), in: Circle())
                                    .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1))
                            }
                            .padding(.leading, 20)
                            .padding(.top, 10)
                            Spacer()
                        }
                    }

                    Spacer()

                    // GPS acquiring indicator
                    if locationService.location == nil {
                        Label("Finding you…", systemImage: "location.slash")
                            .font(.appCaption)
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(.ultraThinMaterial, in: Capsule())
                    }

                    // Lens toggle + scan button row
                    VStack(spacing: 12) {
                        // Community toggle + lens toggle side by side
                        HStack(spacing: 12) {
                            communityToggleButton
                            // 0.5x / 1x lens toggle
                            Button(action: { useUltraWide.toggle() }) {
                                Text(useUltraWide ? "0.5×" : "1×")
                                    .font(.appSubheadlineSemi)
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                                    .background(.black.opacity(0.5), in: Circle())
                            }
                            .accessibilityLabel(useUltraWide ? "Switch to standard lens" : "Switch to ultra-wide lens")

                            // Phase 0 spike entry — AR label registration test.
                            // Release the camera BEFORE presenting: only one
                            // live ARSession may exist or both freeze.
                            Button(action: {
                                arController.isSuspended = true
                                arController.stop()
                                showARSpike = true
                            }) {
                                Text("AR//")
                                    .font(.appCaption)
                                    .foregroundStyle(AppColors.accent)
                                    .frame(width: 44, height: 44)
                                    .background(.black.opacity(0.5), in: Circle())
                            }
                            .accessibilityLabel("Open AR label spike")
                        }

                        // Scan button — ArchetypeOrb if profile loaded, else fallback camera circle
                        Group {
                            if vm.isScanning {
                                ZStack {
                                    Circle()
                                        .fill(.white.opacity(0.15))
                                        .frame(width: 80, height: 80)
                                    ProgressView()
                                        .tint(.white)
                                        .scaleEffect(1.2)
                                }
                            } else if profileLoaded, let profile = appState.aestheticProfile {
                                ArchetypeOrb(
                                    aesthetic: profile,
                                    size: 80,
                                    tapAction: triggerScan
                                )
                                .opacity(profileLoaded ? 1 : 0)
                                .animation(.easeIn(duration: 0.3), value: profileLoaded)
                                .disabled(locationService.location == nil)
                                .accessibilityLabel("Scan building")
                                .accessibilityHint("Point camera at a building facade")
                            } else {
                                // Profile still loading — show transparent placeholder matching orb size
                                Circle()
                                    .fill(.clear)
                                    .frame(width: 80, height: 80)
                            }
                        }
                    }
                    .padding(.bottom, 24)
                }

                if vm.immersiveState != .idle {
                    ZStack {
                        ImmersiveScanOverlayView(state: vm.immersiveState, capturedImage: capturedImage)
                        
                        if vm.showRetryButton {
                            VStack {
                                Spacer()
                                Button("Cancel") {
                                    vm.isScanning = false
                                    vm.immersiveState = .idle
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(AppColors.accent)
                                .padding(.bottom, 60)
                            }
                        }
                    }
                }

                // Compass calibration: when accuracy is bad, iOS itself
                // shows the official figure-8 HUD via the
                // locationManagerShouldDisplayHeadingCalibration delegate
                // in LocationService. We also surface a lightweight
                // top-of-screen hint when either:
                //   - headingAccuracy > 15° (our tighter threshold than Apple's
                //     20° "reliable" line), so the user knows to recalibrate
                //     before scanning instead of getting a wrong-block result
                //   - ARKit override is active (compass and ARKit disagree by
                //     >30°). This is the *strongest* signal a compass is bad
                //     — it survives the headingAccuracy lie that caused the
                //     LIC courthouse scan to fail.
                if !vm.isScanning && vm.errorMessage == nil {
                    let compassBad = locationService.needsCompassCalibration
                    let overrideOn = locationService.compassDisagreesWithARKit
                    if compassBad || overrideOn {
                        VStack {
                            Text(overrideOn
                                ? "// COMPASS ADJUSTED — STEEL NEARBY"
                                : "// MOVE PHONE IN FIGURE-8 TO CALIBRATE")
                                .font(.appCaption)
                                .foregroundStyle(.white)
                                .padding(10)
                                .background(.black.opacity(0.7), in: Capsule())
                                .padding(.top, 60)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }
                }

                // Error toast
                if let err = vm.errorMessage, !vm.isScanning {
                    VStack {
                        Text(err)
                            .font(.appCaption)
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.red.opacity(0.85), in: Capsule())
                            .padding(.top, 60)
                        Spacer()
                    }
                }
                } // end else (camera permitted)
            }
            .navigationDestination(isPresented: $vm.showResult) {
                if let match = vm.scanResult?.topMatch {
                    if onVerified == nil {
                        BuildingInfoView(
                            bin: match.bin,
                            name: match.name ?? "Unknown Building",
                            address: match.address ?? "",
                            latitude: match.latitude,
                            longitude: match.longitude,
                            preloadedBuilding: BuildingCacheService.shared.cachedBuilding(for: match.bin),
                            fromScan: true,
                            scanMatch: match,
                            scanPhoto: vm.scanPhoto,
                            scanId: vm.scanResult?.scanId,
                            confirmedBin: match.bin,
                            detectedPOI: vm.detectedPOI,
                            allScanMatches: vm.scanResult?.matches ?? [],
                            scanPerception: vm.scanPerception
                        )
                    }
                }
            }
            .onChange(of: vm.showResult) { _, show in
                if show, let match = vm.scanResult?.topMatch, let handler = onVerified {
                    // Don't dismiss here — let the walk parent observe showInsights and dismiss
                    handler(match)
                }
            }
            .sheet(isPresented: $vm.showPicker) {
                if let result = vm.scanResult {
                    ScanMatchPickerView(
                        matches: vm.pickerMatches,
                        scanResult: result,
                        scanPhoto: vm.scanPhoto,
                        vm: vm
                    )
                }
            }
            .sheet(isPresented: $vm.showMapPicker) {
                if let result = vm.scanResult {
                    ScanMapPickerView(
                        matches: vm.pickerMatches,
                        scanResult: result,
                        userLocation: locationService.location?.coordinate,
                        vm: vm
                    )
                    .presentationDetents([.large])
                }
            }
            .navigationDestination(isPresented: $vm.notFound) {
                NotFoundView(
                    photo: vm.scanPhoto,
                    location: locationService.location,
                    buildingBin: vm.scanResult?.topMatch?.bin ?? ""
                )
            }
            .fullScreenCover(isPresented: $showARSpike, onDismiss: {
                arController.isSuspended = false
                arController.start()
            }) {
                ARScanOverlayView()
            }
            .sheet(isPresented: $showCommunityPost) {
                if let image = capturedImage {
                    CommunityPostSheet(
                        image: image,
                        latitude: locationService.location?.coordinate.latitude ?? 0,
                        longitude: locationService.location?.coordinate.longitude ?? 0
                    )
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                }
            }
            .onAppear {
                locationService.startUpdating()
                // Configure VM once with the real environment LocationService
                if !vmConfigured {
                    vm = ScanViewModel(locationService: locationService)
                    vmConfigured = true
                }
                // Wire ARKit's per-frame heading into LocationService so the
                // compass can be silently overridden when ARKit (visual-
                // inertial, immune to magnetic interference) and the compass
                // disagree by >30°. Apple's headingAccuracy measures
                // uncertainty, not bias — this is the only signal that
                // catches the 50°-off Queens scenario.
                arController.onTrustworthyHeading = { arHeading in
                    locationService.updateARKitHeading(arHeading)
                }
                cameraPermission = AVCaptureDevice.authorizationStatus(for: .video)
                if cameraPermission == .notDetermined {
                    AVCaptureDevice.requestAccess(for: .video) { granted in
                        DispatchQueue.main.async {
                            cameraPermission = granted ? .authorized : .denied
                        }
                    }
                }
                Task {
                    if let loc = locationService.location {
                        await GPSGridCacheService.shared.initialize(lat: loc.coordinate.latitude, lng: loc.coordinate.longitude)
                    }
                }
                loadAestheticProfile()
            }
            .onDisappear {
                locationService.startLowPowerUpdating()
                arController.stop()
            }
        }
    }
    
    private var cameraGuide: some View {
        ZStack {
            // Crosshair dot
            Circle()
                .fill(.white.opacity(0.6))
                .frame(width: 4, height: 4)

            // Caption
            VStack {
                Spacer()
                Text("POINT AT BUILDING FACADE")
                    .font(.appCaption.monospaced())
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.bottom, 160)
            }
        }
    }

    private func loadAestheticProfile() {
        guard appState.currentUser != nil else {
            appState.aestheticProfile = AestheticProfile.default
            profileLoaded = true
            return
        }
        Task {
            await appState.refreshAestheticProfile()
            if appState.aestheticProfile == nil {
                appState.aestheticProfile = AestheticProfile.default
            }
            profileLoaded = true
        }
    }

    private func triggerScan() {
        NotificationCenter.default.post(name: .capturePhoto, object: nil)
    }

    private func handleTap(_ normalizedPoint: CGPoint) {
        vm.tapPoint = normalizedPoint
        // On the AR path the segmentation overlay already flashes the picked
        // instance's contour, so the SwiftUI ring is a brief secondary cue
        // (~300ms total). On the AV fallback path it's the only feedback the
        // user gets, so 600ms there. We don't know which view we're in from
        // here, so split the difference at 400ms.
        withAnimation(.easeOut(duration: 0.1)) { vm.tapRingOpacity = 1.0 }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            withAnimation(.easeOut(duration: 0.25)) { vm.tapRingOpacity = 0 }
        }
    }

    private func handleCapture(_ image: UIImage) {
        capturedImage = image
        if communityMode {
            // Community mode: open post compose sheet instead of scanning
            showCommunityPost = true
            return
        }
        guard let userId = appState.currentUser?.id.uuidString else { return }
        // Snapshot the AR-corrected pose at shutter time. The view-model
        // prefers it over CoreLocation when present and falls back silently
        // when ARKit isn't .localized.
        let arGeo = arController.bestGeoLocation()
        // Prefer ARKit's visual-inertial heading whenever world tracking is
        // .normal — it's drift-free and immune to the magnetic interference
        // that wrecks compass in midtown. Falls back to compass in
        // ScanViewModel if nil.
        let arHeading = arController.trustworthyHeadingDegrees
        // Two-point world ray: ARKit camera origin + raycast hit, both
        // converted to lat/lng via session.getGeoLocation. Lets the backend
        // intersect the ray against building footprints with zero compass
        // dependency. Resolved at shutter so it uses the current frame.
        let pendingTap = vm.tapPoint
        Task {
            let tapRay: ARScanController.TapRay? = await {
                guard let pt = pendingTap else { return nil }
                return await arController.tapRay(at: pt)
            }()
            await vm.scan(
                image: image, userId: userId, appState: appState,
                isUltraWide: useUltraWide,
                arGeoLocation: arGeo, arHeading: arHeading,
                tapRay: tapRay
            )
        }
    }

    private var communityToggleButton: some View {
        Button(action: {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                communityMode.toggle()
            }
        }) {
            Image(systemName: communityMode ? "lightbulb.fill" : "lightbulb")
                .font(.appSubheadlineSemi)
                .foregroundStyle(communityMode ? AppColors.accent : .white)
                .frame(width: 44, height: 44)
                .background(communityMode ? AppColors.accent.opacity(0.2) : .black.opacity(0.5), in: Circle())
                .overlay(Circle().stroke(communityMode ? AppColors.accent.opacity(0.6) : .white.opacity(0.3), lineWidth: 1))
                .scaleEffect(communityMode ? 1.05 : 1.0)
        }
        .accessibilityLabel(communityMode ? "Exit community mode" : "Community mode")
        .accessibilityHint("Toggle between scanning buildings and posting community finds")
    }
}

// MARK: - Combined Place Searcher

struct PlaceResult: Hashable {
    let title: String
    let subtitle: String
    var bin: String? = nil  // non-nil for DB results, nil for MapKit results
}

@Observable
final class PlaceSearcher: NSObject, MKLocalSearchCompleterDelegate {
    var query = "" {
        didSet {
            let q = query.trimmingCharacters(in: .whitespaces)
            completer.queryFragment = q
            if q.isEmpty {
                dbResults = []
            } else {
                searchDB(q)
            }
        }
    }
    
    var results: [PlaceResult] {
        var merged = dbResults
        // Filter out MapKit results that roughly match DB results by title
        let mapKitConverted = mapKitResults.map { PlaceResult(title: $0.title, subtitle: $0.subtitle) }
        for mk in mapKitConverted {
            if !merged.contains(where: { $0.title.lowercased() == mk.title.lowercased() }) {
                merged.append(mk)
            }
        }
        return merged
    }

    private var completer = MKLocalSearchCompleter()
    private var mapKitResults: [MKLocalSearchCompletion] = []
    private var dbResults: [PlaceResult] = []
    private var searchTask: Task<Void, Never>? = nil

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = .pointOfInterest
    }
    
    func setRegion(latitude: Double, longitude: Double) {
        completer.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            latitudinalMeters: 500, longitudinalMeters: 500
        )
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        self.mapKitResults = completer.results
    }
    
    private func searchDB(_ q: String) {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000) // debounce
            if Task.isCancelled { return }
            let p = "%\(q)%"
            struct SimpleBuilding: Decodable {
                let bin: String?
                let building_name: String?
                let address: String?
            }
            if let rows: [SimpleBuilding] = try? await SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select("bin, building_name, address")
                .or("building_name.ilike.\(p),address.ilike.\(p)")
                .limit(10)
                .execute().value {

                let mapped = rows.compactMap { row -> PlaceResult? in
                    let name = row.building_name ?? row.address ?? ""
                    guard !name.isEmpty else { return nil }
                    let subtitle = row.building_name != nil ? (row.address ?? "Jink Database") : "Jink Database"
                    let cleanBin = row.bin.map { $0.replacingOccurrences(of: ".0", with: "") }
                    return PlaceResult(title: name, subtitle: subtitle, bin: cleanBin)
                }
                
                await MainActor.run {
                    if !Task.isCancelled {
                        self.dbResults = mapped
                    }
                }
            }
        }
    }
}

// MARK: - Community Post Compose Sheet
struct CommunityPostSheet: View {
    let image: UIImage
    let latitude: Double
    let longitude: Double
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var caption: String = ""
    @State private var placeName: String = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String? = nil
    @State private var imageExpanded = false
    
    @State private var placeSearcher = PlaceSearcher()
    @State private var showCompletions = false

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "COMMUNITY_POST",
                status: "SYNCED",
                context: .sheet
            )

            ScrollView {
                VStack(spacing: 20) {
                    // Preview image — tap to expand
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(height: 200)
                        .clipped()
                        .cornerRadius(12)
                        .padding(.horizontal)
                        .onTapGesture { imageExpanded = true }

                    // Place name field (Searchable)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Place name")
                            .font(.appHeadline)
                        TextField("Search nearby places...", text: $placeName)
                            .textFieldStyle(.roundedBorder)
                            .submitLabel(.next)
                            .onChange(of: placeName) { _, newValue in
                                placeSearcher.query = newValue
                                showCompletions = !newValue.isEmpty
                            }

                        if showCompletions && !placeSearcher.results.isEmpty {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(placeSearcher.results, id: \.self) { result in
                                        Button {
                                            placeName = result.title
                                            showCompletions = false
                                        } label: {
                                            VStack(alignment: .leading) {
                                                Text(result.title)
                                                    .foregroundStyle(.primary)
                                                if !result.subtitle.isEmpty {
                                                    Text(result.subtitle)
                                                        .font(.appCaption)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            .padding(.vertical, 8)
                                            .padding(.horizontal, 12)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        Divider()
                                    }
                                }
                            }
                            .frame(maxHeight: 150)
                            .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
                        }
                    }
                    .padding(.horizontal)

                    // Caption field
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What did you find?")
                            .font(.appHeadline)
                        TextField("An interesting detail, a memory, a hidden gem...", text: $caption)
                            .submitLabel(.send)
                            .onSubmit {
                                if !caption.trimmingCharacters(in: .whitespaces).isEmpty && !isSubmitting {
                                    submitPost()
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                    }
                    .padding(.horizontal)

                    // Location indicator
                    HStack(spacing: 6) {
                        Image(systemName: "location.fill")
                            .font(.appCaption)
                            .foregroundStyle(AppColors.accent)
                        Text(String(format: "%.4f, %.4f", latitude, longitude))
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal)

                    if let err = errorMessage {
                        Text(err)
                            .font(.appCaption)
                            .foregroundStyle(.red)
                            .padding(.horizontal)
                    }

                    Spacer()

                    Button(action: submitPost) {
                        HStack {
                            if isSubmitting { ProgressView().tint(.white) }
                            Text(isSubmitting ? "Posting..." : "Post to Community")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(caption.trimmingCharacters(in: .whitespaces).isEmpty ? Color.gray : AppColors.accent)
                        .foregroundStyle(.white)
                        .cornerRadius(12)
                    }
                    .disabled(caption.trimmingCharacters(in: .whitespaces).isEmpty || isSubmitting)
                    .padding(.horizontal)
                    .padding(.bottom, 20)
                }
            }
        }
        .background(Color(.systemBackground))
        .terminalHeaderScreenChrome()
        .fullScreenCover(isPresented: $imageExpanded) {
            FullScreenImageViewer(image: Image(uiImage: image), onDismiss: { imageExpanded = false })
        }
        .onAppear {
            placeSearcher.setRegion(latitude: latitude, longitude: longitude)
            Task {
                let loc = CLLocation(latitude: latitude, longitude: longitude)
                guard let placemark = try? await CLGeocoder().reverseGeocodeLocation(loc).first else { return }
                let street = [placemark.subThoroughfare, placemark.thoroughfare].compactMap { $0 }.joined(separator: " ")
                let resolved = placemark.name.flatMap { $0.isEmpty ? nil : $0 }
                    ?? (street.isEmpty ? nil : street)
                    ?? placemark.locality
                if let resolved, placeName.isEmpty {
                    placeName = resolved
                }
            }
        }
    }

    private func submitPost() {
        guard appState.currentUser?.id.uuidString != nil else {
            errorMessage = "Not signed in"
            return
        }
        let resized = image.resizedToFit(maxDimension: 1920)
        guard let imageData = resized.jpegData(compressionQuality: 0.75) else {
            errorMessage = "Image error"
            return
        }
        isSubmitting = true
        Task {
            do {
                try await CommunityPostService.shared.submitPost(
                    userId: appState.currentUser!.id.uuidString,
                    imageData: imageData,
                    caption: caption.trimmingCharacters(in: .whitespaces),
                    latitude: latitude,
                    longitude: longitude,
                    placeName: placeName.trimmingCharacters(in: .whitespaces)
                )
                PostHogService.shared.capture("community_post_submitted")
                dismiss()
            } catch {
                errorMessage = "Failed to post: \(error.localizedDescription)"
                isSubmitting = false
            }
        }
    }
}

// MARK: - Full Screen Image Viewer
struct FullScreenImageViewer: View {
    let image: Image
    let onDismiss: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            image
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(20)
            }
        }
    }
}

// MARK: - Capture Notification
extension Notification.Name {
    static let capturePhoto = Notification.Name("capturePhoto")
}

// MARK: - Camera Preview (UIViewRepresentable)
struct CameraPreviewView: UIViewRepresentable {
    var captureNotificationName: Notification.Name = .capturePhoto
    var onCapture: (UIImage) -> Void
    var useUltraWide: Bool = false
    /// Receives normalized (0..1) tap coordinates in capture-device space.
    /// Computed via AVCaptureVideoPreviewLayer so aspect-fill, ultrawide vs
    /// wide FOV, and orientation are all handled correctly.
    var onTap: ((CGPoint) -> Void)? = nil

    func makeUIView(context: Context) -> CameraUIView {
        let view = CameraUIView(captureNotificationName: captureNotificationName)
        view.onCapture = onCapture
        view.onTap = onTap
        return view
    }

    func updateUIView(_ uiView: CameraUIView, context: Context) {
        uiView.switchCamera(ultraWide: useUltraWide)
        uiView.onTap = onTap
    }
}

final class CameraUIView: UIView {
    var onCapture: ((UIImage) -> Void)?
    var onTap: ((CGPoint) -> Void)?

    private let session = AVCaptureSession()
    private var photoOutput = AVCapturePhotoOutput()
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private var captureObserver: Any?
    private let captureNotificationName: Notification.Name
    private var currentInput: AVCaptureDeviceInput?
    private let sessionQueue = DispatchQueue(label: "scan.camera.session")

    init(frame: CGRect = .zero, captureNotificationName: Notification.Name) {
        self.captureNotificationName = captureNotificationName
        super.init(frame: frame)
        setupCamera(ultraWide: false)
        captureObserver = NotificationCenter.default.addObserver(
            forName: captureNotificationName, object: nil, queue: .main
        ) { [weak self] _ in
            self?.capturePhoto()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let obs = captureObserver { NotificationCenter.default.removeObserver(obs) }
        session.stopRunning()
    }

    func switchCamera(ultraWide: Bool) {
        // Compare against the LIVE device, not a mirror flag — SwiftUI's
        // updateUIView fires often and a stale-flag guard can race with an
        // in-flight swap. Serialize on sessionQueue so concurrent toggles
        // settle in order.
        let desired: AVCaptureDevice.DeviceType = ultraWide ? .builtInUltraWideCamera : .builtInWideAngleCamera
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.currentInput?.device.deviceType == desired { return }
            guard let device = AVCaptureDevice.default(desired, for: .video, position: .back),
                  let newInput = try? AVCaptureDeviceInput(device: device) else { return }
            self.session.beginConfiguration()
            if let old = self.currentInput { self.session.removeInput(old) }
            if self.session.canAddInput(newInput) {
                self.session.addInput(newInput)
                self.currentInput = newInput
            }
            self.session.commitConfiguration()
        }
    }

    private func setupCamera(ultraWide: Bool) {
        session.sessionPreset = .photo
        let deviceType: AVCaptureDevice.DeviceType = ultraWide ? .builtInUltraWideCamera : .builtInWideAngleCamera
        guard
            let device = AVCaptureDevice.default(deviceType, for: .video, position: .back),
            let input = try? AVCaptureDeviceInput(device: device),
            session.canAddInput(input)
        else { return }

        session.addInput(input)
        currentInput = input

        // Configure continuous auto-focus and auto-exposure
        if input.device.isFocusModeSupported(.continuousAutoFocus) {
            let device = input.device
            try? device.lockForConfiguration()
            device.focusMode = .continuousAutoFocus
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
        }

        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }

        // Enable video stabilization on the connection
        if let connection = photoOutput.connection(with: .video),
           connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = .auto
        }

        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(previewLayer)

        // Tap-to-focus gesture
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleFocusTap(_:)))
        addGestureRecognizer(tap)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    @objc private func handleFocusTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        let cameraPoint = previewLayer.captureDevicePointConverted(fromLayerPoint: point)
        guard let device = currentInput?.device else { return }
        try? device.lockForConfiguration()
        if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus) {
            device.focusPointOfInterest = cameraPoint
            device.focusMode = .autoFocus
        }
        if device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.autoExpose) {
            device.exposurePointOfInterest = cameraPoint
            device.exposureMode = .autoExpose
        }
        device.unlockForConfiguration()
        showFocusIndicator(at: point)
        // Forward the same point in normalized capture-device coords (0..1)
        // — same conversion AVFoundation uses, so it survives aspect-fill,
        // FOV changes between wide/ultrawide, and orientation.
        onTap?(cameraPoint)
    }

    private func showFocusIndicator(at point: CGPoint) {
        let size: CGFloat = 70
        let focusView = UIView(frame: CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size))
        focusView.layer.borderColor = UIColor.yellow.cgColor
        focusView.layer.borderWidth = 1.5
        focusView.backgroundColor = .clear
        addSubview(focusView)
        UIView.animate(withDuration: 0.1, animations: {
            focusView.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
        }, completion: { _ in
            UIView.animate(withDuration: 0.6, delay: 0.5, options: [], animations: {
                focusView.alpha = 0
            }, completion: { _ in focusView.removeFromSuperview() })
        })
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer?.frame = bounds
    }

    private func capturePhoto() {
        let settings = AVCapturePhotoSettings()
        photoOutput.capturePhoto(with: settings, delegate: self)
    }
}

extension CameraUIView: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onCapture?(image)
        }
    }
}

private extension UIImage {
    func resizedToFit(maxDimension: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxDimension else { return self }
        let scale = maxDimension / longest
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}

// MARK: - Focus Reticle

private struct FocusReticleView: View {
    @State private var scale: CGFloat = 1.2
    private let size: CGFloat = 64
    private let tickLen: CGFloat = 12

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3)
                .stroke(Color.white.opacity(0.6), lineWidth: 1)
                .frame(width: size, height: size)
            // Four corner L-ticks
            cornerTick(xSign: -1, ySign: -1)
            cornerTick(xSign:  1, ySign: -1)
            cornerTick(xSign:  1, ySign:  1)
            cornerTick(xSign: -1, ySign:  1)
        }
        .scaleEffect(scale)
        .onAppear {
            withAnimation(.easeOut(duration: 0.15)) { scale = 1.0 }
        }
    }

    private func cornerTick(xSign: CGFloat, ySign: CGFloat) -> some View {
        let half = size / 2
        return Path { p in
            p.move(to: CGPoint(x: xSign * half, y: ySign * (half - tickLen)))
            p.addLine(to: CGPoint(x: xSign * half, y: ySign * half))
            p.addLine(to: CGPoint(x: xSign * (half - tickLen), y: ySign * half))
        }
        .stroke(Color.white, lineWidth: 2)
        .frame(width: size, height: size)
    }
}

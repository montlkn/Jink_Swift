import AVFoundation
import SwiftUI
import Supabase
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
    /// Walk-verify hook: when set, CONFIRM hands the identification to the
    /// caller as a ScanMatch instead of pushing the dossier. The scan row is
    /// still written first so the XP pipeline's dedup sees it.
    var onVerified: ((ScanMatch) -> Void)? = nil
    /// Verify surfaces (walk/featured/map-origin) suppress the contribute
    /// affordance — the user is here to confirm an identification, not to
    /// post a community find. Plain scan-tab / ad-hoc walk-scan usage keeps it.
    var allowContribute: Bool = true

    @Environment(LocationService.self) private var locationService
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var vm = ScanOverlayViewModel()
    @State private var controller = ARBuildingOverlayController()
    @State private var selected: OverlayCandidate? = nil
    /// Tapped-but-not-confirmed candidate — drives the confirm card. The scan
    /// row is only written on CONFIRM; dismissing costs nothing.
    @State private var pendingCandidate: OverlayCandidate? = nil
    @State private var pendingMethod = "ar_label"
    @State private var showDebugHUD = false
    @State private var capturedPhoto: UIImage? = nil
    @State private var currentScanId: String? = nil
    @State private var showPicker = false
    /// Photo for the post composer, carried by the sheet itself so it can't
    /// open blank (same fix as the map's "+").
    @State private var communityDraft: SpotDraft? = nil
    @State private var communityPhotoBin: String? = nil
    @State private var communityPhotoAddress: String? = nil
    /// Cone membership, held steady. Recomputing the cone on every heading
    /// tick made cards appear, vanish and reorder with each hand tremor.
    @State private var coneBins: [String] = []
    /// 1× is AR. 0.5 and zoom run the plain camera (see `ScanLens`).
    @State private var lens: ScanLens = .ar
    @State private var lensCamera = LensCamera()
    @State private var pinchBase: Double? = nil
    /// bin -> headline from the `building_hooks` job, for the card text.
    @State private var coneHooks: [String: String] = [:]
    /// Scan-funnel instrumentation. The core loop had no success event at all —
    /// it was measured only on its failure paths — so `scan_confirmed` here is
    /// the denominator for every retention number that matters.
    @State private var scanStartedAt: Date? = nil
    @State private var didConfirmScan = false
    /// Label stability for this scan session. The beta's worst scan bug is
    /// labels that show and then vanish; these say how often, and when.
    @State private var labelStats = LabelStats()

    struct LabelStats {
        var firstLabelMs: Int? = nil
        var peakVisible = 0
        /// Times the visible label count fell from >0 to 0.
        var drops = 0
        /// Times trust flipped between showing and hiding labels.
        var trustFlips = 0
        var lastShowsLabels: Bool? = nil

        var properties: [String: Any] {
            var p: [String: Any] = [
                "labels_peak": peakVisible,
                "labels_drops": drops,
                "trust_flips": trustFlips,
            ]
            if let firstLabelMs { p["first_label_ms"] = firstLabelMs }
            return p
        }
    }
    /// Emphasize the map escape hatch once labels have stayed suppressed for
    /// a few seconds — not the instant `showsLabels` goes false, which would
    /// also fire on every normal cold-start calibration. Latches on and never
    /// clears: once shown, the picker stays a visibly valid path even if
    /// labels recover, instead of flashing on/off as trust flaps near bad
    /// compass sources.
    @State private var pickerEmphasized = false
    /// Frame grabbed the moment PICK FROM MAP is tapped, while the phone is
    /// still aimed at the building. Attached to the scan if a building is
    /// picked, so map-picked scans get a photo too.
    @State private var pickerPhoto: UIImage? = nil

    /// Below this, leaving the scan tab is a bounce, not an attempt. Set
    /// just above the AR engine's own warm-up: the world-tracking bridge
    /// paints its first pins in roughly a second, so nothing before that
    /// point can tell you anything about whether scanning works.
    private static let minimumScanAttemptMs = 1_500

    var body: some View {
        NavigationStack {
            ZStack {
                if lens.usesAR {
                    AROverlayContainer(controller: controller)
                        .ignoresSafeArea()
                } else {
                    LensCameraPreview(session: lensCamera.session)
                        .ignoresSafeArea()
                        .gesture(zoomPinch)
                }

                VStack {
                    topBar
                    if !coneBins.isEmpty, !lens.isPostMode {
                        Text("SCAN  ·  \(coneBins.count) IN VIEW")
                            .font(.appMonospacedCaption(size: 13, weight: .medium))
                            .tracking(1)
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 24)
                    }
                    if showDebugHUD { debugHUD }
                    Spacer()
                    if let pending = pendingCandidate {
                        ARSelectionCard(
                            candidate: pending,
                            distanceM: distanceTo(pending),
                            onConfirm: { confirmSelection(pending) },
                            onDismiss: { clearPendingSelection() }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.bottom, 16)
                    } else {
                        // Spec: up to 5 buildings in front of you as cards.
                        // Works from GPS + heading alone, so it stays useful
                        // when the AR pins drop out.
                        if lens.isPostMode {
                            postShutter
                        } else if !coneCandidates.isEmpty {
                            candidateCards
                        } else if lens.usesAR {
                            referenceStrip
                        }
                        if lens.usesAR { trustBanner }
                    }
                }
                // Reserves the fixed action bar's own space so the confirm
                // card / trust banner never draw underneath it.
                .padding(.bottom, Self.fixedActionBarHeight)
                .animation(.spring(response: 0.35, dampingFraction: 0.85), value: pendingCandidate)
                .animation(.easeInOut(duration: 0.25), value: controller.focusedCandidate?.bin)

                // Fixed action bar: "Contribute" and "Pick from Map" always
                // render here, in this exact position, regardless of AR
                // state (building detected or not, confirm card shown or
                // not, trust level). They used to live inside the VStack
                // above and get added/removed/reordered per state, which
                // moved them on screen; now they're a separate layer pinned
                // to the bottom and only ever dim/disable in place.
                VStack {
                    Spacer()
                    fixedActionBar
                }

                // Re-pick the cone twice a second, not on every heading tick.
                Color.clear
                    .frame(width: 0, height: 0)
                    .task {
                        while !Task.isCancelled {
                            let next = computeCone()
                            if next != coneBins { coneBins = next }
                            await loadConeHooks(next)
                            try? await Task.sleep(for: .milliseconds(500))
                        }
                    }

                Color.clear
                    .frame(width: 0, height: 0)
                    .task(id: controller.trust.showsLabels) {
                        guard !controller.trust.showsLabels else { return }
                        // VPS needs a few seconds to lock on; that wait is
                        // expected, not a reason to push the picker.
                        let locating = controller.geoModeEnabled && !controller.everLocalized
                        try? await Task.sleep(for: .seconds(locating ? 12 : 3))
                        guard !Task.isCancelled else { return }
                        pickerEmphasized = true
                    }

                if controller.idlePaused {
                    Color.black.opacity(0.75)
                        .ignoresSafeArea()
                        .overlay {
                            VStack(spacing: 8) {
                                Text("SCAN PAUSED")
                                    .font(.appHeadline)
                                Text("Paused to save battery. Tap to resume.")
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.white)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { controller.resumeFromIdle() }
                        .transition(.opacity)
                }

            }
            .onAppear {
            }
            .sheet(isPresented: $showPicker) {
                LocalBuildingPickerView(
                    candidates: vm.pickerCandidates,
                    userLocation: bestLocation?.coordinate,
                    headingDegrees: controller.arHeadingDegrees ?? locationService.smoothedHeading,
                    occluderFootprints: vm.occluderFootprints,
                    headingTrusted: controller.trust.isConfident,
                    onPick: { candidate in
                        showPicker = false
                        // Same confirm gate as an AR-label tap.
                        handleTap(candidate, method: "map_picker")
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
                    confirmedBin: candidate.bin,
                    // Pushed from inside a fullScreenCover with the nav bar
                    // hidden — no back button, so this one keeps its X.
                    showsCloseButton: true
                )
            }
            .sheet(item: $communityDraft) { draft in
                if let coord = locationService.smoothedLocation ?? locationService.location {
                    CommunityPostSheet(
                        image: draft.image,
                        latitude: coord.coordinate.latitude,
                        longitude: coord.coordinate.longitude,
                        buildingBin: communityPhotoBin,
                        buildingAddress: communityPhotoAddress
                    )
                    .environment(appState)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                } else {
                    WaitingForFixView(onCancel: { communityDraft = nil })
                        .presentationDetents([.large])
                }
            }
        }
        .onChange(of: controller.visibleLabelCount) { old, new in
            if new > 0, labelStats.firstLabelMs == nil { labelStats.firstLabelMs = elapsedScanMs }
            labelStats.peakVisible = max(labelStats.peakVisible, new)
            if old > 0, new == 0 { labelStats.drops += 1 }
        }
        .onChange(of: controller.trust.showsLabels) { _, shows in
            if let last = labelStats.lastShowsLabels, last != shows { labelStats.trustFlips += 1 }
            labelStats.lastShowsLabels = shows
        }
        .onAppear {
            scanStartedAt = Date()
            didConfirmScan = false
            labelStats = LabelStats()
            pickerEmphasized = false
            pickerPhoto = nil
            locationService.startUpdating()
            controller.configure(locationService: locationService)
            controller.onSelect = { candidate in handleTap(candidate) }
            lensCamera.configure()
            lens = .ar
            controller.start()
        }
        // Load candidates when the first GPS fix arrives (key goes nil→cell) and
        // reload when the user moves ~40m (cell→cell). The old one-shot Task in
        // onAppear silently loaded nothing if GPS was cold — the "no pin until I
        // reopen the app" case — and never refreshed for a walking user.
        .task(id: locationCellKey) {
            // A cold GPS / empty-tile first load used to stick at zero candidates
            // with no retry (the "no pins until I reopen the tab" case). Retry
            // within the cell until something loads or the task is cancelled.
            for _ in 0..<5 {
                await vm.loadCandidates(locationService: locationService)
                controller.setCandidates(vm.candidates, occluders: vm.occluderFootprints, pinCandidates: vm.pickerCandidates)
                if !vm.pickerCandidates.isEmpty || Task.isCancelled { break }
                try? await Task.sleep(for: .seconds(1.2))
                if Task.isCancelled { break }
            }
            if let user = (locationService.smoothedLocation ?? locationService.location)?.coordinate,
               await vm.enrichNames(around: user), !Task.isCancelled {
                controller.setCandidates(vm.candidates, occluders: vm.occluderFootprints, pinCandidates: vm.pickerCandidates)
            }
            // Warm the nearest building images so the tap-to-identify card is
            // instant instead of cold-fetching on tap.
            prefetchCandidateImages()
        }
        .onDisappear {
            // Left without confirming. `stage` says where the funnel died: the
            // difference between "we never found anything to label" and "we
            // labelled it and they still walked away" is the whole diagnosis.
            if !didConfirmScan {
                let stage: String
                // A departure inside `minimumScanAttemptMs` is not an abandoned
                // scan. AR needs seconds to localize, so every sub-second exit
                // reports `trust: fallback` and `labels_suppressed` — the
                // engine's STARTING state, not a failure. Recording those as
                // funnel deaths made the scan path read as ~100% failure when
                // what actually happened was someone brushing past the tab.
                // The event is still emitted, under its own stage, so the
                // bounce rate stays measurable without polluting the diagnosis.
                if elapsedScanMs < Self.minimumScanAttemptMs {
                    stage = "tab_bounce"
                } else if pendingCandidate != nil {
                    stage = "card_shown_not_confirmed"
                } else if vm.candidates.isEmpty {
                    stage = vm.isLoading ? "loading_candidates" : "no_candidates"
                } else if labelStats.peakVisible > 0, controller.visibleLabelCount == 0 {
                    // Labels showed, then vanished: the pins-disappear bug.
                    stage = "labels_lost"
                } else if !controller.trust.showsLabels {
                    stage = "labels_suppressed"
                } else {
                    stage = "labels_shown_no_tap"
                }
                PostHogService.shared.scanAbandoned(
                    stage: stage,
                    numCandidates: vm.candidates.count,
                    trust: trustSlug,
                    durationMs: elapsedScanMs,
                    extra: controller.geoMetrics.merging(labelStats.properties) { a, _ in a }
                )
            }
            controller.stop()
            lensCamera.stop()
            // Scan runs full-power GPS + heading + accelerometer. Step back to
            // coarse browse power on the way out so we don't leave the most
            // drain-heavy location mode running on the map. An active walk owns
            // its own power tier, so leave that alone.
            if UserDefaults.standard.string(forKey: "active_walk_id") == nil {
                locationService.startLowPowerUpdating()
            }
        }
    }

    /// Prime the quality-first image chain for the nearest handful of buildings
    /// so the tap-to-identify card renders from a warm cache instead of a cold
    /// on-tap network fetch. The bin/name/coords are all known at load time.
    private func prefetchCandidateImages() {
        guard let user = (locationService.smoothedLocation ?? locationService.location)?.coordinate else { return }
        let nearest = vm.candidates
            .sorted { $0.footprint.centroid.distance(to: user) < $1.footprint.centroid.distance(to: user) }
            .prefix(6)
        for c in nearest {
            BuildingImageProvider.shared.prime(
                bin: c.bin,
                name: c.hasRealName ? c.displayName : nil,
                address: c.address,
                borough: nil,
                lat: c.footprint.centroid.latitude,
                lng: c.footprint.centroid.longitude
            )
        }
    }

    /// A coarse ~40m location cell, nil until the first GPS fix. Drives
    /// `.task(id:)` so candidates load on first fix and reload as the user walks
    /// a block, without re-running on every metre of GPS jitter.
    private var locationCellKey: String? {
        guard let c = (locationService.smoothedLocation ?? locationService.location)?.coordinate else { return nil }
        let dLat = 0.00036                                   // ~40m
        let dLng = 0.00036 / max(cos(c.latitude * .pi / 180), 0.01)
        let latCell = Int((c.latitude / dLat).rounded(.down))
        let lngCell = Int((c.longitude / dLng).rounded(.down))
        return "\(latCell)_\(lngCell)"
    }

    /// Milliseconds since the scan surface appeared. Time-to-identify is the
    /// number that tells us whether the AR path is actually faster than the
    /// picker, which is the premise the whole on-device rebuild rests on.
    private var elapsedScanMs: Int {
        guard let scanStartedAt else { return 0 }
        return Int(Date().timeIntervalSince(scanStartedAt) * 1000)
    }

    /// The AR registration state, flattened for analytics. There is no numeric
    /// match score in this pipeline — identification is geometric — so trust is
    /// the honest confidence signal.
    ///
    /// Distinct from the debug HUD's `trustLabel`, which interpolates the
    /// associated reason (`degraded(headingChurn)`). That is useful on screen
    /// and useless as an analytics dimension: it would shatter one bucket into
    /// dozens. This stays coarse and stable.
    private var trustSlug: String {
        switch controller.trust {
        case .confident: return "confident"
        case .calibrating: return "calibrating"
        case .degraded: return "degraded"
        case .fallback: return "fallback"
        }
    }

    /// Coarse numeric form of `trust` for `scans.top_confidence`. Ordinal, not
    /// a probability — labelled as such so nobody later reads it as one.
    private var trustConfidence: Double {
        switch controller.trust {
        case .confident: return 1.0
        case .degraded: return 0.5
        case .calibrating: return 0.25
        case .fallback: return 0.0
        }
    }

    /// Candidates ordered nearest-first. This is the app's implicit prediction
    /// — "you are probably looking at the closest labelable building" — and
    /// ordering by it turns the user's pick into a ranking label.
    private func distanceRankedCandidates() -> [OverlayCandidate] {
        vm.candidates
            .map { ($0, distanceTo($0) ?? .greatestFiniteMagnitude) }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    /// Buildings in a ±25° cone ahead within 150 m, nearest first, max 5.
    /// A card already showing stays until it leaves ±35° or 170 m, so the
    /// carousel only changes when you really turn.
    private func computeCone() -> [String] {
        guard let here = bestLocation?.coordinate else { return [] }
        let heading = (lens.usesAR ? controller.arHeadingDegrees : nil) ?? locationService.smoothedHeading
        let held = Set(coneBins)
        let picked = vm.candidates
            .compactMap { c -> (String, Double)? in
                let d = here.distance(to: c.footprint.centroid)
                let isHeld = held.contains(c.bin)
                guard d <= (isHeld ? 170 : 150) else { return nil }
                var delta = abs(here.bearing(to: c.footprint.centroid) - heading)
                if delta > 180 { delta = 360 - delta }
                guard delta <= (isHeld ? 35 : 25) else { return nil }
                return (c.bin, d)
            }
            .sorted { $0.1 < $1.1 }
            .prefix(5)
            .map(\.0)
        // Keep held cards in their old slots; newcomers go after them.
        let kept = coneBins.filter { picked.contains($0) }
        return kept + picked.filter { !kept.contains($0) }
    }

    private var coneCandidates: [OverlayCandidate] {
        let byBin = Dictionary(vm.candidates.map { ($0.bin, $0) }, uniquingKeysWith: { a, _ in a })
        return coneBins.compactMap { byBin[$0] }
    }

    private func loadConeHooks(_ bins: [String]) async {
        let missing = bins.filter { coneHooks[$0] == nil }
        guard !missing.isEmpty else { return }
        struct HookRow: Decodable { let bin: String; let hook: String }
        guard let rows: [HookRow] = try? await SupabaseService.shared.client
            .from("building_hooks")
            .select("bin, hook")
            .in("bin", values: missing)
            .execute()
            .value else { return }
        for r in rows where !r.hook.isEmpty { coneHooks[r.bin.replacingOccurrences(of: ".0", with: "")] = r.hook }
    }

    /// Figma "Scan candidate card": photo, name, distance, the headline story.
    private var candidateCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(coneCandidates) { candidate in
                    Button { handleTap(candidate, method: "card") } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            LookAroundThumb(
                                bin: candidate.bin,
                                name: candidate.hasRealName ? candidate.displayName : nil,
                                address: candidate.address,
                                borough: nil,
                                lat: candidate.footprint.centroid.latitude,
                                lng: candidate.footprint.centroid.longitude
                            )
                            .frame(width: 196, height: 110)
                            .background(AppColors.paper.inset)
                            .clipShape(RoundedRectangle(cornerRadius: 12))

                            Text(candidate.displayName)
                                .font(.syne(size: 18))
                                .foregroundStyle(AppColors.ink.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .padding(.top, 12)
                            Text(cardMeta(candidate))
                                .font(.appMonospacedCaption(size: 12, weight: .regular))
                                .foregroundStyle(AppColors.ink.tertiary)
                                .lineLimit(1)
                                .padding(.top, 6)
                            if let hook = coneHooks[candidate.bin] ?? candidate.subtitleLine {
                                Text(hook)
                                    .font(.workSans(size: 13))
                                    .foregroundStyle(AppColors.ink.secondary)
                                    .lineLimit(3)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.top, 8)
                            }
                        }
                        .frame(width: 196, alignment: .leading)
                        .padding(12)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 6)
        }
        .padding(.bottom, 8)
        .animation(.easeInOut(duration: 0.3), value: coneBins)
        .transition(.opacity)
    }

    /// "40 m ahead", with the style first when we know it. Distance to the
    /// nearest 5 m so it doesn't tick with GPS noise.
    private func cardMeta(_ c: OverlayCandidate) -> String {
        var parts: [String] = []
        if let a = c.aesthetic, !a.isEmpty { parts.append(a.styleDisplayLabel()) }
        if let d = distanceTo(c) { parts.append("\(Int((d / 5).rounded() * 5)) m ahead") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Lenses

    /// AR runs at 1× only. Every switch stops one camera before the other
    /// starts; the phone can't feed both.
    private func setLens(_ new: ScanLens) {
        guard new != lens else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        let wasAR = lens.usesAR
        pendingCandidate = nil
        lens = new
        switch new {
        case .ar:
            lensCamera.stop()
            controller.start()
        case .ultraWide:
            if wasAR { controller.stop() }
            lensCamera.start(displayZoom: 0.5)
        case .zoom(let z):
            if wasAR { controller.stop() }
            lensCamera.start(displayZoom: z)
        }
    }

    /// Pinch to zoom in post mode. Pinching back under ~1× returns to AR.
    private var zoomPinch: some Gesture {
        MagnificationGesture()
            .onChanged { scale in
                guard case .zoom(let z) = lens else { return }
                let base = pinchBase ?? z
                if pinchBase == nil { pinchBase = z }
                let next = min(max(base * scale, 1), lensCamera.maxDisplayZoom)
                lens = .zoom(next)
                lensCamera.setZoom(next)
            }
            .onEnded { _ in
                pinchBase = nil
                if case .zoom(let z) = lens, z < 1.1 { setLens(.ar) }
            }
    }

    /// Post mode: one shutter, straight into the post composer.
    private var postShutter: some View {
        VStack(spacing: 8) {
            Text("ZOOMED IN: POST MODE")
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .tracking(1)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.5), radius: 3)
            Button(action: takeLensPost) {
                Circle()
                    .stroke(.white, lineWidth: 4)
                    .frame(width: 72, height: 72)
                    .overlay(Circle().fill(.white).padding(8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Take a photo to post")
            .opacity(allowContribute ? 1 : 0.35)
            .disabled(!allowContribute)
        }
        .padding(.bottom, 12)
        .transition(.opacity)
    }

    private func takeLensPost() {
        guard appState.requireAccount(toDo: "post what you find") else { return }
        // Zoomed in, the nearest building is a guess; let the composer ask.
        let nearest = lens.isPostMode ? nil : distanceRankedCandidates().first
        communityPhotoBin = nearest?.bin
        communityPhotoAddress = nearest?.address
        Task {
            if let photo = await lensCamera.capturePhoto() { communityDraft = SpotDraft(image: photo) }
        }
    }

    /// Distance from the user to the candidate's centroid — display only.
    private func distanceTo(_ candidate: OverlayCandidate) -> Double? {
        guard let loc = bestLocation else { return nil }
        return loc.coordinate.distance(to: candidate.footprint.centroid)
    }

    /// VPS position when it has locked on (a few metres), else GPS.
    private var bestLocation: CLLocation? {
        controller.vpsLocation ?? locationService.smoothedLocation ?? locationService.location
    }

    /// Tap on a label opens the confirm card. The camera frame is deep-copied
    /// the instant the tap lands (so the photo matches what was framed) and
    /// converted off-main while the user reads the card.
    private func handleTap(_ candidate: OverlayCandidate, method: String = "ar_label") {
        // Guard against a fast double-tap: a second confirm before navigation
        // would write a duplicate `scans` row (flipping the XP dedup's count>1
        // gate and denying legitimate XP) and push the dossier twice.
        guard selected == nil else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        capturedPhoto = nil
        // A label tap has a meaningful frame: the camera is framing the
        // building. A map-picker pick happens while the phone is tilted down
        // at the sheet, so a frame taken then shows the floor. Use the one
        // grabbed when PICK FROM MAP was tapped instead.
        if method == "map_picker" {
            capturedPhoto = pickerPhoto
        } else if !lens.usesAR {
            let tappedBin = candidate.bin
            Task {
                let image = await lensCamera.capturePhoto()
                if pendingCandidate?.bin == tappedBin || selected?.bin == tappedBin {
                    capturedPhoto = image
                }
            }
        } else if method == "ar_label", let buffer = controller.captureFrame() {
            let tappedBin = candidate.bin
            Task {
                let image = await controller.renderPhoto(from: buffer)
                // Ignore late conversions for a selection the user abandoned.
                if pendingCandidate?.bin == tappedBin || selected?.bin == tappedBin {
                    capturedPhoto = image
                }
            }
        }
        if lens.usesAR { controller.highlight(bin: candidate.bin) }
        pendingMethod = method
        pendingCandidate = candidate
    }

    private func clearPendingSelection() {
        pendingCandidate = nil
        capturedPhoto = nil
    }

    /// CONFIRM on the card = the identification. Writes the scan row (passport
    /// / XP read it) and pushes the dossier.
    private func confirmSelection(_ candidate: OverlayCandidate) {
        guard selected == nil else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        let scanId = UUID().uuidString
        currentScanId = scanId
        let method = pendingMethod
        pendingCandidate = nil

        let loc = bestLocation
        let userId = appState.currentUser?.id.uuidString
        let bearing = controller.bestHeading ?? locationService.smoothedHeading
        let candidateCount = vm.candidates.count
        let lat = loc?.coordinate.latitude ?? candidate.footprint.centroid.latitude
        let lng = loc?.coordinate.longitude ?? candidate.footprint.centroid.longitude
        let accuracy = loc?.horizontalAccuracy
        let pitch = locationService.devicePitch

        // Fired here, at the moment of identification, rather than inside
        // ScanRecordService: guests scan before they have an account, and their
        // rows are replayed through recordConfirmedScan on sign-up. Firing on
        // the write would miss every guest scan and then double-count it later.
        // The anonymous distinct_id is aliased to the account by
        // PostHogService.identify, so the pre-signup funnel stays attached.
        didConfirmScan = true
        // Nearest-first is the app's implicit prediction. Where the user landed
        // in that order is a ranking label we get for free on every scan.
        let ranked = distanceRankedCandidates()
        let chosenRank = ranked.firstIndex(where: { $0.bin == candidate.bin })
        let topMatchBin = ranked.first?.bin
        PostHogService.shared.scanConfirmed(
            bin: candidate.bin,
            method: method,
            numCandidates: candidateCount,
            durationMs: scanStartedAt.map { Int(Date().timeIntervalSince($0) * 1000) },
            hasPhoto: capturedPhoto != nil,
            trust: trustSlug,
            chosenRank: chosenRank,
            extra: controller.geoMetrics.merging(labelStats.properties) { a, _ in a }
        )

        if let userId {
            // Handle retained so BuildingInfoView can await the row before running
            // the XP pipeline (replaces the old blind 3s sleep).
            ScanRecordService.shared.lastConfirmedWrite = Task {
                let result = await ScanRecordService.shared.recordConfirmedScan(
                    scanId: scanId,
                    userId: userId,
                    bin: candidate.bin,
                    gpsLat: lat,
                    gpsLng: lng,
                    gpsAccuracy: accuracy,
                    compassBearing: bearing,
                    phonePitch: pitch,
                    verificationMethod: method,
                    numCandidates: candidateCount,
                    topMatchBin: topMatchBin,
                    topConfidence: trustConfidence
                )
                return result != nil
            }
        } else {
            // No account yet. Held on-device and replayed on sign-up rather
            // than written through — an unauthenticated insert into `scans`
            // no-ops under RLS, and user_id is a foreign key, so there is no
            // id a guest could carry that would survive to be re-attributed.
            GuestActivityStore.shared.record(
                scanId: scanId,
                bin: candidate.bin,
                gpsLat: lat,
                gpsLng: lng,
                gpsAccuracy: accuracy,
                compassBearing: bearing,
                phonePitch: pitch,
                verificationMethod: method,
                numCandidates: candidateCount,
                topMatchBin: topMatchBin,
                topConfidence: trustConfidence
            )
            ScanRecordService.shared.lastConfirmedWrite = nil
        }
        if let onVerified {
            let match = ScanMatch(
                bin: candidate.bin,
                name: candidate.hasRealName ? candidate.displayName : nil,
                address: candidate.address,
                latitude: candidate.footprint.centroid.latitude,
                longitude: candidate.footprint.centroid.longitude
            )
            Task {
                // Let the scans row land before the caller's XP pipeline reads it.
                await ScanRecordService.shared.lastConfirmedWrite?.value
                onVerified(match)
            }
        } else {
            selected = candidate
        }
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
            Text("COMPASS: \(String(format: "%.0f°", compass))  ARKIT: \(ar.map { String(format: "%.0f°", $0) } ?? "—")  CORR: \(String(format: "%+.1f°", controller.northCorrectionDeg))")
            Text("TRACKING: \(controller.worldTrackingNormal ? "normal" : "not_normal")")
            Text("CANDIDATES: \(vm.candidates.count)  VISIBLE: \(controller.visibleLabelCount)")
            Text("TRUST: \(trustLabel)")
            Text("GEO: \(controller.geoModeEnabled ? controller.geoStatusText : "FALLBACK — WORLD")")
                .foregroundStyle(controller.geoLocalized ? AppColors.accent : .white.opacity(0.7))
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

    /// The visual reference the pins can't carry.
    ///
    /// A pin is a name floating in the air, so the one question the AR view
    /// couldn't answer was "is that the building I'm actually looking at?".
    /// This answers it with a photo of whatever the overlay is steadily
    /// pointed at. It rides the controller's debounced focus, not the raw
    /// dominant pin, so panning across a block doesn't strobe a thumbnail —
    /// the building has to hold the sightline for ~0.9s to appear here, and a
    /// momentary loss doesn't take it away.
    @ViewBuilder
    private var referenceStrip: some View {
        if let focused = controller.focusedCandidate {
            HStack(spacing: 10) {
                LookAroundThumb(
                    bin: focused.bin,
                    name: focused.hasRealName ? focused.displayName : nil,
                    address: focused.address,
                    borough: nil,
                    lat: focused.footprint.centroid.latitude,
                    lng: focused.footprint.centroid.longitude
                )
                .frame(width: 54, height: 54)
                .clipped()

                VStack(alignment: .leading, spacing: 2) {
                    Text("LOOKING AT")
                        .font(.appMonospacedCaption(size: 9, weight: .semibold))
                        .tracking(1.2)
                        .foregroundStyle(.secondary)
                    Text(focused.displayName)
                        .font(.appSubheadlineSemi)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if let d = distanceTo(focused) {
                        // Nearest 5m: GPS jitter re-rendered this every frame.
                        Text("\(Int((d / 5).rounded() * 5))M AWAY")
                            .font(.appMonospacedCaption(size: 9, weight: .semibold))
                            .tracking(1)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.15), lineWidth: 1))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var trustBanner: some View {
        switch controller.trust {
        case .confident:
            EmptyView()
        case .calibrating where controller.geoModeEnabled:
            // VPS is finding its position from the buildings in view. The
            // compass is not the problem, so don't ask for a figure-8.
            Text("// LOCKING ON — HOLD UP AND AIM AT THE BUILDINGS")
                .font(.appCaption)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(10)
                .background(.black.opacity(0.7), in: Capsule())
                .padding(.bottom, 16)
        case .calibrating(let reason):
            // Labels are withheld while heading settles — tell the user
            // what's happening. The map escape hatch is the fixed action
            // bar below, always in the same place, so no button here.
            Text("// CALIBRATING — \(reason)")
                .font(.appCaption)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(10)
                .background(.black.opacity(0.7), in: Capsule())
                .padding(.bottom, 16)
        case .degraded:
            Text("// ALIGNMENT UNCERTAIN — LABELS APPROXIMATE")
                .font(.appCaption)
                .foregroundStyle(.white)
                .padding(10)
                .background(.black.opacity(0.7), in: Capsule())
                .padding(.bottom, 24)
        case .fallback(let reason):
            Text("// CAN'T REGISTER LABELS — \(reason)")
                .font(.appCaption)
                .foregroundStyle(.white)
                .padding(10)
                .background(.black.opacity(0.7), in: Capsule())
                .padding(.bottom, 16)
        }
    }

    /// The escape hatch must always go somewhere. It used to be disabled when
    /// no candidates had loaded (no location yet, or outside coverage), which
    /// looked like a dead button on exactly the screen where the user was stuck.
    /// With nothing local to pick from, hand them the full map instead.
    private func pickFromMap() {
        if !vm.pickerCandidates.isEmpty {
            pickerPhoto = nil
            if !lens.usesAR {
                Task { pickerPhoto = await lensCamera.capturePhoto() }
            } else if let buffer = controller.captureFrame() {
                Task { pickerPhoto = await controller.renderPhoto(from: buffer) }
            }
            showPicker = true
        } else if showDismissButton {
            dismiss()
        } else {
            appState.requestedTab = "map"
        }
    }

    /// Reserved height for `fixedActionBar` (buttons + their bottom inset),
    /// so the confirm card / trust banner above it can pad themselves out of
    /// its way instead of drawing underneath it.
    private static let fixedActionBarHeight: CGFloat = 160

    /// Both buttons, always rendered together in the same spot at the
    /// bottom of the screen — never added, removed, or reordered based on
    /// AR state. A button that isn't actionable right now is dimmed and
    /// disabled in place rather than pulled out of the layout, which is
    /// what used to make this row jump around. Stacked rather than
    /// side-by-side: they're different weights (primary CTA vs. a smaller
    /// escape hatch), and a two-column row made that mismatch obvious.
    private var fixedActionBar: some View {
        VStack(spacing: 10) {
            LensPicker(stops: lensCamera.lensStops, current: lens, onPick: setLens)
            contributeButton
            pickFromMapButton
        }
        .padding(.bottom, 20)
    }

    /// Captures the current frame and opens the post-compose sheet, pinning
    /// the find to the user's current location. Disabled (not removed) on
    /// verify surfaces, where `allowContribute` is false for the life of the
    /// view.
    private var contributeButton: some View {
        Button(action: {
            // Same reason as the map's "+": ask before the compose sheet, not
            // after the user has filled it in.
            guard appState.requireAccount(toDo: "post what you find") else { return }
            if !lens.usesAR {
                takeLensPost()
                return
            }
            guard let buffer = controller.captureFrame() else { return }
            // Nearest labelable candidate at the moment of the tap — the same
            // implicit prediction distanceRankedCandidates() uses for scan
            // confirmation. Best-effort: nil just means no bin on the post.
            let nearest = distanceRankedCandidates().first
            communityPhotoBin = nearest?.bin
            communityPhotoAddress = nearest?.address
            Task {
                if let photo = await controller.renderPhoto(from: buffer) { communityDraft = SpotDraft(image: photo) }
            }
        }) {
            Text("MAKE A POST")
                .font(.appSubheadlineSemi)
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .background(.black.opacity(0.5), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 1))
        }
        .opacity(allowContribute ? 1 : 0.35)
        .disabled(!allowContribute)
    }

    /// Always-available escape hatch — even with confident labels, the
    /// building you want may be occluded or unnamed. `pickFromMap()` already
    /// degrades gracefully with no candidates (dismiss, or hand off to the
    /// map tab), so this stays enabled rather than looking dead.
    private var pickFromMapButton: some View {
        Button(action: pickFromMap) {
            Text("PICK FROM MAP")
                .font(.appCaption)
                .foregroundStyle(.white.opacity(pickerEmphasized ? 1 : 0.85))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.black.opacity(0.5), in: Capsule())
                .overlay(
                    Capsule().stroke(.white.opacity(pickerEmphasized ? 0.9 : 0), lineWidth: 1.5)
                )
        }
    }
}

// MARK: - View model

@MainActor
@Observable
final class ScanOverlayViewModel {
    private(set) var candidates: [OverlayCandidate] = []
    /// What the PICKER gets: every nearby footprint, labelable or not.
    ///
    /// `candidates` is the AR-label subset, and it has to be — a building with
    /// neither a name nor an address can't carry a floating pill that says
    /// anything. But that is exactly the building someone opens the picker to
    /// find, and the picker was being handed the filtered set, so "the one I'm
    /// standing in front of isn't in the list" had no recovery anywhere in the
    /// app. (The old comment claimed these stayed "reachable through the map
    /// picker"; nothing implemented it.)
    private(set) var pickerCandidates: [OverlayCandidate] = []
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

        self.tiles = tiles
        rebuildCandidates()

        print("[AROverlay] candidates=\(candidates.count) picker=\(pickerCandidates.count) (tiles=\(tiles.count)) around \(coord.latitude),\(coord.longitude)")
    }

    /// Names and addresses for the footprints near the user that the local
    /// cache could not label. Runs after the first paint so pins appear
    /// immediately and pick up their names a moment later.
    ///
    /// Two sources, in order: our own rows (the grid cache holds only the
    /// thinned map set, so a curated building like the American Radiator
    /// Building could sit right in front of you as "UNNAMED BUILDING"), then
    /// the street address for everything the archive does not cover.
    /// Returns true when anything changed.
    func enrichNames(around user: CLLocationCoordinate2D) async -> Bool {
        let nearby = tiles
            .filter { $0.centroid.distance(to: user) <= Self.enrichRadiusM }
            .sorted { $0.centroid.distance(to: user) < $1.centroid.distance(to: user) }
        var changed = false

        let unknown = nearby.map(\.bin).filter {
            GPSGridCacheService.shared.findByBIN($0) == nil && fetchedRows[$0] == nil
        }
        if !unknown.isEmpty {
            let rows = await SearchService.shared.hydrateBuildings(bins: unknown)
            if !rows.isEmpty {
                for (bin, b) in rows { fetchedRows[bin] = b }
                GPSGridCacheService.shared.mergeBuildings(Array(rows.values))
                for b in rows.values { BuildingCacheService.shared.prime(b) }
                changed = true
            }
        }

        let needAddress = nearby.prefix(Self.maxAddressLookups).filter { fp in
            let row = GPSGridCacheService.shared.findByBIN(fp.bin) ?? fetchedRows[fp.bin]
            return row == nil && addresses[fp.bin] == nil
        }
        await withTaskGroup(of: (String, String?).self) { group in
            for fp in needAddress {
                group.addTask { (fp.bin, await BinAddressService.shared.address(bin: fp.bin, near: fp.centroid)) }
            }
            for await (bin, address) in group {
                if let address { addresses[bin] = address; changed = true }
            }
        }

        if changed { rebuildCandidates() }
        return changed
    }

    private static let enrichRadiusM = 250.0
    private static let maxAddressLookups = 40

    private var tiles: [FootprintBuilding] = []
    /// Curated rows fetched for BINs the grid cache did not hold.
    private var fetchedRows: [String: Building] = [:]
    /// Street addresses for footprints the archive does not cover.
    private var addresses: [String: String] = [:]

    private func rebuildCandidates() {
        pickerCandidates = tiles.map { fp in
            let row = GPSGridCacheService.shared.findByBIN(fp.bin) ?? fetchedRows[fp.bin]
            let realName: String? = {
                if let n = row?.name, !n.isEmpty, n != "0" { return n }
                if let n = fp.name, !n.isEmpty, n != "0" { return n }
                return nil
            }()
            let address = row?.address.flatMap { $0.isEmpty ? nil : $0 } ?? addresses[fp.bin]
            return OverlayCandidate(
                footprint: fp,
                displayName: realName ?? address ?? "Unnamed building",
                hasRealName: realName != nil,
                aesthetic: row?.primaryAesthetic,
                address: address
            )
        }

        // The label set: archive buildings only. A street address fetched
        // for an anonymous footprint names it in the picker, but floating one
        // over every walk-up would bury the buildings worth reading.
        candidates = pickerCandidates.filter { c in
            c.hasRealName || (c.address != nil && addresses[c.bin] == nil)
        }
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


/// Shown in place of the community composer while there is still no GPS fix.
/// Never a blank sheet: the user gets a reason and a way out. Shared with the
/// map `+` and Passport composer, which hit the same no-fix case.
struct WaitingForFixView: View {
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(title: "COMMUNITY_POST", status: "NO_FIX", context: .sheet)
            Spacer()
            VStack(spacing: 14) {
                ProgressView()
                Text("Waiting for a location fix.")
                    .font(.appHeadline)
                Text("A post is pinned where you stood, so it needs one before it can be filed.")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Spacer()
            Button("Cancel", action: onCancel)
                .font(.appHeadline)
                .padding(.bottom, 28)
        }
        .terminalHeaderScreenChrome()
    }
}

// MARK: - Lens camera (kept in this file: the project lists sources by hand)
/// Which lens the scan screen is using.
///
/// ARKit only tracks on the main (1x) camera, so AR pins exist at 1x alone.
/// 0.5x is a plain wide camera that keeps the GPS + heading building cards
/// (they never needed AR), handy on a narrow street. Anything above 1x is a
/// post camera: no pins, no cards, just a shutter, so zooming never turns
/// the screen into a mess of labels pointing at the wrong thing.
enum ScanLens: Equatable {
    case ultraWide
    case ar
    case zoom(Double)

    var usesAR: Bool { self == .ar }
    var isPostMode: Bool { if case .zoom = self { return true } else { return false } }

    /// What the iPhone camera app would print: "0.5", "1×", "2×".
    var label: String {
        switch self {
        case .ultraWide: return "0.5"
        case .ar: return "1×"
        case .zoom(let z):
            let rounded = (z * 10).rounded() / 10
            return rounded == rounded.rounded() ? "\(Int(rounded))×" : "\(rounded)×"
        }
    }
}

/// A plain AVFoundation camera for the non-AR lenses. Uses the phone's
/// virtual multi-camera device, so zoom moves between ultra wide, wide and
/// telephoto the same way the Camera app does.
@MainActor
@Observable
final class LensCamera {
    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var configured = false
    private var photoDelegate: PhotoDelegate?

    /// Display zoom where 1.0 is the main camera (so 0.5 is ultra wide).
    private(set) var hasUltraWide = false
    /// Display factors the phone has real lenses at, e.g. [0.5, 1, 2, 5].
    private(set) var lensStops: [Double] = [1]
    /// Highest display zoom we offer.
    private(set) var maxDisplayZoom: Double = 1

    /// videoZoomFactor that shows as "1x" on this device (2.0 on a
    /// device whose base camera is the ultra wide, else 1.0).
    private var baseFactor: CGFloat = 1

    /// Finds the camera and lens stops without starting it, so the picker
    /// can show the right lenses before the first switch.
    func configure() {
        guard !configured else { return }
        configured = true
        let types: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera,
                                                   .builtInDualCamera, .builtInWideAngleCamera]
        guard let device = AVCaptureDevice.DiscoverySession(
            deviceTypes: types, mediaType: .video, position: .back
        ).devices.first,
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        self.device = device

        session.beginConfiguration()
        session.sessionPreset = .photo
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        session.commitConfiguration()

        let constituents = device.constituentDevices.map(\.deviceType)
        hasUltraWide = constituents.contains(.builtInUltraWideCamera)
        let switches = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        baseFactor = hasUltraWide ? (switches.first ?? 2) : 1
        // Lens stops in display terms: 0.5 (if any), 1, then each telephoto.
        var stops: [Double] = hasUltraWide ? [0.5, 1] : [1]
        for f in switches.dropFirst(hasUltraWide ? 1 : 0) { stops.append(Double(f / baseFactor)) }
        // Phones without a telephoto still get a 2× digital step for posts.
        if stops.count == (hasUltraWide ? 2 : 1) { stops.append(2) }
        lensStops = stops
        // Past 3× the lens's own reach the picture falls apart; cap there.
        let deviceMax = Double(min(device.activeFormat.videoMaxZoomFactor, 30) / baseFactor)
        maxDisplayZoom = min(deviceMax, (stops.last ?? 2) * 3)
    }

    func start(displayZoom: Double) {
        configure()
        setZoom(displayZoom)
        guard !session.isRunning else { return }
        let session = session
        Task.detached { session.startRunning() }
    }

    func stop() {
        guard session.isRunning else { return }
        let session = session
        Task.detached { session.stopRunning() }
    }

    func setZoom(_ displayZoom: Double) {
        guard let device else { return }
        let minDisplay = hasUltraWide ? 0.5 : 1
        let clamped = min(max(displayZoom, minDisplay), maxDisplayZoom)
        let factor = max(device.minAvailableVideoZoomFactor,
                         min(CGFloat(clamped) * baseFactor, device.maxAvailableVideoZoomFactor))
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = factor
            device.unlockForConfiguration()
        } catch {}
    }

    /// One still, oriented for display.
    func capturePhoto() async -> UIImage? {
        guard session.isRunning else { return nil }
        return await withCheckedContinuation { cont in
            let delegate = PhotoDelegate { image in
                cont.resume(returning: image)
            }
            photoDelegate = delegate
            photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: delegate)
        }
    }

    // The project defaults to MainActor isolation; AVFoundation calls this
    // delegate on its own queue, so it opts out.
    private nonisolated final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate {
        let done: @Sendable (UIImage?) -> Void
        init(done: @escaping @Sendable (UIImage?) -> Void) { self.done = done }
        func photoOutput(_ output: AVCapturePhotoOutput,
                         didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
            done(photo.fileDataRepresentation().flatMap(UIImage.init(data:)))
        }
    }
}

/// Live preview for `LensCamera`.
struct LensCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}

/// The lens row: 0.5 · 1× · 2× ..., like the Camera app. 1× is AR.
struct LensPicker: View {
    let stops: [Double]
    let current: ScanLens
    let onPick: (ScanLens) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(stops, id: \.self) { stop in
                let lens = Self.lens(for: stop)
                let isOn = Self.matches(current, stop: stop, stops: stops)
                Button { onPick(lens) } label: {
                    Text(isOn ? current.label : lens.label)
                        .font(.appMonospacedCaption(size: isOn ? 12 : 11, weight: .bold))
                        .foregroundStyle(isOn ? AppColors.accent : .white)
                        .frame(width: isOn ? 40 : 32, height: isOn ? 40 : 32)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(stop == 1 ? "1x, AR scan" : "\(lens.label) lens")
            }
        }
        .padding(4)
        .background(.black.opacity(0.25), in: Capsule())
        .animation(.easeOut(duration: 0.15), value: current)
    }

    static func lens(for stop: Double) -> ScanLens {
        if stop < 1 { return .ultraWide }
        if stop == 1 { return .ar }
        return .zoom(stop)
    }

    /// The highlighted stop is the highest one at or below the live zoom.
    static func matches(_ lens: ScanLens, stop: Double, stops: [Double]) -> Bool {
        switch lens {
        case .ultraWide: return stop < 1
        case .ar: return stop == 1
        case .zoom(let z):
            let zoomStops = stops.filter { $0 > 1 }
            let active = zoomStops.last(where: { $0 <= z + 0.01 }) ?? zoomStops.first
            return stop == active
        }
    }
}

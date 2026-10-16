import SwiftUI
import Auth
import CoreLocation



// MARK: - View

struct BuildingInfoView: View {
    let bin: String
    let name: String
    let address: String
    var latitude: Double? = nil
    var longitude: Double? = nil
    var preloadedBuilding: Building? = nil
    var fromScan: Bool = false
    var scanMatch: ScanMatch? = nil
    var scanPhoto: UIImage? = nil
    var scanId: String? = nil
    var confirmedBin: String? = nil
    var detectedPOI: String? = nil
    var allScanMatches: [ScanMatch] = []
    var scanPerception: KitAIContext.PerceptionAttributes? = nil
    /// Map-origin extras. When `matchScore` is non-nil the view was opened from
    /// the Explore map (replacing the old BuildingDetailSheet), so it renders
    /// the "% MATCH" datum, Kit's deterministic "read" line, and the
    /// proximity-gated AR VERIFY action. Nil for scan/list/passport callers,
    /// which render exactly as before.
    var matchScore: Double? = nil
    var kitScore: KitCanonService.ScoreComponents? = nil
    /// A lore event close enough to name in Kit's read. Supplied by the map,
    /// which already has the lore layer loaded. Mentioned only — it never
    /// enters the ranking that chose this building.
    var nearbyLore: KitCanonService.ScoreComponents.NearbyLore? = nil
    /// True when this building is in the map's "high" anomaly band right now.
    /// Drives the pulse caption below Kit's read — never a claim invented
    /// here, just a mirror of `AnomalyBandService.band(for:) == "high"`.
    var isAnomalous: Bool = false
    /// The server's own sentence for why this building reads as an outlier
    /// (`AnomalyBandService.reason(for:)`). Nil for the ~1,360 buildings with
    /// no neighbours recorded, in which case the caption falls back to a
    /// generic, still-true line rather than fabricating a stat.
    var anomalyReason: String? = nil
    /// True when this building is one of the five sonar just lit up —
    /// Sonar is gone; always false.
    var isSonarPinged: Bool = false
    /// Opt-in circular close control. Off by default: every current presentation
    /// of this view already carries its own dismissal affordance (a sheet
    /// grabber, or a push with edge-swipe back), and a second X on top of the
    /// hero image is redundant chrome. Pass `true` only from a container that
    /// offers no way out at all.
    var showsCloseButton: Bool = false
    /// A short kicker explaining why this card is open, e.g. on first launch.
    var introLine: String? = nil

    /// True when opened from the map — drives the map-only chrome above.
    private var fromMap: Bool { matchScore != nil }

    /// Short, factual line for whichever pulse is active on the map right
    /// now. Sonar outranks anomaly (same priority order the pin itself
    /// uses) since a paid, expiring ping is a stronger claim than ambient
    /// texture. No LLM: every branch here reflects a real flag/column
    /// already on the building or sonar state, never a generated stat.
    private var pulseCaption: String? {
        if isSonarPinged {
            return "Matches your taste, unscanned nearby"
        }
        if isAnomalous {
            return anomalyReason ?? "Stands out structurally from nearby buildings"
        }
        return nil
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    @State private var vm = BuildingInfoViewModel()
    @State private var showAddToList = false
    /// The picture the carousel resolved, kept so SHARE can print the card with
    /// the photo the user is looking at — instantly, and without re-running the
    /// provider (a Look Around snapshot takes seconds).
    @State private var carouselHero: UIImage? = nil
    /// v1 redesign: a collected building leads with its die-cut sticker.
    @State private var heroSticker: UIImage? = nil
    @State private var carouselGallery: ViewerGallery? = nil
    /// One-line story hook under the title: the saved narrative's first
    /// sentence, else Wikipedia's. Used when Kit's read has nothing to say,
    /// so the page never opens on a bare name.
    @State private var headline: String? = nil
    /// Spec: "On here tonight" — upcoming listings at this building (v1.1).
    @State private var onHereEvents: [CulturalEvent] = []
    /// Spec: "Nearby spots" — posts within ~150 m of the building.
    @State private var nearbySpots: [CommunityPost] = []
    @State private var openedSpot: CommunityPost? = nil
    @State private var showSimilar = false
    @State private var showFilter: BuildingFilter? = nil
    @State private var showPriorConversation = false
    @State private var loreExpanded = true
    @State private var showPhotoBanner = false
    @State private var photoBannerDismissed = false
    @State private var showWrongBuildingAlert = false
    @State private var showCorrectionPicker = false
    @State private var correctionDestination: ScanMatch? = nil

    @State private var viewStartTime: Date? = nil
    @State private var accumulatedDwellTime: TimeInterval = 0
    @State private var lastForegroundTime: Date? = nil
    @Environment(\.scenePhase) private var scenePhase
    @State private var processScanTask: Task<Void, Never>? = nil
    @State private var scanRewards: ProgressService.ScanRewards? = nil
    @State private var showVerifyScan = false
    @State private var showScanSaveFailedBanner = false
    @State private var tourArmed = false
    @State private var tourStop: DossierTourStop? = nil
    @State private var tourCancelled = false

    var body: some View {
        ZStack(alignment: .top) {
            ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    // Top Image Section
                    carouselSection
                        .id("dossier_top")
                    Rectangle().fill(AppColors.ink.hairline).frame(height: 1)  // plate hairline

                    if vm.isLoading {
                        ProgressView()
                            .padding(.top, 40)
                    } else if let building = vm.building {
                        buildingContent(building)
                    } else {
                        fallbackContent
                    }
                }
                .padding(.bottom, 40)
                // Pin the content to exactly the scroll container's width. Any
                // subview that reports a wider ideal size then gets compressed
                // instead of growing the scroll view's content size — which is
                // what let the sheet pan sideways.
                .containerRelativeFrame(.horizontal)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .ignoresSafeArea(edges: .top)
            .clipped()
            // The building tour (and the zero-distance drag that ended it) is
            // gone: that drag swallowed the sheet's swipe-down, so the page
            // could not be dismissed.
            }

            // Photo save banner — shown when scan has a scanId (photo was uploaded to backend)
            if showPhotoBanner && !photoBannerDismissed {
                VStack {
                    Spacer()
                    photoBannerView
                        .padding(.bottom, 32)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .animation(.easeInOut(duration: 0.3), value: showPhotoBanner)
            }

            // Scan save failed — the confirm succeeded on-device but the row
            // never landed in `scans` (network failure after retry), so this
            // building will NOT show up as scanned. Distinct from the reward
            // toast so a failure never looks like a success.
            if showScanSaveFailedBanner {
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        Text("COULDN'T SAVE THIS SCAN — CHECK YOUR CONNECTION AND TRY AGAIN")
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .tracking(0.5)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("DISMISS") {
                            withAnimation { showScanSaveFailedBanner = false }
                        }
                        .font(.appMonospacedCaption(size: 10, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .background(AppColors.paper.card, in: Rectangle())
                    .overlay(Rectangle().stroke(AppColors.ink.hairline, lineWidth: 1))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 32)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: showScanSaveFailedBanner)
                .zIndex(10)
                .task {
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                    withAnimation { showScanSaveFailedBanner = false }
                }
            }

            // Close button — opt-in only (see `showsCloseButton`). The sheet
            // presentations own a drag indicator, which already reads as
            // "pull down to dismiss".
            if showsCloseButton {
                HStack {
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark")
                            .font(.appCaption)
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.black.opacity(0.5), in: Circle())
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .zIndex(30)
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .sheet(isPresented: $showCorrectionPicker) {
            WrongBuildingPickerView(
                candidates: allScanMatches.filter { $0.bin != bin },
                originalBin: bin,
                scanId: scanId,
                onSelect: { match in
                    // Prime cache so the corrected BuildingInfoView opens instantly
                    let placeholder = Building.placeholder(
                        bin: match.bin, bbl: match.bbl,
                        name: match.name ?? "", address: match.address ?? "",
                        latitude: match.latitude, longitude: match.longitude,
                        style: match.style, yearBuilt: match.yearBuilt,
                        architect: match.architect, materials: match.materials
                    )
                    BuildingCacheService.shared.prime(placeholder)
                    correctionDestination = match
                },
                onNoneOfThese: {
                    dismiss()
                }
            )
        }
        .navigationDestination(item: $correctionDestination) { match in
            BuildingInfoView(
                bin: match.bin,
                name: match.name ?? "Unknown Building",
                address: match.address ?? "",
                latitude: match.latitude,
                longitude: match.longitude,
                preloadedBuilding: BuildingCacheService.shared.cachedBuilding(for: match.bin),
                fromScan: true,
                scanMatch: match,
                scanPhoto: scanPhoto,
                scanId: scanId,
                confirmedBin: match.bin
            )
        }
        .sheet(isPresented: $showAddToList) {
            let saveBin = (vm.building?.bin ?? bin).replacingOccurrences(of: ".0", with: "")
            SaveToListSheet(
                item: .building(StoredBuilding(bin: saveBin,
                                               name: vm.building?.displayName ?? name,
                                               address: vm.building?.address ?? address,
                                               latitude: vm.building?.latitude,
                                               longitude: vm.building?.longitude)),
                onAdded: { recordListSave(bin: saveBin) }
            )
            .environment(appState)
        }
        .sheet(isPresented: $showSimilar) {
            if let building = vm.building {
                SimilarBuildingsView(building: building)
            }
        }
        .sheet(item: $showFilter) { filter in
            FilteredBuildingsView(filter: filter)
        }
        .task {
            // Independent of the load/narrative chain below so it isn't
            // delayed by a slow (uncached) Grok call eating into its own
            // auto-dismiss window.
            // Only offer the save when there is actually a photo to save —
            // picker-confirmed scans carry none.
            if fromScan, scanId != nil, scanPhoto != nil {
                withAnimation { showPhotoBanner = true }
                // Auto-dismiss after 20s — defaults to Keep Private
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                withAnimation { photoBannerDismissed = true }
            }
        }
        .task {
            // Denominator for every like / save / wishlist rate. Without it
            // "12 saves" is a number with no meaning. `source` separates a
            // dossier reached by scanning from one reached by tapping the map
            // or a search result — those are very different intents.
            if !bin.isEmpty {
                PostHogService.shared.buildingViewed(
                    bin: bin.replacingOccurrences(of: ".0", with: ""),
                    source: fromScan ? "scan" : "browse"
                )
                // This view is the single dossier behind every entry point, so
                // it is also the only honest place to record "the user has
                // opened a building" for the staged reveal. A confirmed scan
                // lands here too, so scans and map taps both count.
                RevealStore.shared.recordBuildingOpened(bin: bin)
            }
            if let match = scanMatch { vm.loadFromMatch(match) }
            let lat = latitude ?? preloadedBuilding?.latitude
            let lng = longitude ?? preloadedBuilding?.longitude
            let userId = appState.currentUser?.id.uuidString
            async let photoTask: () = {
                if !fromScan, !bin.isEmpty {
                    await vm.fetchUserPhotoUrl(bin: bin)
                }
            }()
            // Only the building row is needed to start the (slow, up to 90s)
            // Grok narrative fetch — the user-photo lookup is unrelated and
            // must not sit in front of it. Await just the load, then fan out
            // narrative + prior-conversation immediately; photoTask keeps
            // running fully independently in the background.
            await vm.load(
                bin: bin.isEmpty ? nil : bin,
                name: name, latitude: lat, longitude: lng,
                userId: userId,
                preloadedBuilding: preloadedBuilding
            )
            // Prewarm the similar-structures cache so the sheet opens with
            // rows already in hand (the RPC costs ~0.5s server-side).
            if let loaded = vm.building { SimilarBuildingsViewModel.prewarm(for: loaded) }
            async let priorTask: () = {
                if let uid = userId { await vm.fetchPriorConversation(userId: uid) }
            }()
            // Debounce the (paid) narrative generation: if the user taps
            // through and backs out within this window, `.task` cancels and
            // `Task.sleep` throws before `fetchKitNarrative` ever runs —
            // no wasted Grok call for an accidental tap.
            async let narrativeTask: () = {
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled else { return }
                await vm.fetchKitNarrative(aesthetic: appState.aestheticProfile)
            }()
            _ = await (priorTask, narrativeTask, photoTask)
        }
        .onAppear {
            viewStartTime = Date()
            lastForegroundTime = Date()
            // Verify's proximity gate reads smoothedLocation/location, which
            // stay nil until something starts CLLocationManager. If the map
            // or scan tab hasn't already kicked it off, browsing straight
            // into this sheet leaves verify permanently greyed out. Only
            // start when we have no fix yet, so an active high-power session
            // (scan/walk) is never downgraded.
            if locationService.location == nil {
                locationService.startLowPowerUpdating()
            }
            if fromScan, let match = scanMatch,
               let userId = appState.currentUser?.id.uuidString {
                processScanTask = Task {
                    // Wait for the scan row insert to actually land —
                    // checkIsNewScan's dedup reads it — with a timeout fallback
                    // in case the write hangs. Replaces the old blind 3s sleep.
                    // `nil` means "still unknown at the 3s timeout" (proceed
                    // optimistically, same as the old blind-sleep behavior);
                    // `false` means the write definitively failed after its own
                    // retry — that must NOT award XP for a scan that isn't
                    // actually saved (was showing the XP toast regardless).
                    var writeSucceeded = true
                    if let write = ScanRecordService.shared.lastConfirmedWrite {
                        writeSucceeded = await withTaskGroup(of: Bool?.self) { group -> Bool in
                            group.addTask { await write.value }
                            group.addTask { try? await Task.sleep(nanoseconds: 3_000_000_000); return nil }
                            let first = await group.next() ?? nil
                            group.cancelAll()
                            return first ?? true
                        }
                    } else {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                    }
                    guard !Task.isCancelled else { return }
                    guard writeSucceeded else {
                        await MainActor.run {
                            withAnimation { showScanSaveFailedBanner = true }
                        }
                        return
                    }
                    let rewards = await ProgressService.shared.processScan(userId: userId, match: match)
                    await MainActor.run {
                        appState.passportRefreshTrigger += 1
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        // The COLLECTED label is the confirmation; no XP toast.
                        scanRewards = rewards
                    }
                    await appState.refreshAestheticProfile()
                }
            }
        }
        .onDisappear {
            if let last = lastForegroundTime {
                accumulatedDwellTime += Date().timeIntervalSince(last)
            }
            if let userId = appState.currentUser?.id.uuidString {
                vm.recordDwellTime(userId: userId, timeSpentSeconds: accumulatedDwellTime, appState: appState)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background, .inactive:
                // Pause: accumulate time spent so far
                if let last = lastForegroundTime {
                    accumulatedDwellTime += Date().timeIntervalSince(last)
                    lastForegroundTime = nil
                }
            case .active:
                // Resume: start counting again
                lastForegroundTime = Date()
            @unknown default:
                break
            }
        }
        .fullScreenCover(isPresented: $showVerifyScan) {
            // Map-origin VERIFY opens the on-device AR label overlay (the same
            // surface as the scan tab), NOT the retired backend shutter scan.
            // The overlay writes its own scan row and navigates to a fresh
            // BuildingInfoView(fromScan:) when the user taps this building's
            // label (or picks it from the map), which runs the normal XP /
            // stamp path. The old ScanView path hung forever on the backend
            // ML endpoint and never resolved.
            ARScanOverlayView(showDismissButton: true, allowContribute: false)
                .environment(appState)
                .environment(locationService)
        }
    }

    // MARK: - Verify proximity gate (map-origin VERIFY action)

    /// Same proximity gate WalkNavView / the retired BuildingDetailSheet use.
    /// Matches LoreProximity.nearMeters, the app's existing "nearby" radius —
    /// wide enough to cover across-the-street on a broad NYC avenue plus GPS
    /// error margin, without being so loose it verifies the wrong block.
    private let verifyRangeMeters: Double = 300

    /// Distance from the user to this building in metres, or nil if either
    /// coordinate is unavailable.
    private func distanceToBuildingM(_ building: Building) -> Double? {
        guard let lat = building.latitude, let lng = building.longitude,
              let userLoc = locationService.smoothedLocation ?? locationService.location else { return nil }
        let coord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
        return userLoc.coordinate.distance(to: coord)
    }

    // MARK: - Dossier vocabulary (mirrors BuildingDetailSheet)

    private var accentColor: Color {
        AppColors.archetypeColor(for: vm.building?.primaryAesthetic ?? vm.building?.style ?? "")
    }

    private var badgeLabel: String {
        let raw = vm.building?.primaryAesthetic ?? vm.building?.style ?? ""
        let label = raw.styleDisplayLabel()
        return label.isEmpty ? "Building" : label
    }

    /// Field Dossier hairline: 1px warm ink/300, with the 24pt section gap
    /// split around it (the stack's own 16pt spacing plus 4pt each side).
    private var sectionRule: some View {
        Rectangle()
            .fill(AppColors.ink.hairline)
            .frame(height: 1)
            .padding(.vertical, 4)
    }

    /// Mono caps section label, one register across the page.
    private func eyebrow(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.appMonospacedCaption(size: 10, weight: .bold))
            .tracking(1.5)
            .foregroundStyle(AppColors.ink.tertiary)
    }

    /// Saving a building to a list is a taste signal: record it and refresh
    /// the profile, as the old building add sheet did.
    private func recordListSave(bin saveBin: String) {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        let vector = vm.building?.aestheticProfile.map { profile in
            var dict: [String: Double] = [:]
            for item in profile.all { dict[item.name.lowercased()] = item.score }
            return dict
        }
        Task {
            do {
                try await AestheticService.shared.insertScanEvent(
                    userId: userId, buildingBin: saveBin, aestheticVector: vector, subtype: "save")
            } catch {
                print("[BuildingInfoView] list save event failed: \(error)")
            }
            _ = await AestheticService.shared.processProfile(userId: userId)
            await appState.refreshAestheticProfile()
            await MainActor.run { appState.passportRefreshTrigger += 1 }
        }
    }

    // MARK: - Subviews

    private var carouselSection: some View {
        TabView(selection: $vm.carouselPage) {
            ForEach(Array(carouselCards.enumerated()), id: \.offset) { index, card in
                card.tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: carouselCards.count > 1 ? .automatic : .never))
        .indexViewStyle(.page(backgroundDisplayMode: .always))
        .frame(height: 340)
        .clipped()
        // Tap a photo to open it full screen and zoom.
        .contentShape(Rectangle())
        .onTapGesture { openCarouselViewer() }
        .imageViewer($carouselGallery)
        .task(id: vm.building?.bin) {
            await loadHeroSticker()
            await loadOnHere()
            await loadNearbySpots()
            await loadHeadline()
        }
        .sheet(item: $openedSpot) { post in
            CommunityPostDetailSheet(post: post)
                .environment(appState)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: carouselHero) { _, _ in Task { await loadHeroSticker() } }
        // The collection can finish loading after this page opened.
        .onChange(of: BuildingCacheService.shared.scannedBuildings.count) { _, _ in
            Task { await loadHeroSticker() }
        }
    }

    private func loadHeadline() async {
        guard let building = vm.building else { headline = nil; return }
        let bin = building.bin.replacingOccurrences(of: ".0", with: "")
        let teasers = await ExploreViewModel.writeupTeasers(for: [bin: building])
        guard vm.building?.bin == building.bin else { return }
        if let line = teasers[bin] { headline = line; return }
        // No story yet: why it stands out on its block, from the same
        // anomaly score that makes its map pin pulse.
        await AnomalyBandService.shared.load(bins: [bin])
        guard vm.building?.bin == building.bin else { return }
        headline = AnomalyBandService.shared.reason(for: bin)
    }

    /// Next listings at this BIN from the cached citywide feed. Testers only
    /// while Tonight is v1.1.
    private func loadOnHere() async {
        guard FeatureFlags.shared.tonight else { onHereEvents = []; return }
        let key = (vm.building?.bin ?? bin).replacingOccurrences(of: ".0", with: "")
        guard !key.isEmpty else { return }
        let all = await CulturalEventService.shared.fetchUpcoming()
        onHereEvents = Array(all.filter {
            ($0.bin ?? "").replacingOccurrences(of: ".0", with: "") == key
        }.prefix(3))
        if !onHereEvents.isEmpty {
            PostHogService.shared.capture("on_here_shown", properties: ["bin": key, "count": onHereEvents.count])
        }
    }

    /// Posts in a ~150 m box around the building, newest first, max 8.
    private func loadNearbySpots() async {
        guard let lat = vm.building?.latitude ?? latitude,
              let lng = vm.building?.longitude ?? longitude else { return }
        let dLat = 0.0014, dLng = 0.0018
        let posts = (try? await CommunityPostService.shared.fetchPosts(
            minLat: lat - dLat, maxLat: lat + dLat, minLng: lng - dLng, maxLng: lng + dLng
        )) ?? []
        nearbySpots = Array(posts.filter { !$0.isPastEvent }.prefix(8))
    }

    static func onHereDate(_ event: CulturalEvent) -> String {
        let f = DateFormatter()
        f.dateFormat = event.startsAtHasTime ? "EEE d MMM · h:mm a" : "EEE d MMM"
        return f.string(from: event.startsAt).uppercased()
    }

    private var isCollectedBuilding: Bool {
        let b = (vm.building?.bin ?? bin).replacingOccurrences(of: ".0", with: "")
        return BuildingCacheService.shared.scannedBuildings.contains {
            $0.bin.replacingOccurrences(of: ".0", with: "") == b
        }
    }

    /// Cached cutout first; otherwise lift one from the photo already on
    /// screen (scan photo or the carousel's resolved hero).
    private func loadHeroSticker() async {
        guard heroSticker == nil, isCollectedBuilding || fromScan else { return }
        let key = vm.building?.bin ?? bin
        // A fresh scan: the sticker is cut from YOUR photo. If it won't lift
        // (a car or a person in front), show the photo itself rather than a
        // sticker cut from someone else's picture.
        if fromScan, let scanPhoto {
            if let sticker = await CutoutService.shared.cutout(bin: key, from: scanPhoto, replacing: true) {
                showHeroSticker(sticker)
            }
            return
        }
        if let cached = await CutoutService.shared.cached(bin: key) {
            showHeroSticker(cached)
            return
        }
        // Your own scan photo before the carousel's: it's the picture your
        // sticker book cut from, so the two stickers match.
        let clean = key.replacingOccurrences(of: ".0", with: "")
        let mine = BuildingCacheService.shared.scannedBuildings
            .first { $0.bin.replacingOccurrences(of: ".0", with: "") == clean }?
            .photoUrl.flatMap(URL.init(string:))
        var source = scanPhoto
        if source == nil, let mine { source = await RemoteImageCache.loadImage(from: mine) }
        guard let source = source ?? carouselHero,
              let sticker = await CutoutService.shared.cutout(bin: key, from: source) else { return }
        showHeroSticker(sticker)
    }

    /// The sticker is the first card, and the carousel opens on it even when
    /// it arrives after the photos.
    private func showHeroSticker(_ sticker: UIImage) {
        heroSticker = sticker
        vm.carouselPage = 0
    }

    /// The carousel's pictures in card order, nil where a card has no
    /// picture yet (a Look Around still that hasn't resolved).
    private var carouselPictures: [ViewerImage?] {
        var out: [ViewerImage?] = []
        if let heroSticker { out.append(.image(heroSticker)) }
        if let scanPhoto { out.append(.image(scanPhoto)) }
        if !fromScan, let url = vm.userPhotoUrl.flatMap(URL.init(string:)) { out.append(.url(url)) }
        out.append(carouselHero.map { .image($0) })
        let contributionBin = vm.building?.bin ?? bin
        for photo in CommunityContributionService.shared.photos(entityType: "building", entityId: contributionBin) {
            out.append(URL(string: photo.imageUrl).map { .url($0) })
        }
        return out
    }

    private func openCarouselViewer() {
        let all = carouselPictures
        guard vm.carouselPage < all.count, all[vm.carouselPage] != nil else { return }
        let images = all.compactMap { $0 }
        let start = all[..<vm.carouselPage].compactMap { $0 }.count
        carouselGallery = ViewerGallery(images: images, start: start)
    }

    private var carouselCards: [AnyView] {
        var cards: [AnyView] = []

        // Card 0: the collected sticker on paper (v1 redesign).
        if let sticker = heroSticker {
            cards.append(AnyView(
                AppColors.paper.inset
                    .overlay(
                        Image(uiImage: sticker)
                            .resizable()
                            .scaledToFit()
                            .padding(28)
                            .shadow(color: .white, radius: 1.2)
                            .shadow(color: .white, radius: 1.2)
                            .shadow(color: .white, radius: 1.2)
                            .shadow(color: .black.opacity(0.25), radius: 6, x: 0, y: 3)
                    )
                    .frame(height: 340)
                    .clipped()
            ))
        }

        // Card 1a: scan photo in-memory (fromScan=true)
        if let photo = scanPhoto {
            cards.append(AnyView(
                Image(uiImage: photo)
                    .resizable().aspectRatio(contentMode: .fill)
                    .frame(height: 340).clipped()
            ))
        }
        // Card 1b: user photo URL from DB (fromScan=false)
        if !fromScan, let urlStr = vm.userPhotoUrl, let url = URL(string: urlStr) {
            cards.append(AnyView(
                CachedAsyncImage(url: url, contentMode: .fill)
                    .frame(height: 340)
                    .clipped()
            ))
        }
        // Card 2: top-down provider (Look Around → R2 → placeholder)
        let currentBin = (vm.building?.bin ?? bin).replacingOccurrences(of: ".0", with: "")
        let lat = vm.building?.latitude ?? latitude
        let lng = vm.building?.longitude ?? longitude
        cards.append(AnyView(
            LookAroundThumb(
                bin: currentBin,
                name: vm.building?.name,
                address: vm.building?.address,
                borough: vm.building?.borough,
                lat: lat,
                lng: lng,
                architect: vm.building?.architect,
                heroURL: vm.building?.heroImageUrl,
                contentMode: .fill,
                snapshotSize: CGSize(width: 1200, height: 760),
                onImage: { carouselHero = $0 },
                placeholder: { imagePlaceholder }
            )
            .frame(height: 340)
            .clipped()
        ))
        // Card 3+: community-contributed photos (from ContributeSheet's photo field)
        // Must use the same entity id CommunityContributionSection loads under
        // (raw building.bin) — a cleaned bin is a different cache key, so the
        // strip showed the photos and the carousel showed none.
        let contributionBin = vm.building?.bin ?? bin
        let contributedPhotos = CommunityContributionService.shared.photos(entityType: "building", entityId: contributionBin)
        for photo in contributedPhotos {
            cards.append(AnyView(
                CachedAsyncImage(url: URL(string: photo.imageUrl), contentMode: .fill)
                    .frame(height: 340)
                    .clipped()
            ))
        }
        return cards
    }

    private var imagePlaceholder: some View {
        Color.gray.opacity(0.15).frame(height: 340)
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: "building.columns.fill")
                        .font(.appNumericSM)
                        .foregroundStyle(.secondary)
                    Text("No image")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
            }
    }

    private var photoBannerView: some View {
        HStack(spacing: 12) {
            Text("SAVE YOUR PHOTO TO THIS SCAN?")
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .tracking(0.5)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("KEEP PRIVATE") {
                withAnimation { photoBannerDismissed = true }
            }
            .font(.appMonospacedCaption(size: 10, weight: .semibold))
            .tracking(0.5)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Button("SAVE") {
                withAnimation { photoBannerDismissed = true }
                if let sid = scanId, let cBin = confirmedBin,
                   let userId = appState.currentUser?.id.uuidString {
                    // On-device flow: the photo only leaves the device on this
                    // explicit opt-in.
                    if let photo = scanPhoto {
                        ScanRecordService.shared.uploadPhoto(scanId: sid, image: photo)
                    }
                    Task {
                        await ScanAPIService.shared.confirmScan(scanId: sid, confirmedBin: cBin, userId: userId)
                    }
                }
            }
            .font(.appMonospacedCaption(size: 11, weight: .bold))
            .tracking(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(AppColors.accent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(AppColors.paper.card, in: Rectangle())
        .overlay(Rectangle().stroke(AppColors.ink.hairline, lineWidth: 1))
        .padding(.horizontal, 16)
    }

    // MARK: - Utility strip (dossier register)

    @ViewBuilder
    private func utilityStrip(_ building: Building) -> some View {
        let wishBin = building.bin.replacingOccurrences(of: ".0", with: "")
        let isWishlisted = WishlistService.shared.wishlistedBins.contains(wishBin)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                utilityButton(
                    glyph: AnyView(Image(systemName: vm.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .font(.appSubheadline)),
                    label: "LIKE",
                    active: vm.isLiked,
                    activeColor: AppColors.success
                ) {
                    // Guests included: the verdict is kept locally and replayed
                    // on sign-up, so the button always does something.
                    vm.toggleLike(userId: appState.currentUser?.id.uuidString, appState: appState)
                }

                utilityDivider

                utilityButton(
                    glyph: AnyView(Image(systemName: vm.isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                        .font(.appSubheadline)),
                    label: "PASS",
                    active: vm.isDisliked,
                    activeColor: AppColors.error
                ) {
                    vm.toggleDislike(userId: appState.currentUser?.id.uuidString, appState: appState)
                }

                utilityDivider

                utilityButton(
                    glyph: AnyView(DossierGlyphs.Diamond(filled: isWishlisted)
                        .frame(width: 16, height: 16)),
                    label: isWishlisted ? "SAVED" : "WANT",
                    active: isWishlisted
                ) {
                    // A wishlist has to outlive the session to mean anything, so
                    // this is the one control here that genuinely needs an
                    // account. It asks for one rather than doing nothing.
                    guard appState.requireAccount(toDo: "save places"),
                          let userId = appState.currentUser?.id.uuidString else { return }
                    RevealStore.shared.recordAction(verb: "want", subject: building.bin)
                    Task { await WishlistService.shared.toggle(building: building, userId: userId) }
                }

                utilityDivider

                utilityButton(
                    glyph: AnyView(DossierGlyphs.Route()
                        .stroke(Color.primary, lineWidth: 1.6)
                        .frame(width: 16, height: 16)),
                    label: "SHARE",
                    active: false
                ) { Task { await shareBuilding() } }
            }

            Rectangle().fill(AppColors.ink.hairline.opacity(0.6)).frame(height: 1)

            HStack(spacing: 0) {
                if fromScan {
                    utilityButton(
                        glyph: AnyView(DossierGlyphs.Postmark(stamped: false)
                            .frame(width: 16, height: 16)),
                        label: "WRONG?",
                        active: false
                    ) { showWrongBuildingAlert = true }
                    .confirmationDialog("Is this the wrong building?", isPresented: $showWrongBuildingAlert, titleVisibility: .visible) {
                        Button("Report Wrong Building", role: .destructive) {
                            processScanTask?.cancel()
                            processScanTask = nil
                            let others = allScanMatches.filter { $0.bin != bin }
                            if others.isEmpty {
                                PostHogService.shared.capture("scan_wrong_building_reported", properties: [
                                    "original_bin": bin,
                                    "corrected_bin": "none",
                                    "scan_id": scanId as Any,
                                    "candidates_shown": 0
                                ])
                                dismiss()
                            } else {
                                showCorrectionPicker = true
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    }
                    utilityDivider
                }

                // VERIFY — proximity-gated AR scan. Map-origin only (ported
                // from the retired BuildingDetailSheet). Enabled only when the
                // user is within range of the building.
                if fromMap {
                    let inRange = distanceToBuildingM(building).map { $0 <= verifyRangeMeters } ?? false
                    utilityButton(
                        glyph: AnyView(Image(systemName: "viewfinder")
                            .font(.appSubheadline)),
                        label: "VERIFY",
                        active: false
                    ) {
                        if inRange { showVerifyScan = true }
                    }
                    .disabled(!inRange)
                    .opacity(inRange ? 1 : 0.4)
                    utilityDivider
                }

                Menu {
                    Button(action: { showSimilar = true }) {
                        Label("Find Similar Buildings", systemImage: "square.on.square")
                    }
                    Button(action: { openDirections() }) {
                        Label("Get Directions", systemImage: "arrow.triangle.turn.up.right.circle")
                    }
                    Button(action: { openInMaps() }) {
                        Label("Open in Maps", systemImage: "map")
                    }
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "ellipsis")
                            .font(.appSubheadline)
                            .foregroundStyle(.primary)
                        Text("MORE")
                            .font(.appMonospacedCaption(size: 10, weight: .semibold))
                            .tracking(1)
                            .foregroundStyle(.primary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                }

                utilityDivider

                utilityButton(
                    glyph: AnyView(DossierGlyphs.Postmark(stamped: false)
                        .frame(width: 16, height: 16)),
                    label: "LIST",
                    active: false
                ) { showAddToList = true }
            }
        }
        // Field Dossier card: paper, radius md, 1px hairline, soft shadow.
        .background(AppColors.paper.card, in: Rectangle())
        .clipShape(Rectangle())
        .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.6), lineWidth: 1))
        .shadow(color: AppColors.ink.primary.opacity(0.05), radius: 12, x: 0, y: 4)
    }

    private var utilityDivider: some View {
        Rectangle().fill(AppColors.ink.hairline.opacity(0.6)).frame(width: 1)
    }

    @ViewBuilder
    private func utilityButton(glyph: AnyView, label: String, active: Bool, activeColor: Color? = nil, action: @escaping () -> Void) -> some View {
        let onColor = activeColor ?? accentColor
        Button(action: action) {
            VStack(spacing: 6) {
                glyph
                    .foregroundStyle(active ? onColor : .primary)
                Text(label)
                    .font(.appMonospacedCaption(size: 10, weight: .semibold))
                    .tracking(1)
                    .lineLimit(1)
                    .foregroundStyle(active ? onColor : .primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(active ? onColor.opacity(0.07) : Color.clear)
        }
        .buttonStyle(.plain)
    }

    /// Walks the card's sections once: scroll each into view, outline it, hang
    /// its tag, move on. Stops for good on any touch.
    private func runDossierTour(_ proxy: ScrollViewProxy) async {
        SpotlightCoachOverlay.markSeen("dossier_tour")
        for _ in 0..<30 where vm.isLoading || vm.building == nil {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        guard let building = vm.building, !tourCancelled else { return }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let stops = DossierTourStop.allCases.filter { stop in
            switch stop {
            case .read: return fromMap && kitScore?.kitReadLine(for: building, nearbyLore: nearbyLore) != nil
            case .facts: return !ledgerFacts(building).isEmpty
            case .lore, .actions: return true
            }
        }
        for stop in stops {
            guard !tourCancelled, !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.6)) { proxy.scrollTo(stop.rawValue, anchor: UnitPoint(x: 0.5, y: 0.22)) }
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !tourCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { tourStop = stop }
            try? await Task.sleep(nanoseconds: 1_700_000_000)
        }
        guard !tourCancelled else { return }
        withAnimation(.easeOut(duration: 0.25)) { tourStop = nil }
        withAnimation(.easeInOut(duration: 0.7)) { proxy.scrollTo("dossier_top", anchor: .top) }
        tourCancelled = true   // done: later touches have nothing to cancel
    }

    private func buildingContent(_ building: Building) -> some View {
        VStack(alignment: .leading, spacing: 16) {

            // Why this card opened by itself on first launch. One line, no tour.
            if let introLine {
                Text(introLine)
                    .font(.appMonospacedCaption(size: 10, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }

            // ── Archetype mark + scan datum ──────────────────────────
            HStack(alignment: .center, spacing: 8) {
                Rectangle()
                    .fill(accentColor)
                    .frame(width: 10, height: 10)
                Text(badgeLabel.uppercased())
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(accentColor)
                Spacer()
                // A hard "0% MATCH" is not a reading, it is the absence of one:
                // before the lens is fitted there is no vector to compare
                // against, and printing a zero states as fact something we have
                // not measured. Show nothing until there is something to show.
                if let matchScore, matchScore > 0 {
                    Text("\(Int(matchScore * 100))% MATCH")
                        .font(.appMonospacedCaption(size: 11, weight: .semibold))
                        .tracking(1)
                        .foregroundStyle(.secondary)
                } else if fromScan {
                    // Driven by the actual award — the old static "+50 XP"
                    // lied on repeat scans.
                    if let rewards = scanRewards {
                        Text(rewards.xpAwarded > 0 ? "COLLECTED" : "ALREADY COLLECTED")
                            .font(.appMonospacedCaption(size: 11, weight: .semibold))
                            .tracking(1)
                            .foregroundStyle(rewards.xpAwarded > 0 ? AppColors.accent : .secondary)
                    } else {
                        Text("LOGGING…")
                            .font(.appMonospacedCaption(size: 11, weight: .semibold))
                            .tracking(1)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.top, 4)

            if fromScan, let poi = detectedPOI {
                eyebrow("Inside · \(poi)")
                    .foregroundStyle(accentColor)
            }

            // ── Title block ──────────────────────────────────────────
            VStack(alignment: .leading, spacing: 3) {
                Text(building.displayName)
                    .font(.appTitle2)
                    .tracking(-0.5)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let address = building.address, address != building.displayName {
                    Text(address.uppercased())
                        .font(.appMonospacedCaption(size: 11, weight: .regular))
                        .tracking(0.5)
                        .foregroundStyle(.secondary)
                }
            }

            // ── Collect (v1 redesign) ─────────────────────────────────
            // A building joins your sticker book only when scanned in
            // person, so the page says which side of that line you're on.
            let isCollected = BuildingCacheService.shared.scannedBuildings.contains {
                $0.bin.replacingOccurrences(of: ".0", with: "") == building.bin.replacingOccurrences(of: ".0", with: "")
            }
            // A fresh scan already shows COLLECTED in the hero strip.
            if fromScan {
                EmptyView()
            } else if isCollected {
                Text("COLLECTED")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(AppColors.accent)
            } else {
                Button {
                    dismiss()
                    appState.requestedTab = "scan"
                } label: {
                    Text("Scan it in person to collect")
                        .font(.appSubheadlineSemi)
                        .foregroundStyle(AppColors.paper.card)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(AppColors.ink.primary, in: Rectangle())
                }
                .buttonStyle(.plain)
            }

            // Search Kit — right under collect, so the two things you can do
            // with a building sit together at the top.
            AskMoreButton(context: .fullBuilding(building: building, perception: scanPerception))
                .environment(appState)

            // ── Kit's read (deterministic, map-origin only) ──────────
            // No LLM — composed from the building's own facts via
            // ScoreComponents.kitReadLine. Hidden when there isn't enough
            // grounding to say anything non-hollow.
            if fromMap, let line = kitScore?.kitReadLine(for: building, nearbyLore: nearbyLore) {
                Text(line)
                    .font(.appSubheadline)
                    .foregroundStyle(AppColors.ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .dossierTourMark(.read, active: tourStop)
            } else if let headline, vm.kitNarrative == nil || !loreExpanded {
                // The story's hook, when Kit has no read. Hidden while the
                // full story is open below, so it never repeats itself.
                Text(headline)
                    .font(.appSubheadline)
                    .foregroundStyle(AppColors.ink.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // v1 redesign order: the story first, then what you can do
            // with the building, then the community and the archive, with
            // architecture as the nerd layer at the bottom.
            // ── The story (Figma: a card, orange label) ──────────────
            loreSection(building)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppColors.paper.card, in: Rectangle())
                .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))
                .shadow(color: AppColors.ink.primary.opacity(0.05), radius: 12, x: 0, y: 4)
                .dossierTourMark(.lore, active: tourStop)

            // ── Quiz redemption ───────────────────────────────────────
            // Only after the proximity ping has fired for this building.
            // settledAt is set exactly when that ping is delivered, so an
            // unsettled miss opened from search or the map stays a secret.
            if let miss = QuizMissStore.shared.misses.first(where: {
                $0.bin == building.bin.replacingOccurrences(of: ".0", with: "")
                    && $0.settledAt != nil
            }) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("TODAY'S QUIZ")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1.5)
                        .foregroundStyle(AppColors.accent)
                    Text("\(miss.prompt) \(miss.answerText)")
                        .font(.appMonospacedCaption(size: 12, weight: .regular))
                        .foregroundStyle(.primary.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(AppColors.accent.opacity(0.08), in: Rectangle())
            }


            // ── Actions ──────────────────────────────────────────────
            sectionRule
            utilityStrip(building)
                .dossierTourMark(.actions, active: tourStop)

            // ── On here (v1.1, testers) ─────────────────────────────
            if !onHereEvents.isEmpty {
                sectionRule
                eyebrow("On here")
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(onHereEvents, id: \.id) { event in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.onHereDate(event))
                                .font(.appMonospacedCaption(size: 10, weight: .bold))
                                .tracking(1)
                                .foregroundStyle(AppColors.accent)
                            Text(event.title)
                                .font(.appSubheadlineSemi)
                                .foregroundStyle(AppColors.ink.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            // ── Nearby spots ─────────────────────────────────────────
            if !nearbySpots.isEmpty {
                sectionRule
                eyebrow("Nearby spots · \(nearbySpots.count)")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(nearbySpots) { post in
                            let locked = SpotReveal.shared.lockedIds.contains(post.id)
                            Button {
                                if !locked { openedSpot = post }
                            } label: {
                                CachedAsyncImage(url: URL(string: post.imageUrl), contentMode: .fill)
                                    .frame(width: 84, height: 84)
                                    .blur(radius: locked ? 8 : 0)
                                    .clipShape(Rectangle())
                                    .overlay(Rectangle().stroke(AppColors.ink.hairline, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // ── Your passage (prior conversation memory) ─────────────
            if let convo = vm.priorConversation {
                sectionRule
                PriorFragmentCard(
                    conversation: convo,
                    accent: accentColor,
                    onTap: { showPriorConversation = true }
                )
            }

            // ── On public lists ──────────────────────────────────────
            VenueOnListsSection(venueId: "bin:\(building.bin.replacingOccurrences(of: ".0", with: ""))")
                .environment(appState)
                .padding(.top, 16)

            // ── From the community (field-level contributions) ───────
            sectionRule
            CommunityContributionSection(
                kind: .building,
                entityId: building.bin,
                entityTitle: building.displayName,
                entitySubtitle: building.address,
                accent: accentColor
            )
            .environment(appState)

            // ── Archival Photos ──────────────────────────────────────
            if building.name != nil || (building.bbl != nil && !building.bbl!.isEmpty) {
                sectionRule
                ArchivalPhotoSection(building: building)
            }

            // ── Metadata ledger ──────────────────────────────────────
            let facts = ledgerFacts(building)
            if !facts.isEmpty {
                sectionRule
                eyebrow("Architecture")
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(facts, id: \.0) { label, value in
                        Button {
                            showFilter = BuildingFilter(field: filterField(for: label), value: value)
                        } label: {
                            LedgerRow(label: label, value: value)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .dossierTourMark(.facts, active: tourStop)
            }

            // ── Reading (aesthetic arc) ──────────────────────────────
            sectionRule
            readingSection(building)

            Color.clear.frame(height: 0)
            .sheet(isPresented: $showPriorConversation) {
                if let convo = vm.priorConversation {
                    NavigationStack {
                        SavedConversationDetailView(conversation: convo)
                    }
                }
            }

            Spacer(minLength: 40)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
    }

    /// Aesthetic-arc "Reading" block in the dossier register — top archetypes
    /// as a 2-column chip grid (color square, name, % match) linked by arrows,
    /// the whole row tapping into Similar Buildings. No bar chart; this replaces the ledger.
    @ViewBuilder
    private func readingSection(_ building: Building) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            eyebrow("Reading")
            if let profile = building.aestheticProfile {
                let top = Array(
                    profile.all
                        .filter { $0.score > 0.01 }
                        .sorted { $0.score > $1.score }
                        .prefix(4)
                )
                let rows = stride(from: 0, to: top.count, by: 2).map {
                    Array(top[$0..<min($0 + 2, top.count)])
                }
                Button { showSimilar = true } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, rowItems in
                            HStack(spacing: 6) {
                                ForEach(Array(rowItems.enumerated()), id: \.element.name) { i, item in
                                    let globalIndex = rowIndex * 2 + i
                                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                                        Rectangle()
                                            .fill(item.color)
                                            .frame(width: 8, height: 8)
                                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                                        // "POP CULTURALIST" / "VERNACULARIST"
                                        // are long enough that two chips of
                                        // intrinsic width overflow a narrow
                                        // screen. Wrap first, and only shrink
                                        // (never clip) for the unbreakable
                                        // single-word archetypes.
                                        Text(item.name.uppercased())
                                            .font(.appMonospacedCaption(size: 10, weight: globalIndex == 0 ? .bold : .regular))
                                            .tracking(0.8)
                                            .foregroundStyle(globalIndex == 0 ? .primary : .secondary)
                                            .minimumScaleFactor(0.7)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text("\(Int((item.score * 100).rounded()))%")
                                            .font(.appMonospacedCaption(size: 10, weight: .regular))
                                            .foregroundStyle(.tertiary)
                                            .layoutPriority(1)
                                        if globalIndex < top.count - 1 {
                                            Image(systemName: "arrow.right")
                                                .font(.system(size: 8, weight: .bold))
                                                .foregroundStyle(.tertiary)
                                                .layoutPriority(1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            } else if let primaryAesthetic = building.primaryAesthetic, !primaryAesthetic.isEmpty {
                Button { showSimilar = true } label: {
                    HStack(spacing: 8) {
                        Rectangle()
                            .fill(AppColors.archetypeColor(for: primaryAesthetic))
                            .frame(width: 10, height: 10)
                        Text(primaryAesthetic.styleDisplayLabel().uppercased())
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.right")
                            .font(.appCaption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
            } else {
                Text("No reading on this one.")
                    .font(.appBody)
                    .foregroundStyle(.secondary)
            }
        }
    }


    /// Metadata pairs for the dossier ledger. The ledger LABEL is uppercase mono;
    /// the filter FIELD (passed to `BuildingFilter`) must stay an exact
    /// column-mapped name ("Architect", "Style", "Materials", "Use", "Year Built").
    private func ledgerFacts(_ building: Building) -> [(String, String)] {
        // The newest community correction wins over the canonical column. The
        // canonical value can be wrong for good (Kit's backfill only ever
        // fills blanks, so its first value sticks), and a correction that only
        // appeared further down the sheet left the wrong fact in the ledger.
        let corrections = CommunityContributionService.shared.grouped(
            entityType: SavedRef.Kind.building.rawValue,
            entityId: building.bin
        )
        func corrected(_ key: String, _ canonical: String?) -> String? {
            let latest = corrections[key]?.first?.value.trimmingCharacters(in: .whitespacesAndNewlines)
            return (latest?.isEmpty == false) ? latest : canonical
        }
        return [
            ("ARCHITECT", corrected("architect", building.architect)),
            ("STYLE", corrected("style", building.style)),
            ("MATERIALS", corrected("materials", building.materials ?? vm.contributedMaterials)),
            ("USE", corrected("use", building.use)),
            ("BUILT", corrected("year_built", building.yearBuilt?.replacingOccurrences(of: ".0", with: ""))),
        ].compactMap { label, val -> (String, String)? in
            guard let v = val, !v.isEmpty else { return nil }
            let lower = v.lowercased().trimmingCharacters(in: .whitespaces)
            if lower == "unknown" || lower == "nd" || lower == "not determined" || lower == "n/a" || lower == "0" { return nil }
            return (label, Self.titleCase(v))
        }
    }

    /// Maps the ledger's uppercase label back to the filter's column field name.
    private func filterField(for label: String) -> String {
        switch label {
        case "BUILT": return "Year Built"
        default:      return label.capitalized
        }
    }

    /// Title-case a string: capitalize first letter of each word, but preserve known acronyms
    private static func titleCase(_ input: String) -> String {
        let lowercaseWords: Set<String> = ["of", "the", "and", "in", "for", "at", "by", "de", "van", "von", "le", "la"]
        let words = input.split(separator: " ").enumerated().map { index, word -> String in
            let lower = word.lowercased()
            // Don't lowercase Roman numerals or known acronyms
            let upper = word.uppercased()
            if upper == String(word) && word.count <= 4 && word.count > 1 { return String(word) } // Keep "II", "III", "SOM" etc.
            if index > 0 && lowercaseWords.contains(lower) { return lower }
            return lower.prefix(1).uppercased() + lower.dropFirst()
        }
        return words.joined(separator: " ")
    }

    private func loreSection(_ building: Building) -> some View {
        // Grok is the single source of truth — no fallback to the stale
        // `building.description` / `storytelling` column.
        let displayText: String? = vm.kitNarrative

        return VStack(alignment: .leading, spacing: 10) {
            loreEyebrow(canToggle: !vm.isGeneratingNarrative && displayText != nil)

            if vm.isGeneratingNarrative {
                // No skeleton bars — a single live status line is the whole
                // loading state, then prose streams in beneath the eyebrow.
                let status = vm.narrativeSearchStatus ?? ""
                Text(status.isEmpty
                     ? "FINDING THE STORY…"
                     : "SEARCHING — \(status.uppercased())")
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .transition(.opacity)
                    .animation(.easeInOut(duration: 0.2), value: vm.narrativeSearchStatus)
            } else if let text = displayText {
                let parts = NarrativeParser.split(text)
                if loreExpanded {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(narrativeParagraphs(parts.prose).enumerated()), id: \.offset) { _, para in
                            Text(narrativeAttributed(para))
                                .font(.appBody)
                                .lineSpacing(6)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                SourcesDisclosure(
                    sources: parts.sources,
                    // DB architect only — never the Grok FACTS architect, which can
                    // be hallucinated and would attach the wrong firm's project page
                    // as a "guaranteed-live" citation.
                    facadeHint: facadeHint(building: building),
                    // Repair/verify against the address+borough, NOT displayName —
                    // displayName is often a parcel label ("Union Building") that
                    // re-searches to a different building.
                    subject: Self.repairSubject(for: building)
                )
            } else if vm.narrativeFailed {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Couldn't load the story just now.")
                        .font(.appBody)
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await vm.fetchKitNarrative(aesthetic: appState.aestheticProfile) }
                    } label: {
                        Text("[ RETRY ]")
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(AppColors.accent)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Text("No story on this one yet.")
                    .font(.appBody)
                    .foregroundStyle(.secondary)
            }

            localsSay(building)
        }
    }

    /// Spots posted at this building, closest first. Pinned to the BIN when
    /// the poster tagged it, else within ~40 m of the building.
    private func localSpots(_ building: Building) -> [CommunityPost] {
        let bin = building.bin.replacingOccurrences(of: ".0", with: "")
        let here = nearbySpots.filter {
            ($0.buildingBin?.replacingOccurrences(of: ".0", with: "") == bin)
        }
        if !here.isEmpty { return here }
        guard let lat = building.latitude, let lng = building.longitude else { return [] }
        let origin = CLLocation(latitude: lat, longitude: lng)
        return nearbySpots.filter { p in
            guard let plat = p.latitude, let plng = p.longitude, !p.caption.isEmpty else { return false }
            return origin.distance(from: CLLocation(latitude: plat, longitude: plng)) < 40
        }
    }

    /// The people's layer inside the story: one local's words about this
    /// building, tapping through to their spot.
    @ViewBuilder
    private func localsSay(_ building: Building) -> some View {
        let spots = localSpots(building).filter { !$0.caption.isEmpty }
        if let spot = spots.first {
            Button { openedSpot = spot } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(spots.count > 1 ? "LOCALS SAY · \(spots.count)" : "A LOCAL SAYS")
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(AppColors.accent)
                        Spacer()
                        Text("SEE SPOT ›")
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(AppColors.ink.tertiary)
                    }
                    HStack(alignment: .top, spacing: 10) {
                        CachedAsyncImage(url: URL(string: spot.imageUrl), contentMode: .fill)
                            .frame(width: 44, height: 44)
                            .clipShape(Rectangle())
                        Text("\u{201C}\(spot.caption)\u{201D}")
                            .font(.appCallout.italic())
                            .foregroundStyle(AppColors.ink.primary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 10)
                .overlay(alignment: .top) {
                    Rectangle().fill(AppColors.ink.hairline.opacity(0.5)).frame(height: 1)
                }
            }
            .buttonStyle(.plain)
        }
    }

    /// Disambiguated subject for the /resolve-source Worker: prefer street
    /// address + borough (the geographic anchor) over the parcel-label
    /// displayName, so dead citation slugs get repaired to an article about THIS
    /// building, not another one sharing the legal name.
    static func repairSubject(for building: Building) -> String {
        let addr = (building.address ?? "").trimmingCharacters(in: .whitespaces)
        let boro = (building.borough ?? "").trimmingCharacters(in: .whitespaces)
        let composed = [addr, boro].filter { !$0.isEmpty }.joined(separator: " ")
        return composed.isEmpty ? building.displayName : composed
    }

    private func facadeHint(building: Building, fallbackArchitect: String? = nil) -> (architect: String, subject: String)? {
        var architect = (building.architect ?? "").trimmingCharacters(in: .whitespaces)
        let lower = architect.lowercased()
        if architect.isEmpty || lower == "unknown" || architect == "0" {
            architect = (fallbackArchitect ?? "").trimmingCharacters(in: .whitespaces)
        }
        guard !architect.isEmpty, architect.lowercased() != "unknown", architect != "0" else { return nil }
        let subject: String = {
            if let n = building.name, !n.isEmpty, n != "0" { return n }
            return building.address ?? ""
        }()
        guard !subject.isEmpty else { return nil }
        return (architect, subject)
    }

    /// "LORE" eyebrow with a `[ − ]` / `[ + ]` collapse toggle (dossier idiom).
    @ViewBuilder
    private func loreEyebrow(canToggle: Bool) -> some View {
        if canToggle {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { loreExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    storyLabel
                    Text(loreExpanded ? "[ − ]" : "[ + ]")
                        .font(.appMonospacedCaption(size: 10, weight: .semibold))
                        .tracking(1)
                        .foregroundStyle(AppColors.accent)
                    Spacer()
                }
            }
            .buttonStyle(.plain)
        } else {
            storyLabel
        }
    }

    private var storyLabel: some View {
        Text("THE STORY")
            .font(.appMonospacedCaption(size: 10, weight: .bold))
            .tracking(1.5)
            .foregroundStyle(AppColors.accent)
    }

    private var fallbackContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let error = vm.errorMessage {
                Text(error)
                    .font(.appCaption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.top, 16)
            }
        }
    }

    private func openDirections() {
        guard let lat = vm.building?.latitude, let lng = vm.building?.longitude else { return }
        if let url = URL(string: "maps://?daddr=\(lat),\(lng)&dirflg=w") {
            UIApplication.shared.open(url)
        }
    }

    private func openInMaps() {
        let addr = vm.building?.address ?? address
        let encodedAddress = addr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let urlString = "https://maps.apple.com/?address=\(encodedAddress)"
        if let url = URL(string: urlString) {
            UIApplication.shared.open(url)
        }
    }

    @MainActor
    private func shareBuilding() async {
        guard let building = vm.building else { return }

        // Nothing here touches the network: the sheet has to come up the instant
        // SHARE is tapped. `carouselHero` is the still the carousel already
        // resolved, so the card prints the photo on screen instead of fetching
        // its own — re-running the provider (a Look Around snapshot) is what
        // made sharing take seconds.
        let heroImage: UIImage? = scanPhoto ?? carouselHero

        // The card reads as this sheet cut off mid-scroll: hero, title block,
        // ledger, then three lines of lore and READ MORE…. The link that goes
        // with it is the same one printed in the card's footer.
        // A collected building shares as its sticker (cached cutout only,
        // so this stays instant).
        let isCollected = BuildingCacheService.shared.scannedBuildings.contains {
            $0.bin.replacingOccurrences(of: ".0", with: "") == building.bin.replacingOccurrences(of: ".0", with: "")
        }
        let sticker: UIImage? = isCollected ? await CutoutService.shared.cached(bin: building.bin) : nil
        let card = BuildingShareCard(
            building: building,
            heroImage: heroImage,
            narrative: vm.kitNarrative,
            sticker: sticker
        )
        // Your sticker links to your profile, open on that cutout; anything
        // else links to the building.
        let link: URL = {
            if sticker != nil, let uid = appState.currentUser?.id.uuidString {
                return JinkLink.cutout(userId: uid, bin: building.bin)
            }
            return JinkLink.building(bin: building.bin)
        }()
        SharePresenter.present(
            image: ShareCardRenderer.image(card),
            url: link
        )

        if let userId = appState.currentUser?.id.uuidString {
            let vector: [String: Double]? = building.aestheticProfile.map { p in
                Dictionary(uniqueKeysWithValues: p.all.map { ($0.name.lowercased(), $0.score) })
            }
            try? await AestheticService.shared.insertScanEvent(
                userId: userId,
                buildingBin: building.bin,
                aestheticVector: vector,
                subtype: "share"
            )
            _ = await AestheticService.shared.processProfile(userId: userId)
            await appState.refreshAestheticProfile()
        }
    }
}

// MARK: - Preference Key

struct ScrollOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}




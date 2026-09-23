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
    var asSheet: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    @State private var vm = BuildingInfoViewModel()
    @State private var showAddToList = false
    /// The picture the carousel resolved, kept so SHARE can print the card with
    /// the photo the user is looking at — instantly, and without re-running the
    /// provider (a Look Around snapshot takes seconds).
    @State private var carouselHero: UIImage? = nil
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
    @State private var showRewardToast = false
    @State private var showVerifyScan = false
    @State private var showDossierCoach = false

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    // Top Image Section
                    carouselSection
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(key: ScrollOffsetPreferenceKey.self, value: geo.frame(in: .global).minY)
                            }
                        )
                        .overlay(alignment: .topTrailing) {
                            if asSheet {
                                sheetActionPill
                            }
                        }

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
            .onPreferenceChange(ScrollOffsetPreferenceKey.self) { value in
                scrollOffset = value
            }

            // Header fades in once carousel scrolls off screen (push-nav only)
            if !asSheet {
                headerOverlay
                    .opacity(headerOpacity)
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

            // Reward toast — slides up when the scan earned XP and/or stamps
            if showRewardToast, let rewards = scanRewards, !rewards.isEmpty {
                VStack {
                    Spacer()
                    RewardToast(
                        xpAwarded: rewards.xpAwarded,
                        stampSlugs: rewards.stampSlugs,
                        onTap: {
                            withAnimation { showRewardToast = false }
                            appState.requestedTab = "passport"
                        },
                        onDismiss: {
                            withAnimation { showRewardToast = false }
                        }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: showRewardToast)
                // Sit above the photo banner when both are present
                .zIndex(10)
            }
            // Dossier coach overlay — fires once ever, first time any dossier opens
            if showDossierCoach {
                SpotlightCoachOverlay(
                    surfaceKey: "dossier",
                    steps: [
                        CoachStep(icon: "text.book.closed.fill", title: "Kit's read", body: "The lore block is Kit's take on this building — history, style, and what makes it worth your time."),
                        CoachStep(icon: "hand.thumbsup", title: "Like, pass, or save", body: "LIKE / PASS shapes your aesthetic. WANT wishlists it. SAVE adds it to a list."),
                        CoachStep(icon: "bubble.left.fill", title: "Ask Kit anything", body: "Tap ASK KIT to open a full conversation about this building — materials, history, gossip."),
                    ],
                    isPresented: $showDossierCoach
                )
                .zIndex(20)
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
            AddToListSheet(
                bin: vm.building?.bin ?? bin,
                buildingName: vm.building?.displayName ?? name,
                address: vm.building?.address ?? address,
                aestheticVector: vm.building?.aestheticProfile.map { profile in
                    var dict: [String: Double] = [:]
                    for item in profile.all { dict[item.name.lowercased()] = item.score }
                    return dict
                }
            )
        }
        .sheet(isPresented: $showSimilar) {
            if let building = vm.building {
                SimilarBuildingsView(building: building)
            }
        }
        .sheet(item: $showFilter) { filter in
            FilteredBuildingsView(filter: filter)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .task {
            if let match = scanMatch { vm.loadFromMatch(match) }
            if let lat = latitude, let lng = longitude {
                vm.buildStreetViewUrl(latitude: lat, longitude: lng)
            }
            let userId = appState.currentUser?.id.uuidString
            async let loadTask: () = vm.load(
                bin: bin.isEmpty ? nil : bin,
                name: name, latitude: latitude, longitude: longitude,
                userId: userId
            )
            async let photoTask: () = {
                if !fromScan, let uid = userId, !bin.isEmpty {
                    await vm.fetchUserPhotoUrl(userId: uid, bin: bin)
                }
            }()
            _ = await (loadTask, photoTask)
            // If lat/lng weren't passed in (e.g. from passport/lists), derive
            // Street View URL from the loaded building so the carousel has a
            // fallback when R2 aerials are missing.
            if vm.streetViewUrl == nil,
               let lat = vm.building?.latitude, let lng = vm.building?.longitude {
                vm.buildStreetViewUrl(latitude: lat, longitude: lng)
            }
            await vm.fetchGrokNarrative()
            // Show photo banner if this is a scan with a backend scanId
            if fromScan, scanId != nil {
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
            if SpotlightCoachOverlay.shouldShow("dossier") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    showDossierCoach = true
                }
            }
            if fromScan, let match = scanMatch,
               let userId = appState.currentUser?.id.uuidString {
                processScanTask = Task {
                    // Wait for the scan row insert to actually land —
                    // checkIsNewScan's dedup reads it — with a timeout fallback
                    // in case the write hangs. Replaces the old blind 3s sleep.
                    if let write = ScanRecordService.shared.lastConfirmedWrite {
                        await withTaskGroup(of: Void.self) { group in
                            group.addTask { await write.value }
                            group.addTask { try? await Task.sleep(nanoseconds: 3_000_000_000) }
                            await group.next()
                            group.cancelAll()
                        }
                    } else {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                    }
                    guard !Task.isCancelled else { return }
                    let rewards = await ProgressService.shared.processScan(userId: userId, match: match)
                    await MainActor.run {
                        appState.passportRefreshTrigger += 1
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        if !rewards.isEmpty {
                            scanRewards = rewards
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                                showRewardToast = true
                            }
                        } else {
                            scanRewards = rewards
                        }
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

    private var sectionRule: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.85))
            .frame(height: 1)
            .padding(.vertical, 2)
    }

    private func eyebrow(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.appMonospacedCaption(size: 10, weight: .bold))
            .tracking(2)
            .foregroundStyle(.secondary)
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
    }

    private var carouselCards: [AnyView] {
        var cards: [AnyView] = []

        // Card 1a: scan photo in-memory (fromScan=true)
        if let photo = scanPhoto {
            cards.append(AnyView(
                Image(uiImage: photo)
                    .resizable().aspectRatio(contentMode: .fill)
                    .frame(height: 340).clipped()
            ))
        }
        // Card 1b: user photo URL from DB (fromScan=false)
        if !fromScan {
            if let urlStr = vm.userPhotoUrl, let url = URL(string: urlStr) {
                cards.append(AnyView(
                    CachedAsyncImage(url: url, contentMode: .fill)
                        .frame(height: 380)
                        .clipped()
                ))
            } else if vm.isLoading {
                cards.append(AnyView(imagePlaceholder))
            }
        }
        // Card 2: Google Street View static image
        if let svUrl = vm.streetViewUrl, let url = URL(string: svUrl) {
            cards.append(AnyView(
                CachedAsyncImage(url: url, contentMode: .fill)
                    .frame(height: 380)
                    .clipped()
            ))
        } else if vm.isLoading {
            cards.append(AnyView(imagePlaceholder))
        }
        // Card 3: R2 CDN → heroImageUrl → placeholder (always present)
        let currentBin = vm.building?.bin ?? bin
        let r2Url = URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(currentBin)/0deg_40pitch.jpg")
        let heroUrl = vm.building?.heroImageUrl.flatMap(URL.init)
        cards.append(AnyView(
            LookAroundThumb(
                bin: currentBin,
                name: vm.building?.name,
                address: vm.building?.address,
                borough: vm.building?.borough,
                lat: lat,
                lng: lng,
                architect: vm.building?.architect,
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
        Color(.systemGray5).frame(height: 380)
            .overlay {
                Image(systemName: "building.columns.fill")
                    .font(.appNumericSM)
                    .foregroundStyle(.tertiary)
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
        .background(Color(uiColor: .systemBackground))
        .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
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

            Rectangle().fill(Color.primary.opacity(0.85)).frame(height: 1)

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
                    label: "SAVE",
                    active: false
                ) { showAddToList = true }
            }
        }
        .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
    }

    private var utilityDivider: some View {
        Rectangle().fill(Color.primary.opacity(0.85)).frame(width: 1)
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

    private var sheetActionPill: some View {
        HStack(spacing: 4) {
            Button(action: {
                if let userId = appState.currentUser?.id.uuidString { vm.toggleLike(userId: userId, appState: appState) }
            }) {
                Image(systemName: vm.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    .font(.appSubheadline)
                    .foregroundStyle(vm.isLiked ? AppColors.success : Color.primary)
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel(vm.isLiked ? "Remove like" : "Like")

            Button(action: {
                if let userId = appState.currentUser?.id.uuidString { vm.toggleDislike(userId: userId, appState: appState) }
            }) {
                Image(systemName: vm.isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    .font(.appSubheadline)
                    .foregroundStyle(vm.isDisliked ? AppColors.error : Color.primary)
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel(vm.isDisliked ? "Remove dislike" : "Dislike")

            Button(action: { Task { await shareBuilding() } }) {
                Image(systemName: "square.and.arrow.up")
                    .font(.appSubheadline)
                    .foregroundStyle(Color.primary)
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel("Share")

            Menu {
                Button(action: { showAddToList = true }) {
                    Label("Save to List", systemImage: "list.bullet.below.rectangle")
                }
                Button(action: { showSimilar = true }) {
                    Label("Find Similar Buildings", systemImage: "square.on.square")
                }
                Button(action: { openInMaps() }) {
                    Label("Open in Maps", systemImage: "map")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.appBodyBold)
                    .foregroundStyle(Color.primary)
                    .frame(width: 40, height: 40)
            }
        }
        .padding(.horizontal, 4)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .padding(.trailing, 12)
        .padding(.top, 12)
    }

    private func buildingContent(_ building: Building) -> some View {
        VStack(alignment: .leading, spacing: 14) {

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
                        Text(rewards.xpAwarded > 0 ? "+\(rewards.xpAwarded) XP" : "ALREADY LOGGED")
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

            // ── Quiz redemption ───────────────────────────────────────
            // Only shows up when Kit's proximity bubble sent the user here —
            // never a cold spoiler on a building they haven't been pinged
            // about. Kept regardless of settledAt so the answer still shows
            // after the debt is paid.
            if let miss = QuizMissStore.shared.misses.first(where: {
                $0.bin == building.bin.replacingOccurrences(of: ".0", with: "")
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
                .background(AppColors.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }

            // ── Kit's read (deterministic, map-origin only) ──────────
            // No LLM — composed from the building's own facts via
            // ScoreComponents.kitReadLine. Hidden when there isn't enough
            // grounding to say anything non-hollow.
            if fromMap, let line = kitScore?.kitReadLine(for: building, nearbyLore: nearbyLore) {
                Text("Kit's read: \(line)")
                    .font(.appMonospacedCaption(size: 12, weight: .regular))
                    .foregroundStyle(.primary.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
            }

            // ── Pulse caption (why this building is glowing/lit on the map) ──
            if let pulseCaption {
                Text(pulseCaption.uppercased())
                    .font(.appMonospacedCaption(size: 10, weight: .semibold))
                    .tracking(1)
                    .foregroundStyle(accentColor.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }

            // ── Metadata ledger ──────────────────────────────────────
            let facts = ledgerFacts(building)
            if !facts.isEmpty {
                sectionRule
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
            }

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

            // ── Your passage (prior conversation memory) ─────────────
            if let convo = vm.priorConversation {
                sectionRule
                PriorFragmentCard(
                    conversation: convo,
                    accent: accentColor,
                    onTap: { showPriorConversation = true }
                )
            }

            // ── Lore ─────────────────────────────────────────────────
            sectionRule
            loreSection(building)

            // ── Reading (aesthetic arc) ──────────────────────────────
            sectionRule
            readingSection(building)

            // ── Archival Photos ──────────────────────────────────────
            if building.name != nil || (building.bbl != nil && !building.bbl!.isEmpty) {
                sectionRule
                ArchivalPhotoSection(building: building)
            }

            // ── Actions ──────────────────────────────────────────────
            sectionRule
            utilityStrip(building)

            // Ask Kit — inked block (shared AskMoreButton)
            AskMoreButton(context: .fullBuilding(building: building, perception: scanPerception))
                .environment(appState)
            .sheet(isPresented: $showPriorConversation) {
                if let convo = vm.priorConversation {
                    NavigationStack {
                        SavedConversationDetailView(conversation: convo)
                    }
                }
            }

            Spacer(minLength: 40)
        }
        .padding(.horizontal, 22)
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
        [
            ("ARCHITECT", building.architect),
            ("STYLE", building.style),
            ("MATERIALS", building.materials ?? vm.contributedMaterials),
            ("USE", building.use),
            ("BUILT", building.yearBuilt?.replacingOccurrences(of: ".0", with: "")),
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
                     ? "KIT IS SEARCHING THE WEB…"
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
                    Text("Couldn't reach Kit just now.")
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
                Text("Kit doesn't have anything on this one yet.")
                    .font(.appBody)
                    .foregroundStyle(.secondary)
            }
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
                    eyebrow("Lore")
                    Text(loreExpanded ? "[ − ]" : "[ + ]")
                        .font(.appMonospacedCaption(size: 10, weight: .semibold))
                        .tracking(1)
                        .foregroundStyle(AppColors.accent)
                    Spacer()
                }
            }
            .buttonStyle(.plain)
        } else {
            eyebrow("Lore")
        }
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
        let card = BuildingShareCard(
            building: building,
            heroImage: heroImage,
            narrative: vm.kitNarrative
        )
        SharePresenter.present(
            image: ShareCardRenderer.image(card),
            url: JinkLink.building(bin: building.bin)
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




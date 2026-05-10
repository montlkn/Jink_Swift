import SwiftUI
import Auth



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
    var scanPerception: GrokContext.PerceptionAttributes? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var vm = BuildingInfoViewModel()
    @State private var showAddToList = false
    @State private var showSimilar = false
    @State private var showFilter: BuildingFilter? = nil
    @State private var shareImage: UIImage? = nil
    @State private var showShare = false
    @State private var scrollOffset: CGFloat = 0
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

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView {
                VStack(spacing: 0) {
                    // Top Image Section — tracks scroll offset
                    carouselSection
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(key: ScrollOffsetPreferenceKey.self, value: geo.frame(in: .global).minY)
                            }
                        )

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
            }
            .ignoresSafeArea(edges: .top)
            .onPreferenceChange(ScrollOffsetPreferenceKey.self) { value in
                scrollOffset = value
            }

            // Header fades in once carousel scrolls off screen
            headerOverlay
                .opacity(headerOpacity)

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
        .sheet(isPresented: $showShare) {
            if let img = shareImage {
                ShareSheet(items: [img, "Discover more on jink.app"])
            }
        }
        .sheet(item: $showFilter) { filter in
            FilteredBuildingsView(filter: filter)
        }
        .task {
            if let match = scanMatch { vm.loadFromMatch(match) }
            let lat = latitude ?? preloadedBuilding?.latitude
            let lng = longitude ?? preloadedBuilding?.longitude
            // Build Street View URL immediately if we have a preloaded building
            if let b = preloadedBuilding { vm.buildStreetViewUrl(building: b) }
            let userId = appState.currentUser?.id.uuidString
            async let loadTask: () = vm.load(
                bin: bin.isEmpty ? nil : bin,
                name: name, latitude: lat, longitude: lng,
                userId: userId,
                preloadedBuilding: preloadedBuilding
            )
            async let photoTask: () = {
                if !fromScan, let uid = userId, !bin.isEmpty {
                    await vm.fetchUserPhotoUrl(userId: uid, bin: bin)
                }
            }()
            _ = await (loadTask, photoTask)
            // Build / update Street View URL now that vm.building is populated
            if let b = vm.building { vm.buildStreetViewUrl(building: b) }
            await vm.fetchGrokNarrative()
            // Show photo banner if this is a scan with a backend scanId
            if fromScan, scanId != nil {
                withAnimation { showPhotoBanner = true }
                // Auto-dismiss after 12s — defaults to Keep Private
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                withAnimation { photoBannerDismissed = true }
            }
        }
        .onAppear {
            viewStartTime = Date()
            lastForegroundTime = Date()
            if fromScan, let match = scanMatch,
               let userId = appState.currentUser?.id.uuidString {
                processScanTask = Task {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    guard !Task.isCancelled else { return }
                    await ProgressService.shared.processScan(userId: userId, match: match)
                    await MainActor.run {
                        appState.passportRefreshTrigger += 1
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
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
    }

    // Header is always fully visible — no fading
    private var headerOpacity: Double { 1.0 }

    // MARK: - Subviews

    private var carouselSection: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $vm.carouselPage) {
                ForEach(Array(carouselCards.enumerated()), id: \.offset) { index, card in
                    card.tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: carouselCards.count > 1 ? .automatic : .never))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            LinearGradient(
                colors: [.clear, .black.opacity(0.3), .black.opacity(0.75)],
                startPoint: .center,
                endPoint: .bottom
            ).allowsHitTesting(false)

            if let building = vm.building {
                VStack(alignment: .leading, spacing: 4) {
                    if fromScan {
                        HStack(spacing: 6) {
                            Text("+50 XP")
                                .font(.appCaptionBold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(AppColors.accent, in: Capsule())
                            if let poi = detectedPOI {
                                HStack(spacing: 4) {
                                    Image(systemName: "mappin.circle.fill")
                                        .font(.system(size: 10))
                                    Text("Inside: \(poi)")
                                        .font(.appCaption)
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(.ultraThinMaterial, in: Capsule())
                            }
                        }
                    }
                    Text(building.displayName)
                        .font(.appTitle2.bold())
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 4)
                    if let year = building.yearBuilt, !year.isEmpty {
                        Text("Est. \(year.replacingOccurrences(of: ".0", with: ""))")
                            .font(.appSubheadline)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
                .allowsHitTesting(false)
            }
        }
        .frame(height: 380)
        .clipped()
    }

    private var carouselCards: [AnyView] {
        var cards: [AnyView] = []

        // Card 1a: scan photo in-memory (fromScan=true)
        if let photo = scanPhoto {
            cards.append(AnyView(
                Image(uiImage: photo)
                    .resizable().aspectRatio(contentMode: .fill)
                    .frame(height: 380).clipped()
            ))
        }
        // Card 1b: user photo URL from DB (fromScan=false)
        if !fromScan, let urlStr = vm.userPhotoUrl, let url = URL(string: urlStr) {
            cards.append(AnyView(
                CachedAsyncImage(url: url, contentMode: .fill)
                    .frame(height: 380)
                    .clipped()
            ))
        }
        // Card 2: Google Street View static image
        if let svUrl = vm.streetViewUrl, let url = URL(string: svUrl) {
            cards.append(AnyView(
                CachedAsyncImage(url: url, contentMode: .fill)
                    .frame(height: 380)
                    .clipped()
            ))
        }
        // Card 3: R2 CDN → heroImageUrl → placeholder (always present)
        let currentBin = vm.building?.bin ?? bin
        let r2Url = URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(currentBin)/0deg_40pitch.jpg")
        let heroUrl = vm.building?.heroImageUrl.flatMap(URL.init)
        cards.append(AnyView(
            CachedFirstAvailableImage(urls: [r2Url, heroUrl].compactMap { $0 }, contentMode: .fill) {
                imagePlaceholder
            }
            .frame(height: 380)
            .clipped()
        ))
        return cards
    }

    private var imagePlaceholder: some View {
        Color.gray.opacity(0.15).frame(height: 380)
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: "building.columns.fill")
                        .font(.appNumericSM)
                        .foregroundStyle(.secondary)
                    Text("No image available")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
            }
    }

    private var photoBannerView: some View {
        HStack(spacing: 12) {
            Image(systemName: "camera.fill")
                .font(.appSubheadline)
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text("Save your photo to this scan?")
                    .font(.appSubheadlineSemi)
                    .foregroundStyle(.white)
            }
            Spacer()
            Button("Keep Private") {
                withAnimation { photoBannerDismissed = true }
            }
            .font(.appCaption)
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.white.opacity(0.15), in: Capsule())

            Button("Save") {
                withAnimation { photoBannerDismissed = true }
                if let sid = scanId, let cBin = confirmedBin,
                   let userId = appState.currentUser?.id.uuidString {
                    Task {
                        await ScanAPIService.shared.confirmScan(scanId: sid, confirmedBin: cBin, userId: userId)
                    }
                }
            }
            .font(.appCaptionBold)
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.white, in: Capsule())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 16)
    }

    private var headerOverlay: some View {
        HStack(alignment: .center) {
            // Back pill
            Button(action: { dismiss() }) {
                Image(systemName: "chevron.left")
                    .font(.appBodyBold)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
            }
            .accessibilityLabel("Back")

            Spacer()

            // Action pills
            HStack(spacing: 2) {
                Button(action: {
                    if let userId = appState.currentUser?.id.uuidString { vm.toggleLike(userId: userId, appState: appState) }
                }) {
                    Image(systemName: vm.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .font(.appSubheadline)
                        .foregroundStyle(vm.isLiked ? AppColors.success : .primary)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(vm.isLiked ? "Remove like" : "Like")

                Button(action: {
                    if let userId = appState.currentUser?.id.uuidString { vm.toggleDislike(userId: userId, appState: appState) }
                }) {
                    Image(systemName: vm.isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                        .font(.appSubheadline)
                        .foregroundStyle(vm.isDisliked ? AppColors.error : .primary)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(vm.isDisliked ? "Remove dislike" : "Dislike")

                if fromScan {
                    Button(action: { showWrongBuildingAlert = true }) {
                        Image(systemName: "xmark")
                            .font(.appSubheadline)
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("Report wrong building")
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
                }

                Button(action: { Task { await shareBuilding() } }) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.appSubheadline)
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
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
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: Capsule())
        }
        .padding(.horizontal, 16)
        .padding(.top, (UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.windows.first?.safeAreaInsets.top ?? 56) + 4)
    }

    private func buildingContent(_ building: Building) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Facts grid
            factsGrid(building)

            // Lore section
            loreSection(building)

            // Aesthetic Arc
            VStack(alignment: .leading, spacing: 12) {
                Text("AESTHETIC //")
                    .font(.appMonospacedCaption(size: 12, weight: .bold))
                    .foregroundStyle(AppColors.accent)
                    .padding(.horizontal)

                if let primaryAesthetic = building.primaryAesthetic, !primaryAesthetic.isEmpty {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(AppColors.archetypeColor(for: primaryAesthetic))
                            .frame(width: 10, height: 10)
                        Text(primaryAesthetic.capitalized)
                            .font(.appSubheadlineBold)
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal)
                }

                if let profile = building.aestheticProfile {
                    ArchetypeArcView(profile: profile)
                        .frame(maxWidth: .infinity)
                        .frame(height: 180)
                } else {
                    Text("Aesthetic profile not available for this building.")
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                        .padding(.vertical, 20)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical)

            // Archival Photos — show if building has a name or BBL to search with
            if building.name != nil || (building.bbl != nil && !building.bbl!.isEmpty) {
                archivalPhotosSection(building: building)
            }

            // Ask More
            AskMoreButton(context: .fullBuilding(building: building, perception: scanPerception))
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
    }


    private func factsGrid(_ building: Building) -> some View {
        let facts: [(String, String, String)] = [
            ("hammer.fill", "Architect", building.architect),
            ("paintpalette.fill", "Style", building.style),
            ("shippingbox.fill", "Materials", building.materials ?? vm.contributedMaterials),
            ("building.2.fill", "Use", building.use),
            ("calendar", "Year Built", building.yearBuilt?.replacingOccurrences(of: ".0", with: "")),
        ].compactMap { icon, label, val in
            guard let v = val, !v.isEmpty else { return nil }
            let lower = v.lowercased().trimmingCharacters(in: .whitespaces)
            if lower == "unknown" || lower == "nd" || lower == "not determined" || lower == "n/a" || lower == "0" { return nil }
            return (icon, label, Self.titleCase(v))
        }

        return VStack(spacing: 0) {
            ForEach(Array(facts.enumerated()), id: \.offset) { i, fact in
                Button {
                    showFilter = BuildingFilter(field: fact.1, value: fact.2)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: fact.0)
                            .font(.appSubheadline)
                            .foregroundStyle(AppColors.accent)
                            .frame(width: 22)

                        Text(fact.1.uppercased())
                            .font(.appMicroBold)
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .leading)

                        Text(fact.2)
                            .font(.appSubheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .multilineTextAlignment(.leading)

                        Image(systemName: "chevron.right")
                            .font(.appCaption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if i < facts.count - 1 {
                    Divider().padding(.leading, 50)
                }
            }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { Divider() }
        .overlay(alignment: .top) { Divider() }
    }

    private func cleanStorytelling(_ raw: String) -> String {
        var text = raw

        // Remove Gemini preamble like "Okay, here are..." up to first real paragraph
        if let range = text.range(of: "Option 1", options: .caseInsensitive) {
            let afterOption1 = String(text[range.upperBound...])
            if let opt2 = afterOption1.range(of: "Option 2", options: .caseInsensitive) {
                text = String(afterOption1[..<opt2.lowerBound])
            } else {
                text = afterOption1
            }
        } else if let range = text.range(of: "Okay,", options: .caseInsensitive) {
            if let newline = text[range.upperBound...].firstIndex(of: "\n") {
                text = String(text[text.index(after: newline)...])
            }
        }

        // Strip markdown formatting
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: #"\*([^*]+)\*"#, with: "$1", options: .regularExpression) // *italic*
        text = text.replacingOccurrences(of: #"_([^_]+)_"#, with: "$1", options: .regularExpression)   // _underline_
        text = text.replacingOccurrences(of: #"^#{1,3}\s+"#, with: "", options: .regularExpression)     // # headings
        
        // Strip option headers
        text = text.replacingOccurrences(of: #"Option \d+[:\s]*"#, with: "", options: .regularExpression)
        
        // Strip informal conversational openers
        let informalPrefixes = [
            #"^Hold up,?\s*"#,
            #"^Did you know\s+(that\s+)?"#,
            #"^Fun fact:?\s*"#,
            #"^Get this[—:,]?\s*"#,
            #"^Here'?s the thing[—:,]?\s*"#,
            #"^So,?\s+"#,
        ]
        for pattern in informalPrefixes {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        
        // Strip surrounding quotes
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\"") && text.hasSuffix("\"") {
            text = String(text.dropFirst().dropLast())
        }
        
        // Ensure first character is capitalized after stripping
        if let first = text.first, first.isLowercase {
            text = first.uppercased() + text.dropFirst()
        }
        
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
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
        let fallbackRaw = building.description.map { cleanStorytelling($0) }
        let fallbackCorrupted = fallbackRaw.flatMap { Double($0) } != nil
        let hasFallback = fallbackRaw != nil && (fallbackRaw?.count ?? 0) > 10 && !fallbackCorrupted

        // Never show Gemini fallback while Grok is in-flight — skeleton instead
        let displayText: String?
        if let grok = vm.grokNarrative {
            displayText = grok
        } else if !vm.isGeneratingNarrative && hasFallback {
            displayText = fallbackRaw
        } else {
            displayText = nil
        }

        return VStack(alignment: .leading, spacing: 16) {
            Text("LORE //")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .foregroundStyle(AppColors.accent)

            if vm.isGeneratingNarrative {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.primary.opacity(0.1))
                            .frame(height: 14)
                            .frame(maxWidth: .infinity)
                    }
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.primary.opacity(0.1))
                        .frame(height: 14)
                        .frame(maxWidth: UIScreen.main.bounds.width * 0.6, alignment: .leading)
                }
                .redacted(reason: .placeholder)
            } else if let text = displayText {
                Text(text)
                    .font(.appBody)
                    .lineSpacing(6)
                    .foregroundStyle(.primary)

                HStack(spacing: 4) {
                    if vm.grokNarrative != nil {
                        Image(systemName: "sparkles")
                            .font(.appCaption2)
                            .foregroundStyle(AppColors.accent.opacity(0.7))
                    }
                    Text(vm.grokNarrative != nil ? "AI-researched via Grok" : "Source: NYC Landmarks Preservation Commission")
                        .font(.appCaption2)
                        .foregroundStyle(.tertiary)
                }
            } else {
                Text("No historical records found for this building.")
                    .font(.appBody)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func archivalPhotosSection(building: Building) -> some View {
        ArchivalPhotoSection(building: building)
            .padding(.horizontal)
            .padding(.bottom, 20)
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

        var heroImage: UIImage? = nil
        if let urlStr = building.heroImageUrl, let url = URL(string: urlStr),
           let (data, _) = try? await URLSession.shared.data(from: url) {
            heroImage = UIImage(data: data)
        }

        let card = BuildingShareCard(building: building, heroImage: heroImage)
        let renderer = ImageRenderer(content: card)
        renderer.scale = UIScreen.main.scale
        guard let img = renderer.uiImage else { return }

        shareImage = img
        showShare = true

        if let userId = appState.currentUser?.id.uuidString {
            let vector: [String: Double]? = building.aestheticProfile.map { p in
                Dictionary(uniqueKeysWithValues: p.all.map { ($0.name.lowercased(), $0.score) })
            }
            try? await AestheticService.shared.insertScanEvent(
                userId: userId,
                buildingBbl: building.bbl ?? building.bin,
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




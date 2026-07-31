import SwiftUI
import MapKit

// MARK: - Explore controls
//
// Three pieces:
//
//   KitAskBar      — the ASK KIT search bar, PINNED at the top of the map and
//                    always visible. It is the app's only search entry: typing,
//                    live suggestions, and submitting all live here, so search
//                    is never hidden behind a tap on the orb.
//
//   KitOrbPanel    — the archetype orb anchored bottom-right, plus Kit's
//                    bubble / area-brief card. Tapping it does ONE thing: open
//                    the mood sheet. No search bar, no card growing in place.
//
//   KitSearchSurface — a Google/Apple-Maps-style draggable sheet that only
//                    appears once a search actually returns results. A
//                    collapsible AI writeup sits at the top, then a scrollable
//                    LIST of building results; tapping one navigates to detail.
//
// All search state still lives on `ExploreViewModel`; these views only re-house
// the existing components and report intent back through closures.

/// Same mono-caption loading voice as AskMoreSheet/BuildingInfoView's
/// "KIT IS SEARCHING THE WEB…" line — a single live status line, no skeleton
/// bars — adapted to name the live query. Shared by the pinned KitAskBar and
/// the results surface, so there is never a moment during `isRefining` where
/// neither surface shows any feedback.
struct SearchingStatusLine: View {
    let query: String

    var body: some View {
        Text("SEARCHING — \(query.uppercased())")
            .font(.appMonospacedCaption(size: 10, weight: .bold))
            .tracking(1)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

// MARK: - KitAskBar
//
// The ASK KIT search bar, pinned at the top of the map screen and always
// visible. Previously this was the first section of the card that grew out of
// the orb, so search only existed after a tap on the orb — the single most-used
// control on the map was two taps deep. Now it owns the top edge and the orb
// owns mood only.
//
// Focus is tracked from ExploreSearchBar's own `onFocus` callback rather than a
// `.focused` binding on the wrapper: the TextField holds its own FocusState, so
// an outer binding never reflects the real editing state.

struct KitAskBar: View {
    let vm: ExploreViewModel
    @Binding var searchText: String

    /// Search submitted (return key / suggestion tap).
    let onSearch: () -> Void
    /// Live text changed (quick client-side suggestions / clear).
    let onTextChange: (String) -> Void
    /// Search field gained focus (warm up interpreter, load hint index).
    let onFocus: () -> Void
    /// A suggestion resolved to a real building — open it.
    let onSelectResult: (Building) -> Void
    /// Pan the map to a coordinate.
    let onRecenter: (CLLocationCoordinate2D) -> Void

    @State private var editing = false

    /// Dropdown shows while the user is editing and either the text is empty
    /// (recents-only lane) or long enough to have live suggestions.
    private var showSuggestions: Bool {
        editing && (searchText.isEmpty || searchText.count >= 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("ASK KIT")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .kerning(1.5)
                    .foregroundStyle(.primary)
                    .fixedSize()
                ExploreSearchBar(
                    searchText: $searchText,
                    onSearch: {
                        editing = false
                        onSearch()
                    },
                    onTextChange: onTextChange,
                    onFocus: {
                        editing = true
                        onFocus()
                    }
                )
                .frame(height: 44)
                .background(.thinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 1))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            // A submitted search that hasn't landed results yet (semantic
            // queries have no name-prefix provisional match) shows the same mono
            // status line the results surface uses once it takes over.
            if vm.isRefining {
                SearchingStatusLine(query: searchText)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                    .transition(.opacity)
            } else if showSuggestions {
                Divider().background(Color.primary.opacity(0.12))
                SearchSuggestionsView(
                    vm: vm,
                    query: searchText,
                    onSelectBuilding: { building in
                        // A resolved building suggestion jumps straight to it —
                        // the same as tapping a result row — instead of running a
                        // whole new search for its own name.
                        if let lat = building.latitude, let lng = building.longitude {
                            onRecenter(CLLocationCoordinate2D(latitude: lat, longitude: lng))
                        }
                        editing = false
                        onSelectResult(building)
                    },
                    onSelectQuery: { text in
                        searchText = text
                        editing = false
                        onSearch()
                    }
                )
                .padding(.bottom, 6)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: vm.isRefining)
        .animation(.easeOut(duration: 0.18), value: showSuggestions)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 12, y: 3)
        // Only the card itself takes taps; the map keeps every gesture around it.
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

// MARK: - KitOrbPanel

struct KitOrbPanel: View {
    let aesthetic: AestheticProfile
    let activeMood: JinkMood?

    /// The search / explore view-model — read only to know whether the results
    /// surface currently owns the bottom of the screen.
    let vm: ExploreViewModel

    /// Whether the mood arc is fanned out around the orb. Owned by MapView so
    /// the map's tap-to-dismiss scrim and the pre-quiz nudge can drive it too.
    @Binding var moodArcOpen: Bool
    /// A mood pill was tapped.
    let onPickMood: (JinkMood) -> Void
    /// Active mood cleared.
    let onClearMood: () -> Void
    /// Orb tapped with no aesthetic profile yet (nudge to quiz).
    let onNeedsProfile: () -> Void
    /// Orb tapped while KitSearchSurface is showing results — closes it
    /// (same as the surface's own X) instead of opening the mood sheet on top.
    var onCloseResults: (() -> Void)? = nil

    // Kit bubble — ephemeral line floating above the orb. When `areaBrief` is
    // non-nil the bubble is the brief's hook and tapping it expands the full
    // KitBriefCard in place.
    var bubbleText: String? = nil
    /// Tap on a plain (non-brief) bubble — e.g. open the referenced building.
    var onBubbleTap: (() -> Void)? = nil
    /// CTA treatment (accent ring + slow pulse + manual dismiss) for bubbles
    /// that carry an actual offer, like the discovery route.
    var bubbleEmphasized: Bool = false
    var onBubbleDismiss: (() -> Void)? = nil
    var areaBrief: KitAreaBrief? = nil
    /// Brief card expanded (funnel signal).
    var onBriefExpanded: (() -> Void)? = nil
    /// LOOK FOR line tapped — resolved anchor BIN.
    var onBriefLookFor: ((String) -> Void)? = nil

    @State private var briefOpen = false
    /// Drives the emphasized bubble's slow attention ebb.
    @State private var bubblePulse = false

    /// Whether results exist ANYWHERE — while they do, KitSearchSurface owns
    /// the bottom of the screen and Kit stays quiet.
    private var hasResults: Bool {
        !vm.unifiedHits.isEmpty || !vm.searchResults.isEmpty || !vm.venueHits.isEmpty || !vm.poiOnlyItems.isEmpty
    }

    // Big orb — the bottom-right anchor. ArchetypeOrb reserves size+80 of glow
    // buffer internally; we constrain the badge to size+24 so it sits close to
    // the corner while still letting some halo bleed.
    private let orbSize: CGFloat = 64

    /// Start/stop the slow ebb on the emphasized bubble. A repeatForever
    /// animation must be re-armed from a non-animated base state when the
    /// emphasis flag flips.
    private func updateBubblePulse() {
        if bubbleEmphasized {
            bubblePulse = false
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                bubblePulse = true
            }
        } else {
            withAnimation(.easeOut(duration: 0.2)) { bubblePulse = false }
        }
    }

    var body: some View {
        // spacing 0 + the group's negative bottom padding below: the orb's
        // 120pt frame carries 28pt of invisible glow buffer above the circle,
        // so any positive spacing here parks the bubble ~40pt clear of the orb
        // and it reads as unattached. Pull that buffer back out instead.
        VStack(alignment: .trailing, spacing: 0) {
            // Kit speaking — brief card (expanded) or hook/one-liner bubble.
            // Hidden while the results surface owns the bottom of the screen,
            // and while the mood arc is fanned out over the same space.
            if !hasResults && !moodArcOpen {
                if briefOpen, let brief = areaBrief {
                    KitBriefCard(
                        brief: brief,
                        onLookFor: brief.anchorBin.flatMap { bin in
                            onBriefLookFor.map { handler in { handler(bin) } }
                        },
                        onClose: { briefOpen = false }
                    )
                    .padding(.trailing, 24)
                    .padding(.bottom, -20)   // eat the orb's glow buffer
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottomTrailing)))
                } else if let text = bubbleText {
                    Button {
                        if areaBrief != nil {
                            briefOpen = true
                            onBriefExpanded?()
                        } else {
                            onBubbleTap?()
                        }
                    } label: {
                        KitBubble(
                            text: text,
                            tappable: areaBrief != nil || onBubbleTap != nil,
                            emphasized: bubbleEmphasized
                        )
                    }
                    .buttonStyle(.plain)
                    // Dismiss X is applied BEFORE the pulse scale so it moves
                    // with the bubble instead of floating detached. Every
                    // bubble gets one, not just the emphasized route offer —
                    // an ephemeral line the user can't dismiss just squats on
                    // the map until its timer runs out.
                    .overlay(alignment: .topTrailing) {
                        if let dismiss = onBubbleDismiss {
                            Button(action: dismiss) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20, height: 20)
                                    .background(.regularMaterial, in: Circle())
                                    .overlay(Circle().stroke(Color.primary.opacity(0.12), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .offset(x: 7, y: -7)
                        }
                    }
                    .scaleEffect(bubblePulse ? 1.04 : 1.0, anchor: .bottomTrailing)
                    .padding(.trailing, 24)
                    .padding(.bottom, -20)   // eat the orb's glow buffer
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottomTrailing)))
                    .onAppear { updateBubblePulse() }
                    .onChange(of: bubbleEmphasized) { _, _ in updateBubblePulse() }
                }
            }

            HStack(spacing: 10) {
                if let mood = activeMood {
                    moodPill(mood)
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
                orbButton
            }
            .padding(.trailing, 16)
        }
        .animation(.easeOut(duration: 0.3), value: bubbleText)
        .animation(.easeOut(duration: 0.18), value: moodArcOpen)
        .animation(.easeOut(duration: 0.25), value: briefOpen)
        .onChange(of: areaBrief) { _, newVal in
            // A new (or cleared) brief resets the expansion.
            if newVal == nil { briefOpen = false }
        }
        // Bottom padding matches layerControlsToolbar's 24pt, minus the 12pt of
        // glow buffer orbButton contributes to the layout — so the orb's VISIBLE
        // circle bottom-edge lines up with the LAYERS/recenter buttons' bottom
        // edge instead of sitting 10pt lower. (orbButton frames at orbSize+56 =
        // 28pt of buffer per side, then pulls 16 back with negative padding, so
        // it still occupies 12pt beyond the circle — the number this assumes.)
        .padding(.bottom, 12)
        .animation(.easeOut(duration: 0.25), value: activeMood)
    }

    // MARK: orb

    private var orbButton: some View {
        ArchetypeOrb(
            aesthetic: aesthetic,
            size: orbSize,
            tapAction: {
                if hasResults {
                    // Results own the screen — treat the orb as the results
                    // surface's close button rather than a dead control.
                    onCloseResults?()
                    return
                }
                if aesthetic.dominant == nil {
                    // No signal yet — nudge toward the quiz instead of opening
                    // an empty mood panel.
                    onNeedsProfile()
                    return
                }
                moodArcOpen.toggle()
            },
            animatedGlow: false
        )
        // ArchetypeOrb reserves size+80 internally for a 30-radius blur halo.
        // Constraining it to size+24 clipped the halo mid-blur, so the orb read
        // as a fuzzy smear cut off by the screen edge rather than a sphere.
        // Give the halo most of its room back, then pull the extra out of the
        // layout with negative padding so the visible circle stays exactly where
        // it was against the LAYERS row and the trailing margin.
        .frame(width: orbSize + 56, height: orbSize + 56)
        // Centre-aligned so the arc's origin is the orb's own centre. Applied
        // before the negative padding so the geometry doesn't shift with it.
        .overlay(alignment: .center) {
            MoodArcPills(isOpen: moodArcOpen) { mood in
                moodArcOpen = false
                onPickMood(mood)
            }
        }
        .padding(.trailing, -16)
        .padding(.bottom, -16)
        .accessibilityLabel("Kit — pick a mood")
    }

    // MARK: collapsed mood pill

    private func moodPill(_ mood: JinkMood) -> some View {
        Button(action: onClearMood) {
            HStack(spacing: 6) {
                Text("MOOD")
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                Text(mood.label)
                    .font(.appFootnote)
                    .foregroundStyle(.primary)
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary, Color.primary.opacity(0.12))
            }
            .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear \(mood.label) mood")
    }
}
// MARK: - KitSearchSurface
//
// The results container. Appears once a search returns results. It carries NO
// search field of its own: KitAskBar is pinned at the top of the map and is
// always visible, so a second field here would be the same control twice on one
// screen. Hand-rolled drag container (NOT a system `.sheet`) so the map stays
// interactive behind it.

struct KitSearchSurface: View {
    let vm: ExploreViewModel
    let photosByBin: [String: String]
    @Binding var searchText: String
    /// Pan the map to a tapped result and open its detail.
    let onSelect: (Building) -> Void
    let onRecenter: (CLLocationCoordinate2D) -> Void
    /// Dismiss the sheet (clears search).
    let onClose: () -> Void

    enum Detent { case carousel, half, full }

    // Lands on `.carousel` — map fully visible, pins doing the work — and the
    // user pulls up for the full list. Matches the Google/Apple Maps pattern
    // the redesign is targeting instead of immediately covering the map.
    @State private var detent: Detent = .carousel
    @State private var dragOffset: CGFloat = 0
    @State private var aiExpanded = true

    private let grabberHeight: CGFloat = 22

    /// The dead-end Grok block shows ONLY when a search came up thin AND the
    /// grounded writeup actually has something to say — the unified backend's
    /// deterministic header covers the normal case, so JINK AI never appears
    /// alongside a healthy results list.
    private var hasGrok: Bool { !vm.grokLiveText.isEmpty || vm.grokLiveStreaming }
    private var resultCount: Int {
        if !vm.unifiedHits.isEmpty { return vm.unifiedHits.count }
        if !vm.searchResults.isEmpty { return vm.searchResults.count }
        if !vm.venueHits.isEmpty { return vm.venueHits.count }
        return vm.poiOnlyItems.count
    }

    var body: some View {
        GeometryReader { geo in
            let maxH = geo.size.height
            let targetHeight = height(for: detent, maxH: maxH)
            // The carousel detent gets its own small floor — the blanket 30%-
            // of-screen floor used by half/full would override its whole
            // point (a short strip that keeps the map visible above it).
            let minH: CGFloat = detent == .carousel ? carouselHeight * 0.7 : maxH * 0.30
            let resolved = max(minH, min(maxH, targetHeight - dragOffset))

            VStack(spacing: 0) {
                grabber
                header
                // Mono status line while a search is in flight — the same
                // "SEARCHING — <query>" voice used by AskMoreSheet/
                // BuildingInfoView, so this reads as the app's one loading
                // idiom instead of a bare progress bar.
                if vm.isRefining {
                    searchingStatusLine
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
                if detent == .carousel {
                    // Map fully visible above; a short strip of result cards
                    // below, pins doing the rest of the work.
                    carousel
                        .padding(.bottom, 12)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if let header = vm.searchHeader, !header.isEmpty {
                                Text(header)
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                            }
                            if hasGrok {
                                aiBlock
                            }
                            SearchFacetChips(vm: vm, center: vm.loadCenter)
                            KitResultsList(
                                vm: vm,
                                photosByBin: photosByBin,
                                onSelect: onSelect,
                                onRecenter: onRecenter
                            )
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 28)
                    }
                }
            }
            .frame(height: resolved, alignment: .top)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.primary.opacity(0.10), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.14), radius: 14, y: -3)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .animation(.spring(response: 0.36, dampingFraction: 0.86), value: detent)
            .animation(.interactiveSpring(response: 0.3, dampingFraction: 0.9), value: dragOffset)
        }
        .ignoresSafeArea(edges: .bottom)
    }

    private var grabber: some View {
        Capsule()
            .fill(Color.primary.opacity(0.22))
            .frame(width: 38, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: grabberHeight)
            .contentShape(Rectangle())
            .gesture(dragGesture)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("ASK KIT")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .kerning(1.5)
                .foregroundStyle(.primary)
            Text("\(resultCount)")
                .font(.appMonoCaption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    /// Same mono-caption loading voice as AskMoreSheet/BuildingInfoView's
    /// "KIT IS SEARCHING THE WEB…" line — a single live status line, no
    /// skeleton bars, adapted here to name the live query.
    private var searchingStatusLine: some View {
        SearchingStatusLine(query: searchText)
    }

    private var aiBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { aiExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.appCaptionSemi)
                        .foregroundStyle(AppColors.accent)
                    Text("JINK AI")
                        .font(.appMicroBold)
                        .foregroundStyle(AppColors.accent)
                        .kerning(1.5)
                    Spacer()
                    if vm.grokLiveStreaming {
                        ProgressView().scaleEffect(0.6).tint(.secondary)
                    } else {
                        Image(systemName: aiExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)

            if aiExpanded {
                GrokLivePanel(text: vm.grokLiveText, isStreaming: vm.grokLiveStreaming)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    /// Fixed height for the carousel detent — grabber + header + search bar +
    /// one row of compact cards, tall enough to read a title/thumb but short
    /// enough that most of the map stays visible above it (the Google/Apple
    /// Maps pattern: pins do the work, the sheet is a strip at the bottom).
    private let carouselHeight: CGFloat = 230

    private func height(for d: Detent, maxH: CGFloat) -> CGFloat {
        switch d {
        case .carousel: return carouselHeight
        case .half: return maxH * 0.5
        case .full: return maxH * 0.9
        }
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { v in dragOffset = v.translation.height }
            .onEnded { v in
                let velocity = v.predictedEndTranslation.height
                dragOffset = 0
                if velocity < -60 {
                    // Swipe up: carousel -> half -> full.
                    detent = (detent == .carousel) ? .half : .full
                } else if velocity > 60 {
                    // Swipe down: full -> half -> carousel -> close.
                    switch detent {
                    case .full: detent = .half
                    case .half: detent = .carousel
                    case .carousel: onClose()
                    }
                }
            }
    }

    /// Compact horizontal strip for the carousel detent — EVERY hit type,
    /// not just buildings, so a lore/venue-heavy result set (e.g. "something
    /// spooky") doesn't show a near-empty strip under a header that says
    /// "40" results. Reuses the same row family + tap dispatch as the full
    /// list (`UnifiedHitRow` / `handleUnifiedHitTap`), just width-capped.
    private var carousel: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !vm.unifiedHits.isEmpty {
                    ForEach(vm.unifiedHits) { hit in
                        UnifiedHitRow(hit: hit, vm: vm, photosByBin: photosByBin) {
                            handleUnifiedHitTap(hit, vm: vm, onSelect: onSelect, onRecenter: onRecenter)
                        }
                        .frame(width: 280)
                    }
                } else {
                    ForEach(vm.searchResults) { building in
                        let cleanBin = building.bin.replacingOccurrences(of: ".0", with: "")
                        Button {
                            if let lat = building.latitude, let lng = building.longitude {
                                onRecenter(CLLocationCoordinate2D(latitude: lat, longitude: lng))
                            }
                            onSelect(building)
                        } label: {
                            DossierBuildingRow(
                                building: building,
                                distanceM: distanceMeters(to: building, from: vm.loadCenter),
                                userPhotoUrl: photosByBin[cleanBin]
                            )
                            .padding(8)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .frame(width: 280)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

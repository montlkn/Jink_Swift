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

/// Indeterminate progress: an orange segment sweeping along a hairline.
/// One repeating animation, no per-frame state.
struct SearchProgressLine: View {
    @State private var run = false

    var body: some View {
        GeometryReader { g in
            Rectangle()
                .fill(LinearGradient(colors: [AppColors.accent.opacity(0), AppColors.accent, AppColors.accent.opacity(0)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: g.size.width * 0.35, height: 2)
                .offset(x: run ? g.size.width : -g.size.width * 0.35)
        }
        .frame(height: 2)
        .clipped()
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { run = true }
        }
        .allowsHitTesting(false)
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
    /// Bump to focus the search field (the map's Kit orb).
    var focusTrigger: Int = 0

    @Environment(AppState.self) private var appState
    @State private var editing = false
    /// What's in the field right now. `searchText` only updates on submit.
    @State private var liveText = ""

    /// A leading @ searches people instead of places.
    private var isPeopleQuery: Bool { liveText.hasPrefix("@") }

    /// Dropdown shows while the user is editing and either the text is empty
    /// (recents-only lane) or long enough to have live suggestions.
    private var showSuggestions: Bool {
        editing && (searchText.isEmpty || searchText.count >= 2)
    }

    var body: some View {
        // Google Maps-style: the bar keeps a fixed place in the layout and
        // everything under it (suggestions, status) floats OVER the chips
        // and the map instead of pushing them down.
        barRow
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { barBackground }
            .overlay(Rectangle().stroke(AppColors.ink.primary.opacity(0.22), lineWidth: 1))
            // Still working: a thin orange line runs along the bar's bottom
            // edge, the way a browser shows a page loading.
            .overlay(alignment: .bottom) {
                if vm.isRefining { SearchProgressLine().transition(.opacity) }
            }
            .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
            // Only the card itself takes taps; the map keeps every gesture around it.
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                dropdown
                    .fixedSize(horizontal: false, vertical: true)
                    .alignmentGuide(.bottom) { $0[.top] - 6 }
            }
            .animation(.easeInOut(duration: 0.2), value: vm.isRefining)
            .animation(.easeOut(duration: 0.18), value: showSuggestions)
            .onChange(of: editing) { _, now in vm.searchEditing = now }
    }

    /// Lighter than a solid card: paper over frosted glass.
    private var barBackground: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Rectangle().fill(AppColors.paper.card.opacity(0.6))
        }
    }

    private var barRow: some View {
        HStack(spacing: 10) {
            // Tester-notes bar: orange mono label, then the query.
            Text("SEARCH KIT")
                .font(.appMonospacedCaption(size: 10, weight: .semibold))
                .kerning(1.3)
                .foregroundStyle(AppColors.accent)
                .fixedSize()
            ExploreSearchBar(
                searchText: $searchText,
                onSearch: {
                    // An @ query is answered by the People lane, not Kit.
                    guard !isPeopleQuery else { return }
                    editing = false
                    onSearch()
                },
                onTextChange: { text in
                    // Only track live text around an @ query, so ordinary
                    // typing doesn't redraw this bar on every key.
                    if text.hasPrefix("@") || liveText.hasPrefix("@") { liveText = text }
                    guard !text.hasPrefix("@") else { return }
                    onTextChange(text)
                },
                onFocus: {
                    editing = true
                    onFocus()
                },
                onBlur: { editing = false },
                focusTrigger: focusTrigger
            )
            .frame(height: 24)
        }
        .padding(.horizontal, 12)
        // 12, not 8: a thinner bar was hard to hit with a thumb.
        .padding(.vertical, 12)

    }

    /// Status line or suggestions, in their own floating panel.
    @ViewBuilder
    private var dropdown: some View {
        let content = VStack(alignment: .leading, spacing: 0) {
            // A submitted search that hasn't landed results yet (semantic
            // queries have no name-prefix provisional match) shows the same mono
            // status line the results surface uses once it takes over.
            if vm.isRefining && vm.unifiedHits.isEmpty {
                SearchingStatusLine(query: searchText)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                    .transition(.opacity)
            } else if vm.searchFoundNothing && !vm.kitLiveStreaming && vm.kitLiveText.isEmpty
                        && !searchText.isEmpty && !editing {
                Text("NOTHING FOUND. TRY A NAME, AN ADDRESS OR A TOPIC.")
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(AppColors.ink.secondary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                    .transition(.opacity)
            } else if editing && isPeopleQuery {
                PeopleSuggestionsLane(query: liveText) { person in
                    editing = false
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    appState.presentedProfile = ProfileRoute(id: person.id)
                }
                .padding(.bottom, 6)
                .transition(.opacity)
            } else if showSuggestions {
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
        if (vm.isRefining && vm.unifiedHits.isEmpty) || showSuggestions || (editing && isPeopleQuery)
            || (vm.searchFoundNothing && !vm.kitLiveStreaming && vm.kitLiveText.isEmpty
                && !editing && !searchText.isEmpty) {
            content
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { barBackground }
                .overlay(Rectangle().stroke(AppColors.ink.primary.opacity(0.25), lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 10, y: 3)
        }
    }
}

// MARK: - KitOrbPanel

struct KitOrbPanel: View {
    let aesthetic: AestheticProfile

    /// The search / explore view-model — read only to know whether the results
    /// surface currently owns the bottom of the screen.
    let vm: ExploreViewModel

    /// Orb tap. Opens the Passport.
    let onOrbTap: () -> Void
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
        !vm.unifiedHits.isEmpty || !vm.searchResults.isEmpty || !vm.venueHits.isEmpty || !vm.poiOnlyItems.isEmpty || !vm.spotHits.isEmpty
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
            if !hasResults {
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
                orbButton
            }
            .padding(.trailing, 16)
        }
        .animation(.easeOut(duration: 0.3), value: bubbleText)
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
                // The orb is you: it opens your Passport. No quiz yet is
                // handled there (the orb offers it).
                onOrbTap()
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
        .padding(.trailing, -16)
        .padding(.bottom, -16)
        .accessibilityLabel("Kit — start a jink")
    }

    // MARK: collapsed mood pill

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
    /// Marks a tapped result as the selected map pin.
    var onSelectPin: ((UnifiedHit) -> Void)? = nil
    /// Dismiss the sheet (clears search).
    let onClose: () -> Void

    enum Detent { case peek, half, full }

    // Lands on `.peek` — map fully visible, pins doing the work — and the
    // user pulls up for the full list. Matches the Google/Apple Maps pattern
    // the redesign is targeting instead of immediately covering the map.
    //
    // All three detents render the SAME vertical list; only the height
    // changes. The old `.carousel` detent swapped in a horizontal card strip,
    // which meant dragging up didn't grow the list — it replaced one UI with a
    // different one. That read as two separate search surfaces.
    @State private var detent: Detent = .peek
    @State private var dragOffset: CGFloat = 0
    @State private var aiExpanded = true

    private let grabberHeight: CGFloat = 22

    /// The dead-end Grok block shows ONLY when a search came up thin AND the
    /// grounded writeup actually has something to say — the unified backend's
    /// deterministic header covers the normal case, so JINK AI never appears
    /// alongside a healthy results list.
    private var hasKitLive: Bool { !vm.kitLiveText.isEmpty || vm.kitLiveStreaming }
    private var resultCount: Int {
        if !vm.unifiedHits.isEmpty { return vm.unifiedHits.count + vm.spotHits.count }
        if !vm.searchResults.isEmpty { return vm.searchResults.count }
        if !vm.venueHits.isEmpty { return vm.venueHits.count }
        return vm.poiOnlyItems.count
    }

    var body: some View {
        GeometryReader { geo in
            let maxH = geo.size.height
            let targetHeight = height(for: detent, maxH: maxH)
            // The peek detent gets its own small floor — the blanket 30%-
            // of-screen floor used by half/full would override its whole
            // point (a short strip that keeps the map visible above it).
            let minH: CGFloat = detent == .peek ? peekHeight * 0.7 : maxH * 0.30
            let resolved = max(minH, min(maxH, targetHeight - dragOffset))

            VStack(spacing: 0) {
                // Grabber + header are ONE drag handle. The grabber alone was
                // a 22pt strip, which is why the sheet felt stuck.
                VStack(spacing: 0) {
                    grabber
                    header
                }
                .contentShape(Rectangle())
                .gesture(dragGesture(maxH: maxH))
                // Mono status line while a search is in flight — the same
                // "SEARCHING — <query>" voice used by AskMoreSheet/
                // BuildingInfoView, so this reads as the app's one loading
                // idiom instead of a bare progress bar.
                if vm.isRefining {
                    searchingStatusLine
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        // The header/facets/AI block are context ABOUT the
                        // result set — at peek height they'd eat the whole
                        // sheet and push every actual result out of view, so
                        // they only appear once the user has pulled up.
                        // Kit's take leads whenever there is one, at every
                        // height: for a topic search it IS the answer.
                        if hasKitLive {
                            aiBlock
                        }
                        if detent != .peek {
                            if let header = vm.searchHeader, !header.isEmpty {
                                Text(header)
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                            }
                            SearchFacetChips(vm: vm, center: vm.loadCenter)
                        }
                        KitResultsList(
                            vm: vm,
                            photosByBin: photosByBin,
                            onSelect: onSelect,
                            // Drop to peek so the pin the camera just flew
                            // to is not under the sheet.
                            onRecenter: { c in
                                detent = .peek
                                onRecenter(c)
                            },
                            onSelectPin: onSelectPin
                        )
                    }
                    .padding(.horizontal, 16)
                    // Clears the system tab bar + home indicator. The sheet
                    // deliberately extends its material behind that chrome
                    // (`.ignoresSafeArea` below), so without this inset the
                    // bottom ~83pt of content renders underneath it. 96 is the
                    // clearance MapKitView already uses for the same chrome.
                    .padding(.bottom, tabBarClearance)
                }
                // Below full height the list doesn't scroll: a drag anywhere on
                // the sheet moves the sheet, like Google Maps. At full height
                // the list scrolls and the header is the handle.
                .scrollDisabled(detent != .full)
                .simultaneousGesture(dragGesture(maxH: maxH), including: detent == .full ? .subviews : .all)
            }
            .frame(height: resolved, alignment: .top)
            .frame(maxWidth: .infinity)
            // The app's own surface: paper, a hairline top edge, hard corners.
            .background(AppColors.paper.background, in: Rectangle())
            .overlay(alignment: .top) {
                Rectangle().fill(AppColors.ink.hairline).frame(height: 1)
            }
            .shadow(color: .black.opacity(0.12), radius: 14, y: -3)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .animation(.spring(response: 0.36, dampingFraction: 0.86), value: detent)
            .animation(.interactiveSpring(response: 0.3, dampingFraction: 0.9), value: dragOffset)
        }
        .ignoresSafeArea(edges: .bottom)
    }

    private var grabber: some View {
        Rectangle()
            .fill(AppColors.ink.hairline)
            .frame(width: 36, height: 4)
            .frame(maxWidth: .infinity)
            .frame(height: grabberHeight)
    }

    /// Same header as every sheet: a mono kind line, the query as the title.
    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("RESULTS · \(resultCount)")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(AppColors.accent)
                Text(searchText.isEmpty ? "Results" : searchText.prefix(1).uppercased() + searchText.dropFirst())
                    .font(.appTitle3)
                    .foregroundStyle(AppColors.ink.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer()
            // The only way to close results. The sheet can't be swiped away.
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(AppColors.ink.secondary)
                    .frame(width: 32, height: 32)
                    .overlay(Rectangle().stroke(AppColors.ink.hairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close results")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    /// Same mono-caption loading voice as AskMoreSheet/BuildingInfoView's
    /// "KIT IS SEARCHING THE WEB…" line — a single live status line, no
    /// skeleton bars, adapted here to name the live query.
    private var searchingStatusLine: some View {
        SearchingStatusLine(query: searchText)
    }

    /// A place named in Kit's take: same as tapping its row.
    private func openCitedPlace(_ hit: UnifiedHit) {
        handleUnifiedHitTap(hit, vm: vm, onSelect: onSelect,
                            onRecenter: { c in detent = .peek; onRecenter(c) },
                            onSelectPin: onSelectPin)
    }

    private var aiBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { aiExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("KIT'S TAKE")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .foregroundStyle(AppColors.accent)
                        .tracking(1.5)
                    Spacer()
                    if vm.kitLiveStreaming {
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
                KitLivePanel(text: vm.kitLiveText, isStreaming: vm.kitLiveStreaming,
                             places: vm.kitLivePlaces, onOpenPlace: openCitedPlace)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
        }
        .dossierPlate()
    }

    /// System tab bar (~49pt) + home indicator (~34pt), rounded up. The sheet
    /// draws its material behind both, so every content edge needs this back.
    /// Matches the 96pt clearance MapKitView uses to lift map attribution.
    private let tabBarClearance: CGFloat = 96

    /// Fixed height for the peek detent: grabber + header + TWO full result
    /// rows + the tab-bar clearance. Sized off the row geometry rather than a
    /// round number so two rows are genuinely readable — the previous 230pt
    /// left ~90pt of usable space for rows wanting a 64pt thumb plus text.
    private var peekHeight: CGFloat {
        grabberHeight + headerHeight + (resultRowHeight * 2) + tabBarClearance
    }

    private let headerHeight: CGFloat = 46
    /// 72pt thumb + 8pt card padding top/bottom + 8pt inter-row spacing.
    private let resultRowHeight: CGFloat = 96

    private func height(for d: Detent, maxH: CGFloat) -> CGFloat {
        switch d {
        case .peek: return min(peekHeight, maxH * 0.45)
        case .half: return maxH * 0.55
        case .full: return maxH * 0.92
        }
    }

    /// Snaps to whichever detent is nearest where the fling would land, so
    /// one strong swipe can go peek -> full. Never closes: the X does that.
    private func dragGesture(maxH: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { v in dragOffset = v.translation.height }
            .onEnded { v in
                let projected = height(for: detent, maxH: maxH) - v.predictedEndTranslation.height
                dragOffset = 0
                detent = [Detent.peek, .half, .full].min {
                    abs(height(for: $0, maxH: maxH) - projected) < abs(height(for: $1, maxH: maxH) - projected)
                } ?? detent
            }
    }

}

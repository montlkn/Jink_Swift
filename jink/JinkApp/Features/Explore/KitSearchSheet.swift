import SwiftUI
import MapKit

// MARK: - Orb-centric Explore controls
//
// The persistent browse bottom-sheet is gone. Two pieces replace it:
//
//   KitOrbPanel    — a big archetype orb anchored bottom-right. Collapsed it's
//                    JUST the orb (Kit). Tap it and it grows IN PLACE into a
//                    compact card: a search bar at the TOP, then the mood panel.
//                    Everything "lives inside the orb" — there is no sheet to
//                    browse. Picking a mood or running a search collapses it.
//
//   KitResultsSheet — a Google/Apple-Maps-style draggable sheet that only
//                    appears once a search actually returns results. A
//                    collapsible AI writeup sits at the top, then a scrollable
//                    LIST of building results; tapping one navigates to detail.
//
// All search state still lives on `ExploreViewModel`; these views only re-house
// the existing components and report intent back through closures.

// MARK: - KitOrbPanel

struct KitOrbPanel: View {
    let aesthetic: AestheticProfile
    let activeMood: JinkMood?

    @Binding var searchText: String

    /// The search / explore view-model — drives results display inline.
    let vm: ExploreViewModel
    /// Pre-fetched user photos keyed by clean BIN.
    var photosByBin: [String: String] = [:]
    /// A result row was tapped — open its detail.
    let onSelectResult: (Building) -> Void
    /// Pan the map to a coordinate (used by result rows).
    let onRecenter: (CLLocationCoordinate2D) -> Void

    /// Search submitted (return key / explicit search).
    let onSearch: () -> Void
    /// Live text changed (quick client-side suggestions / clear).
    let onTextChange: (String) -> Void
    /// Search field gained focus (warm up interpreter, load hint index).
    let onFocus: () -> Void
    /// A mood was picked.
    let onPickMood: (JinkMood) -> Void
    /// Active mood cleared.
    let onClearMood: () -> Void
    /// Orb tapped with no aesthetic profile yet (nudge to quiz).
    let onNeedsProfile: () -> Void

    @State private var expanded = false
    @State private var aiExpanded = true
    @FocusState private var fieldFocused: Bool

    private var hasResults: Bool {
        !vm.searchResults.isEmpty || !vm.venueHits.isEmpty || !vm.poiOnlyItems.isEmpty
    }
    private var hasGrok: Bool { !vm.grokLiveText.isEmpty || vm.grokLiveStreaming }

    private var resultCount: Int {
        if !vm.searchResults.isEmpty { return vm.searchResults.count }
        if !vm.venueHits.isEmpty { return vm.venueHits.count }
        return vm.poiOnlyItems.count
    }

    // Big orb — the bottom-right anchor. ArchetypeOrb reserves size+80 of glow
    // buffer internally; we constrain the badge to size+24 so it sits close to
    // the corner while still letting some halo bleed.
    private let orbSize: CGFloat = 64

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            if expanded {
                // Full-width search surface — no longer a small bottom-right
                // popover. Spans the screen with standard 16pt side margins so
                // the search field and mood rows have real room.
                expandedCard
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(spacing: 10) {
                if !expanded, let mood = activeMood {
                    moodPill(mood)
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
                orbButton
            }
            .padding(.trailing, 16)
        }
        // Bottom padding matches layerControlsToolbar's 24pt, minus the 12pt of
        // glow buffer baked into orbButton's (orbSize+24) frame — so the orb's
        // VISIBLE circle bottom-edge lines up with the LAYERS/recenter buttons'
        // bottom edge instead of sitting 10pt lower.
        .padding(.bottom, 12)
        .animation(.spring(response: 0.4, dampingFraction: 0.82), value: expanded)
        .animation(.easeOut(duration: 0.25), value: activeMood)
        .onChange(of: hasResults) { _, newValue in
            // When results clear (text erased), reset AI expanded for next search.
            if !newValue { aiExpanded = true }
        }
    }

    // MARK: orb

    private var orbButton: some View {
        ArchetypeOrb(
            aesthetic: aesthetic,
            size: orbSize,
            tapAction: {
                if aesthetic.dominant == nil && !expanded {
                    // No signal yet — nudge toward the quiz instead of opening
                    // an empty mood panel.
                    onNeedsProfile()
                    return
                }
                if expanded { fieldFocused = false }
                expanded.toggle()
            },
            animatedGlow: false
        )
        .frame(width: orbSize + 24, height: orbSize + 24)
        .accessibilityLabel(expanded ? "Close Kit" : "Open Kit — search and mood")
    }

    // MARK: expanded card

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header + search bar are always pinned at top
            VStack(alignment: .leading, spacing: 14) {
                header
                searchField
            }
            .padding(16)

            if hasResults {
                // Results section — scrollable, capped at ~50% screen height so
                // the orb + search bar always remain visible above.
                Divider().background(Color.primary.opacity(0.12)).padding(.horizontal, 16)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if hasGrok {
                            aiBlock
                                .padding(.horizontal, 16)
                        }
                        SearchFacetChips(vm: vm, center: vm.loadCenter)
                        KitResultsList(
                            vm: vm,
                            photosByBin: photosByBin,
                            onSelect: onSelectResult,
                            onRecenter: onRecenter
                        )
                        .padding(.horizontal, 16)
                    }
                    .padding(.top, 12)
                    .padding(.bottom, 16)
                }
                .frame(maxHeight: UIScreen.main.bounds.height * 0.45)
            } else {
                // No results yet — show mood picker
                Divider().background(Color.primary.opacity(0.12)).padding(.horizontal, 16)
                moodSection.padding(16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 16, y: 4)
    }

    // MARK: AI block (collapsible, matches KitResultsSheet style)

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

    private var header: some View {
        HStack(spacing: 8) {
            Text(hasResults ? "RESULTS" : "ASK KIT")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .kerning(1.5)
                .foregroundStyle(.primary)
            if hasResults {
                Text("\(resultCount)")
                    .font(.appMonoCaption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let mood = activeMood {
                Button(action: onClearMood) {
                    HStack(spacing: 4) {
                        Text(mood.label)
                            .font(.appCaption2)
                            .foregroundStyle(AppColors.accent)
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(AppColors.accent.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
            } else if let dom = aesthetic.dominant {
                Text(dom.name)
                    .font(.appCaption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var searchField: some View {
        ExploreSearchBar(
            searchText: $searchText,
            onSearch: {
                onSearch()
                // Keep panel open — results appear inline below the search bar.
                fieldFocused = false
            },
            onTextChange: onTextChange,
            onFocus: onFocus
        )
        .focused($fieldFocused)
        .frame(height: 44)
        .background(.thinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 1))
    }

    private var moodSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("IN THE MOOD FOR")
                .font(.appMonospacedCaption(size: 10, weight: .bold))
                .kerning(1.0)
                .foregroundStyle(.secondary)
            ForEach(JinkMood.allCases) { mood in
                let active = activeMood == mood
                Button {
                    onPickMood(mood)
                    expanded = false
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mood.label)
                            .font(.appSubheadlineSemi)
                            .foregroundStyle(AppColors.accent)
                        Text(mood.hint)
                            .font(.appCaption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .background(AppColors.accent.opacity(active ? 0.16 : 0.06), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(AppColors.accent.opacity(active ? 0.35 : 0.16), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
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

// MARK: - KitResultsSheet
//
// Appears only when a search returns results. Hand-rolled drag container (NOT a
// system `.sheet`) so the map stays interactive behind it. A collapsible AI
// writeup sits at the top, then a vertical list of building results.

struct KitResultsSheet: View {
    let vm: ExploreViewModel
    let photosByBin: [String: String]
    /// Pan the map to a tapped result and open its detail.
    let onSelect: (Building) -> Void
    let onRecenter: (CLLocationCoordinate2D) -> Void
    /// Dismiss the sheet (clears search).
    let onClose: () -> Void

    enum Detent { case half, full }

    @State private var detent: Detent = .half
    @State private var dragOffset: CGFloat = 0
    @State private var aiExpanded = true

    private let grabberHeight: CGFloat = 22

    private var hasGrok: Bool { !vm.grokLiveText.isEmpty || vm.grokLiveStreaming }
    private var resultCount: Int {
        if !vm.searchResults.isEmpty { return vm.searchResults.count }
        if !vm.venueHits.isEmpty { return vm.venueHits.count }
        return vm.poiOnlyItems.count
    }

    var body: some View {
        GeometryReader { geo in
            let maxH = geo.size.height
            let targetHeight = height(for: detent, maxH: maxH)
            let minH = maxH * 0.30
            let resolved = max(minH, min(maxH, targetHeight - dragOffset))

            VStack(spacing: 0) {
                grabber
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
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
            Text("RESULTS")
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

    private func height(for d: Detent, maxH: CGFloat) -> CGFloat {
        switch d {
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
                if velocity < -60 { detent = .full }
                else if velocity > 60 {
                    if detent == .full { detent = .half }
                    else { onClose() }
                }
            }
    }
}

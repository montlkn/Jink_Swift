import SwiftUI
import MapKit

// MARK: - KitSearchSheet
//
// One draggable, Google-Maps-style bottom sheet that consolidates what used to
// be three disconnected pieces on the Explore map: the floating Kit orb, the top
// search bar, and the bottom result-card strip + JINK AI writeup.
//
// It's a hand-rolled drag container (NOT a system `.sheet`/`.presentationDetents`)
// so the map stays fully interactive behind it — a system sheet would eat map
// gestures. The map is drawn by `MapView`; this view is overlaid at the bottom.
//
// Detents:
//   .peek  — Kit prompt + inline search field (+ a one-line AI summary once an
//            answer exists). The search field IS Kit's entry point.
//   .half  — search field + AI block + result rows, ~half height.
//   .full  — same, taller; the state the keyboard raises us to on focus.
//
// All search logic and state stay on `ExploreViewModel`; this view only re-houses
// the existing components and reports user intent (search / clear / tap result)
// back to `MapView` through closures.
struct KitSearchSheet: View {
    @Binding var searchText: String
    let vm: ExploreViewModel
    let aesthetic: AestheticProfile
    let activeMood: JinkMood?
    let photosByBin: [String: String]

    /// User submitted the search field (return key / explicit search).
    let onSearch: () -> Void
    /// Live text changed (drives quick client-side suggestions / clear).
    let onTextChange: (String) -> Void
    /// Search field gained focus (warm up interpreter, load hint index).
    let onFocus: () -> Void
    /// Pan the map to a tapped result's coordinate.
    let onRecenter: (CLLocationCoordinate2D) -> Void
    /// Kit identity tapped (open mood sheet / aesthetic nudge).
    let onKitTap: () -> Void
    /// Active mood chip tapped to clear it.
    let onClearMood: () -> Void

    enum Detent { case peek, half, full }

    @State private var detent: Detent = .peek
    @State private var dragOffset: CGFloat = 0
    @FocusState private var fieldFocused: Bool

    private let peekHeight: CGFloat = 132
    private let grabberHeight: CGFloat = 22

    private var hasResults: Bool {
        (!vm.searchResults.isEmpty || !vm.poiOnlyItems.isEmpty || !vm.venueHits.isEmpty) && !searchText.isEmpty
    }
    private var hasGrok: Bool { !vm.grokLiveText.isEmpty || vm.grokLiveStreaming }

    /// First sentence of the AI answer — the collapsed summary shown in peek.
    private var grokSummary: String? {
        let t = vm.grokLiveText.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if let end = t.firstIndex(where: { $0 == "." || $0 == "\n" }) {
            return String(t[...end]).trimmingCharacters(in: .whitespaces)
        }
        return t
    }

    var body: some View {
        GeometryReader { geo in
            let maxH = geo.size.height
            let targetHeight = height(for: detent, maxH: maxH)
            let resolved = max(peekHeight, min(maxH, targetHeight - dragOffset))

            VStack(spacing: 0) {
                grabber
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        kitHeader
                        searchField

                        if detent == .peek {
                            // Collapsed: show a one-line AI summary if we have one.
                            if let summary = grokSummary, hasResults || hasGrok {
                                Button { expand() } label: { peekSummary(summary) }
                                    .buttonStyle(.plain)
                            }
                        } else {
                            // Expanded: full AI block, then the result rows.
                            if hasGrok {
                                GrokLivePanel(text: vm.grokLiveText, isStreaming: vm.grokLiveStreaming)
                                    .transition(.opacity)
                            }
                            if hasResults {
                                ExploreSearchResultsView(
                                    buildings: vm.searchResults, vm: vm,
                                    photosByBin: photosByBin,
                                    onRecenter: { coord in
                                        onRecenter(coord)
                                        collapse()
                                    }
                                )
                                .padding(.horizontal, -16)  // cards manage their own inset
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .scrollDisabled(detent == .peek)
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
        // Auto-expand when results arrive; auto-collapse when search is cleared.
        .onChange(of: hasResults) { _, now in
            if now && detent == .peek { detent = .half }
        }
        .onChange(of: fieldFocused) { _, focused in
            if focused { onFocus(); detent = .full }
        }
    }

    // MARK: pieces

    private var grabber: some View {
        Capsule()
            .fill(Color.primary.opacity(0.22))
            .frame(width: 38, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: grabberHeight)
            .contentShape(Rectangle())
            .gesture(dragGesture)
    }

    private var kitHeader: some View {
        HStack(spacing: 10) {
            ArchetypeOrb(aesthetic: aesthetic, size: 34, tapAction: onKitTap, animatedGlow: false)
            VStack(alignment: .leading, spacing: 1) {
                Text("ASK KIT")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .kerning(1.5)
                    .foregroundStyle(.secondary)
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
                    }
                    .buttonStyle(.plain)
                } else if let dom = aesthetic.dominant {
                    Text(dom.name)
                        .font(.appCaption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    private var searchField: some View {
        ExploreSearchBar(
            searchText: $searchText,
            onSearch: onSearch,
            onTextChange: onTextChange,
            onFocus: onFocus
        )
        .focused($fieldFocused)
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(.thinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 1))
    }

    private func peekSummary(_ summary: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.appCaption2)
                .foregroundStyle(AppColors.accent)
            Text(summary)
                .font(.appCaption)
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(2)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up")
                .font(.appCaption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }

    // MARK: detent math + gesture

    private func height(for d: Detent, maxH: CGFloat) -> CGFloat {
        switch d {
        case .peek: return peekHeight
        case .half: return maxH * 0.52
        case .full: return maxH * 0.88
        }
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { v in dragOffset = v.translation.height }
            .onEnded { v in
                let velocity = v.predictedEndTranslation.height
                dragOffset = 0
                // Drag up (negative) promotes; drag down (positive) demotes.
                if velocity < -60 {
                    detent = (detent == .peek) ? .half : .full
                } else if velocity > 60 {
                    if detent == .full { detent = .half }
                    else { collapse() }
                }
            }
    }

    private func expand() {
        detent = .half
    }

    private func collapse() {
        fieldFocused = false
        detent = .peek
    }
}

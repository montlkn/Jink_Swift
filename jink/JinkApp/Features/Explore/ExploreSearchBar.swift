import SwiftUI

struct ExploreSearchBar: View {
    @Binding var searchText: String
    let onSearch: () -> Void
    var onTextChange: ((String) -> Void)? = nil
    var onFocus: (() -> Void)? = nil
    /// Search field LOST focus. Without this the suggestions dropdown has no
    /// dismiss path at all — resignFirstResponder drops the keyboard but the
    /// owner's `editing` flag stays true and the panel sticks on screen.
    var onBlur: (() -> Void)? = nil
    /// Bump to focus the field from outside (the map's Kit orb).
    var focusTrigger: Int = 0
    @State private var localText: String = ""
    @State private var placeholderIndex: Int = 0
    @State private var typedPlaceholder: String = ""
    /// Placeholder fades out, swaps, fades in. A crossfade drew the old and
    /// new hints on top of each other ("abtuilding you saw").
    @State private var placeholderOpacity: Double = 0
    /// Typewriter, as in the tester notes: how much of the hint is shown
    /// (0 to 1). One animated value per hint, not a state change per letter,
    /// so the bar isn't rebuilt 28 times a second like the old typewriter.
    @State private var reveal: CGFloat = 0
    @State private var hintWidth: CGFloat = 0
    @State private var rotationTask: Task<Void, Never>? = nil
    @FocusState private var isFocused: Bool

    // Rotating placeholder hints. Only searches the backend's eval set
    // (NYC_Scanning backend/tests/search_eval_cases.json) checks, so a tester
    // who copies one gets a good answer. Add one here only after adding it there.
    private let placeholders = [
        "who lived at the dakota",
        "mob history in little italy",
        "where did famous writers live",
        "kitty genovese",
        "gargoyles",
        "demolished theaters",
        "gothic church in harlem",
        "@ a friend's username"
    ]

    var body: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .leading) {
                if localText.isEmpty && !isFocused && !typedPlaceholder.isEmpty {
                    // As in the tester notes: the hint in ink, an orange caret.
                    HStack(spacing: 2) {
                        Text(typedPlaceholder)
                            .font(.workSans(size: 15))
                            .foregroundStyle(AppColors.ink.primary)
                            .lineLimit(1)
                            .fixedSize()
                            .background(GeometryReader { g in
                                Color.clear
                                    .onAppear { hintWidth = g.size.width }
                                    .onChange(of: g.size.width) { _, w in hintWidth = w }
                            })
                            .frame(width: hintWidth * reveal, alignment: .leading)
                            .clipped()
                        BlinkingCaret()
                    }
                    .opacity(placeholderOpacity)
                }
                TextField("", text: $localText)
                    .font(.workSans(size: 15))
                    .tint(AppColors.accent)
                    .submitLabel(.search)
                    .focused($isFocused)
                    .onChange(of: focusTrigger) { _, _ in isFocused = true }
                    .onSubmit {
                        searchText = localText
                        onSearch()
                    }
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
            }

            if !localText.isEmpty {
                Button(action: {
                    localText = ""
                    searchText = ""
                    onSearch()
                    onTextChange?("")
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(AppColors.ink.secondary)
                        .frame(width: 28, height: 28)
                }
                .transition(.opacity)
            }
        }
        .onAppear {
            localText = searchText
            startPlaceholderRotation()
        }
        .onDisappear {
            rotationTask?.cancel()
            rotationTask = nil
        }
        .onChange(of: searchText) { _, newValue in
            if localText != newValue { localText = newValue }
        }
        .onChange(of: isFocused) { _, focused in
            if focused { onFocus?() } else { onBlur?() }
        }
        .onChange(of: localText) { _, newValue in
            // Only notify for predictions — do NOT update searchText binding
            // This prevents the entire MapView from re-rendering on every keystroke
            onTextChange?(newValue)
        }
        .animation(.easeOut(duration: 0.2), value: localText.isEmpty)
    }

    /// Slow crossfade, one state change every few seconds. The old typewriter
    /// changed state every 35 ms, which kept SwiftUI re-rendering the bar
    /// (and the map above it) around 28 times a second while idle.
    private func startPlaceholderRotation() {
        rotationTask?.cancel()
        rotationTask = Task { @MainActor in
            while !Task.isCancelled {
                if isFocused || !localText.isEmpty {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    continue
                }
                let hint = placeholders[placeholderIndex % placeholders.count]
                placeholderIndex += 1
                reveal = 0
                typedPlaceholder = hint
                placeholderOpacity = 1
                // Type it out at about 16 letters a second, hold, then erase.
                let typeTime = Double(hint.count) * 0.06
                withAnimation(.linear(duration: typeTime)) { reveal = 1 }
                try? await Task.sleep(nanoseconds: UInt64((typeTime + 2.6) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                withAnimation(.linear(duration: 0.45)) { reveal = 0 }
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
        }
    }
}

/// Orange text caret that blinks. A repeating animation, so it costs no
/// re-renders of the bar.
private struct BlinkingCaret: View {
    @State private var on = true
    var body: some View {
        Rectangle()
            .fill(AppColors.accent)
            .frame(width: 2, height: 17)
            .opacity(on ? 1 : 0)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { on = false }
            }
    }
}

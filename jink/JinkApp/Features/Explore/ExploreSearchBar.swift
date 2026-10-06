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
    @State private var rotationTask: Task<Void, Never>? = nil
    @FocusState private var isFocused: Bool

    // Rotating placeholder hints — suggest the semantic search differentiator.
    private let placeholders = [
        "who lived at the dakota",
        "mob history in little italy",
        "haunted buildings",
        "where basquiat worked",
        "@ a friend's username",
        "a building you saw",
        "rooftop spots"
    ]

    var body: some View {
        HStack(spacing: 10) {
            Image("search_icon")
                .resizable()
                .renderingMode(.template)
                .aspectRatio(contentMode: .fit)
                .frame(width: 22, height: 22)
                .foregroundStyle(.secondary)

            ZStack(alignment: .leading) {
                if localText.isEmpty && !isFocused && !typedPlaceholder.isEmpty {
                    Text(typedPlaceholder)
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                        .id(typedPlaceholder)
                        .transition(.opacity)
                }
                TextField("", text: $localText)
                    .font(.appSubheadline)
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
                    Image(systemName: "xmark.circle.fill")
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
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
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: Capsule())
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
                withAnimation(.easeInOut(duration: 0.6)) {
                    typedPlaceholder = placeholders[placeholderIndex % placeholders.count]
                }
                placeholderIndex += 1
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }
}

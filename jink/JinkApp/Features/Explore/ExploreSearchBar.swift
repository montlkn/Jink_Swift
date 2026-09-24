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
    @State private var localText: String = ""
    @State private var placeholderIndex: Int = 0
    @State private var rotationTask: Task<Void, Never>? = nil
    @FocusState private var isFocused: Bool

    // Rotating placeholder hints — suggest the semantic search differentiator.
    // Placeholder copy; final voice pass in Phase 5.
    private let placeholders = [
        "art deco bars near you",
        "tin ceilings in tribeca",
        "anything in soho",
        "a building you saw"
    ]

    private var currentPlaceholder: String {
        placeholders[placeholderIndex % placeholders.count]
    }

    var body: some View {
        HStack(spacing: 10) {
            Image("search_icon")
                .resizable()
                .renderingMode(.template)
                .aspectRatio(contentMode: .fit)
                .frame(width: 16, height: 16)
                .foregroundStyle(.secondary)

            ZStack(alignment: .leading) {
                if localText.isEmpty && !isFocused {
                    Text(currentPlaceholder)
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                        .id(placeholderIndex)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                TextField("", text: $localText)
                    .font(.appSubheadline)
                    .submitLabel(.search)
                    .focused($isFocused)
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
        .animation(.easeInOut(duration: 0.4), value: placeholderIndex)
        .animation(.easeOut(duration: 0.2), value: localText.isEmpty)
    }

    private func startPlaceholderRotation() {
        rotationTask?.cancel()
        rotationTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                guard !Task.isCancelled else { return }
                if isFocused || !localText.isEmpty { continue }
                placeholderIndex += 1
            }
        }
    }
}

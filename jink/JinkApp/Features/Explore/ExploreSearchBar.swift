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
    @State private var typedPlaceholder: String = ""
    @State private var rotationTask: Task<Void, Never>? = nil
    @FocusState private var isFocused: Bool

    // Rotating placeholder hints — suggest the semantic search differentiator.
    private let placeholders = [
        "who lived at the dakota",
        "dim lit moody bars",
        "tin ceilings in tribeca",
        "buildings with gargoyles",
        "@ a friend's username",
        "a building you saw"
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
        .animation(.easeOut(duration: 0.2), value: localText.isEmpty)
    }

    private func startPlaceholderRotation() {
        rotationTask?.cancel()
        rotationTask = Task { @MainActor in
            while !Task.isCancelled {
                if isFocused || !localText.isEmpty {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    continue
                }

                let full = placeholders[placeholderIndex % placeholders.count]

                // Type it out.
                for count in 1...full.count {
                    guard !Task.isCancelled else { return }
                    if isFocused || !localText.isEmpty { break }
                    typedPlaceholder = String(full.prefix(count))
                    try? await Task.sleep(nanoseconds: 35_000_000)
                }

                try? await Task.sleep(nanoseconds: 1_400_000_000)

                // Delete it.
                while !typedPlaceholder.isEmpty {
                    guard !Task.isCancelled else { return }
                    if isFocused || !localText.isEmpty { break }
                    typedPlaceholder.removeLast()
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }

                typedPlaceholder = ""
                placeholderIndex += 1
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }
}

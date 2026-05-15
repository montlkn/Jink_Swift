import SwiftUI

struct ExploreSearchBar: View {
    @Binding var searchText: String
    let onSearch: () -> Void
    var onTextChange: ((String) -> Void)? = nil
    var onFocus: (() -> Void)? = nil
    @State private var localText: String = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            TextField("Search buildings, styles, architects...", text: $localText)
                .submitLabel(.search)
                .focused($isFocused)
                .onSubmit {
                    searchText = localText
                    onSearch()
                }
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
            
            if !localText.isEmpty {
                Button(action: {
                    localText = ""
                    searchText = ""
                    onSearch()
                    onTextChange?("")
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { localText = searchText }
        .onChange(of: searchText) { _, newValue in
            if localText != newValue { localText = newValue }
        }
        .onChange(of: isFocused) { _, focused in
            if focused { onFocus?() }
        }
        .onChange(of: localText) { _, newValue in
            // Only notify for predictions — do NOT update searchText binding
            // This prevents the entire ExploreView from re-rendering on every keystroke
            onTextChange?(newValue)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.primary.opacity(0.1), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.05), radius: 5, y: 2)
    }
}

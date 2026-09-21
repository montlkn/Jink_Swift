import SwiftUI

// MARK: - Lore Add To List Sheet

/// Lets the user file a lore event into any existing list (mixed with buildings)
/// or a freshly created one. Mirrors `AddToListSheet` for buildings.
struct LoreAddToListSheet: View {
    let lore: StoredLore
    @Environment(\.dismiss) private var dismiss
    @State private var vm = ListsViewModel()
    @State private var isCreatingNew = false
    @State private var newListName = ""
    @FocusState private var newListFieldFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TerminalHeader(
                    title: "ADD_TO_LIST",
                    status: "SYNCED",
                    backAction: { dismiss() },
                    context: .sheet,
                    rightView: { AnyView(Button("Done") { dismiss() }) }
                )

                List {
                    Section {
                        if isCreatingNew {
                            HStack {
                                TextField("List name", text: $newListName)
                                    .focused($newListFieldFocused)
                                    .onSubmit { createAndAdd() }
                                Button("Add") { createAndAdd() }
                                    .disabled(newListName.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        } else {
                            Button(action: {
                                isCreatingNew = true
                                newListFieldFocused = true
                            }) {
                                Label("New List", systemImage: "plus.circle.fill")
                                    .foregroundStyle(AppColors.accent)
                            }
                        }
                    }

                    if vm.isLoading {
                        ProgressView()
                    } else {
                        ForEach(vm.lists) { list in
                            let inList = alreadyInList(list)
                            Button(action: { addToList(list) }) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(list.name)
                                            .font(.appSubheadlineBold)
                                            .foregroundStyle(inList ? .secondary : .primary)
                                        Text(inList ? "Already added" : "\(list.entryCount) entries")
                                            .font(.appCaption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: inList ? "checkmark.circle.fill" : "plus.circle")
                                        .foregroundStyle(inList ? .secondary : AppColors.accent)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(inList)
                        }
                    }
                }
            }
            .terminalHeaderScreenChrome()
            .onAppear { vm.load() }
        }
    }

    private func createAndAdd() {
        let trimmed = newListName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let newList = ListStorageService.shared.createList(name: trimmed)
        ListStorageService.shared.addLore(lore, to: newList.id)
        dismiss()
    }

    private func alreadyInList(_ list: DisplayList) -> Bool {
        list.lore.contains(where: { $0.loreEventId == lore.loreEventId })
    }

    private func addToList(_ list: DisplayList) {
        guard !alreadyInList(list) else { return }
        vm.addLore(lore, to: list.id)
    }
}

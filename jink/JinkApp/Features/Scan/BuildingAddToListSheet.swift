import SwiftUI
import Auth

// MARK: - Add To List Sheet

struct AddToListSheet: View {
    let bin: String
    let buildingName: String
    let address: String
    var aestheticVector: [String: Double]? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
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
                    // New List row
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

                    // Existing lists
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
                                        Text(inList ? "Already added" : "\(list.buildings.count) buildings")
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
        let building = StoredBuilding(bin: bin, name: buildingName, address: address)
        ListStorageService.shared.addBuilding(building, to: newList.id)
        fireAestheticEvent()
        dismiss()
    }

    private func alreadyInList(_ list: DisplayList) -> Bool {
        list.buildings.contains(where: { $0.bin == bin })
    }

    private func addToList(_ list: DisplayList) {
        guard !alreadyInList(list) else { return }
        let building = StoredBuilding(bin: bin, name: buildingName, address: address)
        vm.addBuilding(building, to: list.id)
        fireAestheticEvent()
    }

    private func fireAestheticEvent() {
        if let userId = appState.currentUser?.id.uuidString {
            Task {
                do {
                    try await AestheticService.shared.insertScanEvent(
                        userId: userId,
                        buildingBin: bin,
                        aestheticVector: aestheticVector,
                        subtype: "save"
                    )
                } catch {
                    print("[AddToListSheet] Aesthetic event insert failed: \(error)")
                }
                _ = await AestheticService.shared.processProfile(userId: userId)
                await appState.refreshAestheticProfile()
                await MainActor.run { appState.passportRefreshTrigger += 1 }
            }
        }
    }
}

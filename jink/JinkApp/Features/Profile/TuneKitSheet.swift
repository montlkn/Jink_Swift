import Auth
import SwiftUI

/// Lets the user pick up to 3 lore categories Kit should lean into when
/// choosing which fact to lead with. Persisted to `profiles.lore_taste`.
struct TuneKitSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var selected: Set<LoreEvent.Category> = []
    @State private var isSaving = false

    private static let maxPicks = 3

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "TUNE_KIT",
                status: "\(selected.count)/\(Self.maxPicks)",
                backAction: { dismiss() },
                context: .sheet
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("WHAT KIND OF LORE PULLS YOU IN?")
                            .font(.appCaptionBold)
                            .kerning(2)
                            .foregroundStyle(.secondary)
                        Text("Pick up to \(Self.maxPicks). Kit will lead with these angles when a building has them — and admit it when it doesn't.")
                            .font(.appBody)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 150), spacing: 10)],
                        spacing: 10
                    ) {
                        ForEach(LoreEvent.Category.allCases, id: \.self) { cat in
                            CategoryChip(
                                category: cat,
                                isOn: selected.contains(cat),
                                isDisabled: !selected.contains(cat) && selected.count >= Self.maxPicks
                            ) {
                                toggle(cat)
                            }
                        }
                    }
                    .padding(.horizontal, 20)

                    Spacer().frame(height: 24)
                }
            }

            Divider()

            HStack(spacing: 12) {
                Button {
                    selected.removeAll()
                } label: {
                    Text("Clear")
                        .font(.appSubheadlineBold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.primary.opacity(0.15), lineWidth: 1)
                )

                Button {
                    Task { await save() }
                } label: {
                    Text(isSaving ? "Saving…" : "Save")
                        .font(.appSubheadlineBold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .foregroundStyle(.white)
                        .background(AppColors.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .disabled(isSaving)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color.clear)
        .onAppear {
            selected = Set(appState.loreTaste?.picks ?? [])
        }
    }

    private func toggle(_ cat: LoreEvent.Category) {
        if selected.contains(cat) {
            selected.remove(cat)
        } else if selected.count < Self.maxPicks {
            selected.insert(cat)
        }
    }

    private func save() async {
        guard let userId = appState.currentUser?.id.uuidString else {
            dismiss(); return
        }
        isSaving = true
        // Preserve enum declaration order (crime, popcult, history, ...) so
        // saved order is stable regardless of pick order.
        let picks = LoreEvent.Category.allCases.filter { selected.contains($0) }
        let taste = LoreTaste(picks: picks)
        do {
            try await LoreTasteService.shared.save(userId: userId, taste: taste)
            await MainActor.run { appState.loreTaste = taste }
        } catch {
            print("[TuneKitSheet] save failed: \(error)")
        }
        isSaving = false
        dismiss()
    }
}

private struct CategoryChip: View {
    let category: LoreEvent.Category
    let isOn: Bool
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(category.icon)
                    .font(.system(size: 18))
                Text(category.label.uppercased())
                    .font(.appMonospacedCaption(size: 12, weight: .bold))
                    .kerning(0.5)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 11)
                    .fill(isOn ? AppColors.accent.opacity(0.14) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11)
                    .stroke(isOn ? AppColors.accent : Color.primary.opacity(0.18), lineWidth: 1)
            )
            .foregroundStyle(isOn ? AppColors.accent : .primary)
            .opacity(isDisabled ? 0.35 : 1.0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}

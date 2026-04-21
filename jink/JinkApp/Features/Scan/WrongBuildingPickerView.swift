import SwiftUI
import Auth

/// Sheet shown when the user reports the scanned building is wrong.
/// Presents the alternative ML candidates so the user can pick the correct one.
struct WrongBuildingPickerView: View {
    /// All candidates from the original scan, excluding the currently-shown building.
    let candidates: [ScanMatch]
    let originalBin: String
    let scanId: String?
    /// Called when the user selects a corrected building. Receives the chosen match.
    var onSelect: (ScanMatch) -> Void
    /// Called when the user taps "None of these are it" — instructs the caller to go back to scan.
    var onNoneOfThese: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Which one is it?")
                        .font(.appTitle3.bold())
                    Text("Select the correct building or report it as unrecognised.")
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 16)

                Divider()

                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(candidates.enumerated()), id: \.offset) { _, match in
                            Button {
                                let userId = appState.currentUser?.id.uuidString ?? ""
                                PostHogService.shared.capture("scan_wrong_building_reported", properties: [
                                    "original_bin": originalBin,
                                    "corrected_bin": match.bin,
                                    "scan_id": scanId as Any,
                                    "candidates_shown": candidates.count
                                ])
                                if let sid = scanId {
                                    Task {
                                        await ScanAPIService.shared.confirmScan(scanId: sid, confirmedBin: match.bin, userId: userId)
                                    }
                                }
                                dismiss()
                                onSelect(match)
                            } label: {
                                matchRow(match)
                            }
                            .buttonStyle(.plain)
                            Divider().padding(.leading, 20)
                        }

                        // None of these
                        Button {
                            PostHogService.shared.capture("scan_wrong_building_reported", properties: [
                                "original_bin": originalBin,
                                "corrected_bin": "none",
                                "scan_id": scanId as Any,
                                "candidates_shown": candidates.count
                            ])
                            dismiss()
                            onNoneOfThese()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("None of these are it")
                                        .font(.appSubheadlineSemi)
                                        .foregroundStyle(.primary)
                                    Text("Go back and try scanning again")
                                        .font(.appCaption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.appCaption)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func matchRow(_ match: ScanMatch) -> some View {
        HStack(spacing: 14) {
            CachedFirstAvailableImage(
                urls: [
                    URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(match.bin)/0deg_40pitch.jpg"),
                    URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(match.bin)/0deg_0pitch.jpg")
                ].compactMap { $0 },
                contentMode: .fill
            ) {
                Rectangle()
                    .fill(Color.secondary.opacity(0.2))
                    .overlay(Image(systemName: "building.2").foregroundStyle(.secondary))
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 3) {
                Text(match.name ?? match.address ?? "Unknown Building")
                    .font(.appSubheadlineSemi)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let address = match.address, match.name != nil {
                    Text(address)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let year = match.yearBuilt, !year.isEmpty {
                        Text("Est. \(year)")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }
                    if let style = match.style, !style.isEmpty {
                        Text("·")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                        Text(style)
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer()

            if let confidence = match.confidence {
                Text("\(Int(confidence))%")
                    .font(.appCaptionBold)
                    .foregroundStyle(confidence >= 60.0 ? AppColors.accent : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((confidence >= 60.0 ? AppColors.accent : Color.secondary).opacity(0.12), in: Capsule())
            }

            Image(systemName: "chevron.right")
                .font(.appCaption)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

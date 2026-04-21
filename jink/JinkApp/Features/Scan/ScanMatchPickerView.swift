import SwiftUI
import Auth

/// Presented as a sheet when the ML scan returns low-confidence results.
/// User picks the correct building or taps "None of these".
struct ScanMatchPickerView: View {
    let matches: [ScanMatch]
    let scanResult: ScanAPIResponse
    let scanPhoto: UIImage?
    let vm: ScanViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(matches.count == 1 ? "Is this the right building?" : "Which building is this?")
                        .font(.appTitle3.bold())
                    Text(matches.count == 1 ? "Confirm or report as unrecognised." : "We found multiple possibilities. Pick the right one.")
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 16)

                Divider()

                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(matches.enumerated()), id: \.offset) { _, match in
                            Button {
                                selectMatch(match)
                            } label: {
                                matchRow(match)
                            }
                            .buttonStyle(.plain)
                            Divider().padding(.leading, 20)
                        }

                        // None of these
                        Button {
                            vm.showPicker = false
                            vm.notFound = true
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("None of these")
                                        .font(.appSubheadlineSemi)
                                        .foregroundStyle(.primary)
                                    Text("Report as unrecognised")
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
                    Button("Cancel") {
                        vm.showPicker = false
                        dismiss()
                    }
                }
            }
        }
    }

    private func matchRow(_ match: ScanMatch) -> some View {
        HStack(spacing: 14) {
            // R2 aerial thumbnail for this specific candidate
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

    private func selectMatch(_ match: ScanMatch) {
        let userId = appState.currentUser?.id.uuidString ?? ""
        // Build a new single-match result with the user's chosen building
        let chosenResult = ScanAPIResponse(
            scanId: scanResult.scanId,
            matches: [match],
            verificationMethod: "picker"
        )
        Task {
            await vm.handleVerifiedScan(result: chosenResult, userId: userId, subtype: "picker", appState: appState)
            vm.scanResult = chosenResult
            vm.showPicker = false
            dismiss()
            try? await Task.sleep(nanoseconds: 300_000_000)
            vm.showResult = true
        }
    }
}

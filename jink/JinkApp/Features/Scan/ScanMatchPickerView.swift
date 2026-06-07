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
            matchThumbnail(match)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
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
                    if let dist = match.distanceMeters {
                        Text("·")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                        Text("~\(Int(dist))m")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }
                    if let offset = match.bearingOffsetDeg {
                        Text("·")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                        Text("\(Int(abs(offset)))° off")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }
                }
                if !match.evidence.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(match.evidence.prefix(2), id: \.self) { chip in
                            Text(chip)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.1), in: Capsule())
                        }
                    }
                }
            }

            Spacer()

            if let confidence = match.confidence {
                Text("\(Int(confidence))%")
                    .font(.appCaptionBold)
                    .foregroundStyle(confidence >= 40.0 ? AppColors.accent : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((confidence >= 40.0 ? AppColors.accent : Color.secondary).opacity(0.12), in: Capsule())
            }

            Image(systemName: "chevron.right")
                .font(.appCaption)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private func matchThumbnail(_ match: ScanMatch) -> some View {
        if let urlStr = match.thumbnailUrl, let url = URL(string: urlStr) {
            CachedAsyncImage(url: url, contentMode: .fill)
        } else {
            LookAroundThumb(
                bin: match.bin,
                name: match.name,
                address: match.address,
                lat: match.latitude,
                lng: match.longitude
            )
        }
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
            if let scanId = scanResult.scanId {
                await ScanAPIService.shared.confirmScan(
                    scanId: scanId,
                    confirmedBin: match.bin,
                    userId: userId,
                    verificationMethod: "list_picker"
                )
            }
            await vm.handleVerifiedScan(result: chosenResult, userId: userId, subtype: "picker", appState: appState)
            vm.scanResult = chosenResult
            vm.showPicker = false
            dismiss()
            try? await Task.sleep(nanoseconds: 300_000_000)
            vm.showResult = true
        }
    }
}

import SwiftUI
import Auth
import CoreLocation

/// Sheet shown when the user reports the scanned building is wrong.
/// Presents the alternative ML candidates so the user can pick the correct one,
/// or lets them search manually.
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
                    Text("Select the correct building or search manually.")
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

                        // Search manually
                        NavigationLink(destination: ManualBuildingSearchView(
                            scanId: scanId,
                            originalBin: originalBin,
                            onSelect: { match in
                                dismiss()
                                onSelect(match)
                            },
                            onNoneOfThese: {
                                dismiss()
                                onNoneOfThese()
                            }
                        )) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Search for the building")
                                        .font(.appSubheadlineSemi)
                                        .foregroundStyle(.primary)
                                    Text("Find by name or address")
                                        .font(.appCaption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "magnifyingglass")
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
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
                matchMetaLine(match)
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

    private func matchMetaLine(_ match: ScanMatch) -> some View {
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
    }
}

// MARK: - Manual Building Search

/// Also reached from the scan's map picker when nothing nearby fits.
struct ManualBuildingSearchView: View {
    let scanId: String?
    let originalBin: String
    var onSelect: (ScanMatch) -> Void
    var onNoneOfThese: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    @State private var searcher = PlaceSearcher()
    @State private var notInDBToast = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search by name or address", text: $searcher.query)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !searcher.query.isEmpty {
                    Button { searcher.query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if searcher.results.isEmpty && !searcher.query.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "building.2")
                        .font(.appTitle3)
                        .foregroundStyle(.secondary)
                    Text("No results")
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(searcher.results, id: \.self) { result in
                    Button {
                        handleSelection(result)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(result.title)
                                .font(.appSubheadlineSemi)
                                .foregroundStyle(.primary)
                            Text(result.bin != nil ? result.subtitle : result.subtitle + " · MapKit")
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }

            Divider()

            Button {
                onNoneOfThese()
            } label: {
                Text("Not in database — go back to scan")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 14)
            }
        }
        .navigationTitle("Find Building")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let loc = locationService.location {
                searcher.setRegion(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
            }
        }
        .overlay(alignment: .bottom) {
            if notInDBToast {
                Text("Building not in database yet")
                    .font(.appCaptionBold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.8), in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: notInDBToast)
    }

    private func handleSelection(_ result: PlaceResult) {
        guard let bin = result.bin else {
            // MapKit-only result — no BIN, can't confirm
            notInDBToast = true
            Task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                await MainActor.run { notInDBToast = false }
            }
            return
        }
        let userId = appState.currentUser?.id.uuidString ?? ""
        PostHogService.shared.capture("scan_manual_search_confirmed", properties: [
            "original_bin": originalBin,
            "corrected_bin": bin,
            "scan_id": scanId as Any
        ])
        if let sid = scanId {
            Task { await ScanAPIService.shared.confirmScan(scanId: sid, confirmedBin: bin, userId: userId) }
        }
        let match = ScanMatch(bin: bin, name: result.title, address: result.subtitle)
        onSelect(match)
    }
}

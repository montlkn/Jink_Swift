import SwiftUI
import MapKit
import CoreLocation
import Auth

/// Map-based picker. Presented when the scan API is unsure which building the
/// user is looking at: shows the candidate footprints overlaid on a map and a
/// horizontal scroll of cards. Tapping a footprint or card selects it.
struct ScanMapPickerView: View {
    let matches: [ScanMatch]
    let scanResult: ScanAPIResponse
    let userLocation: CLLocationCoordinate2D?
    let vm: ScanViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var selectedBin: String? = nil
    @State private var cameraPosition: MapCameraPosition

    init(
        matches: [ScanMatch],
        scanResult: ScanAPIResponse,
        userLocation: CLLocationCoordinate2D?,
        vm: ScanViewModel
    ) {
        self.matches = matches
        self.scanResult = scanResult
        self.userLocation = userLocation
        self.vm = vm

        // Camera region: tight bounding box around candidate footprints + user.
        let coords = ScanMapPickerView.collectCoordinates(
            matches: matches, userLocation: userLocation
        )
        let region = ScanMapPickerView.region(for: coords)
        _cameraPosition = State(initialValue: .region(region))
        _selectedBin = State(initialValue: matches.first?.bin)
    }

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "Tap the Building",
                count: matches.count,
                status: "you're looking at",
                backAction: { dismissPicker() },
                context: .sheet
            )

            mapLayer

            candidateStrip
        }
        .background(Color(.systemBackground))
        .interactiveDismissDisabled(false)
    }

    // MARK: - Map

    private var mapLayer: some View {
        Map(position: $cameraPosition, selection: Binding(
            get: { selectedBin },
            set: { selectedBin = $0 }
        )) {
            ForEach(matches, id: \.bin) { match in
                if let polygons = polygons(for: match) {
                    ForEach(Array(polygons.enumerated()), id: \.offset) { _, poly in
                        MapPolygon(coordinates: poly)
                            .foregroundStyle(fillColor(for: match).opacity(0.45))
                            .stroke(strokeColor(for: match), lineWidth: match.bin == selectedBin ? 3 : 1.5)
                    }
                }
            }
            UserAnnotation()
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .mapControls {
            MapUserLocationButton()
            MapCompass()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Candidate strip

    private var candidateStrip: some View {
        VStack(spacing: 12) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(matches, id: \.bin) { match in
                            candidateCard(match)
                                .id(match.bin)
                                .onTapGesture { selectedBin = match.bin }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 96)
                .onChange(of: selectedBin) { _, newBin in
                    guard let bin = newBin else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(bin, anchor: .center)
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    vm.showMapPicker = false
                    vm.notFound = true
                    dismiss()
                } label: {
                    Text("None of these")
                        .font(.appCaptionBold)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.secondary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    confirmSelection()
                } label: {
                    Text("Confirm")
                        .font(.appCaptionBold)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            (selectedBin == nil ? Color.secondary : AppColors.accent),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(selectedBin == nil)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    private func candidateCard(_ match: ScanMatch) -> some View {
        let isSelected = match.bin == selectedBin
        return HStack(spacing: 10) {
            thumbnail(match)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 3) {
                Text(match.name ?? match.address ?? "Unknown")
                    .font(.appSubheadlineSemi)
                    .lineLimit(1)
                if let address = match.address, match.name != nil {
                    Text(address)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let dist = match.distanceMeters {
                    Text("~\(Int(dist))m")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .frame(width: 240)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.systemBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(isSelected ? AppColors.accent : Color.secondary.opacity(0.25),
                                lineWidth: isSelected ? 2 : 1)
                )
        )
    }

    @ViewBuilder
    private func thumbnail(_ match: ScanMatch) -> some View {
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

    // MARK: - Actions

    private func confirmSelection() {
        guard let bin = selectedBin,
              let match = matches.first(where: { $0.bin == bin }) else { return }
        let userId = appState.currentUser?.id.uuidString ?? ""
        let chosenResult = ScanAPIResponse(
            scanId: scanResult.scanId,
            matches: [match],
            verificationMethod: "map_picker"
        )
        Task {
            // Fire-and-forget — map-picker taps are gold-quality training
            // data even if the photo-save banner is later dismissed. See
            // scanning_strategy_2026-05-15.md (flywheel).
            if let scanId = scanResult.scanId {
                await ScanAPIService.shared.confirmScan(
                    scanId: scanId,
                    confirmedBin: bin,
                    userId: userId,
                    verificationMethod: "map_picker"
                )
            }
            await vm.handleVerifiedScan(result: chosenResult, userId: userId, subtype: "map_picker", appState: appState)
            vm.scanResult = chosenResult
            vm.showMapPicker = false
            dismiss()
            try? await Task.sleep(nanoseconds: 300_000_000)
            vm.showResult = true
        }
    }

    private func dismissPicker() {
        vm.showMapPicker = false
        dismiss()
    }

    // MARK: - Color

    private func fillColor(for match: ScanMatch) -> Color {
        match.bin == selectedBin ? AppColors.accent : Color.secondary
    }

    private func strokeColor(for match: ScanMatch) -> Color {
        match.bin == selectedBin ? AppColors.accent : Color.secondary.opacity(0.7)
    }

    // MARK: - GeoJSON decoding

    private func polygons(for match: ScanMatch) -> [[CLLocationCoordinate2D]]? {
        guard let raw = match.footprintGeoJson,
              let data = raw.data(using: .utf8) else { return nil }
        return ScanMapPickerView.decodePolygons(data)
    }

    nonisolated private static func decodePolygons(_ data: Data) -> [[CLLocationCoordinate2D]]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String,
              let coords = json["coordinates"] else { return nil }

        switch type {
        case "Polygon":
            // coords: [ring][point][lng,lat]
            guard let rings = coords as? [[[Double]]] else { return nil }
            return rings.map(ringToCoords)
        case "MultiPolygon":
            // coords: [polygon][ring][point][lng,lat]
            guard let polys = coords as? [[[[Double]]]] else { return nil }
            // Use only the outer ring of each polygon — that's enough for a footprint outline.
            return polys.compactMap { $0.first.map(ringToCoords) }
        default:
            return nil
        }
    }

    nonisolated private static func ringToCoords(_ ring: [[Double]]) -> [CLLocationCoordinate2D] {
        ring.compactMap { pt in
            guard pt.count >= 2 else { return nil }
            return CLLocationCoordinate2D(latitude: pt[1], longitude: pt[0])
        }
    }

    // MARK: - Camera region

    nonisolated private static func collectCoordinates(
        matches: [ScanMatch], userLocation: CLLocationCoordinate2D?
    ) -> [CLLocationCoordinate2D] {
        var coords: [CLLocationCoordinate2D] = []
        if let userLocation { coords.append(userLocation) }
        for m in matches {
            if let lat = m.latitude, let lng = m.longitude {
                coords.append(.init(latitude: lat, longitude: lng))
            }
            if let raw = m.footprintGeoJson,
               let data = raw.data(using: .utf8),
               let polys = decodePolygons(data) {
                coords.append(contentsOf: polys.flatMap { $0 })
            }
        }
        return coords
    }

    nonisolated private static func region(for coords: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        let fallback = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 40.7648, longitude: -73.9685),
            span: MKCoordinateSpan(latitudeDelta: 0.002, longitudeDelta: 0.002)
        )
        guard !coords.isEmpty else { return fallback }
        let lats = coords.map(\.latitude)
        let lngs = coords.map(\.longitude)
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLng = lngs.min(), let maxLng = lngs.max() else { return fallback }
        let centerLat = (minLat + maxLat) / 2
        let centerLng = (minLng + maxLng) / 2
        // Add padding so footprints aren't flush against the edge.
        let latDelta = max((maxLat - minLat) * 1.8, 0.0008)
        let lngDelta = max((maxLng - minLng) * 1.8, 0.0008)
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: centerLng),
            span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lngDelta)
        )
    }
}

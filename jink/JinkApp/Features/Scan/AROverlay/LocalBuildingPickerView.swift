import SwiftUI
import MapKit
import CoreLocation

/// Instant, fully-local "which building are you looking at?" picker — the
/// honest fallback when the AR overlay can't trust its registration, and the
/// whole product on devices/conditions where AR can't run.
///
/// Candidates come from the on-device footprint tiles (no network), ordered
/// by how well they align with where the user is facing. Always presents
/// multiple options: numbered footprints on the map stay in lockstep with
/// large paging cards below — tap either side to select, confirm to commit.
struct LocalBuildingPickerView: View {
    let candidates: [OverlayCandidate]
    let userLocation: CLLocationCoordinate2D?
    let headingDegrees: Double?
    /// Every nearby footprint (labelable or not) for the shared occlusion test,
    /// so the picker hides buildings behind a nearer one exactly as the AR
    /// overlay does. Empty in the centroid-only fallback (no occlusion).
    var occluderFootprints: [FootprintBuilding] = []
    let onPick: (OverlayCandidate) -> Void
    /// A building picked from the wider ring or a panned area. Opens its
    /// page without counting as a scan: you are not standing at it.
    var onSearchPick: ((ScanMatch) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    /// Selection is keyed by the stable building id (BIN), not a list index —
    /// the ordering below would otherwise reshuffle under a positional index and
    /// make a tap appear to select neighbouring buildings on a loop.
    @State private var selectedBin: String?
    /// false = forward sector (facing-aligned); true = everything nearby.
    /// Starts in facing-sector mode UNLESS the caller says heading can't be
    /// trusted — the same heading source that ranks the sector is the one the
    /// AR overlay itself refused to trust, so leading with it here would
    /// reintroduce the 180°-off mislabel this whole fallback exists to avoid.
    @State private var showAllDirections: Bool
    /// NONE OF THESE climbs a ladder: the nearby list, then a wider ring
    /// around you, then a free map you pan and SEARCH THIS AREA on, as on
    /// the main map. It used to flip between FACING ONLY and NONE OF THESE
    /// forever, and in a park (nothing within 160 m) both were empty.
    /// Seeing the San Remo across the lake now works.
    @State private var step: Step = .nearby
    @State private var areaCenter: CLLocationCoordinate2D?
    /// Where the last area search ran; the pill shows once you pan away.
    @State private var searchedCenter: CLLocationCoordinate2D?
    @State private var areaLoading = false
    private enum Step { case nearby, wide, pan }
    private var areaMode: Bool { step != .nearby }
    private static let wideRadiusM = 400.0

    init(
        candidates: [OverlayCandidate],
        userLocation: CLLocationCoordinate2D?,
        headingDegrees: Double?,
        occluderFootprints: [FootprintBuilding] = [],
        headingTrusted: Bool = true,
        onPick: @escaping (OverlayCandidate) -> Void,
        onSearchPick: ((ScanMatch) -> Void)? = nil
    ) {
        self.onSearchPick = onSearchPick
        self.candidates = candidates
        self.userLocation = userLocation
        self.headingDegrees = headingDegrees
        self.occluderFootprints = occluderFootprints
        self.onPick = onPick
        _showAllDirections = State(initialValue: !headingTrusted)
    }
    @State private var camera: MapCameraPosition = .automatic
    /// Heading/location are snapshotted ONCE when the sheet opens. The live
    /// values tick many times per second (ARKit frame + GPS), and feeding them
    /// into the ranking made the whole picker re-sort and re-render every frame
    /// ("constantly refetching / glitching"). Freezing them makes `ranked`/
    /// `shown` a pure, stable function.
    @State private var frozenUser: CLLocationCoordinate2D?
    @State private var frozenHeading: Double?
    @State private var didFreeze = false
    /// The ranked list, computed ONCE per (freeze, direction mode) and held.
    ///
    /// Freezing the inputs wasn't enough. `shown` was a computed property over
    /// another computed property, and it is read by the header count, the map's
    /// polygons, the map's numbered annotations, every card, the card's "n/total"
    /// and `fitCamera` — so one SwiftUI pass ran the whole facade + occlusion
    /// solve half a dozen times, and every pass handed `Map` a brand-new set of
    /// polygon and annotation values. That churn is what read as the picker
    /// flickering and the map fighting your pan: MapKit was being told its
    /// contents had changed while you were dragging it.
    @State private var shown: [Ranked] = []
    /// Every building in range, not just the shortlist. Drawn faintly and
    /// tappable, so the right one is never unreachable when the compass
    /// ranked it out of the top six.
    @State private var nearby: [Ranked] = []

    private static let forwardSectorDegrees = 70.0
    private static let forwardCount = 6
    private static let allCount = 12
    private static let maxDistanceM = 160.0

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "ARCHIVE // PICK YOUR BUILDING",
                count: shown.count,
                status: statusText,
                backAction: { dismiss() },
                context: .sheet
            )
            .padding(.horizontal, 16)
            .padding(.top, 14)

            map
                .frame(maxHeight: .infinity)
                .overlay {
                    if shown.isEmpty && didFreeze && !areaLoading {
                        VStack(spacing: 6) {
                            Text("NO BUILDINGS WITHIN \(Int(Self.maxDistanceM * 3.28084 / 50) * 50) FT")
                                .font(.appMonospacedCaption(size: 12, weight: .bold))
                            Text(step == .pan ? "Pan to the building, then search this area."
                                              : "Tap NONE OF THESE to look further.")
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .background(Color(uiColor: .systemBackground).opacity(0.92), in: Rectangle())
                    }
                }

            cards
            actionRow
        }
        .background(Color(uiColor: .systemBackground))
        .onAppear {
            if !didFreeze {
                frozenUser = userLocation
                frozenHeading = headingDegrees
                didFreeze = true
            }
            recomputeShown()
            if selectedBin == nil { selectedBin = shown.first?.candidate.bin }
            fitCamera()
        }
        .onChange(of: showAllDirections) {
            guard !areaMode else { return }
            recomputeShown()
            selectedBin = shown.first?.candidate.bin
            fitCamera()
        }
    }

    // MARK: - Candidate ordering

    private struct Ranked: Identifiable {
        let candidate: OverlayCandidate
        let distanceM: Double
        let bearing: Double
        /// Signed degrees off the user's facing (-180…180).
        let offFacing: Double?
        /// Hidden behind a nearer footprint on the user→facade sightline.
        /// Sorted last so it never wins the front card, but kept selectable.
        let occluded: Bool
        var id: String { candidate.bin }
    }

    private func recomputeShown() {
        nearby = ranked
        shown = computeShown()
    }

    private var ranked: [Ranked] {
        guard let user = frozenUser else {
            return candidates.prefix(Self.allCount).map {
                Ranked(candidate: $0, distanceM: 0, bearing: 0, offFacing: nil, occluded: false)
            }
        }
        // Distance/bearing measured to the FACADE point — the wall you see, not
        // the block centroid — so the picker's "FT" matches the AR card's for
        // the same building. Falls back to centroid for ring-less candidates.
        let occluders = GeoProjection.occluders(
            from: occluderFootprints, user: user, maxDistanceM: Self.maxDistanceM + 30
        )
        return candidates.compactMap { c in
            let facade = GeoProjection.nearestFacade(
                rings: c.footprint.rings, centroid: c.footprint.centroid, from: user
            )
            let target = facade.coordinate
            let d = user.distance(to: target)
            guard d <= Self.maxDistanceM else { return nil }
            let bearing = user.bearing(to: target)
            var off: Double? = nil
            if let heading = frozenHeading {
                var v = bearing - heading
                if v > 180 { v -= 360 }
                if v < -180 { v += 360 }
                off = v
            }
            let (e, n) = GeoProjection.enuOffset(from: user, to: target)
            let occluded = GeoProjection.isOccluded(
                target: (e, n), targetDistance: d, selfBin: c.bin, occluders: occluders
            )
            return Ranked(candidate: c, distanceM: d, bearing: bearing, offFacing: off, occluded: occluded)
        }
    }

    /// What's on screen right now. Forward mode keeps the facing sector but
    /// pads with nearest others so there are NEVER fewer than four options.
    private func computeShown() -> [Ranked] {
        let all = ranked
        if showAllDirections || frozenHeading == nil {
            // Nearest first, but a building hidden behind a nearer one drops
            // below visible ones so the obvious pick still leads.
            return Array(all.sorted {
                if $0.occluded != $1.occluded { return !$0.occluded }
                return $0.distanceM < $1.distanceM
            }.prefix(Self.allCount))
        }
        var forward = all
            .filter { abs($0.offFacing ?? 180) <= Self.forwardSectorDegrees }
            .sorted { alignmentScore($0) > alignmentScore($1) }
        if forward.count < 4 {
            let have = Set(forward.map(\.id))
            let pad = all
                .filter { !have.contains($0.id) }
                .sorted { $0.distanceM < $1.distanceM }
            forward.append(contentsOf: pad.prefix(4 - forward.count))
        }
        return Array(forward.prefix(Self.forwardCount))
    }

    /// Closer + better aligned with facing wins the front card. Occluded and
    /// unnamed candidates are penalised so the picker's top card matches the AR
    /// overlay's top pick (named > nearest, what's-in-front first).
    private func alignmentScore(_ r: Ranked) -> Double {
        let align = cos((r.offFacing ?? 0) * .pi / 180)   // 1 ahead, 0 at 90°
        let proximity = 1.0 - min(r.distanceM, Self.maxDistanceM) / Self.maxDistanceM
        var score = align * 0.6 + proximity * 0.4
        if r.candidate.hasRealName { score += 0.15 }
        if r.occluded { score -= 1.0 }   // behind something → last, but still listed
        return score
    }

    private var statusText: String {
        if areaLoading { return "LOADING" }
        if step == .wide { return "WITHIN \(Int(Self.wideRadiusM * 3.28084 / 100) * 100) FT" }
        if step == .pan { return "THIS AREA" }
        if let heading = frozenHeading, !showAllDirections {
            return "FACING \(cardinal(heading))"
        }
        return "NEAREST FIRST"
    }

    // MARK: - Map

    private var map: some View {
        MapReader { proxy in
            mapContent
                // Footprints are the big targets, but MapPolygon takes no taps,
                // so only the small number badges selected anything. Tapping an
                // outline left the card on building #1, which read as every
                // polygon being the same building.
                .onTapGesture { point in
                    guard let coord = proxy.convert(point, from: .local),
                          let bin = binAt(coord) else { return }
                    withAnimation { selectedBin = bin }
                }
        }
    }

    /// The shown building under a tapped coordinate: inside a footprint ring
    /// first, else the nearest centroid within a few metres (ring-less
    /// candidates from the centroid fallback).
    private func binAt(_ coord: CLLocationCoordinate2D) -> String? {
        if let hit = shown.first(where: { item in
            item.candidate.footprint.rings.contains { Self.ring($0, contains: coord) }
        }) {
            return hit.candidate.bin
        }
        // Off the shortlist: add it to the front so it gets a card.
        if let hit = nearby.first(where: { item in
            item.candidate.footprint.rings.contains { Self.ring($0, contains: coord) }
        }) {
            shown.insert(hit, at: 0)
            return hit.candidate.bin
        }
        return shown
            .map { ($0.candidate.bin, $0.candidate.footprint.centroid.distance(to: coord)) }
            .filter { $0.1 <= 25 }
            .min { $0.1 < $1.1 }?.0
    }

    /// Even-odd ray cast in lat/lng. Fine at building scale.
    private static func ring(_ ring: [CLLocationCoordinate2D], contains p: CLLocationCoordinate2D) -> Bool {
        guard ring.count >= 3 else { return false }
        var inside = false
        var j = ring.count - 1
        for i in 0..<ring.count {
            let a = ring[i], b = ring[j]
            if (a.latitude > p.latitude) != (b.latitude > p.latitude),
               p.longitude < (b.longitude - a.longitude) * (p.latitude - a.latitude) / (b.latitude - a.latitude) + a.longitude {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    private var mapContent: some View {
        Map(position: $camera, interactionModes: [.pan, .zoom]) {
            UserAnnotation()
            let shownBins = Set(shown.map(\.id))
            ForEach(nearby.filter { !shownBins.contains($0.id) }) { item in
                ForEach(Array(item.candidate.footprint.rings.enumerated()), id: \.offset) { _, ring in
                    MapPolygon(coordinates: ring)
                        .foregroundStyle(AppColors.ink.primary.opacity(0.05))
                        .stroke(AppColors.ink.primary.opacity(0.35), lineWidth: 1)
                }
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                let isSelected = item.candidate.bin == selectedBin
                let color = AppColors.archetypeColor(for: item.candidate.aesthetic ?? "")
                ForEach(Array(item.candidate.footprint.rings.enumerated()), id: \.offset) { _, ring in
                    MapPolygon(coordinates: ring)
                        .foregroundStyle(color.opacity(isSelected ? 0.45 : 0.18))
                        .stroke(
                            isSelected ? AppColors.accent : color.opacity(0.7),
                            lineWidth: isSelected ? 3 : 1.5
                        )
                }
                Annotation("", coordinate: item.candidate.footprint.centroid) {
                    Text("\(index + 1)")
                        .font(.appMonospacedCaption(size: 12, weight: .bold))
                        .foregroundStyle(isSelected ? .white : .primary)
                        .frame(width: 26, height: 26)
                        .background(
                            Circle().fill(isSelected ? AppColors.accent : Color(uiColor: .systemBackground))
                        )
                        .overlay(Circle().stroke(isSelected ? .white : color, lineWidth: 2))
                        .onTapGesture {
                            withAnimation { selectedBin = item.candidate.bin }
                        }
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .onMapCameraChange(frequency: .onEnd) { areaCenter = $0.region.center }
        .overlay(alignment: .top) {
            if step == .pan, pannedAway {
                Button { Task { await searchArea(radius: Self.maxDistanceM) } } label: {
                    Text("SEARCH THIS AREA")
                        .font(.appMonospacedCaption(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(Capsule().fill(AppColors.accent))
                }
                .padding(.top, 12)
                .transition(.opacity)
            }
        }
    }

    /// The map has moved off the last searched spot by more than a block.
    private var pannedAway: Bool {
        guard let areaCenter else { return false }
        guard let searchedCenter else { return true }
        return areaCenter.distance(to: searchedCenter) > 60
    }

    private func fitCamera() {
        var coords = shown.map { $0.candidate.footprint.centroid }
        if let user = frozenUser { coords.append(user) }
        guard !coords.isEmpty else { return }
        let lats = coords.map(\.latitude), lngs = coords.map(\.longitude)
        let center = CLLocationCoordinate2D(
            latitude: (lats.min()! + lats.max()!) / 2,
            longitude: (lngs.min()! + lngs.max()!) / 2
        )
        let span = MKCoordinateSpan(
            latitudeDelta: max(0.0016, (lats.max()! - lats.min()!) * 1.5),
            longitudeDelta: max(0.0016, (lngs.max()! - lngs.min()!) * 1.5)
        )
        camera = .region(MKCoordinateRegion(center: center, span: span))
    }

    // MARK: - Cards

    /// One card, for the selected building. Swipe to step through the list.
    ///
    /// This was a paging TabView bound two-way to `selectedBin`. When a pin
    /// tap moved the selection several pages over, the pager reported the
    /// pages it scrolled PAST back into the binding, so the selection could
    /// settle on a neighbour and CONFIRM logged the building next door. Now
    /// the selection is the only source of truth and the card just renders it.
    private var cards: some View {
        let index = shown.firstIndex { $0.candidate.bin == selectedBin }
        return Group {
            if let index {
                card(for: shown[index], index: index)
                    .id(shown[index].id)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 148)
        .padding(.top, 10)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    guard let index, abs(value.translation.width) > abs(value.translation.height) else { return }
                    let next = value.translation.width < 0 ? index + 1 : index - 1
                    guard shown.indices.contains(next) else { return }
                    withAnimation(.easeInOut(duration: 0.2)) { selectedBin = shown[next].candidate.bin }
                }
        )
    }

    private func card(for item: Ranked, index: Int) -> some View {
        let c = item.candidate
        return HStack(spacing: 14) {
            LookAroundThumb(
                bin: c.bin,
                name: c.hasRealName ? c.displayName : nil,
                address: c.address,
                borough: nil,
                lat: c.footprint.centroid.latitude,
                lng: c.footprint.centroid.longitude
            ) {
                ZStack {
                    Rectangle().fill(Color.primary.opacity(0.06))
                    Image(systemName: "building.2")
                        .font(.appTitle3)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 116, height: 116)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 5) {
                Text("\(index + 1)/\(shown.count)")
                    .font(.appMonospacedCaption(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(c.displayName.uppercased())
                    .font(.appHeadline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                if c.hasRealName, let address = c.address, !address.isEmpty {
                    Text(address)
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(positionText(item))
                    .font(.appMonospacedCaption(size: 11, weight: .semibold))
                    .foregroundStyle(AppColors.archetypeColor(for: c.aesthetic ?? ""))
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(c.bin == selectedBin ? AppColors.accent : .clear, lineWidth: 2)
        )
    }

    private func positionText(_ item: Ranked) -> String {
        let feet = (item.distanceM * 3.28084 / 5).rounded() * 5
        var parts = ["\(Int(feet)) FT"]
        if let off = item.offFacing {
            parts.append(relativeDirection(off))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Actions

    private var actionRow: some View {
        HStack(spacing: 12) {
            if step != .pan {
                Button(action: noneOfThese) {
                    Text("NONE OF THESE")
                        .font(.appMonospacedCaption(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
            }
            Button(action: confirm) {
                Text("CONFIRM")
                    .font(.appMonospacedCaption(size: 12, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(Capsule().fill(AppColors.accent))
            }
            .disabled(shown.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func noneOfThese() {
        switch step {
        case .nearby:
            step = .wide
            Task { await searchArea(radius: Self.wideRadiusM, around: frozenUser) }
        case .wide, .pan:
            withAnimation { step = .pan }
            searchedCenter = areaCenter
        }
    }

    /// The buildings around the map's centre, nearest the centre first.
    private func searchArea(radius: Double, around: CLLocationCoordinate2D? = nil) async {
        guard let center = around ?? areaCenter ?? frozenUser, !areaLoading else { return }
        searchedCenter = center
        areaLoading = true
        defer { areaLoading = false }
        let footprints = await ScanFootprintService.shared.buildings(around: center)
            .map { ($0, $0.centroid.distance(to: center)) }
            .filter { $0.1 <= radius }
            .sorted { $0.1 < $1.1 }
        let unknown = footprints.prefix(Self.allCount).map(\.0.bin)
            .filter { BuildingCacheService.shared.cachedBuilding(for: $0) == nil && GPSGridCacheService.shared.findByBIN($0) == nil }
        let fetched = unknown.isEmpty ? [:] : await SearchService.shared.hydrateBuildings(bins: unknown)
        let ranked = footprints.map { fp, d -> Ranked in
            let row = BuildingCacheService.shared.cachedBuilding(for: fp.bin)
                ?? GPSGridCacheService.shared.findByBIN(fp.bin) ?? fetched[fp.bin]
            let name = row?.name.flatMap { $0.isEmpty ? nil : $0 } ?? fp.name
            let c = OverlayCandidate(
                footprint: fp,
                displayName: name ?? row?.address ?? "Unnamed building",
                hasRealName: name != nil,
                aesthetic: row?.primaryAesthetic,
                address: row?.address
            )
            return Ranked(candidate: c, distanceM: d, bearing: 0, offFacing: nil, occluded: false)
        }
        nearby = ranked
        // Named buildings first: from far away you are after a landmark.
        shown = Array(ranked.prefix(Self.allCount).sorted {
            if $0.candidate.hasRealName != $1.candidate.hasRealName { return $0.candidate.hasRealName }
            return $0.distanceM < $1.distanceM
        })
        selectedBin = shown.first?.candidate.bin
        if step == .wide { fitCamera() }
    }

    private func confirm() {
        guard let bin = selectedBin,
              let pick = shown.first(where: { $0.candidate.bin == bin }) else { return }
        // Picked from a panned area: open it, but it is not a scan.
        if areaMode, let onSearchPick {
            let c = pick.candidate
            dismiss()
            onSearchPick(ScanMatch(
                bin: c.bin, name: c.hasRealName ? c.displayName : nil, address: c.address,
                latitude: c.footprint.centroid.latitude, longitude: c.footprint.centroid.longitude
            ))
            return
        }
        onPick(pick.candidate)
    }

    // MARK: - Direction helpers

    private func relativeDirection(_ offDegrees: Double) -> String {
        let a = abs(offDegrees)
        let side = offDegrees < 0 ? "LEFT" : "RIGHT"
        switch a {
        case ..<20: return "AHEAD"
        case ..<60: return "AHEAD \(side)"
        case ..<120: return side
        default: return "BEHIND"
        }
    }

    private func cardinal(_ degrees: Double) -> String {
        let dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let idx = Int((degrees + 22.5).truncatingRemainder(dividingBy: 360) / 45)
        return dirs[max(0, min(7, idx))]
    }
}

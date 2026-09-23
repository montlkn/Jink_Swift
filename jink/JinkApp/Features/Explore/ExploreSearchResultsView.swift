import SwiftUI
import MapKit

// MARK: - Grok Live Panel

struct KitLivePanel: View {
    let text: String
    let isStreaming: Bool

    /// Shared renderer — native bold/italic, citations stripped, no stray
    /// asterisks. `stripStreaming` additionally withholds a half-arrived
    /// citation token while this panel is live-streaming.
    private var richText: Text {
        Text(narrativeAttributed(InlineCitations.stripStreaming(text)))
            .font(.appCaption)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            richText
                .foregroundStyle(.primary.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Results List (unified, interleaved — used by KitSearchSurface)
//
// ONE list driven by `vm.unifiedHits` order — no more mutually-exclusive
// building/venue/POI buckets. Each hit renders as the row matching its `type`.
// Falls back to the legacy `searchResults` (ILIKE path) when unifiedHits is
// empty but the backend was unreachable.

/// Tap dispatch for a unified hit — shared by every detent of the one
/// `KitSearchSurface` sheet, so tapping a hit does the same thing (recenter +
/// open detail / venue sheet) regardless of how far the sheet is pulled up.
func handleUnifiedHitTap(
    _ hit: UnifiedHit,
    vm: ExploreViewModel,
    onSelect: (Building) -> Void,
    onRecenter: (CLLocationCoordinate2D) -> Void,
    /// Marks the hit as the selected map pin, so tapping a ROW highlights the
    /// same pin that tapping the pin would. Without this the list and the map
    /// had no shared notion of "the thing you're looking at" — which is why
    /// selecting a result left every pin looking identical.
    onSelectPin: ((UnifiedHit) -> Void)? = nil
) {
    onSelectPin?(hit)
    switch hit.type {
    case "building":
        if let bin = hit.cleanBin, let building = vm.buildingsByBin[bin] {
            if let c = hit.coordinate { onRecenter(c) }
            onSelect(building)
        } else if let c = hit.coordinate {
            onRecenter(c)
        }
    case "venue", "apple":
        if let c = hit.coordinate { onRecenter(c) }
        vm.selectedVenue = VenueHit(hit: hit)
    case "wiki":
        if let c = hit.coordinate { onRecenter(c) }
        vm.pendingLoreItem = hit.wikiLoreItem
    default:
        // lore / plaque / contribution. The pin now always exists (rendered
        // from the hit itself), so recentring lands on something visible even
        // when the full row was never fetched locally.
        if let c = hit.coordinate { onRecenter(c) }
    }
}

struct KitResultsList: View {
    let vm: ExploreViewModel
    var photosByBin: [String: String] = [:]
    let onSelect: (Building) -> Void
    let onRecenter: (CLLocationCoordinate2D) -> Void
    /// Marks the tapped hit as the selected map pin (see handleUnifiedHitTap).
    var onSelectPin: ((UnifiedHit) -> Void)? = nil

    var body: some View {
        LazyVStack(spacing: 8) {
            if !vm.unifiedHits.isEmpty {
                ForEach(vm.unifiedHits) { hit in
                    UnifiedHitRow(hit: hit, vm: vm, photosByBin: photosByBin) {
                        handleUnifiedHitTap(hit, vm: vm, onSelect: onSelect, onRecenter: onRecenter, onSelectPin: onSelectPin)
                    }
                }
            } else {
                // Backend-down ILIKE fallback — plain building rows only.
                ForEach(vm.searchResults) { building in
                    let cleanBin = building.bin.replacingOccurrences(of: ".0", with: "")
                    Button {
                        if let lat = building.latitude, let lng = building.longitude {
                            onRecenter(CLLocationCoordinate2D(latitude: lat, longitude: lng))
                        }
                        onSelect(building)
                    } label: {
                        DossierBuildingRow(
                            building: building,
                            distanceM: distanceMeters(to: building, from: vm.loadCenter),
                            userPhotoUrl: photosByBin[cleanBin]
                        )
                        .padding(8)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }

            // RA events render AFTER the unified hits, capped at 3 — they
            // supplement real venue/building results, never bury them.
            if !vm.searchedRAEvents.isEmpty {
                ForEach(vm.searchedRAEvents.prefix(3)) { event in
                    RAEventResultRow(event: event) {
                        if let c = event.coordinate { onRecenter(c) }
                    }
                }
            }
        }
    }
}

/// One row in the unified list, dispatching on `hit.type`.
struct UnifiedHitRow: View {
    let hit: UnifiedHit
    let vm: ExploreViewModel
    let photosByBin: [String: String]
    let action: () -> Void

    var body: some View {
        switch hit.type {
        case "building":
            if let bin = hit.cleanBin, let building = vm.buildingsByBin[bin] {
                Button(action: action) {
                    DossierBuildingRow(
                        building: building,
                        whyLine: hit.why,
                        distanceM: hit.distM,
                        badgePct: hit.matchPct,
                        badgeLabel: "MATCH",
                        userPhotoUrl: photosByBin[bin]
                    )
                    .padding(8)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            } else {
                UnifiedFallbackRow(hit: hit, action: action)
            }
        case "venue", "apple":
            // Apple results reuse the venue row wholesale — same shape, same
            // thumb strategy — and are marked as Apple-sourced by their
            // accent line rather than a different-looking card.
            VenueResultRow(hit: hit, action: action)
        default:
            LoreHitRow(hit: hit, action: action)
        }
    }
}

// MARK: - Query facet chips

/// Removable chips showing how the query parsed (backend-computed, e.g.
/// style/material/year/borough). Tapping ✕ re-runs search without that facet.
struct SearchFacetChips: View {
    let vm: ExploreViewModel
    let center: CLLocationCoordinate2D?

    /// User-applied filters (from the "add filter" sheet) rendered as removable
    /// chips alongside server-parsed facets. Distinguished only by a small
    /// slider icon per spec — same thinMaterial capsule styling.
    private var userFilterChips: [(param: String, label: String)] {
        let f = vm.activeFilters
        var chips: [(String, String)] = []
        if let yf = f.yearFrom, let yt = f.yearTo {
            chips.append(("year_from", "\(yf)–\(yt)"))
        } else if let yf = f.yearFrom {
            chips.append(("year_from", "from \(yf)"))
        } else if let yt = f.yearTo {
            chips.append(("year_to", "to \(yt)"))
        }
        if let v = f.styleFamily { chips.append(("style_family", v)) }
        if let v = f.borough { chips.append(("borough", v)) }
        if let v = f.material { chips.append(("material", v)) }
        if let v = f.loreStatus { chips.append(("lore_status", v)) }
        if f.landmark == "true" { chips.append(("landmark", "Landmark")) }
        return chips
    }

    var body: some View {
        // The auto-parsed backend facets (one chip per style found among the
        // results — "Contemporary / Deconstructivism / Modern / Post...")
        // were pure noise for a semantic query: they just restate what's
        // already on each row's meta line, aren't a real filter (removing one
        // just re-runs the same query per `removeFacet`'s doc comment), and
        // multiply into an unreadable row for a broad query. Dropped — only
        // the user's OWN applied filters (from the "add filter" sheet, which
        // genuinely narrow the query) still show as removable chips.
        if !userFilterChips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(userFilterChips, id: \.param) { chip in
                        HStack(spacing: 4) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 8, weight: .bold))
                            Text(chip.label)
                                .font(.appMonospacedCaption(size: 10, weight: .bold))
                                .lineLimit(1)
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(AppColors.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.thinMaterial, in: Capsule())
                        .contentShape(Capsule())
                        .onTapGesture { vm.clearFilter(param: chip.param, center: center) }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

// MARK: - List rows (full-width)
//
// Building hits render via the shared `DossierBuildingRow` (BuildingDossierShared.swift)
// so search results match SimilarBuildings/FilteredBuildings visually.

/// Straight-line metres from `center` to `building`, for the DossierBuildingRow
/// metadata line — used by the ILIKE-fallback path, which has no `dist_m` from
/// the backend the way unified hits do.
func distanceMeters(to building: Building, from center: CLLocationCoordinate2D?) -> Double? {
    guard let center, let lat = building.latitude, let lng = building.longitude else { return nil }
    return CLLocation(latitude: lat, longitude: lng)
        .distance(from: CLLocation(latitude: center.latitude, longitude: center.longitude))
}

/// Shared skeleton for every non-building hit row — same 64×64 thumb, title,
/// dot+mono meta line, optional why-line, and trailing chevron that
/// `DossierBuildingRow` uses, so the whole results list reads as one family
/// regardless of hit type.
struct CompactHitRow<Thumb: View>: View {
    let title: String
    var metaDotColor: Color? = nil
    var metaText: String? = nil
    var accentLine: String? = nil
    var whyLine: String? = nil
    @ViewBuilder let thumb: () -> Thumb
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                thumb()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.appFootnoteBold)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if metaDotColor != nil || metaText != nil {
                        HStack(spacing: 5) {
                            if let metaDotColor {
                                Circle().fill(metaDotColor).frame(width: 6, height: 6)
                            }
                            if let metaText {
                                Text(metaText)
                                    .font(.appMonospacedCaption(size: 9, weight: .bold))
                                    .tracking(0.5)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    if let accentLine {
                        Text(accentLine)
                            .font(.appMonospacedCaption(size: 9, weight: .bold))
                            .tracking(0.5)
                            .foregroundStyle(AppColors.accent)
                            .lineLimit(1)
                    }
                    if let whyLine, !whyLine.isEmpty {
                        Text(whyLine)
                            .font(.appCaption2)
                            .foregroundStyle(.primary.opacity(0.72))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 24)
            }
            .padding(8)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}

/// A "building" hit the backend returned but hydration didn't resolve (should
/// be rare — network/DB hiccup). Renders directly from the hit fields.
struct UnifiedFallbackRow: View {
    let hit: UnifiedHit
    let action: () -> Void

    var body: some View {
        CompactHitRow(title: hit.name, whyLine: hit.why) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color(.systemGray5))
                Image(systemName: "building.columns").font(.system(size: 22)).foregroundStyle(AppColors.accent.opacity(0.6))
            }
        } action: {
            action()
        }
        let cleanBin = bin.replacingOccurrences(of: ".0", with: "")
        let rows: [ScanRow]? = try? await SupabaseService.shared.buildingsClient
            .from("scans")
            .select("user_photo_url")
            .eq("user_id", value: userId)
            .eq("confirmed_bin", value: cleanBin)
            .not("user_photo_url", operator: .is, value: "null")
            .order("created_at", ascending: false)
            .limit(1)
            .execute()
            .value
        let url = rows?.first?.userPhotoUrl
        return url
    }
}

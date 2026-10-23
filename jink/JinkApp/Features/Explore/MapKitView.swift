import SwiftUI
import MapKit
import os

/// Precomputed per-building display inputs. Built once per recompute in
/// `recomputeMapItems` (off the render path) so annotation views are pure
/// functions of this struct — no Set lookups or cache scans per frame.
struct BuildingPinMeta: Equatable {
    var role: MapView.KitRole
    var isScanned: Bool
    var hasMemory: Bool
    var labelAllowed: Bool
    /// "Unusual for THIS block" — server-banded, never a raw sigma. Nil means
    /// not measured yet (or no neighbours to measure against), which must read
    /// as unknown rather than as ordinary: 1,360 buildings have no neighbour
    /// data at all, and treating absence as "not unusual" is how the old
    /// neighbour_count column became a constant nobody questioned.
    var anomalyBand: String? = nil
    /// Legacy sonar highlight. Sonar is gone; always false.
    var isSonar: Bool = false
}

/// Reference-type annotation MapKit can manage in its reuse pool. Carries the
/// building plus its precomputed meta. Clustering is NOT native: the
/// coordinator's declutter pass (MapDeclutter) decides what is on the map.
final class BuildingAnnotation: NSObject, MKAnnotation, MapStackHost {
    let building: Building
    var meta: BuildingPinMeta
    /// Marks this pin absorbed in the declutter pass (drawn as a +N badge).
    var stack: MapStack?
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var cleanBin: String { building.bin.replacingOccurrences(of: ".0", with: "") }

    init(building: Building, meta: BuildingPinMeta, coordinate: CLLocationCoordinate2D) {
        self.building = building
        self.meta = meta
        self.coordinate = coordinate
        super.init()
    }
}

/// One annotation type for all the low-count overlay layers. The `payload`
/// enum carries the model + identity; the hosted view switches on it. A stable
/// `id` lets the sync diff without remove/re-add churn.
final class OverlayAnnotation: NSObject, MKAnnotation, MapStackHost {
    enum Payload {
        case loreItem(LoreItem)
        case loreEvent(LoreEvent)
        /// Lens-mode cross-layer pick — a lore entry promoted to pick status.
        /// Renders as a pill (LorePickPill) instead of the lore layer's dot pin.
        case lorePick(LoreEvent)
        case loreStack(events: [LoreEvent])
        case plaque(PlaqueMark)
        /// Named area (park / cemetery) — renders as a PlacePin tag.
        case place(Place)
        case community(CommunityPost)
        case raEvent(RAEvent)
        /// Events & Music: every listing at one place (cinema, gallery, park).
        case eventGroup(CulturalEventGroup)
        case droppedPin
        /// Discovery-route preview stop — numbered, tinted by source.
        case routeStop(RouteStop, index: Int, highlighted: Bool)
        /// A non-building search hit (lore / plaque / contribution / Apple POI)
        /// rendered STRAIGHT from the unified result, not from a locally
        /// fetched row. The layer arrays above can only show a hit whose full
        /// row happens to be loaded, which for search meant a matched result
        /// outside the lore/plaque fetch radius — or any contribution at all —
        /// silently had no pin. The hit already carries name/coord/type.
        case searchHit(UnifiedHit, emphasis: SearchPinEmphasis)
    }
    let id: String
    let payload: Payload
    @objc dynamic var coordinate: CLLocationCoordinate2D
    /// Marks this pin absorbed in the declutter pass (drawn as a +N badge).
    var stack: MapStack?

    init(id: String, payload: Payload, coordinate: CLLocationCoordinate2D) {
        self.id = id
        self.payload = payload
        self.coordinate = coordinate
        super.init()
    }
}

/// UIKit `MKMapView` wrapped for SwiftUI. Replaces the SwiftUI `Map` so the
/// Explore map can use MapKit's annotation **reuse pool** — the cost of
/// rendering scales with *visible* annotations, not total data, which the
/// SwiftUI `Map` could not do (it hosts every annotation in its own
/// `UIHostingController` and repositions all of them every frame).
///
/// Only the map surface lives here; all chrome (search bar, LAYERS panel, Kit
/// orb, legend, sheets) stays SwiftUI and overlays this representable in
/// `MapView.mainContentView`.
///
/// Build phase: STEP 2 — bare map + camera plumbing + recenter. Annotations
/// are added in later steps; `viewFor` / annotation sync are stubbed for now.
struct MapKitView: UIViewRepresentable {
    /// Programmatic camera target. When this changes via `recenter` (search,
    /// tap-to-zoom, location button), the map animates to it. User pans/zooms
    /// do NOT write back here per-frame — they flow out through the camera
    /// callbacks instead, so there's no feedback loop.
    @Binding var region: MKCoordinateRegion
    /// Bumped by the SwiftUI side whenever it wants the map to move to `region`
    /// (so two consecutive recenters to nearby points still animate). A plain
    /// region-equality check would miss those.
    var programmaticMoveToken: Int
    var animateProgrammaticMove: Bool

    /// Cheap, per-camera-frame callback (search-here pill visibility only).
    var onCameraChangeLive: (MKCoordinateRegion) -> Void
    /// Heavy, debounced-to-gesture-end callback (region sync, canon reload …).
    var onCameraChangeEnd: (MKCoordinateRegion) -> Void

    // MARK: Building layer
    /// Whether the buildings layer is visible at all.
    var showBuildings: Bool
    /// Building items to pin. Collision and clustering across ALL layers
    /// happen in the coordinator's declutter pass, not upstream.
    var buildingItems: [MapItem]
    /// A content layer (lore, events, plaques, places, wiki, ghosts) is on.
    /// Only then is layer content decluttered (clusters, badges, the city
    /// heatmap). With it off the map shows every pin as-is.
    var declutterLayers: Bool = false
    /// Hide base building pins so only the chosen layers show. The selected
    /// building, search results, a sonar ping and the user's own marks stay.
    var hideBaseBuildings: Bool = false
    /// Read by the coordinator's own timer for the location arrow's heading.
    /// A reference, not a value: passing the heading itself would re-run
    /// updateUIView (and every annotation diff) on each turn of the phone.
    var locationService: LocationService? = nil
    /// Archive layer points (every era-filtered base building, uncapped by the
    /// per-cell thinning `buildingItems` went through). Non-empty only while
    /// the archive is on. At city tier these feed the density field and the
    /// ambient archive pins step aside, the same rule every other layer
    /// follows; closer in, buildings render as pins exactly as before.
    var archiveHeat: [ArchiveHeatPoint] = []
    /// The subset of `archiveHeat` the per-cell caps kept OFF the map. At
    /// neighborhood tier these become the field under the surviving dots, so
    /// a dense block glows instead of looking as sparse as an empty one.
    var archiveHidden: [ArchiveHeatPoint] = []
    /// Where the SwiftUI chrome starts and stops, in WINDOW coordinates,
    /// measured live by MapView: the bottom edge of the search bar and the top
    /// edge of the bottom controls. Marks between those edges and the screen
    /// edges are hidden rather than drawn behind the glass. Window space, not
    /// the SwiftUI frame of the map, because that frame stops above the tab
    /// bar while the MKMapView itself runs to the screen edge.
    /// Nil disables that band (route-preview takeover, before first layout).
    var hudTopY: CGFloat? = nil
    var hudBottomY: CGFloat? = nil
    /// Per-building display metadata, keyed by clean BIN, precomputed by
    /// `recomputeMapItems` so the annotation views never do per-frame work.
    var buildingMeta: [String: BuildingPinMeta]
    /// Currently-selected building BIN (for the pill's selected ring).
    var selectedBin: String?
    /// Smooth pill→dot morph factor, snapshotted per recompute.
    var registerStrength: Double
    var onSelectBuilding: (Building) -> Void
    var onMemoryTap: (String) -> Void

    // MARK: Overlay layers (lore / plaque / community / RA / dropped pin)
    /// All hosted as SwiftUI pins (low counts). Each is gated by its toggle in
    /// the parent; we just render whatever arrays we're handed.
    var loreItems: [LoreItem]
    var loreMapItems: [LoreMapItem]
    /// Lens-mode cross-layer picks (lore promoted to pick pills). Parent gates
    /// these to lens mode; taps route through `onSelectLensLorePick` so the
    /// funnel can distinguish them from lore-layer taps.
    var lensLorePicks: [LoreEvent]
    var onSelectLensLorePick: (LoreEvent) -> Void
    var plaques: [PlaqueMark]
    /// Named-area layer (parks + cemeteries). Low count; gated by its toggle
    /// upstream.
    var places: [Place]
    var communityPosts: [CommunityPost]
    var raEvents: [RAEvent]
    /// Ingested listings grouped per place. Defaulted so call sites that
    /// don't show the Events & Music layer need not pass it.
    var eventGroups: [CulturalEventGroup] = []
    /// Non-building search hits, rendered directly from the unified response
    /// so every result in the list has a pin regardless of what's cached.
    var searchHits: [UnifiedHit] = []
    /// `id` of the search hit the user tapped, if any — the others dim.
    var selectedSearchHitID: String? = nil
    var onSelectSearchHit: (UnifiedHit) -> Void = { _ in }
    var droppedPin: CLLocationCoordinate2D?
    var onSelectLoreItem: (LoreItem) -> Void
    var onSelectLoreEvent: (LoreEvent) -> Void
    var onSelectLoreStack: ([LoreEvent]) -> Void
    var onSelectPlaque: (PlaqueMark) -> Void
    var onSelectPlace: (Place) -> Void
    var onSelectCommunityPost: (CommunityPost) -> Void
    var onSelectRAEvent: (RAEvent) -> Void
    var onSelectEventGroup: (CulturalEventGroup) -> Void = { _ in }
    var onDroppedPinTap: () -> Void
    /// Long-press on the map — fed a precise coordinate (replaces the old
    /// manual screen-math drop-pin).
    var onLongPressDropPin: (CLLocationCoordinate2D) -> Void

    // MARK: Discovery-route preview (takeover mode)
    /// Ordered stops to pin (empty when preview mode is off). The polyline
    /// connects them; the circle is the cluster's bounding radius. `routeToken`
    /// bumps whenever the route identity changes so the coordinator rebuilds
    /// the MKOverlays exactly once per route, not per update pass.
    var routeStops: [RouteStop] = []
    var highlightedRouteStopIndex: Int? = nil
    var routeCircle: (center: CLLocationCoordinate2D, radius: CLLocationDistance)? = nil
    var routeToken: Int = 0
    var onSelectRouteStop: (Int) -> Void = { _ in }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator

        // Match the SwiftUI Map's look: muted standard, no Apple POIs, flat,
        // light. The app forces light scheme on the map.
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        config.showsTraffic = false
        map.preferredConfiguration = config
        map.overrideUserInterfaceStyle = .light

        map.showsUserLocation = true
        context.coordinator.startArrowUpdates(map)
        map.showsCompass = false
        map.showsScale = false
        // MapKit positions the Apple logo and Legal link against the map's
        // layout margins. Left at the default they sat underneath the LAYERS /
        // recenter row and the tab bar — attribution has to stay visible, so
        // lift it above our own bottom chrome rather than moving the controls.
        // Bottom left, from the bottom up: the Apple logo, then + / locate
        // (lifted to leave it room), then the story tab. Legal keeps clear of
        // the orb on the right.
        map.layoutMargins = UIEdgeInsets(top: 0, left: 16, bottom: 4, right: 92)
        map.pointOfInterestFilter = .excludingAll
        map.isRotateEnabled = false
        map.isPitchEnabled = false

        // Reuse identifiers — one per visual family so dequeued views are the
        // right subclass.
        map.register(BuildingPillAnnotationView.self, forAnnotationViewWithReuseIdentifier: BuildingPillAnnotationView.reuseID)
        map.register(BuildingDotAnnotationView.self, forAnnotationViewWithReuseIdentifier: BuildingDotAnnotationView.reuseID)
        map.register(MapClusterAnnotationView.self, forAnnotationViewWithReuseIdentifier: MapClusterAnnotationView.reuseID)
        map.register(OverlayAnnotationView.self, forAnnotationViewWithReuseIdentifier: OverlayAnnotationView.reuseID)

        // Long-press to drop a pin.
        let lp = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        lp.minimumPressDuration = 0.45
        map.addGestureRecognizer(lp)

        map.setRegion(region, animated: false)
        context.coordinator.lastProgrammaticToken = programmaticMoveToken

        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self

        // Only move the camera when the SwiftUI side asked for it (token bump).
        // Never echo the user's own gesture-driven region back into the map.
        if programmaticMoveToken != context.coordinator.lastProgrammaticToken {
            context.coordinator.lastProgrammaticToken = programmaticMoveToken
            // If the target is effectively where the map already is, MKMapView
            // won't fire `regionDidChangeAnimated` — which is the ONLY place
            // `isProgrammaticMove` is cleared. Setting the flag here would then
            // strand it `true` forever, and the next real user pan would take
            // the early-return branch in regionDidChangeAnimated and never call
            // `onCameraChangeEnd` → lore/wikipedia layers stop reloading on pan.
            // (Reproduces on device, where the startup recenter resolves to the
            // live-GPS camera that's already current; never on the simulator,
            // where GPS is static so the recenter actually moves the camera.)
            // So only arm the flag + setRegion when a real move will occur.
            if Self.regionsDiffer(map.region, region) {
                context.coordinator.armProgrammaticMove()
                map.setRegion(region, animated: animateProgrammaticMove)
            }
        }

        let hud = [hudTopY ?? -1, hudBottomY ?? -1]
        let hudChanged = context.coordinator.lastHUD != hud
        context.coordinator.syncAll(on: map)
        if hudChanged {
            context.coordinator.lastHUD = hud
            context.coordinator.applyHUDMask(on: map)
        }
        context.coordinator.syncRouteOverlays(on: map)
    }

    /// True only when the target region is far enough from the current one
    /// that `setRegion` will actually move the camera (and therefore fire
    /// `regionDidChangeAnimated`). Epsilon is ~a few metres of center drift and
    /// a small fraction of span, well below any deliberate recenter.
    static func regionsDiffer(_ a: MKCoordinateRegion, _ b: MKCoordinateRegion) -> Bool {
        let centerEps = 0.00005   // ~5.5m latitude
        let spanEps = 0.0005
        return abs(a.center.latitude - b.center.latitude) > centerEps
            || abs(a.center.longitude - b.center.longitude) > centerEps
            || abs(a.span.latitudeDelta - b.span.latitudeDelta) > spanEps
            || abs(a.span.longitudeDelta - b.span.longitudeDelta) > spanEps
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    // MARK: - Coordinator

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: MapKitView
        /// True while a programmatic `setRegion` is in flight, so the
        /// region-change delegate callbacks don't treat it as a user gesture
        /// and re-fire the heavy end handler (which would reload canon etc.).
        var isProgrammaticMove = false
        var lastProgrammaticToken = 0
        private var liveThrottle: Date = .distantPast
        /// Monotonic id for the in-flight programmatic move, so a stale timeout
        /// can't clear a flag belonging to a newer move.
        private var programmaticMoveID = 0

        init(_ parent: MapKitView) { self.parent = parent }

        private weak var arrowMap: MKMapView?
        private var arrowTimer: Timer?
        private var lastArrowRotation: Double = .nan

        /// Points the location arrow where the phone faces, net of the map's
        /// own rotation. A light poll: it touches one layer, never SwiftUI.
        func startArrowUpdates(_ map: MKMapView) {
            arrowMap = map
            guard arrowTimer == nil else { return }
            arrowTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateArrow() }
            }
        }

        func updateArrow() {
            guard let map = arrowMap,
                  let view = map.view(for: map.userLocation) as? HeadingArrowAnnotationView,
                  let heading = parent.locationService?.smoothedHeading else { return }
            var r = (heading - map.camera.heading).truncatingRemainder(dividingBy: 360)
            if r < 0 { r += 360 }
            guard lastArrowRotation.isNaN || abs(r - lastArrowRotation) > 1 else { return }
            lastArrowRotation = r
            view.setRotation(r)
        }

        deinit { arrowTimer?.invalidate() }

        /// Arm the programmatic-move flag with a timeout self-heal. If
        /// `regionDidChangeAnimated` never fires (MKMapView occasionally drops
        /// it), the flag would otherwise stay `true` forever and suppress every
        /// future pan's end-handler. The timeout clears it defensively.
        func armProgrammaticMove() {
            isProgrammaticMove = true
            programmaticMoveID &+= 1
            let id = programmaticMoveID
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.programmaticMoveID == id, self.isProgrammaticMove else { return }
                self.isProgrammaticMove = false
            }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            let region = mapView.region
            relayoutIfNeeded(on: mapView)
            nudgeEdgePills(on: mapView)
            applyHUDMask(on: mapView)
            if isProgrammaticMove {
                // The programmatic move settled — sync region out once so the
                // SwiftUI mirror matches, but skip the heavy end handler.
                isProgrammaticMove = false
                programmaticMoveID &+= 1   // invalidate any pending timeout self-heal
                parent.onCameraChangeLive(region)
                return
            }
            // User-driven settle: both callbacks fire.
            parent.onCameraChangeLive(region)
            parent.onCameraChangeEnd(region)
            schedulePinSetLog(on: mapView)
        }

        // MARK: Choice-set logging
        //
        // The pins that were shown and NOT tapped are the label. A tap is ~1 bit;
        // "one of these 20, at this location" is ~4.3 bits and it is
        // counterfactual. It also cannot be backfilled — once the map moves, the
        // set that was on screen is gone. See docs/ROADMAP_2026_08.md item 1.
        //
        // Logged on settle rather than in syncAll, which runs on
        // every diff as pins stream in and would emit dozens of events per pan.
        // Debounced so a flick-scroll across the city logs where you stopped, not
        // every frame it passed over, and deduped so idling on one view does not
        // repeat the same set.
        private var pinSetLogTask: Task<Void, Never>?
        private var lastLoggedPinSet: Set<String> = []

        func schedulePinSetLog(on map: MKMapView) {
            pinSetLogTask?.cancel()
            // Only buildings that are actually drawn as their own pin — a
            // building folded into a cluster mark was not "shown".
            let annotated = Set(onMap.keys.compactMap { $0.hasPrefix("b_") ? String($0.dropFirst(2)) : nil })
            // Ordered by the parent's item order (picks first), NOT by the
            // dictionary's, so the logged set carries a rank. A Set would make
            // "which of these was chosen" answerable but "out of what ordering"
            // not, and the ordering is the label worth having.
            let orderedBins: [String] = parent.buildingItems.compactMap { item in
                guard case .single(let b) = item else { return nil }
                let clean = b.bin.replacingOccurrences(of: ".0", with: "")
                return annotated.contains(clean) ? clean : nil
            }
            let region = map.region
            pinSetLogTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled, let self else { return }
                guard !annotated.isEmpty, annotated != self.lastLoggedPinSet else { return }
                self.lastLoggedPinSet = annotated
                // Span in metres so density is comparable across zoom levels;
                // latitude degrees are ~111km everywhere, longitude is not.
                let spanMeters = region.span.latitudeDelta * 111_000
                // Single dual-write path: this emits the PostHog event AND
                // mirrors the row to Postgres. Logging here rather than at the
                // recompute means the set is what MapKit actually has on screen
                // after its own diffing, debounced past the pan.
                ChoiceEventService.shared.recordImpression(
                    surface: .map,
                    candidates: orderedBins.enumerated().map { .init(id: $1, rank: $0) },
                    centerLat: region.center.latitude,
                    centerLng: region.center.longitude,
                    spanMeters: spanMeters
                )
            }
        }

        /// Keep every on-screen pill inside the viewport. Cheap: the pill family
        /// is a low-count tier, and each view early-outs when its offset is
        /// already correct.
        private func nudgeEdgePills(on map: MKMapView) {
            for ann in map.annotations {
                guard let v = map.view(for: ann) as? BuildingPillAnnotationView else { continue }
                v.applyEdgeNudge(on: map)
            }
        }

        /// Live during pinch: re-lay out the moment the camera crosses a zoom
        /// bucket, so marks merge and split as you zoom instead of piling up
        /// until the gesture ends. Within a bucket this is a key compare.
        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            relayoutIfNeeded(on: mapView)
            applyHUDMask(on: mapView)
        }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            // Light throttle on the live callback during a drag so the
            // search-here check doesn't run every single frame.
            let now = Date()
            guard now.timeIntervalSince(liveThrottle) > 0.1 else { return }
            liveThrottle = now
            parent.onCameraChangeLive(mapView.region)
        }

        // MARK: Annotation pools
        //
        // Two stages, deliberately separate:
        //  1. POOLS — every mark the parent wants to exist, as long-lived
        //     annotation objects keyed by identity (clean BIN / overlay id).
        //     Diffed against the parent's arrays, so a recompute that returns
        //     the same data touches nothing.
        //  2. LAYOUT — the declutter pass decides which pool members are
        //     actually on the map at this zoom, and which fold into a cluster
        //     mark or a +N badge. Re-run only when the pool changes or the
        //     camera crosses a zoom bucket; a pan within a bucket re-runs
        //     nothing, which is what keeps pins from churning.

        /// Every building the parent handed us, keyed by clean BIN.
        private var buildingPool: [String: BuildingAnnotation] = [:]
        /// Every overlay mark the parent handed us, keyed by stable id.
        private var overlayPool: [String: OverlayAnnotation] = [:]
        /// What is actually added to the map right now, keyed by layout key
        /// ("b_<bin>", overlay id, "cl_<seed key>").
        private var onMap: [String: MKAnnotation] = [:]
        /// Set whenever a pool changes membership or meta; cleared by layout.
        private var poolDirty = true
        private var lastLayoutKey: LayoutKey?
        private var lastSelectedBin: String?
        weak var mapView: MKMapView?
        var lastHUD: [CGFloat] = []

        private struct LayoutKey: Equatable {
            let tier: MapZoomTier
            let bucket: Double
        }

        /// Parent-driven entry point, from `updateUIView`.
        func syncAll(on map: MKMapView) {
            mapView = map
            syncBuildingPool(on: map)
            let buildingsChanged = poolDirty
            syncOverlayPool()
            syncArchiveHeat()
            if poolDirty { densityDirty = true }
            relayoutIfNeeded(on: map)
            // Pins usually land after the first camera settle, so logging only
            // on settle recorded nothing for anyone who never panned.
            if buildingsChanged { schedulePinSetLog(on: map) }
        }

        private func syncBuildingPool(on map: MKMapView) {
            var desired: [String: (Building, BuildingPinMeta, CLLocationCoordinate2D)] = [:]
            if parent.showBuildings {
                for item in parent.buildingItems {
                    guard case .single(let b) = item,
                          let lat = b.latitude, let lng = b.longitude else { continue }
                    let clean = b.bin.replacingOccurrences(of: ".0", with: "")
                    let meta = parent.buildingMeta[clean]
                        ?? BuildingPinMeta(role: .defaultLandmark, isScanned: false, hasMemory: false, labelAllowed: false)
                    desired[clean] = (b, meta, CLLocationCoordinate2D(latitude: lat, longitude: lng))
                }
            }

            let existing = Set(buildingPool.keys)
            let want = Set(desired.keys)
            for bin in existing.subtracting(want) {
                buildingPool[bin] = nil
                poolDirty = true
            }
            for bin in want.subtracting(existing) {
                guard let (b, meta, coord) = desired[bin] else { continue }
                buildingPool[bin] = BuildingAnnotation(building: b, meta: meta, coordinate: coord)
                poolDirty = true
            }

            // Update IN PLACE any annotation whose meta changed (role flip,
            // memory added). Mutating `meta` + reconfiguring the live view
            // avoids the remove/re-add churn that made the map "constantly
            // shift" as canon/buildings streamed in. A BIN's coordinate never
            // changes, so coordinates are not touched.
            for bin in want.intersection(existing) {
                guard let ann = buildingPool[bin], let (_, meta, _) = desired[bin] else { continue }
                guard ann.meta != meta else { continue }
                let oldNeedsPill = (family(for: ann.meta) == .pill)
                let priorityChanged = ann.meta.role != meta.role
                    || ann.meta.hasMemory != meta.hasMemory
                    || ann.meta.isSonar != meta.isSonar
                ann.meta = meta
                if priorityChanged { poolDirty = true }
                guard onMap["b_\(bin)"] != nil, let v = map.view(for: ann) else { continue }
                if oldNeedsPill == (family(for: meta) == .pill) {
                    reconfigure(view: v, for: ann, on: map)
                } else {
                    // Tier crossed the pill/dot boundary — the view is the
                    // wrong subclass; cheapest correct path is a re-add of
                    // this one annotation.
                    map.removeAnnotation(ann)
                    map.addAnnotation(ann)
                }
            }

            // Selection is exempt from decluttering (the sheet is about that
            // pin, so it must be on the map), so a change re-runs layout and
            // refreshes the ring on the two pills involved.
            if parent.selectedBin != lastSelectedBin {
                let old = lastSelectedBin
                lastSelectedBin = parent.selectedBin
                poolDirty = true
                for raw in [old, parent.selectedBin].compactMap({ $0 }) {
                    let clean = raw.replacingOccurrences(of: ".0", with: "")
                    if let ann = buildingPool[clean], let v = map.view(for: ann) {
                        reconfigure(view: v, for: ann, on: map)
                    }
                }
            }
        }

        private func syncOverlayPool() {
            // Build the desired overlay set from whatever arrays the parent
            // handed us (already gated by layer toggles upstream).
            var desired: [String: (OverlayAnnotation.Payload, CLLocationCoordinate2D)] = [:]
            func add(_ id: String, _ payload: OverlayAnnotation.Payload, _ coord: CLLocationCoordinate2D) {
                desired[id] = (payload, coord)
            }
            for i in parent.loreItems { add("lore_\(i.id)", .loreItem(i), i.coordinate) }
            for e in parent.lensLorePicks { add("lenspick_\(e.id)", .lorePick(e), e.coordinate) }
            for item in parent.loreMapItems {
                switch item {
                case .single(let e): add("loreev_\(e.id)", .loreEvent(e), e.coordinate)
                case .stack(let events, let c, let stackKey):
                    // Membership is part of identity: a stack that gains a
                    // story must redraw its count.
                    add("lorestk_\(stackKey)_\(events.count)", .loreStack(events: events), c)
                }
            }
            for p in parent.plaques { add("plaque_\(p.id)", .plaque(p), p.coordinate) }
            for pl in parent.places { add("place_\(pl.id)", .place(pl), pl.coordinate) }
            for post in parent.communityPosts {
                if let lat = post.latitude, let lng = post.longitude {
                    add("comm_\(post.id)", .community(post), CLLocationCoordinate2D(latitude: lat, longitude: lng))
                }
            }
            for e in parent.raEvents {
                if let c = e.coordinate { add("ra_\(e.id)", .raEvent(e), c) }
            }
            for g in parent.eventGroups {
                // Program signature in the id: a changed lineup re-hosts the
                // pin instead of keeping yesterday's title under a stable id.
                add("cev_\(g.id)_\(g.signature)", .eventGroup(g), g.coordinate)
            }
            if parent.searchHits.isEmpty { droppedHitIDs.removeAll() }
            for hit in parent.searchHits {
                guard let c = hit.coordinate else { continue }
                // Selection is baked into the id so a selection change re-adds
                // the affected pins (same trick as routeStop).
                let emphasis: SearchPinEmphasis
                if let selID = parent.selectedSearchHitID {
                    emphasis = (selID == hit.id) ? .selected : .dimmed
                } else {
                    emphasis = .normal
                }
                add("shit_\(hit.id)_\(emphasis)", .searchHit(hit, emphasis: emphasis), c)
            }
            if let pin = parent.droppedPin { add("droppedpin", .droppedPin, pin) }
            for (i, stop) in parent.routeStops.enumerated() {
                // Highlight state is baked into the id so paging the preview
                // card re-adds just the two affected pins.
                let highlighted = parent.highlightedRouteStopIndex == i
                add("route_\(stop.id)_\(highlighted)", .routeStop(stop, index: i, highlighted: highlighted), stop.coordinate)
            }

            let existing = Set(overlayPool.keys)
            let want = Set(desired.keys)
            for id in existing.subtracting(want) {
                overlayPool[id] = nil
                poolDirty = true
            }
            for id in want.subtracting(existing) {
                guard let (payload, coord) = desired[id] else { continue }
                overlayPool[id] = OverlayAnnotation(id: id, payload: payload, coordinate: coord)
                poolDirty = true
            }
        }

        // MARK: Declutter layout

        /// Re-run the layout if the pool changed or the camera crossed a zoom
        /// bucket / tier. Called from the parent sync and from every visible-
        /// region change; the key check makes the camera path nearly free.
        func relayoutIfNeeded(on map: MKMapView) {
            guard map.bounds.width > 0, map.visibleMapRect.size.width > 0 else { return }
            let mode = LayoutMode(
                declutter: parent.declutterLayers,
                hideBase: parent.hideBaseBuildings,
                archiveHeat: !parent.archiveHeat.isEmpty
            )
            if mode != lastMode { lastMode = mode; poolDirty = true; densityDirty = true }
            // No layer on: nothing depends on zoom, so the camera path is a
            // no-op and only a pool change re-runs layout.
            guard mode.declutter else {
                guard poolDirty else { return }
                poolDirty = false
                lastLayoutKey = nil
                layoutPlain(on: map)
                if densityOverlay != nil { removeDensityOverlay(on: map) }
                return
            }
            let scale = Double(map.bounds.width) / map.visibleMapRect.size.width
            let key = LayoutKey(
                tier: MapZoomTier.tier(forLatitudeDelta: map.region.span.latitudeDelta),
                bucket: MapDeclutter.bucket(forScale: scale)
            )
            guard poolDirty || key != lastLayoutKey else { return }
            let tierChanged = key.tier != lastLayoutKey?.tier
            poolDirty = false
            lastLayoutKey = key
            let state = mapPerfSignposter.beginInterval("declutterLayout")
            layout(on: map, tier: key.tier, scale: pow(2, key.bucket))
            mapPerfSignposter.endInterval("declutterLayout", state)
            if tierChanged || densityDirty { syncDensityOverlay(on: map, tier: key.tier) }
        }

        private struct LayoutMode: Equatable {
            let declutter: Bool
            let hideBase: Bool
            let archiveHeat: Bool
        }
        private var lastMode: LayoutMode?

        /// Base building pins that stay on the map while a content layer
        /// hides the rest: the selected building, search results, a paid
        /// sonar ping, and the user's own marks (wishlist, saved passages).
        private func keepsBuildingWithLayersOn(_ ann: BuildingAnnotation) -> Bool {
            if isExempt(ann) { return true }
            return ann.meta.hasMemory || ann.meta.role == .wantToVisit
        }

        /// Buildings that are on the map in this mode. Never decluttered:
        /// with no layer on they all show, exactly as before decluttering.
        /// Exception: archive at city tier, where the ambient archive pins
        /// are carried by the density field and only Kit's headliner picks and
        /// the user's own marks stay as pins over it.
        private func desiredBuildings(tier: MapZoomTier? = nil) -> [String: MKAnnotation] {
            var out: [String: MKAnnotation] = [:]
            let hide = parent.hideBaseBuildings
            let heatArchive = tier == .city && !parent.archiveHeat.isEmpty
            for (bin, ann) in buildingPool {
                if hide && !keepsBuildingWithLayersOn(ann) { continue }
                if heatArchive && !(keepsBuildingWithLayersOn(ann) || ann.meta.role == .pick) { continue }
                out["b_\(bin)"] = ann
            }
            return out
        }

        /// No content layer on: every pool member is on the map as its own
        /// pin. No clusters, no badges, no heatmap.
        private func layoutPlain(on map: MKMapView) {
            var desired = desiredBuildings()
            for (id, ann) in overlayPool { desired[id] = ann }
            apply(desired: desired, stacks: [:], clusters: [:], on: map)
        }

        private func layout(on map: MKMapView, tier: MapZoomTier, scale: Double) {
            // Buildings are never candidates: they are either on (kept) or
            // hidden by the layer mode, and never feed clusters. The archive
            // feeds the city field through `archiveHeat`, not through here.
            var desired = desiredBuildings(tier: tier)
            var candidates: [DeclutterCandidate] = []
            candidates.reserveCapacity(overlayPool.count)
            for (id, ann) in overlayPool {
                guard let c = candidate(for: ann, key: id) else { desired[id] = ann; continue }
                candidates.append(c)
            }
            // Kept for the density field, which wants every layer mark
            // whatever the tier decides to draw.
            lastCandidates = candidates

            // City register: only headliners compete, for a handful of labels.
            // Everything else is carried by the density field.
            let pool: [DeclutterCandidate]
            if tier == .city {
                pool = candidates.filter { isCityLabel($0) }
            } else {
                pool = candidates
            }
            let groups = MapDeclutter.run(pool, scale: scale, tier: tier)

            var stacks: [String: MapStack] = [:]
            var clusters: [String: MapClusterAnnotation] = [:]
            var cityLandmarks = 0

            // Seeds in priority order, so the city cap keeps the best.
            let ordered = groups.sorted { a, b in
                let ca = pool[a.seed], cb = pool[b.seed]
                if ca.priority != cb.priority { return ca.priority > cb.priority }
                return ca.key < cb.key
            }
            for g in ordered {
                let seed = pool[g.seed]
                let members = g.members.map { pool[$0] }
                if tier == .city {
                    guard cityLandmarks < MapDeclutter.cityHeadlinerCap else { continue }
                    cityLandmarks += 1
                    desired[seed.key] = seed.annotation
                    continue
                }
                // Small overlaps are not worth a mark of their own: "+1" and
                // "+2" are noise. Members show beside the winner and may
                // overlap it slightly; one that would sit squarely on a shown
                // mark stays off until the next zoom step separates them.
                let hidden = members.filter { !$0.isAmbient }.reduce(0) { $0 + $1.weight }
                if hidden < MapDeclutter.minFoldCount {
                    desired[seed.key] = seed.annotation
                    var shown = [MapDeclutter.drawnRect(for: seed, scale: scale)]
                    for m in members {
                        let r = MapDeclutter.drawnRect(for: m, scale: scale)
                        guard !shown.contains(where: { MapDeclutter.buries(r, $0) }) else { continue }
                        desired[m.key] = m.annotation
                        shown.append(r)
                    }
                    continue
                }
                if tier == .neighborhood && !seed.isHeadliner {
                    let ck = "cl_\(seed.key)"
                    clusters[ck] = makeCluster(key: ck, seed: seed, members: members)
                    desired[ck] = clusters[ck]
                } else {
                    desired[seed.key] = seed.annotation
                    if let s = makeStack(seed: seed, members: members) { stacks[seed.key] = s }
                }
            }

            apply(desired: desired, stacks: stacks, clusters: clusters, on: map)
        }

        /// Diff the desired set against what is on the map. Clusters keep
        /// their annotation object across layouts (same seed → same key), so a
        /// count change redraws in place instead of removing and re-adding.
        private func apply(
            desired: [String: MKAnnotation],
            stacks: [String: MapStack],
            clusters: [String: MapClusterAnnotation],
            on map: MKMapView
        ) {
            var toRemove: [MKAnnotation] = []
            for (key, ann) in onMap where desired[key] == nil {
                toRemove.append(ann)
                onMap[key] = nil
            }
            if !toRemove.isEmpty { map.removeAnnotations(toRemove) }

            var toAdd: [MKAnnotation] = []
            for (key, ann) in desired {
                if let live = onMap[key] {
                    if let liveCluster = live as? MapClusterAnnotation, let fresh = clusters[key] {
                        guard liveCluster.count != fresh.count || liveCluster.segments != fresh.segments
                                || !MKMapRectEqualToRect(liveCluster.memberRect, fresh.memberRect) else { continue }
                        liveCluster.count = fresh.count
                        liveCluster.segments = fresh.segments
                        liveCluster.memberRect = fresh.memberRect
                        if let v = map.view(for: liveCluster) as? MapClusterAnnotationView {
                            v.configure(cluster: liveCluster)
                        }
                    }
                    continue
                }
                onMap[key] = ann
                toAdd.append(ann)
            }

            // Badges: set on the annotation (so a recycled view redraws from
            // it), then refresh any live view.
            for (key, ann) in onMap {
                guard let host = ann as? MapStackHost else { continue }
                let next = stacks[key]
                let changed = (host.stack?.count ?? 0) != (next?.count ?? 0)
                host.stack = next
                if changed, let v = map.view(for: ann) as? MapStackBadgeHosting {
                    v.applyStackBadge(next) { [weak self, weak ann] in
                        guard let ann else { return }
                        self?.handleStackTap(on: ann)
                    }
                }
            }

            if !toAdd.isEmpty { map.addAnnotations(toAdd) }

            // Pills added by this pass have no edge offset yet (their view isn't
            // in the hierarchy at configure time). Nudge on the next runloop
            // turn, once MapKit has laid the new views out.
            DispatchQueue.main.async { [weak self] in
                self?.nudgeEdgePills(on: map)
                self?.applyHUDMask(on: map)
            }
        }

        private func makeStack(seed: DeclutterCandidate, members: [DeclutterCandidate]) -> MapStack? {
            // Ambient texture folds silently — see DeclutterCandidate.isAmbient.
            let counted = members.filter { !$0.isAmbient }
            let count = counted.reduce(0) { $0 + $1.weight }
            guard count > 0 else { return nil }
            var rect = MKMapRect(origin: seed.point, size: MKMapSize(width: 0, height: 0))
            for m in counted { rect = rect.union(MKMapRect(origin: m.point, size: MKMapSize(width: 0, height: 0))) }
            return MapStack(count: count, members: counted.map(\.annotation), memberRect: rect)
        }

        private func makeCluster(key: String, seed: DeclutterCandidate, members: [DeclutterCandidate]) -> MapClusterAnnotation {
            let all = [seed] + members
            var rect = MKMapRect(origin: seed.point, size: MKMapSize(width: 0, height: 0))
            var byKind: [MapMarkKind: (count: Int, tints: [UIColor: Int])] = [:]
            var total = 0
            for m in all {
                total += m.weight
                rect = rect.union(MKMapRect(origin: m.point, size: MKMapSize(width: 0, height: 0)))
                var entry = byKind[m.kind] ?? (0, [:])
                entry.count += m.weight
                entry.tints[m.tint, default: 0] += m.weight
                byKind[m.kind] = entry
            }
            // One segment per layer, coloured by that layer's dominant tint
            // (dominant archetype for buildings, dominant category for lore).
            let segments: [MapClusterSegment] = MapMarkKind.allCases.compactMap { kind in
                guard let e = byKind[kind] else { return nil }
                let tint = e.tints.max { a, b in
                    a.value != b.value ? a.value < b.value : a.key.description < b.key.description
                }?.key ?? UIColor(AppColors.accent)
                return MapClusterSegment(kind: kind, color: tint, count: e.count)
            }
            return MapClusterAnnotation(
                key: key,
                coordinate: seed.annotation.coordinate,
                count: total,
                segments: segments,
                memberRect: rect
            )
        }

        // MARK: Candidate classification

        /// Marks that must never be decluttered away: the selected building,
        /// a paid sonar ping, explicit search results, and the transient UI
        /// marks (dropped pin, route stops, search hits).
        private func isExempt(_ ann: BuildingAnnotation) -> Bool {
            if ann.meta.isSonar || ann.meta.role == .searchResult { return true }
            if let sel = parent.selectedBin,
               sel.replacingOccurrences(of: ".0", with: "") == ann.cleanBin { return true }
            return false
        }

        /// City register labels over the density field: named places and
        /// Kit's lore picks.
        private func isCityLabel(_ c: DeclutterCandidate) -> Bool {
            guard let o = c.annotation as? OverlayAnnotation else { return false }
            switch o.payload {
            case .place, .lorePick: return true
            default: return false
            }
        }

        /// Nil for exempt overlay marks.
        ///
        /// Priority order is the product decision in one place: a user's
        /// photo beats an event beats a lore pick beats a named place beats a
        /// plaque beats a story beats a wiki stub. Events rank high because an
        /// event pin must keep its name; photos, events and named places keep
        /// their own pin at neighborhood zoom, stories fold into count marks.
        private func candidate(for ann: OverlayAnnotation, key: String) -> DeclutterCandidate? {
            let kind: MapMarkKind
            let priority: Int
            let footprint: MarkFootprint
            var tint: UIColor
            var weight = 1
            var headliner = false
            var ambient = false
            switch ann.payload {
            case .community(let post):
                kind = .photo; priority = 90; headliner = true
                // An event is a labelled pill, as wide as its name.
                if post.isEvent {
                    let label = CommunityPostPin.eventLabel(for: post)
                    footprint = MarkFootprint(width: 33 + MapPillLabel.width(of: label, font: .systemFont(ofSize: 11, weight: .bold)),
                                              height: 30)
                } else {
                    footprint = MarkFootprint(width: 30, height: 36)
                }
                tint = UIColor(CommunityPostPin.accent(for: post))
            case .place(let pl):
                kind = .place; priority = 80; headliner = true
                footprint = Self.tagFootprint(label: shortMapLabel(pl.name))
                tint = UIColor(pl.kind.pinColor)
            case .lorePick(let e):
                kind = .lore; priority = 84; headliner = true
                footprint = Self.tagFootprint(label: shortMapLabel(e.title))
                tint = UIColor(e.category.pinColor)
            case .plaque:
                kind = .plaque; priority = 60
                footprint = MarkFootprint(width: 28, height: 28)
                tint = UIColor(PlaquePin.edgeColor)
            case .loreStack(let events):
                kind = .lore; priority = 55
                footprint = MarkFootprint(width: 46, height: 46)
                weight = events.count
                let dominant = events.map(\.category)
                    .reduce(into: [LoreEvent.Category: Int]()) { $0[$1, default: 0] += 1 }
                    .max { $0.value != $1.value ? $0.value < $1.value : $0.key.rawValue < $1.key.rawValue }?.key
                tint = UIColor((dominant ?? .history).pinColor)
            case .loreEvent(let e):
                kind = .lore; priority = e.status.isGhost ? 48 : 50
                footprint = MarkFootprint(width: 34, height: 40)
                tint = UIColor(e.category.pinColor)
            case .raEvent(let ev):
                // Headliner: an event keeps its own labelled pill and wins
                // collisions against stories, so its name is never lost.
                kind = .event; priority = 86; headliner = true
                let s = RAEventPin.footprint(label: shortMapLabel(ev.title))
                footprint = MarkFootprint(width: s.width, height: s.height)
                tint = UIColor(AppColors.ink.primary)
            case .eventGroup(let g):
                kind = .event; priority = 86; headliner = true
                let s = RAEventPin.footprint(
                    label: CulturalEventPin.label(for: g),
                    count: g.events.count > 1 ? g.events.count : nil
                )
                footprint = MarkFootprint(width: s.width, height: s.height)
                weight = g.events.count
                tint = UIColor(AppColors.ink.primary)
            case .loreItem:
                // Wikipedia stubs are the thinnest layer: lowest priority, and
                // texture for badge purposes, so they never earn or cause a
                // +N badge. Drawn as the full LorePin (36pt disc + nub).
                kind = .wiki; priority = 5
                footprint = MarkFootprint(width: 38, height: 44)
                tint = UIColor(AppColors.ink.secondary)
                ambient = true
            case .droppedPin, .routeStop, .searchHit:
                return nil
            }
            return DeclutterCandidate(
                key: key,
                annotation: ann,
                point: MKMapPoint(ann.coordinate),
                priority: priority,
                kind: kind,
                tint: tint,
                footprint: footprint,
                weight: weight,
                isHeadliner: headliner,
                isAmbient: ambient
            )
        }

        /// Glyph + gap + measured label + padding, plus the nub, for the
        /// place / lore-pick tag pills. A dropped label leaves the glyph.
        private static func tagFootprint(label: String) -> MarkFootprint {
            let w = MapPillLabel.fittedWidth(of: label).map { $0 + 4 } ?? 0
            return MarkFootprint(width: 14 + w + 14, height: 32)
        }

        // MARK: HUD mask

        /// Hide every mark that sits under the search bar or the bottom
        /// controls. Visibility only, never add/remove,
        /// so it can run every camera frame without touching the layout or
        /// causing churn. The user's location dot is left alone.
        func applyHUDMask(on map: MKMapView) {
            let (top, bottom) = hudBand(on: map)
            for ann in onMap.values {
                guard let v = map.view(for: ann) else { continue }
                maskView(v, for: ann, on: map, top: top, bottom: bottom)
            }
        }

        /// Visible band between the chrome edges, in the map's own space.
        private func hudBand(on map: MKMapView) -> (CGFloat, CGFloat) {
            let top = parent.hudTopY.map { map.convert(CGPoint(x: 0, y: $0), from: nil).y } ?? -.greatestFiniteMagnitude
            let bottom = parent.hudBottomY.map { map.convert(CGPoint(x: 0, y: $0), from: nil).y } ?? .greatestFiniteMagnitude
            return (top, bottom)
        }

        private func maskView(_ v: MKAnnotationView, for ann: MKAnnotation, on map: MKMapView, top: CGFloat, bottom: CGFloat) {
            let p = map.convert(ann.coordinate, toPointTo: map)
            let size = v.bounds.size
            var rect = CGRect(
                x: p.x + v.centerOffset.x - size.width / 2,
                y: p.y + v.centerOffset.y - size.height / 2,
                width: size.width, height: size.height
            )
            // The +N badge hangs outside the view's bounds; it counts too.
            if let badge = (v as? MapStackBadgeHosting)?.stackBadge, !badge.isHidden {
                rect = rect.union(badge.frame.offsetBy(dx: rect.minX, dy: rect.minY))
            }
            let covered = rect.minY < top || rect.maxY > bottom
            // Hide the view's CONTENT, never the annotation view itself: MapKit
            // owns the view's alpha (fade-in on add) and hidden state, and
            // silently undid a mask set on either.
            if let m = v as? HUDMaskable, m.hudHidden != covered { m.hudHidden = covered }
        }

        /// Search pins that already played their drop.
        var droppedHitIDs = Set<String>()

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            let (top, bottom) = hudBand(on: mapView)
            var searchIndex = 0
            for v in views {
                guard let ann = v.annotation, !(ann is MKUserLocation) else { continue }
                maskView(v, for: ann, on: mapView, top: top, bottom: bottom)
                // Search results land rather than appear: a short drop and
                // fade, one after another, so the map visibly answers.
                // Once per hit: a selection change re-adds every search pin
                // (emphasis is in the id), and replaying the drop on each tap
                // made the whole map jump.
                if let o = ann as? OverlayAnnotation, case .searchHit(let hit, _) = o.payload,
                   droppedHitIDs.insert(hit.id).inserted {
                    let target = v.alpha
                    v.alpha = 0
                    v.transform = CGAffineTransform(translationX: 0, y: -14).scaledBy(x: 0.85, y: 0.85)
                    UIView.animate(
                        withDuration: 0.45, delay: 0.035 * Double(min(searchIndex, 12)),
                        usingSpringWithDamping: 0.72, initialSpringVelocity: 0.4,
                        options: [.allowUserInteraction, .beginFromCurrentState]
                    ) {
                        v.alpha = target
                        v.transform = .identity
                    }
                    searchIndex += 1
                }
            }
        }

        // MARK: Taps on clusters and badges

        /// Zoom so the group's members fill the screen. The floor stops a
        /// group of co-located marks from asking for a sub-building zoom.
        private func zoom(toFit rect: MKMapRect, on map: MKMapView) {
            let perMeter = MKMapPointsPerMeterAtLatitude(MKMapPoint(x: rect.midX, y: rect.midY).coordinate.latitude)
            let minSide = 220 * perMeter
            var r = rect
            if r.width < minSide { r = r.insetBy(dx: -(minSide - r.width) / 2, dy: 0) }
            if r.height < minSide { r = r.insetBy(dx: 0, dy: -(minSide - r.height) / 2) }
            // Always a real step in: never less than one zoom bucket.
            let current = map.visibleMapRect
            if r.width > current.width / 2 && r.height > current.height / 2 {
                r = MKMapRect(
                    x: r.midX - current.width / 4, y: r.midY - current.height / 4,
                    width: current.width / 2, height: current.height / 2
                )
            }
            map.setVisibleMapRect(r, edgePadding: UIEdgeInsets(top: 150, left: 48, bottom: 190, right: 48), animated: true)
        }

        /// +N badge tapped. If every mark involved is a story, open them as a
        /// list (they may be co-located and would never separate by zooming);
        /// otherwise zoom until they do.
        private func handleStackTap(on host: MKAnnotation) {
            guard let map = mapView, let stack = (host as? MapStackHost)?.stack else { return }
            var events: [LoreEvent] = []
            var allLore = true
            for a in [host] + stack.members {
                guard let o = a as? OverlayAnnotation else { allLore = false; break }
                switch o.payload {
                case .loreEvent(let e), .lorePick(let e): events.append(e)
                case .loreStack(let es): events.append(contentsOf: es)
                default: allLore = false
                }
                if !allLore { break }
            }
            if allLore, !events.isEmpty {
                parent.onSelectLoreStack(events)
            } else {
                zoom(toFit: stack.memberRect, on: map)
            }
        }

        // MARK: City-register density overlay

        private var densityOverlay: DensityOverlay?
        private var densityDirty = true
        private var lastCandidates: [DeclutterCandidate] = []
        private var lastArchiveHeatSignature: Int = 0

        /// Archive points changed (pan refetch, era filter): redraw the field
        /// and re-run layout even if the pinned building set did not move.
        private func syncArchiveHeat() {
            var h = Hasher()
            h.combine(parent.archiveHeat.count)
            for p in parent.archiveHeat {
                h.combine(p.coordinate.latitude); h.combine(p.coordinate.longitude); h.combine(p.count)
            }
            h.combine(parent.archiveHidden.count)
            for p in parent.archiveHidden {
                h.combine(p.coordinate.latitude); h.combine(p.coordinate.longitude); h.combine(p.count)
            }
            let sig = h.finalize()
            guard sig != lastArchiveHeatSignature else { return }
            lastArchiveHeatSignature = sig
            poolDirty = true
        }

        /// City tier with a layer on: one tiled overlay, fed the layer marks
        /// (never buildings). The overlay object lives for as long as the
        /// city tier does; data changes swap its samples and redraw tiles in
        /// place instead of replacing it (a replace re-tiles and flashes).
        private func syncDensityOverlay(on map: MKMapView, tier: MapZoomTier) {
            guard parent.declutterLayers, tier != .block else {
                removeDensityOverlay(on: map)
                return
            }
            densityDirty = false
            var samples: [DensitySample] = []
            if tier == .city {
                samples = lastCandidates.map {
                    DensitySample(point: $0.point, weight: Double($0.weight) * $0.kind.densityWeight)
                }
                // Archive buildings number in the hundreds against a few dozen
                // layer marks; at full weight they would flatten the lore and
                // posts peaks into one building-shaped blanket.
                for p in parent.archiveHeat {
                    samples.append(DensitySample(point: MKMapPoint(p.coordinate),
                                                 weight: MapDeclutter.archiveDensityWeight * Double(p.count)))
                }
            } else {
                // Neighborhood: layer marks are pins and clusters here, so the
                // field carries only the archive under the dots.
                for p in parent.archiveHidden {
                    samples.append(DensitySample(point: MKMapPoint(p.coordinate),
                                                 weight: MapDeclutter.archiveDensityWeight * Double(p.count)))
                }
            }
            guard !samples.isEmpty else {
                removeDensityOverlay(on: map)
                return
            }
            if let o = densityOverlay {
                if o.update(samples: samples) {
                    // Our own reference, not `map.renderer(for:)`, which is
                    // nil until MapKit has created the renderer; an update
                    // landing in that window left tiles drawn from old data.
                    densityRenderer?.setNeedsDisplay()
                }
            } else {
                let o = DensityOverlay()
                o.update(samples: samples)
                densityOverlay = o
                map.addOverlay(o, level: .aboveRoads)
            }
        }

        private func removeDensityOverlay(on map: MKMapView) {
            guard let o = densityOverlay else { return }
            map.removeOverlay(o)
            densityOverlay = nil
            densityRenderer = nil
        }
        private var densityRenderer: DensityOverlayRenderer?

        // MARK: Discovery-route overlays (polyline + radius circle)

        private var routeOverlays: [MKOverlay] = []
        private var lastRouteToken = 0

        func syncRouteOverlays(on map: MKMapView) {
            guard parent.routeToken != lastRouteToken else { return }
            lastRouteToken = parent.routeToken

            if !routeOverlays.isEmpty {
                map.removeOverlays(routeOverlays)
                routeOverlays.removeAll()
            }
            guard !parent.routeStops.isEmpty else { return }

            var coords = parent.routeStops.map(\.coordinate)
            let polyline = MKPolyline(coordinates: &coords, count: coords.count)
            routeOverlays.append(polyline)
            if let circle = parent.routeCircle {
                routeOverlays.append(MKCircle(center: circle.center, radius: circle.radius))
            }
            map.addOverlays(routeOverlays)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let density = overlay as? DensityOverlay {
                let r = DensityOverlayRenderer(
                    overlay: density,
                    tint: UIColor(AppColors.accent),
                    deep: UIColor(AppColors.daily)
                )
                densityRenderer = r
                return r
            }
            if let polyline = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: polyline)
                r.strokeColor = UIColor(AppColors.accent).withAlphaComponent(0.85)
                r.lineWidth = 3
                r.lineDashPattern = [6, 6]
                r.lineCap = .round
                return r
            }
            if let circle = overlay as? MKCircle {
                let r = MKCircleRenderer(circle: circle)
                r.fillColor = UIColor(AppColors.accent).withAlphaComponent(0.05)
                r.strokeColor = UIColor(AppColors.accent).withAlphaComponent(0.45)
                r.lineWidth = 1.5
                r.lineDashPattern = [4, 6]
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        // MARK: Long-press drop-pin

        @objc func handleLongPress(_ gr: UILongPressGestureRecognizer) {
            guard gr.state == .began, let map = gr.view as? MKMapView else { return }
            let point = gr.location(in: map)
            let coord = map.convert(point, toCoordinateFrom: map)
            parent.onLongPressDropPin(coord)
        }

        private enum ViewFamily { case pill, dot }
        private func family(for meta: BuildingPinMeta) -> ViewFamily {
            // Memory (saved-passage) buildings always take the hosted-pill
            // family regardless of tier — the CALayer dot can't render the
            // quote glyph, which made passage marks invisible on dot tiers.
            // A pinged building takes the hosted-pill family whatever its
            // own tier is. The CALayer dot tiers cannot draw the ring, and an
            // ambient dot is also subject to collision culling — so the one
            // pin the user just paid to be shown could be the one MapKit
            // decided not to draw.
            if meta.isSonar { return .pill }
            if meta.hasMemory { return .pill }
            switch meta.role {
            case .pick, .wantToVisit, .searchResult: return .pill
            case .demotedPick, .ghost, .defaultLandmark: return .dot
            }
        }

        /// Re-apply a building annotation's current meta to its existing view
        /// (used for in-place updates). Routes to the same configure paths as
        /// `viewFor` without dequeuing a fresh view.
        private func reconfigure(view: MKAnnotationView, for ann: BuildingAnnotation, on map: MKMapView) {
            switch family(for: ann.meta) {
            case .pill:
                if let v = view as? BuildingPillAnnotationView {
                    v.configure(
                        annotation: ann,
                        isSelected: parent.selectedBin == ann.building.bin,
                        isScanned: ann.meta.isScanned,
                        registerStrength: parent.registerStrength,
                        labelAllowed: ann.meta.labelAllowed,
                        anomalyBand: ann.meta.anomalyBand,
                        isSonar: ann.meta.isSonar,
                        onMemoryTap: ann.meta.hasMemory ? { [weak self] in self?.parent.onMemoryTap(ann.building.bin) } : nil
                    )
                }
            case .dot:
                if let v = view as? BuildingDotAnnotationView { v.configure(annotation: ann) }
            }
            // The mark may have changed size; re-seat its badge.
            attachBadge(to: view, for: ann)
        }

        // MARK: Annotation views

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation {
                // An arrow that shows which way you face, not the blue dot.
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: HeadingArrowAnnotationView.reuseID)
                    as? HeadingArrowAnnotationView
                    ?? HeadingArrowAnnotationView(annotation: annotation, reuseIdentifier: HeadingArrowAnnotationView.reuseID)
                v.annotation = annotation
                lastArrowRotation = .nan
                DispatchQueue.main.async { [weak self] in self?.updateArrow() }
                return v
            }

            if let cluster = annotation as? MapClusterAnnotation {
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: MapClusterAnnotationView.reuseID, for: cluster) as! MapClusterAnnotationView
                v.configure(cluster: cluster)
                return v
            }

            if let overlay = annotation as? OverlayAnnotation {
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: OverlayAnnotationView.reuseID, for: overlay) as! OverlayAnnotationView
                v.configure(annotation: overlay)
                v.clusteringIdentifier = nil
                v.displayPriority = .required
                // Draw order follows declutter priority, so where marks do
                // overlap slightly the one that matters (an event's name) is
                // on top instead of wherever MapKit happened to put it.
                if let c = candidate(for: overlay, key: overlay.id) {
                    v.zPriority = MKAnnotationViewZPriority(rawValue: 400 + Float(c.priority) * 2)
                } else {
                    v.zPriority = .max
                }
                attachBadge(to: v, for: overlay)
                return v
            }

            guard let b = annotation as? BuildingAnnotation else { return nil }
            switch family(for: b.meta) {
            case .pill:
                // Hosted SwiftUI pill / star / memory pin — low count, exact look.
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: BuildingPillAnnotationView.reuseID, for: b) as! BuildingPillAnnotationView
                v.configure(
                    annotation: b,
                    isSelected: parent.selectedBin == b.building.bin,
                    isScanned: b.meta.isScanned,
                    registerStrength: parent.registerStrength,
                    labelAllowed: b.meta.labelAllowed,
                    anomalyBand: b.meta.anomalyBand,
                    isSonar: b.meta.isSonar,
                    onMemoryTap: b.meta.hasMemory ? { [weak self] in self?.parent.onMemoryTap(b.building.bin) } : nil
                )
                v.clusteringIdentifier = nil   // picks never cluster
                v.displayPriority = .required
                attachBadge(to: v, for: b)
                return v
            case .dot:
                // NO clustering: the map should read as editorial pills plus a
                // sparse colored-dot texture, not a soup of count circles.
                //
                // Priority is NOT uniform, and that distinction is the whole
                // point. Demoted picks and ghosts are editorial signal and keep
                // `.required` so they can never be culled. Ambient
                // default-landmark dots drop to `.defaultLow`, which re-enables
                // MapKit's collision culling for that tier only — so overlapping
                // ambient dots get hidden instead of stacking into the neon
                // field the map had become. The annotation still exists and its
                // identity is unchanged; MapKit just declines to draw some.
                //
                // Everything used to be `.required`, which disabled culling
                // globally while a comment upstream in computeMapItems claimed
                // the renderer was clustering these natively. It never was.
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: BuildingDotAnnotationView.reuseID, for: b) as! BuildingDotAnnotationView
                v.configure(annotation: b)
                v.clusteringIdentifier = nil
                // Buildings are never decluttered; this is the only collision
                // handling they get.
                switch b.meta.role {
                case .demotedPick, .ghost:
                    v.displayPriority = .required
                default:
                    v.displayPriority = .defaultLow
                }
                attachBadge(to: v, for: b)
                return v
            }
        }

        /// Redraw a dequeued view's +N badge from its annotation's stack.
        private func attachBadge(to view: MKAnnotationView, for ann: MKAnnotation) {
            guard let host = view as? MapStackBadgeHosting else { return }
            host.applyStackBadge((ann as? MapStackHost)?.stack) { [weak self, weak ann] in
                guard let ann else { return }
                self?.handleStackTap(on: ann)
            }
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            defer { mapView.deselectAnnotation(view.annotation, animated: false) }
            if let cluster = view.annotation as? MapClusterAnnotation {
                zoom(toFit: cluster.memberRect, on: mapView)
            } else if let b = view.annotation as? BuildingAnnotation {
                // Resolves against the set logged above, so the tap carries both
                // its rank and the full list of pins that were shown and passed
                // over. Emits the PostHog event and the Postgres row together.
                ChoiceEventService.shared.recordChoice(
                    surface: .map,
                    chosenId: b.building.bin.replacingOccurrences(of: ".0", with: "")
                )
                parent.onSelectBuilding(b.building)
            } else if let o = view.annotation as? OverlayAnnotation {
                switch o.payload {
                case .loreItem(let i): parent.onSelectLoreItem(i)
                case .loreEvent(let e): parent.onSelectLoreEvent(e)
                case .lorePick(let e): parent.onSelectLensLorePick(e)
                case .loreStack(let events): parent.onSelectLoreStack(events)
                case .plaque(let p): parent.onSelectPlaque(p)
                case .place(let pl): parent.onSelectPlace(pl)
                case .community(let c): parent.onSelectCommunityPost(c)
                case .raEvent(let e): parent.onSelectRAEvent(e)
                case .eventGroup(let g): parent.onSelectEventGroup(g)
                case .droppedPin: parent.onDroppedPinTap()
                case .routeStop(_, let index, _): parent.onSelectRouteStop(index)
                case .searchHit(let hit, emphasis: _): parent.onSelectSearchHit(hit)
                }
            }
        }
    }
}

// MARK: - Annotation views

/// High-count tiers (demoted / ghost / default) drawn as a `CALayer` circle —
/// no SwiftUI hosting, so hundreds can recycle through the pool cheaply. The
/// 44pt frame keeps an iOS-sized tap target around the small visible dot.
final class BuildingDotAnnotationView: MKAnnotationView, MapStackBadgeHosting, HUDMaskable {
    static let reuseID = "BuildingDot"
    var stackBadge: MapStackBadge?
    var hudHidden = false {
        didSet {
            dot.isHidden = hudHidden
            ebb.isHidden = hudHidden
            stackBadge?.alpha = hudHidden ? 0 : 1
            isUserInteractionEnabled = !hudHidden
        }
    }
    var markRect: CGRect { dot.frame }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || badgeContains(point)
    }
    private let dot = CALayer()
    /// Small white core shown when the building is scanned — the "collected"
    /// mark. Scanned places read as filled-in; unexplored picks keep their
    /// solid glow, so the map doubles as a record of your coverage.
    private let core = CALayer()
    /// Soft radial bloom that breathes outward under the dot when this
    /// building is locally anomalous. Sits BELOW the dot so it never fights the
    /// pin's colour or its tap target.
    ///
    /// A gradient, not a stroked ring: an expanding outline reads as a UI
    /// affordance (a selection halo, a hit target) rather than as light coming
    /// off the building. The bloom is atmospheric, which is what "this one is
    /// unusual" should feel like.
    private let ebb = CAGradientLayer()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        centerOffset = .zero
        backgroundColor = .clear
        // masksToBounds MUST be false so the colored glow (layer shadow) shows.
        dot.masksToBounds = false
        ebb.masksToBounds = false
        ebb.type = .radial
        // Radial gradients need both start and end points expressed in unit
        // space, centre-out.
        ebb.startPoint = CGPoint(x: 0.5, y: 0.5)
        ebb.endPoint = CGPoint(x: 1.0, y: 1.0)
        ebb.opacity = 0
        layer.addSublayer(ebb)
        layer.addSublayer(dot)
        // Scanned core reads dark now that the body is white — "collected"
        // should be a mark ON the pin, and white-on-white is invisible.
        core.backgroundColor = UIColor(white: 0.10, alpha: 0.85).cgColor
        dot.addSublayer(core)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(annotation: BuildingAnnotation) {
        self.annotation = annotation
        let role = annotation.meta.role
        let archetype = annotation.building.primaryAesthetic ?? annotation.building.style
        let base = UIColor(archetypeColor(for: archetype))

        // Bumped sizes for easier tapping + presence (user feedback). The 44pt
        // frame is still the full tap target; the visible dot just fills more
        // of it. Glow is a colored layer shadow, matching the old SwiftUI look.
        let diameter: CGFloat
        let glyphColor: UIColor
        let glow: UIColor
        let glowRadius: CGFloat
        // ONE mark, not nine coloured discs.
        //
        // Every pin used to be FILLED with its archetype colour, so the map was
        // a field of competing hues and the first thing anyone asked was "what
        // do all the colours mean?" — the clearest possible sign that hue was
        // carrying more than it could. The mark is now the building glyph
        // itself, tinted; tier is carried by SIZE and weight alone.
        //
        // Sizes are deliberately small. These are texture — the thing the eye
        // sweeps past on the way to a pick — and a dense block of 16pt marks
        // was the wall the map kept becoming.
        switch role {
        case .demotedPick:
            diameter = 24; glyphColor = base
            glow = UIColor.black.withAlphaComponent(0.28); glowRadius = 2.5
        case .ghost:
            // Famous but unendorsed: the same mark, drawn faint. Presence
            // without endorsement.
            diameter = 20; glyphColor = base.withAlphaComponent(0.5)
            glow = UIColor.black.withAlphaComponent(0.16); glowRadius = 1.5
        default: // .defaultLandmark
            // Ambient tier — smallest and quietest. Contrast between "look at
            // this" and "this is context" comes from weight, not from count.
            diameter = 16; glyphColor = base.withAlphaComponent(0.8)
            glow = UIColor.black.withAlphaComponent(0.14); glowRadius = 1
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.frame = CGRect(x: (44 - diameter) / 2, y: (44 - diameter) / 2, width: diameter, height: diameter)
        // The building glyph replaces the geometric body entirely. A square read
        // as a placeholder and a circle as a generic map dot; the drawn
        // silhouette says "building" without spending colour on it. The mark is
        // the ARCHETYPE colour now, on no body at all — at this size a body plus
        // a ring plus a glyph is three shapes competing inside 11 points.
        dot.contents = BuildingGlyph.image(size: diameter, color: glyphColor)?.cgImage
        dot.contentsGravity = .resizeAspect
        // A building is a square, not a circle. Circles read as generic map
        // dots — the same mark every map app uses for "a thing is here" — and
        // they gave the archive no identity of its own. A square with a barely
        // rounded corner reads as a footprint, and it separates buildings from
        // the round lore marks at a glance without needing colour to do it.
        dot.cornerRadius = 0
        dot.backgroundColor = UIColor.clear.cgColor
        dot.borderWidth = 0
        dot.shadowColor = glow.cgColor
        // The glow is now a neutral drop shadow, not a coloured halo: a white
        // body on a pale map needs separation from the ground, and a coloured
        // bloom around every pin was half of the saturation problem.
        dot.shadowOpacity = (role == .defaultLandmark) ? 0.5 : 0.85
        dot.shadowOffset = CGSize(width: 0, height: 0.5)
        dot.shadowRadius = glowRadius
        dot.shadowOffset = .zero
        // Collected core for scanned buildings.
        core.isHidden = !annotation.meta.isScanned
        let coreD = diameter * 0.35
        core.frame = CGRect(x: (diameter - coreD) / 2, y: (diameter - coreD) / 2, width: coreD, height: coreD)
        core.cornerRadius = 1
        CATransaction.commit()

        applyEbb(band: annotation.meta.anomalyBand, tint: base, dotDiameter: diameter)
    }

    /// Only 'high' animates. 'mid' and 'low' stay still, and nil (unmeasured)
    /// is treated exactly like low — an absent measurement is not evidence of
    /// ordinariness, but it is also not a claim worth animating.
    ///
    /// ~4.3% of buildings band 'high' (1,539 of 35,382), roughly one pin in
    /// twenty-three. At the 2-sigma threshold it was 14.6%, common enough that
    /// a moving pin would have stopped meaning anything.
    private func applyEbb(band: String?, tint: UIColor, dotDiameter: CGFloat) {
        guard band == "high" else {
            ebb.removeAllAnimations()
            ebb.opacity = 0
            dot.removeAnimation(forKey: "ebbBreath")
            return
        }
        // Already running for this view (reuse pool hands back live views).
        if ebb.animation(forKey: "ebb") != nil { return }

        let maxD = dotDiameter * 3.6
        ebb.frame = CGRect(x: (44 - maxD) / 2, y: (44 - maxD) / 2, width: maxD, height: maxD)
        ebb.cornerRadius = maxD / 2
        // Dense in the middle, gone by the rim — light falling off, not a ring.
        // The mid stop is what keeps it from looking like a flat disc.
        ebb.colors = [
            tint.withAlphaComponent(0.55).cgColor,
            tint.withAlphaComponent(0.22).cgColor,
            tint.withAlphaComponent(0.0).cgColor
        ]
        ebb.locations = [0.0, 0.45, 1.0]

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.35
        scale.toValue = 1.4

        // Double-beat rather than a single fade: the second, smaller pulse is
        // what makes it read as a heartbeat instead of a slow glow, which is
        // easy to mistake for a rendering artefact.
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.0, 1.0, 0.25, 0.9, 0.0]
        fade.keyTimes = [0.0, 0.18, 0.45, 0.60, 1.0]

        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 1.6
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)

        // Stagger by BIN so a dense block does not pulse in lockstep, which
        // reads as a UI glitch rather than as separate buildings.
        //
        // Derived from the BIN's digits, NOT hashValue: Swift seeds its hasher
        // per process, so a hash-based offset would put the same building on a
        // different beat every launch.
        let binDigits = Int((annotation as? BuildingAnnotation)?.cleanBin ?? "") ?? 0
        group.beginTime = CACurrentMediaTime() + Double(binDigits % 100) / 100.0 * 1.6
        ebb.add(group, forKey: "ebb")

        // The pin itself breathes with the bloom, so the whole mark pulses
        // rather than just the light around it.
        let breath = CABasicAnimation(keyPath: "shadowOpacity")
        breath.fromValue = 0.55
        breath.toValue = 1.0
        breath.duration = 0.8
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.beginTime = group.beginTime
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dot.add(breath, forKey: "ebbBreath")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        clusteringIdentifier = nil
        hudHidden = false
        ebb.removeAllAnimations()
        ebb.opacity = 0
        dot.removeAnimation(forKey: "ebbBreath")
    }
}

/// Pick pill + wishlist star — low count, hosted as the existing SwiftUI
/// `BuildingCallout` so the look (label, hatch, dog-ear, morph) is identical.
final class BuildingPillAnnotationView: MKAnnotationView, MapStackBadgeHosting, HUDMaskable {
    static let reuseID = "BuildingPill"
    var stackBadge: MapStackBadge?
    var markRect: CGRect { bounds }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || badgeContains(point)
    }
    private var host: UIHostingController<BuildingCallout>?
    /// Fitted pill width from the last `configure`. `applyEdgeNudge` measures
    /// against this rather than `bounds.width`, which can still be zero the
    /// first time the nudge runs (before MapKit lays the view out) — that made
    /// the clamp treat the pill as zero-width and leave edge pills clipped.
    private var pillWidth: CGFloat = 0
    /// Two independent reasons to hide a pill: its anchor is off the side of
    /// the screen (edge nudge), or it sits under the map chrome (HUD mask).
    var edgeHidden = false { didSet { isHidden = edgeHidden } }
    var hudHidden = false {
        didSet {
            host?.view.isHidden = hudHidden
            stackBadge?.alpha = hudHidden ? 0 : 1
            isUserInteractionEnabled = !hudHidden
        }
    }

    func configure(annotation: BuildingAnnotation, isSelected: Bool, isScanned: Bool, registerStrength: Double, labelAllowed: Bool, anomalyBand: String?, isSonar: Bool = false, onMemoryTap: (() -> Void)?) {
        self.annotation = annotation
        backgroundColor = .clear
        let callout = BuildingCallout(
            building: annotation.building,
            isSelected: isSelected,
            isScanned: isScanned,
            hasMemory: annotation.meta.hasMemory,
            role: annotation.meta.role,
            registerStrength: registerStrength,
            labelAllowed: labelAllowed,
            anomalyBand: anomalyBand,
            isSonar: isSonar,
            onMemoryTap: onMemoryTap
        )
        let h: UIHostingController<BuildingCallout>
        if let existing = host {
            existing.rootView = callout
            h = existing
        } else {
            h = UIHostingController(rootView: callout)
            h.view.backgroundColor = .clear
            // Frame-based layout (NOT autolayout) — MKAnnotationView positions
            // by frame/centerOffset, and mixing in autolayout collapsed the
            // hosted view to zero size, which is why picks were rendering
            // invisible (looking like "missing pills").
            h.view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(h.view)
            host = h
        }
        // Size the SwiftUI content, then frame both the host view and self.
        let fitted = h.sizeThatFits(in: CGSize(width: 200, height: 200))
        let w = max(fitted.width, 24)
        let hgt = max(fitted.height, 24)
        h.view.frame = CGRect(x: 0, y: 0, width: w, height: hgt)
        frame = CGRect(x: 0, y: 0, width: w, height: hgt)
        pillWidth = w
        // The callout owns its own vertical anchoring: the pill sits its nub on
        // the coordinate, the dot forms centre their dot on it. A blanket
        // -hgt/2 lifted the dot forms' whole 44pt box above the coordinate, so
        // the visible mark floated well above the place it points at. The
        // horizontal offset is owned by `applyEdgeNudge`, which needs the map to
        // measure against and so runs once the camera settles.
        centerOffset = CGPoint(x: 0, y: callout.mapCenterOffsetY(hostHeight: hgt))
    }

    /// Self-apply the edge nudge as soon as MapKit lays this view out. The
    /// coordinator's post-sync sweep can run before the view exists (MapKit
    /// creates annotation views lazily), which left freshly-added edge pills
    /// clipped until the next camera settle.
    override func layoutSubviews() {
        super.layoutSubviews()
        if let map = mapViewAncestor() { applyEdgeNudge(on: map) }
    }

    private func mapViewAncestor() -> MKMapView? {
        var v: UIView? = superview
        while let current = v {
            if let map = current as? MKMapView { return map }
            v = current.superview
        }
        return nil
    }

    /// Shift the pill inward when its anchor sits close enough to a viewport
    /// edge that part of the pill would hang off screen. Half-pills clipped by
    /// the screen edge ("Fred F. French Build" running off the right) read as a
    /// layout bug. The nub stays put inside the hosted view, so a nudged pill
    /// sits slightly off its own point — the cheaper of the two costs.
    ///
    /// Converges in one pass: the offset moves the view, not the anchor it is
    /// measured from, so re-running this is idempotent.
    func applyEdgeNudge(on map: MKMapView) {
        guard let coord = (annotation as? BuildingAnnotation)?.coordinate, pillWidth > 0 else { return }
        let point = map.convert(coord, toPointTo: map)
        // MapKit keeps annotation views alive slightly outside the viewport, so
        // a building just off the left or right edge renders as a half-pill
        // sliced by the screen. Hide those instead of nudging them in: the pill
        // would then float with its nub pointing off-screen, claiming a location
        // that isn't visible. Unhides on its own when the user pans it back.
        edgeHidden = !map.bounds.insetBy(dx: -2, dy: 0).contains(CGPoint(x: point.x, y: map.bounds.midY))
        guard !edgeHidden else { return }
        let margin: CGFloat = 4
        let half = pillWidth / 2
        let nudge: CGFloat
        let overflowLeft = (map.bounds.minX + margin) - (point.x - half)
        let overflowRight = (point.x + half) - (map.bounds.maxX - margin)
        if overflowLeft > 0 { nudge = overflowLeft }
        else if overflowRight > 0 { nudge = -overflowRight }
        else { nudge = 0 }
        guard abs(nudge - centerOffset.x) > 0.5 else { return }
        centerOffset = CGPoint(x: nudge, y: centerOffset.y)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        clusteringIdentifier = nil
        host?.view.frame = .zero
        // Both are per-position state — a recycled view must not inherit the
        // previous annotation's edge handling.
        edgeHidden = false
        hudHidden = false
        centerOffset = .zero
    }
}

/// Generic hosted-SwiftUI view for the low-count overlay layers (lore, plaque,
/// community, RA, dropped pin). Switches on the annotation payload to render
/// the existing pin view. Frame-based hosting (same pattern as the pill view).
final class OverlayAnnotationView: MKAnnotationView, MapStackBadgeHosting, HUDMaskable {
    static let reuseID = "Overlay"
    var stackBadge: MapStackBadge?
    var hudHidden = false {
        didSet {
            host?.view.isHidden = hudHidden
            stackBadge?.alpha = hudHidden ? 0 : 1
            isUserInteractionEnabled = !hudHidden
        }
    }
    var markRect: CGRect { bounds }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || badgeContains(point)
    }
    private var host: UIHostingController<AnyView>?

    func configure(annotation: OverlayAnnotation) {
        self.annotation = annotation
        backgroundColor = .clear
        let content: AnyView
        switch annotation.payload {
        case .loreItem(let i):          content = AnyView(LorePin(item: i))
        case .loreEvent(let e):         content = AnyView(LoreEventPin(event: e))
        case .lorePick(let e):          content = AnyView(LorePickPill(event: e))
        case .loreStack(let events):     content = AnyView(LoreStackPin(events: events))
        case .plaque(let p):            content = AnyView(PlaquePin(plaque: p))
        case .place(let pl):            content = AnyView(PlacePin(place: pl))
        case .community(let post):      content = AnyView(CommunityPostPin(post: post))
        case .raEvent(let e):           content = AnyView(RAEventPin(event: e))
        case .eventGroup(let g):        content = AnyView(CulturalEventPin(group: g))
        case .droppedPin:               content = AnyView(DroppedPinView())
        case .routeStop(let s, let i, let hl): content = AnyView(RouteStopPin(stop: s, index: i, isHighlighted: hl))
        case .searchHit(let hit, let e): content = AnyView(SearchHitPin(hit: hit, emphasis: e))
        }
        let h: UIHostingController<AnyView>
        if let existing = host {
            existing.rootView = content
            h = existing
        } else {
            h = UIHostingController(rootView: content)
            h.view.backgroundColor = .clear
            h.view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(h.view)
            host = h
        }
        // Fixed sizes for pins with a known, non-negotiable layout — sizeThatFits
        // right after a reused UIHostingController's rootView swap can read the
        // SwiftUI tree before it re-lays-out, silently shrinking the view to the
        // 24pt floor below (seen as pins shrinking on zoom/pan as views recycle).
        let w: CGFloat
        let hgt: CGFloat
        switch annotation.payload {
        case .community:
            w = 28
            hgt = 34
        default:
            let fitted = h.sizeThatFits(in: CGSize(width: 200, height: 200))
            w = max(fitted.width, 24)
            hgt = max(fitted.height, 24)
        }
        h.view.frame = CGRect(x: 0, y: 0, width: w, height: hgt)
        frame = CGRect(x: 0, y: 0, width: w, height: hgt)
        centerOffset = .zero
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        clusteringIdentifier = nil
        hudHidden = false
        host?.view.frame = .zero
    }
}

import SwiftUI
import MapKit

// MARK: - Zoom tiers
//
// The Explore map reads in three registers, and each one answers a different
// question:
//
//  - CITY ("where is the stuff?") — no individual pins. A density field drawn
//    as a map overlay, plus a handful of headliner labels.
//  - NEIGHBORHOOD ("what is around here?") — one clustering pass over EVERY
//    layer together. Headliners keep their own pin with a +N badge; everything
//    else folds into a compact count mark. No two marks overlap.
//  - BLOCK ("what is this?") — individual entries. Collisions are settled by
//    priority: the loser folds into a +N badge on the winner instead of
//    stacking under it.
//
// Everything here is layer-agnostic: the coordinator hands in candidates with
// a priority, a kind and an estimated on-screen footprint, and gets groups back.

enum MapZoomTier: Equatable {
    case city, neighborhood, block

    /// Latitude span above which the map is in the city register. ~5.5km of
    /// latitude: a borough, or Manhattan from the Battery to the Park.
    static let cityAboveLatDelta: Double = 0.05
    /// Latitude span at or below which the map is in the block register. Same
    /// threshold Kit already uses for "the tactical register" (MapView).
    static let blockAtOrBelowLatDelta: Double = 0.012

    static func tier(forLatitudeDelta d: Double) -> MapZoomTier {
        if d > cityAboveLatDelta { return .city }
        if d <= blockAtOrBelowLatDelta { return .block }
        return .neighborhood
    }
}

/// Layer family a mark belongs to. Drives the composition bar on cluster marks
/// and the density weight on the city field.
enum MapMarkKind: Int, CaseIterable {
    case photo, place, building, lore, plaque, wiki, event

    /// Density weight on the city field. Buildings are the archive's texture
    /// and there are many more of them per block than stories; at full weight
    /// they would drown every other layer's signal.
    var densityWeight: Double {
        switch self {
        case .building: return 0.5
        default: return 1.0
        }
    }
}

/// Where a mark sits relative to its coordinate, in screen points. `anchorY`
/// is the fraction of the height that sits ABOVE the coordinate: 0.5 for a
/// centred mark, 1.0 for a pill whose nub touches the point.
struct MarkFootprint {
    var width: CGFloat
    var height: CGFloat
    var anchorY: CGFloat = 0.5

    /// Rect relative to the anchor point (0,0), in points.
    var rect: CGRect {
        CGRect(x: -width / 2, y: -height * anchorY, width: width, height: height)
    }
}

/// One mark the declutter pass may place. Built by the coordinator from the
/// building + overlay annotation pools.
struct DeclutterCandidate {
    let key: String
    let annotation: MKAnnotation
    let point: MKMapPoint
    /// Higher wins. Ties break on `key` so the result is a pure function of
    /// the data — never of arrival or dictionary order.
    let priority: Int
    let kind: MapMarkKind
    /// The colour this mark contributes to a cluster's composition bar.
    let tint: UIColor
    let footprint: MarkFootprint
    /// Items this mark stands for (a lore stack carries several stories).
    let weight: Int
    /// Named, editorial marks that keep their own pin when they win a group.
    let isHeadliner: Bool
    /// Background texture: building dots (demoted, ghost, default) and
    /// Wikipedia stubs. Collides and is absorbed like anything else, but is
    /// never counted in a +N badge and never reserves room for one. A badge
    /// only appears when it is hiding real content; "+14" meaning fourteen
    /// unnamed walk-ups is noise.
    let isAmbient: Bool
}

/// Result of the declutter pass: a seed and the candidates it absorbed.
struct DeclutterGroup {
    let seed: Int
    var members: [Int]   // excludes the seed
}

enum MapDeclutter {
    /// Room a cluster mark needs. Every neighborhood seed that might become a
    /// cluster reserves at least this much, so separation holds whichever way
    /// the group ends up rendering.
    static let clusterFootprint = MarkFootprint(width: 58, height: 26)
    /// Room a +N badge needs at the top-right of its host mark.
    static let badgeSize = CGSize(width: 20, height: 13)
    /// Breathing room between reserved boxes.
    static let padding: CGFloat = 3
    /// City register: how many named headliners may carry a label over the
    /// density field. User-owned marks are exempt from the cap (see
    /// `isUserOwned` on the caller side) but not from collision.
    static let cityHeadlinerCap = 7

    /// Snap the live points-per-map-point scale DOWN to a half-zoom-level
    /// bucket. Two things depend on this:
    ///  - stability: the layout only changes when the user crosses a bucket,
    ///    so a pan (same bucket) never reshuffles a single mark;
    ///  - the separation guarantee: the real scale is always >= the bucket
    ///    scale, so marks laid out non-overlapping at the bucket can only move
    ///    FURTHER apart on screen until the next bucket re-lays them out.
    static func bucket(forScale scale: Double) -> Double {
        guard scale > 0 else { return 0 }
        return (log2(scale) * 2).rounded(.down) / 2
    }

    /// Box a candidate reserves in the given tier, in points relative to its
    /// anchor. The union of everything it could render as — so no later mark
    /// can land where its badge or cluster form would go.
    static func reserve(for c: DeclutterCandidate, tier: MapZoomTier) -> CGRect {
        var r = c.footprint.rect
        switch tier {
        case .city:
            break
        case .neighborhood:
            if c.isHeadliner {
                r = r.union(badgeRect(onHost: r))
            } else {
                r = r.union(clusterFootprint.rect)
            }
        case .block:
            if !c.isAmbient { r = r.union(badgeRect(onHost: r)) }
        }
        return r.insetBy(dx: -padding, dy: -padding)
    }

    /// Where the +N badge sits on a host mark: straddling its top-right corner.
    static func badgeRect(onHost host: CGRect) -> CGRect {
        CGRect(
            x: host.maxX - badgeSize.width * 0.55,
            y: host.minY - badgeSize.height * 0.45,
            width: badgeSize.width,
            height: badgeSize.height
        )
    }

    /// Greedy priority-ordered placement with a guaranteed minimum separation.
    ///
    /// Candidates are visited best-first. Each one either lands (becomes a seed
    /// and reserves its box) or, if its box overlaps an already-reserved one,
    /// joins the nearest overlapping seed. Seeds' reserved boxes are therefore
    /// pairwise disjoint — which is the "markers never overlap" guarantee, not
    /// a heuristic.
    ///
    /// Positions are the SEED's own coordinate, never a centroid, so a group
    /// that gains or loses a member does not move on screen.
    ///
    /// Cost is O(n · k) with a uniform spatial hash sized to the largest
    /// reserved box, so k (seeds checked per candidate) stays small however
    /// dense the data gets.
    static func run(
        _ candidates: [DeclutterCandidate],
        scale: Double,
        tier: MapZoomTier
    ) -> [DeclutterGroup] {
        guard !candidates.isEmpty, scale > 0 else { return [] }

        let order = candidates.indices.sorted { a, b in
            let ca = candidates[a], cb = candidates[b]
            if ca.priority != cb.priority { return ca.priority > cb.priority }
            return ca.key < cb.key
        }

        // Reserved boxes in MAP-POINT space at the bucket scale.
        let invScale = 1.0 / scale
        var reserves = [CGRect](repeating: .zero, count: candidates.count)
        var maxDim: CGFloat = 1
        for i in candidates.indices {
            let r = reserve(for: candidates[i], tier: tier)
            let p = candidates[i].point
            let mr = CGRect(
                x: p.x + Double(r.minX) * invScale,
                y: p.y + Double(r.minY) * invScale,
                width: Double(r.width) * invScale,
                height: Double(r.height) * invScale
            )
            reserves[i] = mr
            maxDim = max(maxDim, max(mr.width, mr.height))
        }

        // Hash cell at least as large as any box → a box can only overlap
        // seeds registered in its own or the eight neighbouring cells.
        let cell = Double(maxDim)
        struct CellKey: Hashable { let x: Int; let y: Int }
        func cellOf(_ r: CGRect) -> CellKey {
            CellKey(x: Int((Double(r.midX) / cell).rounded(.down)), y: Int((Double(r.midY) / cell).rounded(.down)))
        }

        var grid: [CellKey: [Int]] = [:]       // cell → group indices
        var groups: [DeclutterGroup] = []

        for i in order {
            let r = reserves[i]
            let home = cellOf(r)
            var best: Int? = nil
            var bestDist = Double.greatestFiniteMagnitude
            for dx in -1...1 {
                for dy in -1...1 {
                    guard let bucket = grid[CellKey(x: home.x + dx, y: home.y + dy)] else { continue }
                    for g in bucket {
                        let s = groups[g].seed
                        guard reserves[s].intersects(r) else { continue }
                        let d = candidates[s].point.distance(to: candidates[i].point)
                        if d < bestDist { bestDist = d; best = g }
                    }
                }
            }
            if let g = best {
                groups[g].members.append(i)
            } else {
                groups.append(DeclutterGroup(seed: i, members: []))
                grid[home, default: []].append(groups.count - 1)
            }
        }
        return groups
    }
}

// MARK: - Cluster annotation

/// Composition of a cluster, one entry per layer kind present.
struct MapClusterSegment: Identifiable, Equatable {
    let kind: MapMarkKind
    let color: UIColor
    let count: Int
    var id: Int { kind.rawValue }
}

/// A neighborhood-register group rendered as a single count mark. Identity is
/// the seed's key, and the coordinate is the seed's own, so the mark stays put
/// while its membership changes.
final class MapClusterAnnotation: NSObject, MKAnnotation {
    let key: String
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var count: Int
    var segments: [MapClusterSegment]
    /// Bounding map rect of every member — what a tap zooms to.
    var memberRect: MKMapRect

    init(key: String, coordinate: CLLocationCoordinate2D, count: Int, segments: [MapClusterSegment], memberRect: MKMapRect) {
        self.key = key
        self.coordinate = coordinate
        self.count = count
        self.segments = segments
        self.memberRect = memberRect
        super.init()
    }
}

/// A winner's absorbed neighbours. Carried on the host annotation so a
/// recycled view can redraw its badge from the annotation alone.
struct MapStack {
    let count: Int
    let members: [MKAnnotation]
    let memberRect: MKMapRect
}

/// Implemented by every annotation that can host a +N badge.
protocol MapStackHost: AnyObject {
    var stack: MapStack? { get set }
}

// MARK: - Cluster mark view

/// Cluster mark: a paper ticket with an ink rule, a mono count, and a
/// composition bar along its foot — one segment per layer in the group, sized
/// by share. It reads as a data label from the same printed system as the
/// pills, not as a generic numbered bubble.
struct MapClusterMark: View {
    let count: Int
    let segments: [MapClusterSegment]

    static let height: CGFloat = 22
    static let barHeight: CGFloat = 3

    static func label(for count: Int) -> String {
        if count >= 10_000 { return "\(count / 1000)K" }
        if count >= 1000 {
            let tenths = Int((Double(count) / 100).rounded())
            return tenths % 10 == 0 ? "\(tenths / 10)K" : "\(tenths / 10).\(tenths % 10)K"
        }
        return "\(count)"
    }

    /// Deterministic width. Measured from the same font the view draws with,
    /// never from `sizeThatFits` on a recycled host (which can read the tree
    /// before it re-lays-out — see OverlayAnnotationView).
    static func width(for count: Int) -> CGFloat {
        let font = UIFont.monospacedSystemFont(ofSize: 11, weight: .bold)
        let text = (label(for: count) as NSString).size(withAttributes: [.font: font]).width
        return max(30, ceil(text) + 18)
    }

    var body: some View {
        let total = max(1, segments.reduce(0) { $0 + $1.count })
        let w = Self.width(for: count)
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 4)
                .fill(AppColors.paper.card)
            Text(Self.label(for: count))
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .foregroundStyle(AppColors.ink.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, Self.barHeight - 1)
            // Composition bar, inset from the rule so the ticket keeps its
            // outline. Segments are ordered by kind so the same mix always
            // prints the same way.
            HStack(spacing: 1) {
                ForEach(segments) { s in
                    Rectangle()
                        .fill(Color(s.color))
                        .frame(width: max(3, (w - 8 - CGFloat(segments.count - 1)) * CGFloat(s.count) / CGFloat(total)))
                }
            }
            .frame(width: w - 8, height: Self.barHeight, alignment: .leading)
            .clipped()
            .padding(.bottom, 3)
        }
        .frame(width: w, height: Self.height)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(AppColors.ink.primary, lineWidth: 1.25)
        )
        .shadow(color: AppColors.ink.primary.opacity(0.22), radius: 2, x: 0, y: 1)
    }
}

final class MapClusterAnnotationView: MKAnnotationView, HUDMaskable {
    static let reuseID = "MapCluster"
    private var host: UIHostingController<MapClusterMark>?
    var hudHidden = false {
        didSet {
            host?.view.isHidden = hudHidden
            isUserInteractionEnabled = !hudHidden
        }
    }

    func configure(cluster: MapClusterAnnotation) {
        self.annotation = cluster
        backgroundColor = .clear
        let mark = MapClusterMark(count: cluster.count, segments: cluster.segments)
        if let host {
            host.rootView = mark
        } else {
            let h = UIHostingController(rootView: mark)
            h.view.backgroundColor = .clear
            h.view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(h.view)
            host = h
        }
        let w = MapClusterMark.width(for: cluster.count)
        // Small margin so the shadow is not clipped by the host frame.
        let box = CGSize(width: w + 4, height: MapClusterMark.height + 4)
        host?.view.frame = CGRect(origin: .zero, size: box)
        frame = CGRect(origin: .zero, size: box)
        centerOffset = .zero
        displayPriority = .required
        clusteringIdentifier = nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hudHidden = false
        host?.view.frame = .zero
    }
}

// MARK: - +N badge

/// Quiet +N tag: paper ticket, ink hairline, mono ink count, in the same
/// printed system as the cluster mark. Carried by pins that won a collision
/// at block zoom (or a headliner at neighborhood zoom). Plain UIKit: it rides
/// on the CALayer dot tier too, which must stay free of SwiftUI hosting.
final class MapStackBadge: UIView {
    private let label = UILabel()
    var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(AppColors.paper.card)
        layer.cornerRadius = 3
        layer.borderWidth = 0.75
        layer.borderColor = UIColor(AppColors.ink.primary).withAlphaComponent(0.55).cgColor
        layer.shadowColor = UIColor(AppColors.ink.primary).cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 1
        layer.shadowOffset = CGSize(width: 0, height: 0.5)
        label.font = UIFont.monospacedSystemFont(ofSize: 8, weight: .bold)
        label.textColor = UIColor(AppColors.ink.primary)
        label.textAlignment = .center
        addSubview(label)
        isUserInteractionEnabled = true
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(count: Int) {
        label.text = "+\(MapClusterMark.label(for: count))"
        let textW = ceil(label.intrinsicContentSize.width)
        let w = max(MapDeclutter.badgeSize.width, textW + 6)
        bounds = CGRect(x: 0, y: 0, width: w, height: MapDeclutter.badgeSize.height)
        label.frame = bounds
    }

    @objc private func tapped() { onTap?() }
}

/// Shared badge plumbing for the three pin view classes. The badge straddles
/// the host's `markRect` top-right corner, matching `MapDeclutter.badgeRect`.
protocol MapStackBadgeHosting: MKAnnotationView {
    var stackBadge: MapStackBadge? { get set }
    /// The visible mark inside the view's bounds (not the full tap box).
    var markRect: CGRect { get }
}

extension MapStackBadgeHosting {
    func applyStackBadge(_ stack: MapStack?, onTap: @escaping () -> Void) {
        guard let stack, stack.count > 0 else {
            stackBadge?.isHidden = true
            stackBadge?.onTap = nil
            return
        }
        let badge: MapStackBadge
        if let existing = stackBadge {
            badge = existing
        } else {
            badge = MapStackBadge(frame: .zero)
            addSubview(badge)
            stackBadge = badge
        }
        badge.isHidden = false
        // A host under the map chrome keeps its badge hidden too, whichever of
        // the two was applied last.
        badge.alpha = ((self as? HUDMaskable)?.hudHidden ?? false) ? 0 : 1
        badge.set(count: stack.count)
        badge.onTap = onTap
        let host = markRect
        badge.center = CGPoint(
            x: host.maxX - MapDeclutter.badgeSize.width * 0.55 + badge.bounds.width / 2,
            y: host.minY - MapDeclutter.badgeSize.height * 0.45 + badge.bounds.height / 2
        )
        bringSubviewToFront(badge)
    }

    /// Hit area including the badge, which hangs outside the view's bounds.
    func badgeContains(_ point: CGPoint) -> Bool {
        guard let b = stackBadge, !b.isHidden else { return false }
        return b.frame.insetBy(dx: -4, dy: -4).contains(point)
    }
}

/// Annotation views that can hide their drawn content while the annotation
/// sits under the map chrome. Content-level on purpose: MapKit manages the
/// annotation view's own alpha and hidden state and overrides both.
protocol HUDMaskable: AnyObject {
    var hudHidden: Bool { get set }
}

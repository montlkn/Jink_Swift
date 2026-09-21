import Foundation

/// The one place the "same place" distances live.
///
/// Three constants used to encode roughly this idea at three different values:
/// a ~55m stacking grid in `ExploreHelpers`, a 40m "right here" phrasing bucket
/// in `KitCanonService`, and a 40m `p_at_m` default on the `lore_context_at`
/// RPC. They were set independently and drifted, which is how a building could
/// be described as having lore "steps away" that was in fact its own.
///
/// Calibrated 2026-08-12 against 8 buildings with known lore (Hotel Chelsea,
/// Ansonia, Apollo, Chrysler, Empire State, Flatiron, Grand Central,
/// Woolworth). Distance from each building's geocoded position to its nearest
/// lore event: 3.5, 3.8, 8.0, 11.9, 13.2, 30.1, 30.1, 33.8 m.
///
/// Lore coordinates are ADDRESS CENTROIDS, not footprints, so the distance from
/// a building to its own story is nonzero and varies with geocoding quality.
/// That is the whole reason this needs headroom rather than a tight radius.
enum LoreProximity {
    /// "This lore belongs to this building." 8/8 known cases clear at 40m, so
    /// 60m is ~1.8x the worst observed case while staying inside a block face.
    /// At 120m the average catch nearly doubles — that is the neighbours.
    static let atMeters: Double = 60

    /// "On this block." Beyond this, a person walking would not call it nearby.
    static let nearMeters: Double = 300

    /// Two lore events this close are about the same place and should stack
    /// rather than render as separate pins.
    static let coincidentMeters: Double = 60
}

import Foundation
import CoreLocation
import ImageIO

/// Which building a spot photo shows, rebuilt from where it was taken and
/// which way the camera faced. Same footprints, cone and occlusion test as the
/// AR labels, so a post links to the building in the frame, not just the one
/// nearest the phone (across the street from it, in a park, behind you).
///
/// Works for the live camera (heading from the compass) and for library
/// photos (EXIF GPS, GPSImgDirection and focal length).
enum SpotAimResolver {
    /// Where the camera was and what it could see.
    struct Aim {
        let coordinate: CLLocationCoordinate2D
        /// True-north degrees. Nil when the photo has no direction.
        var heading: Double? = nil
        /// Half the horizontal field of view, in degrees.
        var halfFOV: Double = 25
        /// How far a building can be and still be the subject. Zoom reaches
        /// further; footprint tiles only cover a few hundred metres.
        var maxDistanceM: Double = 150
    }

    /// NYC magnetic declination, about 13° west. Close enough for a 25° cone.
    private static let nycDeclination = -13.0

    /// The aim stored in a photo's metadata. Nil without GPS.
    static func aim(from properties: [String: Any]?, location: CLLocationCoordinate2D?) -> Aim? {
        guard let location else { return nil }
        var aim = Aim(coordinate: location)
        let gps = properties?[kCGImagePropertyGPSDictionary as String] as? [String: Any]
        if let dir = gps?[kCGImagePropertyGPSImgDirection as String] as? Double {
            let ref = gps?[kCGImagePropertyGPSImgDirectionRef as String] as? String ?? "T"
            var h = ref == "M" ? dir + nycDeclination : dir
            h = h.truncatingRemainder(dividingBy: 360)
            aim.heading = h < 0 ? h + 360 : h
        }
        // 35mm-equivalent focal length gives the field of view: 26mm (main
        // lens) is about ±35°, 77mm (3x) about ±13°. Zoomed shots reach further.
        let exif = properties?[kCGImagePropertyExifDictionary as String] as? [String: Any]
        if let f35 = exif?[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? Double, f35 > 0 {
            aim.halfFOV = min(40, atan(18 / f35) * 180 / .pi)
            aim.maxDistanceM = min(400, 150 * max(1, f35 / 26))
        }
        return aim
    }

    /// The building the aim lands on, hydrated for its name and address.
    /// Without a heading it is the footprint the photo was taken in or the
    /// nearest wall within 40 m; past that, nothing (a lake is not a building).
    static func building(for aim: Aim) async -> Building? {
        guard let bin = await bin(for: aim) else { return nil }
        return await displayBuilding(bin: bin, near: aim.coordinate)
    }

    /// A building to show for any BIN. The archive row when there is one;
    /// otherwise a plain card from its footprint (name if it has one, else
    /// its street address). Footprints cover every building in the city and
    /// the archive does not, so camera spots linked to an ordinary building
    /// showed nothing at all.
    static func displayBuilding(bin rawBin: String, near: CLLocationCoordinate2D) async -> Building? {
        let bin = rawBin.replacingOccurrences(of: ".0", with: "")
        guard !bin.isEmpty else { return nil }
        if let cached = BuildingCacheService.shared.cachedBuilding(for: bin) { return cached }
        if let row = await SearchService.shared.hydrateBuildings(bins: [bin])[bin] { return row }
        let fp = await ScanFootprintService.shared.buildings(around: near).first { $0.bin == bin }
        let address = await BinAddressService.shared.address(bin: bin, near: fp?.centroid ?? near)
        let name = fp?.name.flatMap { $0.isEmpty ? nil : $0 } ?? address
        guard let name else { return nil }
        return Building.placeholder(
            bin: bin, name: name, address: address ?? "",
            latitude: fp?.centroid.latitude ?? near.latitude,
            longitude: fp?.centroid.longitude ?? near.longitude
        )
    }

    static func bin(for aim: Aim) async -> String? {
        await bins(for: aim, limit: 1).first
    }

    /// Everything the aim can see, the frame's centre first, then nearest.
    /// `withinM` is the reach when the aim has no heading.
    static func bins(for aim: Aim, limit: Int, withinM: Double = 40) async -> [String] {
        let here = aim.coordinate
        let footprints = await ScanFootprintService.shared.buildings(around: here)
            .filter { !$0.rings.isEmpty }
        guard !footprints.isEmpty else { return [] }

        guard let heading = aim.heading else {
            let ranked = footprints
                .map { fp -> (String, Double) in
                    let rings = fp.rings.map { $0.map { GeoProjection.enuOffset(from: here, to: $0) } }
                    if rings.contains(where: { GeoProjection.contains($0, (0, 0)) }) { return (fp.bin, 0) }
                    let wall = GeoProjection.nearestFacade(rings: fp.rings, centroid: fp.centroid, from: here).coordinate
                    return (fp.bin, here.distance(to: wall))
                }
                .filter { $0.1 <= withinM }
                .sorted { $0.1 < $1.1 }
            return Array(ranked.prefix(limit).map(\.0))
        }

        let occluders = GeoProjection.occluders(from: footprints, user: here, maxDistanceM: aim.maxDistanceM + 30)
        let hits = footprints.compactMap { fp -> (bin: String, off: Double, d: Double)? in
            let rings = fp.rings.map { $0.map { GeoProjection.enuOffset(from: here, to: $0) } }
            guard let v = GeoProjection.visibility(
                rings: rings, selfBin: fp.bin, heading: heading, halfFOV: aim.halfFOV,
                maxDistance: aim.maxDistanceM, occluders: occluders
            ) else { return nil }
            return (fp.bin, v.offAxis, v.distance)
        }
        // The building on the centre of the frame wins, then the nearest.
        return Array(hits.sorted { ($0.off < 1 ? 0 : 1, $0.d) < ($1.off < 1 ? 0 : 1, $1.d) }
            .prefix(limit).map(\.bin))
    }
}

import SwiftUI
import MapKit

// MARK: - City-register density field
//
// At city zoom the map stops drawing pins and draws WHERE THINGS ARE instead:
// every mark the other registers would show, binned on a map-space grid,
// blurred into a field, and printed as a few flat tonal bands in the app's
// accent — a risograph density map rather than a weather-radar heatmap.
//
// Cost model:
//  - Built once per DATA change (never per camera change). The grid lives in
//    map-point space, so panning and pinching are free: MapKit scales and
//    tiles the one image it was given.
//  - Grid is capped at `maxCells` on its long side. Binning is O(points), the
//    blur is O(cells), and colouring is one pass — a few ms for any realistic
//    lore volume, and it does not grow with the number of points beyond the
//    binning loop.

/// One weighted point in the field.
struct DensitySample {
    let point: MKMapPoint
    let weight: Double
}

final class DensityOverlay: NSObject, MKOverlay {
    let boundingMapRect: MKMapRect
    var coordinate: CLLocationCoordinate2D {
        MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate
    }

    private let lock = NSLock()
    private var _image: CGImage?
    /// Read on MapKit's render threads, written on main.
    var image: CGImage? {
        get { lock.lock(); defer { lock.unlock() }; return _image }
        set { lock.lock(); _image = newValue; lock.unlock() }
    }

    init(boundingMapRect: MKMapRect, image: CGImage?) {
        self.boundingMapRect = boundingMapRect
        self._image = image
        super.init()
    }
}

final class DensityOverlayRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let o = overlay as? DensityOverlay, let image = o.image else { return }
        let r = rect(for: o.boundingMapRect)
        context.saveGState()
        // Overlay contexts are y-down; CGImage draws y-up. Flip so row 0 of
        // the grid (the north edge) lands on top.
        context.translateBy(x: r.minX, y: r.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: r.size))
        context.restoreGState()
    }
}

enum DensityField {
    /// Long-side resolution cap. Upscaled bilinearly by the renderer, so the
    /// field stays smooth without paying for a full-res raster.
    static let maxCells = 220
    /// Finest a cell may be, in metres. Below this the field would resolve
    /// individual buildings, which is the neighborhood register's job.
    static let minCellMeters: Double = 70
    /// Blur radius in metres — roughly a short walk, so the field reads as
    /// "this part of town is dense" rather than as a scatter of blobs.
    static let blurMeters: Double = 320
    /// Padding around the data so the blur never clips at the image edge.
    static let paddingMeters: Double = 1_200
    /// Tonal bands. Flat steps read as print; a continuous ramp reads as a
    /// generic heatmap.
    static let bands = 5
    /// Output pixels per grid cell per axis. Bands are cut on this finer
    /// raster so their edges read as contours, not cell steps.
    static let upsample = 4

    /// The bounding rect the field should cover for these samples, snapped
    /// outward to a coarse grid so small data changes reuse the same overlay
    /// instead of replacing it (a replace re-tiles and flashes).
    static func bounds(for samples: [DensitySample]) -> MKMapRect? {
        guard let first = samples.first else { return nil }
        var minX = first.point.x, maxX = first.point.x
        var minY = first.point.y, maxY = first.point.y
        for s in samples {
            minX = min(minX, s.point.x); maxX = max(maxX, s.point.x)
            minY = min(minY, s.point.y); maxY = max(maxY, s.point.y)
        }
        let perMeter = MKMapPointsPerMeterAtLatitude(first.point.coordinate.latitude)
        let pad = paddingMeters * perMeter
        let snap = 4 * pad
        minX = ((minX - pad) / snap).rounded(.down) * snap
        minY = ((minY - pad) / snap).rounded(.down) * snap
        maxX = ((maxX + pad) / snap).rounded(.up) * snap
        maxY = ((maxY + pad) / snap).rounded(.up) * snap
        return MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Bin, blur, band and colour the samples into an RGBA image covering
    /// `rect`. Returns nil when there is nothing to draw.
    static func render(samples: [DensitySample], in rect: MKMapRect, tint: UIColor, deep: UIColor) -> CGImage? {
        guard !samples.isEmpty, rect.width > 0, rect.height > 0 else { return nil }
        let perMeter = MKMapPointsPerMeterAtLatitude(MKMapPoint(x: rect.midX, y: rect.midY).coordinate.latitude)
        let minCell = minCellMeters * perMeter
        let cellSize = max(minCell, max(rect.width, rect.height) / Double(maxCells))
        let cols = max(1, Int((rect.width / cellSize).rounded(.up)))
        let rows = max(1, Int((rect.height / cellSize).rounded(.up)))

        // 1. Bin.
        var grid = [Double](repeating: 0, count: cols * rows)
        for s in samples {
            let cx = Int((s.point.x - rect.minX) / cellSize)
            let cy = Int((s.point.y - rect.minY) / cellSize)
            guard cx >= 0, cx < cols, cy >= 0, cy < rows else { continue }
            grid[cy * cols + cx] += s.weight
        }

        // 2. Blur: three separable box passes ≈ a gaussian.
        let radius = max(1, Int((blurMeters * perMeter / cellSize).rounded()))
        var scratch = [Double](repeating: 0, count: grid.count)
        for _ in 0..<3 {
            boxBlurHorizontal(&grid, into: &scratch, cols: cols, rows: rows, radius: radius)
            boxBlurVertical(&scratch, into: &grid, cols: cols, rows: rows, radius: radius)
        }

        // 3. Normalise against a high percentile, not the max: one very dense
        //    block (Hotel Chelsea's residents) would otherwise flatten the rest
        //    of the city to the bottom band.
        let nonZero = grid.filter { $0 > 1e-9 }.sorted()
        guard !nonZero.isEmpty else { return nil }
        let ref = nonZero[min(nonZero.count - 1, Int(Double(nonZero.count) * 0.97))]
        guard ref > 0 else { return nil }

        // 4. Band + colour. Band 0 is transparent so the basemap shows through
        //    wherever there is next to nothing.
        var tr: CGFloat = 0, tg: CGFloat = 0, tb: CGFloat = 0, ta: CGFloat = 0
        var dr: CGFloat = 0, dg: CGFloat = 0, db: CGFloat = 0, da: CGFloat = 0
        tint.getRed(&tr, green: &tg, blue: &tb, alpha: &ta)
        deep.getRed(&dr, green: &dg, blue: &db, alpha: &da)
        var palette: [(UInt8, UInt8, UInt8, UInt8)] = [(0, 0, 0, 0)]
        for b in 1...bands {
            let t = CGFloat(b - 1) / CGFloat(max(1, bands - 1))
            let alpha = 0.14 + 0.42 * t
            let r = (tr + (dr - tr) * t) * alpha
            let g = (tg + (dg - tg) * t) * alpha
            let bl = (tb + (db - tb) * t) * alpha
            palette.append((UInt8(r * 255), UInt8(g * 255), UInt8(bl * 255), UInt8(alpha * 255)))
        }

        // 5. Band at a finer resolution than the grid. Banding the raw cells
        //    printed each band edge as a staircase of cells; sampling the
        //    blurred field bilinearly first turns the edges into contours.
        let k = upsample
        let outCols = cols * k, outRows = rows * k
        var pixels = [UInt8](repeating: 0, count: outCols * outRows * 4)
        let cutoff = 0.06   // below this share of the reference, draw nothing
        let invK = 1.0 / Double(k)
        for oy in 0..<outRows {
            let fy = max(0, (Double(oy) + 0.5) * invK - 0.5)
            let y0 = min(Int(fy), rows - 1), y1 = min(y0 + 1, rows - 1)
            let ty = fy - Double(y0)
            for ox in 0..<outCols {
                let fx = max(0, (Double(ox) + 0.5) * invK - 0.5)
                let x0 = min(Int(fx), cols - 1), x1 = min(x0 + 1, cols - 1)
                let tx = fx - Double(x0)
                let top = grid[y0 * cols + x0] * (1 - tx) + grid[y0 * cols + x1] * tx
                let bot = grid[y1 * cols + x0] * (1 - tx) + grid[y1 * cols + x1] * tx
                let v = min(1.0, (top * (1 - ty) + bot * ty) / ref)
                guard v > cutoff else { continue }
                // Perceptual curve so the mid-density neighbourhoods separate.
                let shaped = pow((v - cutoff) / (1 - cutoff), 0.6)
                let band = min(bands, 1 + Int(shaped * Double(bands)))
                let c = palette[band]
                let i = (oy * outCols + ox) * 4
                pixels[i] = c.0
                pixels[i + 1] = c.1
                pixels[i + 2] = c.2
                pixels[i + 3] = c.3
            }
        }

        let space = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: outCols, height: outRows,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: outCols * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    private static func boxBlurHorizontal(_ src: inout [Double], into dst: inout [Double], cols: Int, rows: Int, radius: Int) {
        let norm = 1.0 / Double(2 * radius + 1)
        for y in 0..<rows {
            let row = y * cols
            var acc = 0.0
            for x in -radius...radius { acc += src[row + min(max(x, 0), cols - 1)] }
            for x in 0..<cols {
                dst[row + x] = acc * norm
                let add = src[row + min(x + radius + 1, cols - 1)]
                let sub = src[row + max(x - radius, 0)]
                acc += add - sub
            }
        }
    }

    private static func boxBlurVertical(_ src: inout [Double], into dst: inout [Double], cols: Int, rows: Int, radius: Int) {
        let norm = 1.0 / Double(2 * radius + 1)
        for x in 0..<cols {
            var acc = 0.0
            for y in -radius...radius { acc += src[min(max(y, 0), rows - 1) * cols + x] }
            for y in 0..<rows {
                dst[y * cols + x] = acc * norm
                let add = src[min(y + radius + 1, rows - 1) * cols + x]
                let sub = src[max(y - radius, 0) * cols + x]
                acc += add - sub
            }
        }
    }
}

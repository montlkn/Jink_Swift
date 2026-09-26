import SwiftUI
import MapKit
import os
import Accelerate

// MARK: - City-register density field
//
// At city zoom, with a content layer on, the map draws WHERE THE LAYER
// CONTENT IS (lore, events, plaques, places, posts, wiki) as a kernel density
// field. Base buildings never feed it.
//
// Drawn tile by tile by MapKit, off the main thread:
//  - `canDraw` rejects tiles with no point within reach of the kernel, so the
//    empty ocean of the world costs nothing.
//  - `draw` rasterises each tile at DEVICE-PIXEL resolution: points are
//    splatted (bilinear, sub-pixel exact) into a float buffer, blurred with a
//    separable Gaussian (vImage), then mapped through a smooth colour ramp.
//  - The kernel is a fixed size ON SCREEN, so in map terms it shrinks as you
//    zoom in: the field sharpens instead of turning into a blurry blob.
//  - The normalisation reference is computed once per zoom level from all
//    points (not per tile), so neighbouring tiles agree and there are no seams.
// MapKit caches the tiles it draws, so pan and pinch just move cached bitmaps.

/// Archive heat input: a building (count 1) or a grid cell of `count` buildings.
struct ArchiveHeatPoint: Sendable {
    let coordinate: CLLocationCoordinate2D
    let count: Int
}

/// One weighted point in the field.
struct DensitySample {
    let point: MKMapPoint
    let weight: Double
}

let mapPerfSignposter = OSSignposter(subsystem: "com.jink.map", category: "MapPerf")

final class DensityOverlay: NSObject, MKOverlay {
    /// Whole world: tiles with no data are rejected by `canDraw`, so there is
    /// no data-dependent bounding rect to outgrow (a replaced overlay flashes).
    let boundingMapRect: MKMapRect = .world
    var coordinate: CLLocationCoordinate2D {
        MKMapPoint(x: MKMapRect.world.midX, y: MKMapRect.world.midY).coordinate
    }

    /// Read on MapKit's render threads, written on main.
    private let lock = NSLock()
    /// Sorted by x, so a tile finds its points with two binary searches.
    private var _samples: [DensitySample] = []
    private var _signature: Int = 0
    private var refCache: [Int: Double] = [:]

    /// Returns true when the data actually changed (so the caller redraws).
    @discardableResult
    func update(samples: [DensitySample]) -> Bool {
        var h = Hasher()
        h.combine(samples.count)
        for s in samples {
            h.combine(s.point.x); h.combine(s.point.y); h.combine(s.weight)
        }
        let sig = h.finalize()
        lock.lock(); defer { lock.unlock() }
        guard sig != _signature else { return false }
        _signature = sig
        _samples = samples.sorted { $0.point.x < $1.point.x }
        refCache.removeAll()
        _version &+= 1
        return true
    }

    private var _version = 0
    /// Bumped on every data change. A tile that started drawing on an older
    /// version redraws itself, so a draw racing an update never leaves a
    /// stale tile behind.
    var version: Int { lock.lock(); defer { lock.unlock() }; return _version }

    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return _samples.isEmpty }

    /// Points whose x lies in `minX...maxX` and y in `minY...maxY`.
    func samples(in r: MKMapRect) -> [DensitySample] {
        lock.lock(); let all = _samples; lock.unlock()
        guard !all.isEmpty else { return [] }
        let lo = Self.lowerBound(all, r.minX)
        var out: [DensitySample] = []
        var i = lo
        while i < all.count, all[i].point.x <= r.maxX {
            let y = all[i].point.y
            if y >= r.minY && y <= r.maxY { out.append(all[i]) }
            i += 1
        }
        return out
    }

    func hasSamples(in r: MKMapRect) -> Bool {
        lock.lock(); let all = _samples; lock.unlock()
        var i = Self.lowerBound(all, r.minX)
        while i < all.count, all[i].point.x <= r.maxX {
            let y = all[i].point.y
            if y >= r.minY && y <= r.maxY { return true }
            i += 1
        }
        return false
    }

    private static func lowerBound(_ a: [DensitySample], _ x: Double) -> Int {
        var lo = 0, hi = a.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if a[mid].point.x < x { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Density that maps to the top of the colour ramp at this zoom, in
    /// "coincident points" (a lone point peaks at 1). A high percentile of
    /// kernel-sized bin sums, not the max, so one very dense block does not
    /// flatten the rest of the city to the bottom of the ramp. Cached per
    /// zoom level; identical for every tile at that level.
    func reference(zoomScale: MKZoomScale, sigmaMapPoints: Double) -> Double {
        let key = Int((log2(Double(zoomScale)) * 4).rounded())
        lock.lock()
        if let r = refCache[key] { lock.unlock(); return r }
        let all = _samples
        let builtOn = _version
        lock.unlock()

        let cell = max(1, sigmaMapPoints * 2)
        var bins: [Int64: Double] = [:]
        for s in all {
            let cx = Int64((s.point.x / cell).rounded(.down))
            let cy = Int64((s.point.y / cell).rounded(.down))
            bins[(cx << 32) ^ (cy & 0xFFFF_FFFF), default: 0] += s.weight
        }
        let sums = bins.values.sorted()
        var ref = 4.0
        if !sums.isEmpty {
            // 98th percentile: only the densest few spots reach the top of
            // the ramp, so dense districts keep their internal structure
            // instead of flooding into one flat blob.
            let p = sums[min(sums.count - 1, Int(Double(sums.count) * 0.98))]
            ref = max(4.0, p)
        }
        // Only cache against the data it was computed from.
        lock.lock(); if builtOn == _version { refCache[key] = ref }; lock.unlock()
        return ref
    }
}

final class DensityOverlayRenderer: MKOverlayRenderer {
    /// Kernel standard deviation in SCREEN points. Fixed on screen, so the
    /// kernel tightens in map space as the user zooms in.
    static let sigmaPoints: Double = 9
    /// Longest side of a tile raster, in pixels. MapKit's city-zoom tiles are
    /// 512pt, so this keeps full 3x device resolution; it only bites on
    /// unusually large tiles.
    static let maxTilePixels = 1536

    /// Colour ramp as four 256-entry channel tables (premultiplied RGBA).
    /// Built once; read concurrently by MapKit's tile threads.
    private let lut: DensityLUT

    init(overlay: DensityOverlay, tint: UIColor, deep: UIColor) {
        self.lut = DensityLUT(tint: tint, deep: deep)
        super.init(overlay: overlay)
    }

    private func reach(zoomScale: MKZoomScale) -> Double {
        // Three sigmas covers >99% of the kernel's mass.
        3 * Self.sigmaPoints / Double(zoomScale)
    }

    override func canDraw(_ mapRect: MKMapRect, zoomScale: MKZoomScale) -> Bool {
        guard let o = overlay as? DensityOverlay else { return false }
        let pad = reach(zoomScale: zoomScale)
        let ok = o.hasSamples(in: mapRect.insetBy(dx: -pad, dy: -pad))
        return ok
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let o = overlay as? DensityOverlay else { return }
        let state = mapPerfSignposter.beginInterval("densityTile")
        defer {
            mapPerfSignposter.endInterval("densityTile", state)
        }

        let version = o.version
        defer {
            if o.version != version {
                DispatchQueue.main.async { [weak self] in
                    self?.setNeedsDisplay(mapRect, zoomScale: zoomScale)
                }
            }
        }
        let sigmaMap = Self.sigmaPoints / Double(zoomScale)
        let pad = reach(zoomScale: zoomScale)
        let samples = o.samples(in: mapRect.insetBy(dx: -pad, dy: -pad))
        // An emptied tile must not keep what it showed before.
        guard !samples.isEmpty else { context.clear(rect(for: mapRect)); return }
        let ref = o.reference(zoomScale: zoomScale, sigmaMapPoints: sigmaMap)

        // Device pixels per map point for this tile.
        var pxPerMap = Double(zoomScale) * Double(contentScaleFactor)
        let longest = max(mapRect.width, mapRect.height) * pxPerMap
        if longest > Double(Self.maxTilePixels) { pxPerMap *= Double(Self.maxTilePixels) / longest }
        let tileW = max(1, Int((mapRect.width * pxPerMap).rounded(.up)))
        let tileH = max(1, Int((mapRect.height * pxPerMap).rounded(.up)))

        let r = rect(for: mapRect)
        guard let image = Self.rasterize(
            samples: samples, origin: mapRect.origin, pxPerMap: pxPerMap,
            tileW: tileW, tileH: tileH, sigmaPx: sigmaMap * pxPerMap, ref: ref, lut: lut
        ) else { context.clear(r); return }

        context.saveGState()
        // Overlay contexts are y-down; CGImage draws y-up. Flip so row 0 (the
        // north edge of the tile) lands on top.
        context.translateBy(x: r.minX, y: r.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .low   // 1:1 with device pixels
        // Replace, never composite: MapKit can draw the same tile more than
        // once (a redraw after a data change), and source-over stacked each
        // pass's alpha into a darker square with hard tile edges.
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(origin: .zero, size: r.size))
        context.restoreGState()
    }

    // MARK: Raster
    //
    // Every heavy step runs in Accelerate (vImage), so a tile costs the same
    // in a debug build as in release and never stalls MapKit's tile queue.

    static func rasterize(
        samples: [DensitySample], origin: MKMapPoint, pxPerMap: Double,
        tileW: Int, tileH: Int, sigmaPx: Double, ref: Double, lut: DensityLUT
    ) -> CGImage? {
        // Wide enough to hold every point `draw` fetched (three sigmas out),
        // so a tile sees exactly what its neighbours see: no seams.
        let half = max(1, Int((3 * sigmaPx).rounded(.up)))
        let margin = half + 2
        let w = tileW + 2 * margin
        let h = tileH + 2 * margin
        let n = w * h

        let field = UnsafeMutablePointer<Float>.allocate(capacity: n)
        let blurred = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { field.deallocate(); blurred.deallocate() }
        field.initialize(repeating: 0, count: n)

        // 1. Splat, bilinear, so a point's centre is sub-pixel exact.
        for s in samples {
            let fx = (s.point.x - origin.x) * pxPerMap + Double(margin) - 0.5
            let fy = (s.point.y - origin.y) * pxPerMap + Double(margin) - 0.5
            let x0 = Int(fx.rounded(.down)), y0 = Int(fy.rounded(.down))
            guard x0 >= 0, y0 >= 0, x0 + 1 < w, y0 + 1 < h else { continue }
            let tx = Float(fx - Double(x0)), ty = Float(fy - Double(y0))
            let wt = Float(s.weight)
            field[y0 * w + x0] += wt * (1 - tx) * (1 - ty)
            field[y0 * w + x0 + 1] += wt * tx * (1 - ty)
            field[(y0 + 1) * w + x0] += wt * (1 - tx) * ty
            field[(y0 + 1) * w + x0 + 1] += wt * tx * ty
        }

        // 2. Separable Gaussian, normalised so a lone point peaks at 1
        //    (1D kernel peak squared). Density then reads in coincident points.
        var kernel = (-half...half).map { i -> Float in
            Float(exp(-Double(i * i) / (2 * sigmaPx * sigmaPx)))
        }
        let kPeak = kernel[half]
        for i in kernel.indices { kernel[i] /= kPeak }
        var src = vImage_Buffer(data: field, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
        var dst = vImage_Buffer(data: blurred, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
        let err = kernel.withUnsafeBufferPointer { k in
            vImageSepConvolve_PlanarF(
                &src, &dst, nil, 0, 0,
                k.baseAddress!, UInt32(k.count), k.baseAddress!, UInt32(k.count),
                0, 0, vImage_Flags(kvImageBackgroundColorFill)
            )
        }
        guard err == kvImageNoError else { return nil }

        // 2b. Square-root compression. The archive is 6x denser in the
        //     Village than in Midtown (3,554 vs 574 buildings per equal box,
        //     2026-09-26), so a linear map left Midtown at ~0.1 of the ramp,
        //     under the fade-in, and the heatmap showed a hole there. sqrt
        //     keeps the order but lifts mid densities into view.
        var zero: Float = 0
        vDSP_vthr(blurred, 1, &zero, blurred, 1, vDSP_Length(n))
        var count = Int32(n)
        vvsqrtf(blurred, blurred, &count)

        // 3. Field → ramp index (0...255) over the tile interior, with
        //    `ref` coincident points (sqrt-compressed) at the top of the ramp.
        let index = UnsafeMutablePointer<UInt8>.allocate(capacity: tileW * tileH)
        defer { index.deallocate() }
        var interior = vImage_Buffer(
            data: blurred + margin * w + margin,
            height: vImagePixelCount(tileH), width: vImagePixelCount(tileW), rowBytes: w * 4
        )
        var idx = vImage_Buffer(data: index, height: vImagePixelCount(tileH), width: vImagePixelCount(tileW), rowBytes: tileW)
        guard vImageConvert_PlanarFtoPlanar8(&interior, &idx, Float(ref.squareRoot()), 0, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }

        // Nothing but zeros: skip the image entirely.
        var maxIndex: UInt8 = 0
        for i in stride(from: 0, to: tileW * tileH, by: 7) where index[i] > maxIndex { maxIndex = index[i] }
        guard maxIndex > 0 else { return nil }

        // 4. Colour: one table lookup per channel, then interleave to RGBA.
        let planes = (0..<4).map { _ in UnsafeMutablePointer<UInt8>.allocate(capacity: tileW * tileH) }
        defer { planes.forEach { $0.deallocate() } }
        var bufs = planes.map {
            vImage_Buffer(data: $0, height: vImagePixelCount(tileH), width: vImagePixelCount(tileW), rowBytes: tileW)
        }
        for c in 0..<4 {
            lut.channels[c].withUnsafeBufferPointer { t in
                _ = vImageTableLookUp_Planar8(&idx, &bufs[c], t.baseAddress!, vImage_Flags(kvImageNoFlags))
            }
        }
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: tileW * tileH * 4)
        var outBuf = vImage_Buffer(data: out, height: vImagePixelCount(tileH), width: vImagePixelCount(tileW), rowBytes: tileW * 4)
        // Argument order is the memory order: R, G, B, A.
        let ierr = vImageConvert_Planar8toARGB8888(&bufs[0], &bufs[1], &bufs[2], &bufs[3], &outBuf, vImage_Flags(kvImageNoFlags))
        guard ierr == kvImageNoError else { out.deallocate(); return nil }

        let data = Data(bytesNoCopy: out, count: tileW * tileH * 4, deallocator: .custom { p, _ in p.deallocate() })
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: tileW, height: tileH,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: tileW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }
}

/// Smooth ramp: transparent at the bottom (the basemap shows through where
/// there is next to nothing), fading in, then running from the accent tint to
/// the deep tone as density climbs. Premultiplied, one table per channel.
struct DensityLUT {
    /// R, G, B, A tables, 256 entries each.
    let channels: [[UInt8]]

    init(tint: UIColor, deep: UIColor) {
        var tr: CGFloat = 0, tg: CGFloat = 0, tb: CGFloat = 0, ta: CGFloat = 0
        var dr: CGFloat = 0, dg: CGFloat = 0, db: CGFloat = 0, da: CGFloat = 0
        tint.getRed(&tr, green: &tg, blue: &tb, alpha: &ta)
        deep.getRed(&dr, green: &dg, blue: &db, alpha: &da)
        var r = [UInt8](repeating: 0, count: 256), g = r, b = r, a = r
        for i in 0..<256 {
            let v = Double(i) / 255
            // Slight perceptual lift so mid densities separate.
            let t = pow(v, 0.85)
            // A lone point sits low on the ramp; fade in over the bottom so
            // it reads as a soft dot, not a hard disc.
            let alpha = Self.smoothstep(0.02, 0.2, v) * (0.18 + 0.44 * t)
            let mix = Self.smoothstep(0.1, 1.0, t)
            func ch(_ lo: CGFloat, _ hi: CGFloat) -> UInt8 {
                UInt8(min(255, ((Double(lo) + (Double(hi) - Double(lo)) * mix) * alpha * 255).rounded()))
            }
            r[i] = ch(tr, dr); g[i] = ch(tg, dg); b[i] = ch(tb, db)
            a[i] = UInt8(min(255, (alpha * 255).rounded()))
        }
        channels = [r, g, b, a]
    }

    private static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - e0) / (e1 - e0)))
        return t * t * (3 - 2 * t)
    }
}


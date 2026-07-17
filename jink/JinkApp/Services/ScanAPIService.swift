import Foundation
import UIKit
import CoreLocation

struct ScanAPIRequest: Encodable, Sendable {
    let lat: Double
    let lng: Double
    let bearing: Double
    // image sent as multipart
}

struct ScanPerformance: Decodable {
    // V1 fields
    let totalMs: Int?
    let resizeMs: Int?
    let uploadAndGeoMs: Int?
    let referenceImagesMs: Int?
    let numRefs: Int?
    // V2 fields
    let uploadMs: Int?
    let geospatialMs: Int?
    let clipCostUsd: Double?
    // Shared
    let clipMs: Int?
    let numCandidates: Int?

    enum CodingKeys: String, CodingKey {
        case totalMs = "total_ms"
        case resizeMs = "resize_ms"
        case uploadAndGeoMs = "upload_and_geo_ms"
        case referenceImagesMs = "reference_images_ms"
        case numRefs = "num_refs"
        case uploadMs = "upload_ms"
        case geospatialMs = "geospatial_ms"
        case clipCostUsd = "clip_cost_usd"
        case clipMs = "clip_ms"
        case numCandidates = "num_candidates"
    }

    var summary: String {
        var parts: [String] = []
        if let t = totalMs        { parts.append("total \(t)ms") }
        if let r = resizeMs       { parts.append("resize \(r)ms") }
        if let u = uploadAndGeoMs { parts.append("upload+geo \(u)ms") }
        if let u = uploadMs       { parts.append("upload \(u)ms") }
        if let g = geospatialMs   { parts.append("geo \(g)ms") }
        if let ref = referenceImagesMs { parts.append("refs \(ref)ms") }
        if let c = clipMs         { parts.append("clip \(c)ms") }
        if let cost = clipCostUsd, cost > 0 { parts.append("$\(String(format: "%.4f", cost))") }
        if let n = numCandidates  { parts.append("\(n) candidates") }
        if let r = numRefs        { parts.append("\(r) refs") }
        return parts.joined(separator: " | ")
    }
}

struct ScanAPIResponse: Decodable {
    let scanId: String?
    let matches: [ScanMatch]
    let showPicker: Bool?
    let bail: Bool?
    let canContribute: Bool?
    let verificationMethod: String?
    let processingTimeMs: Int?
    let performance: ScanPerformance?
    /// CLIP zero-shot visual attributes extracted from the scan photo.
    let perception: GrokContext.PerceptionAttributes?
    /// Structured error code from the backend ("pose_rejected", "no_candidates", etc.).
    let error: String?
    /// Sub-reason for `error` ("bad_pitch", "bad_gps").
    let reason: String?
    /// Human-readable message to show the user when `error` is set.
    let message: String?

    /// Best match = first match (highest confidence)
    var topMatch: ScanMatch? { matches.first }

    /// Verified if we have at least one match with a non-empty BIN
    var verified: Bool {
        guard let top = topMatch else { return false }
        return !top.bin.isEmpty
    }

    /// Memberwise init for cache-hit construction
    init(scanId: String? = nil, matches: [ScanMatch], showPicker: Bool? = false,
         bail: Bool? = false, canContribute: Bool? = true, verificationMethod: String? = nil,
         processingTimeMs: Int? = nil, performance: ScanPerformance? = nil,
         perception: GrokContext.PerceptionAttributes? = nil,
         error: String? = nil, reason: String? = nil, message: String? = nil) {
        self.scanId = scanId
        self.matches = matches
        self.showPicker = showPicker
        self.bail = bail
        self.canContribute = canContribute
        self.verificationMethod = verificationMethod
        self.processingTimeMs = processingTimeMs
        self.performance = performance
        self.perception = perception
        self.error = error
        self.reason = reason
        self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case scanId = "scan_id"
        case matches
        case showPicker = "show_picker"
        case bail
        case canContribute = "can_contribute"
        case verificationMethod = "verification_method"
        case processingTimeMs = "processing_time_ms"
        case performance
        case perception
        case error
        case reason
        case message
    }
}

struct ScanMatch: Decodable, Equatable, Identifiable, Hashable {
    var id: String { bin }
    let bin: String
    let bbl: String?
    let name: String?
    let address: String?
    let architect: String?
    let yearBuilt: String?
    let style: String?
    let materials: String?
    let use: String?
    let distanceMeters: Double?
    let bearingDifference: Double?
    let bearingOffsetDeg: Double?
    let confidence: Double?
    let isLandmark: Bool?
    let latitude: Double?
    let longitude: Double?
    /// R2 aerial thumbnail URL (pipeline v3+). nil = show placeholder.
    let thumbnailUrl: String?
    /// Human-readable evidence chips from CLIP perception ↔ metadata alignment.
    let evidence: [String]
    /// PostGIS footprint as a GeoJSON string (MultiPolygon, SRID 4326).
    /// Only populated when backend is returning picker candidates so the
    /// map picker can overlay polygons.
    let footprintGeoJson: String?

    enum CodingKeys: String, CodingKey {
        case bin, bbl, name, address, architect, style, materials, use, confidence, evidence
        case yearBuilt = "year_built"
        case distanceMeters = "distance_meters"
        case bearingDifference = "bearing_difference"
        case bearingOffsetDeg = "bearing_offset_deg"
        case isLandmark = "is_landmark"
        case latitude = "geocoded_lat"
        case longitude = "geocoded_lng"
        case thumbnailUrl = "thumbnail_url"
        case footprintGeoJson = "footprint_geojson"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // BIN can be int, double, or string
        if let binInt = try? container.decode(Int.self, forKey: .bin) {
            self.bin = String(binInt)
        } else if let binDouble = try? container.decode(Double.self, forKey: .bin) {
            self.bin = String(Int(binDouble))
        } else {
            self.bin = (try? container.decode(String.self, forKey: .bin)) ?? ""
        }
        self.bbl = try? container.decodeIfPresent(String.self, forKey: .bbl)
        self.name = try? container.decodeIfPresent(String.self, forKey: .name)
        self.address = try? container.decodeIfPresent(String.self, forKey: .address)
        self.architect = try? container.decodeIfPresent(String.self, forKey: .architect)
        self.style = try? container.decodeIfPresent(String.self, forKey: .style)
        self.materials = try? container.decodeIfPresent(String.self, forKey: .materials)
        self.use = try? container.decodeIfPresent(String.self, forKey: .use)
        self.confidence = try? container.decodeIfPresent(Double.self, forKey: .confidence)
        self.distanceMeters = try? container.decodeIfPresent(Double.self, forKey: .distanceMeters)
        self.bearingDifference = try? container.decodeIfPresent(Double.self, forKey: .bearingDifference)
        self.bearingOffsetDeg = try? container.decodeIfPresent(Double.self, forKey: .bearingOffsetDeg)
        self.isLandmark = try? container.decodeIfPresent(Bool.self, forKey: .isLandmark)
        self.latitude = try? container.decodeIfPresent(Double.self, forKey: .latitude)
        self.longitude = try? container.decodeIfPresent(Double.self, forKey: .longitude)
        self.thumbnailUrl = try? container.decodeIfPresent(String.self, forKey: .thumbnailUrl)
        self.evidence = (try? container.decodeIfPresent([String].self, forKey: .evidence)) ?? []
        self.footprintGeoJson = try? container.decodeIfPresent(String.self, forKey: .footprintGeoJson)
        // yearBuilt: API sends as int, double, or string (e.g. "1901.0")
        if let yearInt = try? container.decode(Int.self, forKey: .yearBuilt) {
            self.yearBuilt = String(yearInt)
        } else if let yearDouble = try? container.decode(Double.self, forKey: .yearBuilt) {
            self.yearBuilt = String(Int(yearDouble))
        } else {
            let raw = try? container.decodeIfPresent(String.self, forKey: .yearBuilt)
            // Trim ".0" suffix from strings like "1901.0"
            if let raw, raw.hasSuffix(".0") {
                self.yearBuilt = String(raw.dropLast(2))
            } else {
                self.yearBuilt = raw
            }
        }
    }

    /// Memberwise init for constructing from cached Building
    init(bin: String, bbl: String? = nil, name: String? = nil, address: String? = nil,
         architect: String? = nil, yearBuilt: String? = nil, style: String? = nil,
         materials: String? = nil, use: String? = nil, distanceMeters: Double? = nil,
         bearingDifference: Double? = nil, bearingOffsetDeg: Double? = nil,
         confidence: Double? = nil, isLandmark: Bool? = nil,
         latitude: Double? = nil, longitude: Double? = nil,
         thumbnailUrl: String? = nil, evidence: [String] = [],
         footprintGeoJson: String? = nil) {
        self.bin = bin; self.bbl = bbl; self.name = name; self.address = address
        self.architect = architect; self.yearBuilt = yearBuilt; self.style = style
        self.materials = materials; self.use = use; self.distanceMeters = distanceMeters
        self.bearingDifference = bearingDifference; self.bearingOffsetDeg = bearingOffsetDeg
        self.confidence = confidence; self.isLandmark = isLandmark
        self.latitude = latitude; self.longitude = longitude
        self.thumbnailUrl = thumbnailUrl; self.evidence = evidence
        self.footprintGeoJson = footprintGeoJson
    }
}

final class ScanAPIService {
    static let shared = ScanAPIService()
    private init() {}

    private var apiURL: URL {
        // Backend base URL from `SCAN_API_URL` (Secrets.xcconfig) so the
        // Render↔Railway cutover is a config change, not a code edit. Falls
        // back to Render if the key is absent.
        let s = (Bundle.main.object(forInfoDictionaryKey: "SCAN_API_URL") as? String)
            ?? "https://nyc-scanning.onrender.com"
        return URL(string: s)!
    }

    func scan(image: UIImage, lat: Double, lng: Double, bearing: Double, pitch: Double, gpsAccuracy: Double, headingAccuracy: Double = -1, userId: String? = nil, isUltraWide: Bool = false, tapPoint: CGPoint? = nil, tapMask: ScanTapMask? = nil, tapDepthM: Float? = nil, nearestPOI: String? = nil, gpsSource: String? = nil, ocrHints: [String] = [], tapRay: ARScanController.TapRay? = nil, ocrPOIMatch: ScanPOIService.OCRPOIMatch? = nil) async throws -> ScanAPIResponse {
        let delays = [1.0, 2.0, 4.0]
        var attempt = 0
        var lastError: Error?

        while attempt < delays.count + 1 {
            do {
                return try await performScan(image: image, lat: lat, lng: lng, bearing: bearing, pitch: pitch, gpsAccuracy: gpsAccuracy, headingAccuracy: headingAccuracy, userId: userId, isUltraWide: isUltraWide, tapPoint: tapPoint, tapMask: tapMask, tapDepthM: tapDepthM, nearestPOI: nearestPOI, gpsSource: gpsSource, ocrHints: ocrHints, tapRay: tapRay, ocrPOIMatch: ocrPOIMatch)
            } catch {
                lastError = error
                if attempt < delays.count {
                    try await Task.sleep(nanoseconds: UInt64(delays[attempt] * 1_000_000_000))
                } else {
                    break
                }
                attempt += 1
            }
        }
        throw lastError ?? URLError(.unknown)
    }

    func confirmScan(scanId: String, confirmedBin: String, userId: String, verificationMethod: String = "photo_banner") async {
        let baseString = apiURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let endpoint = URL(string: "\(baseString)/api/scans/\(scanId)/confirm") else { return }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        let boundary = UUID().uuidString
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        appendField("confirmed_bin", confirmedBin)
        appendField("user_id", userId)
        appendField("verification_method", verificationMethod)
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body
        do {
            let (_, _) = try await URLSession.shared.data(for: request)
            print("[ScanAPIService]  Confirmed scan \(scanId)  BIN \(confirmedBin)")
        } catch {
            print("[ScanAPIService]  Confirm failed (non-critical): \(error)")
        }
    }

    private func performScan(image: UIImage, lat: Double, lng: Double, bearing: Double, pitch: Double, gpsAccuracy: Double, headingAccuracy: Double = -1, userId: String? = nil, isUltraWide: Bool = false, tapPoint: CGPoint? = nil, tapMask: ScanTapMask? = nil, tapDepthM: Float? = nil, nearestPOI: String? = nil, gpsSource: String? = nil, ocrHints: [String] = [], tapRay: ARScanController.TapRay? = nil, ocrPOIMatch: ScanPOIService.OCRPOIMatch? = nil) async throws -> ScanAPIResponse {
        var baseString = apiURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        // If the base URL already ends in /api/scan, don't append it again
        if baseString.hasSuffix("/api/scan") {
            baseString = baseString.replacingOccurrences(of: "/api/scan", with: "")
        }
        
        guard let endpoint = URL(string: "\(baseString)/api/scan") else { throw URLError(.badURL) }
        print("[ScanAPIService] Scanning at: \(endpoint.absoluteString)")
        
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 45

        let boundary = UUID().uuidString
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        // Send higher-resolution image — backend runs object detection at 1024px
        guard let resizedImage = image.resized(toMaxDimension: 1024),
              let imageData = resizedImage.jpegData(compressionQuality: 0.85) else {
            throw URLError(.unknown)
        }
        if gpsAccuracy > 30 {
            print("[ScanAPIService] ⚠️ GPS accuracy poor: \(String(format: "%.1f", gpsAccuracy))m — scan may be less reliable")
        }
        print("[ScanAPIService] Image: \(resizedImage.size), \(imageData.count / 1024)KB")

        var body = Data()

        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        // Photo field  API expects "photo" not "image"
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"photo\"; filename=\"scan.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(imageData)
        body.append("\r\n".data(using: .utf8)!)

        appendField("gps_lat", "\(lat)")
        appendField("gps_lng", "\(lng)")
        appendField("compass_bearing", "\(bearing)")
        appendField("phone_pitch", "\(pitch)")
        appendField("phone_roll", "0")
        appendField("gps_accuracy", String(format: "%.1f", gpsAccuracy))
        if headingAccuracy >= 0 {
            appendField("heading_accuracy", String(format: "%.1f", headingAccuracy))
        }
        if let userId { appendField("user_id", userId) }
        appendField("lens_type", isUltraWide ? "ultrawide" : "standard")
        appendField("use_pipeline_v3", "true")

        if let tap = tapPoint {
            appendField("tap_x", String(format: "%.6f", tap.x))
            appendField("tap_y", String(format: "%.6f", tap.y))
        }
        if let mask = tapMask {
            appendField("tap_mask_b64", mask.maskBytes.base64EncodedString())
            appendField("tap_mask_w", "\(Int(mask.downscale.width))")
            appendField("tap_mask_h", "\(Int(mask.downscale.height))")
        }
        if let depth = tapDepthM {
            appendField("tap_depth_m", String(format: "%.3f", depth))
        }
        if let poi = nearestPOI, !poi.isEmpty {
            appendField("nearest_poi", poi)
        }
        if !ocrHints.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: ocrHints, options: []),
           let json = String(data: data, encoding: .utf8) {
            appendField("ocr_hints", json)
        }
        if let src = gpsSource {
            appendField("gps_source", src)
        }
        if let r = tapRay {
            // Two-point world ray from ARKit. Backend intersects the line
            // (origin → hit) against building footprints in plan view to pick
            // the building with zero compass dependency. Altitude is dropped —
            // footprints are 2D polygons.
            appendField("tap_ray_origin_lat", String(format: "%.7f", r.originLat))
            appendField("tap_ray_origin_lng", String(format: "%.7f", r.originLng))
            appendField("tap_ray_hit_lat", String(format: "%.7f", r.hitLat))
            appendField("tap_ray_hit_lng", String(format: "%.7f", r.hitLng))
            appendField("tap_ray_distance_m", String(format: "%.2f", r.distanceM))
        }
        if let poi = ocrPOIMatch {
            // Tenant POI lookup: iOS resolved an OCR phrase against
            // MapKit and got a real lat/lng. Backend runs ST_Contains
            // against building_footprints to find the host building.
            appendField("ocr_poi_name", poi.name)
            appendField("ocr_poi_lat", String(format: "%.7f", poi.coordinate.latitude))
            appendField("ocr_poi_lng", String(format: "%.7f", poi.coordinate.longitude))
        }

        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        request.httpBody = body

        let t0 = Date()
        print("[ScanAPI] ▶ POST \(imageData.count / 1024)KB to \(endpoint.host ?? "")")
        let (data, response) = try await URLSession.shared.data(for: request)
        let rttMs = Int(Date().timeIntervalSince(t0) * 1000)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let body = String(data: data, encoding: .utf8) ?? "no body"
            throw NSError(domain: "ScanAPI", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode): \(body)"])
        }
        let decoder = JSONDecoder()
        let result = try decoder.decode(ScanAPIResponse.self, from: data)
        let modalMs = result.performance?.totalMs ?? 0
        print("[ScanAPI] ◀ RTT \(rttMs)ms | Modal exec \(modalMs)ms | Network+coldstart \(rttMs - modalMs)ms")
        // Belt-and-braces: drop any candidate the picker can't render.
        // Backend now filters these too, but old/cached deploys might still
        // return BIN-only stubs.
        let renderable = result.matches.filter { m in
            let hasLabel = !(m.name?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
                || !(m.address?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
            let hasCoords = m.latitude != nil && m.longitude != nil
            return hasLabel && hasCoords
        }
        if renderable.count == result.matches.count {
            return result
        }
        return ScanAPIResponse(
            scanId: result.scanId, matches: renderable, showPicker: result.showPicker,
            bail: result.bail, canContribute: result.canContribute,
            verificationMethod: result.verificationMethod,
            processingTimeMs: result.processingTimeMs,
            performance: result.performance, perception: result.perception,
            error: result.error, reason: result.reason, message: result.message
        )
    }
}

extension UIImage {
    func resized(toMaxDimension maxDimension: CGFloat) -> UIImage? {
        let maxDim = max(size.width, size.height)
        if maxDim <= maxDimension { return self }
        let scale = maxDimension / maxDim
        let newWidth = size.width * scale
        let newHeight = size.height * scale
        let newSize = CGSize(width: newWidth, height: newHeight)
        
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in
            self.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}

import Foundation
import UIKit
import CoreLocation
import Supabase
import Auth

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

/// Identification is fully on-device now (footprint tiles + GPS + ARKit).
/// The backend survives only for the scan-confirm bookkeeping endpoint used
/// by the dossier's photo banner and the wrong-building correction flow.
final class ScanAPIService {
    static let shared = ScanAPIService()
    private init() {}

    private var apiURL: URL {
        // Backend base URL from `SCAN_API_URL` (Secrets.xcconfig) so the
        // Render↔Railway cutover is a config change, not a code edit. Falls
        // back to Railway if the key is absent.
        let s = (Bundle.main.object(forInfoDictionaryKey: "SCAN_API_URL") as? String)
            ?? "https://nycscanning-production.up.railway.app"
        return URL(string: s)!
    }

    func confirmScan(scanId: String, confirmedBin: String, userId: String, verificationMethod: String = "photo_banner") async {
        let baseString = apiURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let endpoint = URL(string: "\(baseString)/api/scans/\(scanId)/confirm") else { return }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        // The backend only lets a signed-in owner confirm a scan; without the
        // token this is rejected once the legacy rollout flag is turned off.
        if let session = try? await SupabaseService.shared.client.auth.session,
           !session.user.isAnonymous {
            request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        }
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
            // The response was previously discarded entirely, so a rejected
            // confirmation logged as a success. Non-2xx is still non-fatal —
            // the scan row exists either way — but it must not claim otherwise,
            // because "confirmed" is what the Passport count is read from.
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                print("[ScanAPIService]  Confirm rejected for \(scanId): HTTP \(http.statusCode)")
                return
            }
            print("[ScanAPIService]  Confirmed scan \(scanId)  BIN \(confirmedBin)")
        } catch {
            print("[ScanAPIService]  Confirm failed (non-critical): \(error)")
        }
    }
}

import Foundation
import CoreLocation

/// Unified building context passed to all Grok calls.
/// Both narrative generation and AskMore use this — they diverged because
/// they were built separately, causing borough/coord hallucinations.
struct GrokContext {

    /// Visual attributes extracted by CLIP on the scan photo.
    /// Nil when the building was opened from the map or passport (no scan photo available).
    struct PerceptionAttributes: Codable {
        struct Attribute: Codable {
            let label: String
            let score: Double
        }
        let material: [Attribute]
        let feature: [Attribute]
        let era: [Attribute]
        let form: [Attribute]

        var topMaterial: String? { material.first?.label }
        var topEra: String? { era.first?.label }

        /// Human-readable summary line for injection into prompts.
        var summaryLine: String {
            var parts: [String] = []
            if let m = material.prefix(2).map(\.label).joined(separator: ", ").nilIfEmpty { parts.append(m) }
            if let f = feature.prefix(3).map(\.label).joined(separator: ", ").nilIfEmpty { parts.append(f) }
            if let e = era.first?.label { parts.append(e) }
            return parts.joined(separator: ", ")
        }
    }

    /// Build the context string for Grok from a Building model + optional perception.
    /// Pass `neighborhood` from a prior `reverseGeocodeNeighborhood` call — callers
    /// that don't have it can pass nil and the field is simply omitted.
    static func buildingContext(
        _ building: Building,
        perception: PerceptionAttributes? = nil,
        neighborhood: String? = nil
    ) -> String {
        var parts: [String] = []

        // Identity
        parts.append("Building: \(building.displayName)")
        if let addr = building.address { parts.append("Address: \(addr)") }

        // Explicit geography — the missing piece that caused borough hallucinations
        if let borough = building.borough, !borough.isEmpty {
            parts.append("Borough: \(borough)")
        }
        if let n = neighborhood, !n.isEmpty {
            parts.append("Neighborhood: \(n)")
        }
        if let lat = building.latitude, let lng = building.longitude {
            parts.append(String(format: "Coordinates: %.5f, %.5f", lat, lng))
        }

        // Architectural metadata
        if let year = building.yearBuilt {
            parts.append("Year built: \(year.replacingOccurrences(of: ".0", with: ""))")
        }
        if let arch = building.architect { parts.append("Architect: \(arch)") }
        if let style = building.style { parts.append("Style: \(style)") }
        if let mat = building.materials { parts.append("Primary material: \(mat)") }
        if let aesthetic = building.primaryAesthetic { parts.append("Primary aesthetic: \(aesthetic)") }
        if let hd = building.historicDistrict, !hd.isEmpty { parts.append("Historic district: \(hd)") }
        if let landmark = building.landmark, !landmark.isEmpty { parts.append("Landmark: \(landmark)") }

        // CLIP visual cues from the scan photo — makes lore reference what's actually visible
        if let p = perception {
            let summary = p.summaryLine
            if !summary.isEmpty {
                parts.append("Visual cues from scan photo: \(summary)")
            }
        }

        // Nickname-search nudge: many NYC towers are far more findable by their colloquial
        // name (Jenga Building, Lipstick Building, Vessel) than by their legal / DB name.
        // Cheap to include; harmless if no nickname exists.
        parts.append(
            "Also search the web for any popular nickname or colloquial name for this " +
            "address or building, and if one exists, prefer it in the narrative."
        )

        return parts.joined(separator: "\n")
    }

    /// Reverse-geocode lat/lng to a neighborhood name (subLocality).
    /// Returns nil quickly on failure — never blocks the Grok call.
    static func reverseGeocodeNeighborhood(lat: Double, lng: Double) async -> String? {
        let location = CLLocation(latitude: lat, longitude: lng)
        return await withCheckedContinuation { continuation in
            CLGeocoder().reverseGeocodeLocation(location) { placemarks, _ in
                let neighborhood = placemarks?.first?.subLocality
                continuation.resume(returning: neighborhood)
            }
        }
    }

    /// Hardening suffix added to every narrative system prompt.
    static let geographicGroundingInstruction = """
    All geographic claims (borough, neighborhood, street, district) must come \
    from the supplied building context. Do not infer borough or neighborhood \
    from the street address alone — a street name appears in multiple boroughs. \
    If the context omits a geographic detail you would normally mention, omit \
    it from your response too. Never substitute a different building or location.
    """
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

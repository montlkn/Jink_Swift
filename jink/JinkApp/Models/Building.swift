import Foundation

struct Building: Identifiable, Codable, Sendable {
    let bin: String
    let bbl: String?
    let name: String?
    let address: String?
    let architect: String?
    let yearBuilt: String?
    let style: String?
    let description: String?
    let aestheticProfile: AestheticProfile?
    let latitude: Double?
    let longitude: Double?
    
    // Additional fields from schema
    let materials: String?
    let use: String?
    let landmark: String?
    let historicDistrict: String?
    let borough: String?
    let primaryAesthetic: String?
    let secondaryAesthetic: String?
    let heroImageUrl: String?
    /// Curated nicknames / colloquial names for this building (e.g.
    /// "Jenga Tower", "NYT Building"). Populated from the buildings DB
    /// `colloquial_names` text[] column. Decode-only; never set by client-
    /// side mutations or merge helpers — searches still match through the
    /// generated `colloquial_names_text` column so we don't lose anything
    /// by leaving it nil after `withName` / `mergingMissingFields`.
    let colloquialNames: [String]?
    var poiName: String?   // set client-side when building matched via a POI search; never stored in DB

    var id: String { bin }

    /// Returns name if valid, otherwise falls back to address
    var displayName: String {
        let n = name ?? ""
        return (n.isEmpty || n == "0") ? (address ?? "Unknown Address") : n
    }

    /// Short form of `displayName` for map pills. See `shortMapLabel`.
    var mapLabel: String { shortMapLabel(displayName) }

    /// True when `name` is a real building name, not empty/"0" and not just a restatement of the address.
    var hasRealName: Bool {
        let n = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != "0" else { return false }
        let normN = n.lowercased().split(separator: " ").joined(separator: " ")
        let normA = (address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().split(separator: " ").joined(separator: " ")
        return normN != normA
    }

    /// Count of meaningful non-empty fields. Higher = more complete record.
    var fieldScore: Int {
        var s = 0
        if hasRealName { s += 1 }
        if let v = architect, !v.isEmpty { s += 1 }
        if let v = yearBuilt, !v.isEmpty { s += 1 }
        if let v = style, !v.isEmpty { s += 1 }
        if let v = description, !v.isEmpty { s += 1 }
        if let v = materials, !v.isEmpty { s += 1 }
        if let v = primaryAesthetic, !v.isEmpty { s += 1 }
        if let v = heroImageUrl, !v.isEmpty { s += 1 }
        return s
    }

    /// Grouping key collapsing multiple BIN rows that represent the same physical building.
    /// Prefers BBL (NYC tax lot); falls back to ~11m coord bucket; finally BIN.
    var dedupeKey: String {
        if let b = bbl?.replacingOccurrences(of: ".0", with: ""), !b.isEmpty, b != "0" {
            return "bbl:\(b)"
        }
        if let lat = latitude, let lng = longitude {
            let la = (lat * 1e4).rounded()
            let ln = (lng * 1e4).rounded()
            return "geo:\(Int(la))_\(Int(ln))"
        }
        return "bin:\(bin)"
    }

    enum CodingKeys: String, CodingKey {
        case bin, bbl, address, architect, style, landmark, borough
        case name = "building_name"
        case description = "storytelling"
        case yearBuilt = "year_built"
        case aestheticProfile = "normalized_profile"
        case latitude = "geocoded_lat"
        case longitude = "geocoded_lng"
        case materials = "mat_prim"
        case buildingType = "building_type"
        case historicDistrict = "historic_district"
        case primaryAesthetic = "primary_aesthetic"
        case secondaryAesthetic = "secondary_aesthetic"
        case heroImageUrl = "hero_image_url"
        case colloquialNames = "colloquial_names"
        case poiName = "poi_name"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        // Handle bin potentially being float/int or string in DB
        if let binInt = try? container.decode(Int.self, forKey: .bin) {
            self.bin = String(binInt)
        } else if let binDouble = try? container.decode(Double.self, forKey: .bin) {
            self.bin = String(Int(binDouble))
        } else if let binStr = try? container.decode(String.self, forKey: .bin) {
            self.bin = Building.cleanIdString(binStr)
        } else {
            self.bin = ""
        }
        
        // Handle bbl potentially being Int, Double, or String
        if let bblInt = try? container.decode(Int.self, forKey: .bbl) {
            self.bbl = String(bblInt)
        } else if let bblDouble = try? container.decode(Double.self, forKey: .bbl) {
            self.bbl = String(Int(bblDouble))
        } else if let bblStr = try? container.decode(String.self, forKey: .bbl) {
            self.bbl = Building.cleanIdString(bblStr)
        } else {
            self.bbl = nil
        }
        
        self.name = try? container.decodeIfPresent(String.self, forKey: .name)
        self.address = try? container.decodeIfPresent(String.self, forKey: .address)
        self.architect = try? container.decodeIfPresent(String.self, forKey: .architect)
        
        // Handle yearBuilt being Int, Double, or String
        if let yearInt = try? container.decode(Int.self, forKey: .yearBuilt) {
            self.yearBuilt = String(yearInt)
        } else if let yearDouble = try? container.decode(Double.self, forKey: .yearBuilt) {
            self.yearBuilt = String(Int(yearDouble))
        } else if let yearStr = try? container.decodeIfPresent(String.self, forKey: .yearBuilt) {
            // Strip ".0" suffix that arrives when DB column is numeric
            self.yearBuilt = yearStr.replacingOccurrences(of: ".0", with: "")
        } else {
            self.yearBuilt = nil
        }
        
        self.style = try? container.decodeIfPresent(String.self, forKey: .style)
        self.description = try? container.decodeIfPresent(String.self, forKey: .description)
        
        // Handle aestheticProfile as object or JSON string
        if let profile = try? container.decodeIfPresent(AestheticProfile.self, forKey: .aestheticProfile) {
            self.aestheticProfile = profile
        } else if let profileString = try? container.decodeIfPresent(String.self, forKey: .aestheticProfile),
                  let data = profileString.data(using: .utf8),
                  let profile = try? JSONDecoder().decode(AestheticProfile.self, from: data) {
            self.aestheticProfile = profile
        } else {
            self.aestheticProfile = nil
        }
        
        // Handle latitude/longitude potentially being String or Double
        if let latDouble = try? container.decode(Double.self, forKey: .latitude) {
            self.latitude = latDouble
        } else if let latStr = try? container.decode(String.self, forKey: .latitude), let dVal = Double(latStr) {
            self.latitude = dVal
        } else {
            self.latitude = nil
        }
        
        if let lngDouble = try? container.decode(Double.self, forKey: .longitude) {
            self.longitude = lngDouble
        } else if let lngString = try? container.decode(String.self, forKey: .longitude), let dVal = Double(lngString) {
            self.longitude = dVal
        } else {
            self.longitude = nil
        }
        
        self.materials = try? container.decodeIfPresent(String.self, forKey: .materials)
        
        self.use = try? container.decodeIfPresent(String.self, forKey: .buildingType)
        
        self.landmark = try? container.decodeIfPresent(String.self, forKey: .landmark)
        self.historicDistrict = try? container.decodeIfPresent(String.self, forKey: .historicDistrict)
        self.borough = try? container.decodeIfPresent(String.self, forKey: .borough)
        self.primaryAesthetic = try? container.decodeIfPresent(String.self, forKey: .primaryAesthetic)
        self.secondaryAesthetic = try? container.decodeIfPresent(String.self, forKey: .secondaryAesthetic)
        self.heroImageUrl = try? container.decodeIfPresent(String.self, forKey: .heroImageUrl)
        self.colloquialNames = try? container.decodeIfPresent([String].self, forKey: .colloquialNames)
        self.poiName = try? container.decodeIfPresent(String.self, forKey: .poiName)
    }

    /// Returns a copy where any nil/empty field is filled in from `other`. Never overwrites existing values.
    /// Used by dedup field-merge: when a junk row is absorbed into a real-named row, keep the real row's
    /// identity (bin/bbl/name) but pick up any data only the junk row carried.
    nonisolated func mergingMissingFields(from other: Building) -> (merged: Building, filled: [String]) {
        var filled: [String] = []
        func pick<T>(_ mine: T?, _ theirs: T?, _ label: String) -> T? where T == String {
            if let m = mine, !m.isEmpty { return m }
            if let t = theirs, !t.isEmpty { filled.append(label); return t }
            return mine
        }
        let newArchitect = pick(architect, other.architect, "architect")
        let newYearBuilt = pick(yearBuilt, other.yearBuilt, "yearBuilt")
        let newStyle = pick(style, other.style, "style")
        let newDescription = pick(description, other.description, "description")
        let newMaterials = pick(materials, other.materials, "materials")
        let newUse = pick(use, other.use, "use")
        let newLandmark = pick(landmark, other.landmark, "landmark")
        let newHistoricDistrict = pick(historicDistrict, other.historicDistrict, "historicDistrict")
        let newBorough = pick(borough, other.borough, "borough")
        let newPrimaryAesthetic = pick(primaryAesthetic, other.primaryAesthetic, "primaryAesthetic")
        let newSecondaryAesthetic = pick(secondaryAesthetic, other.secondaryAesthetic, "secondaryAesthetic")
        let newHeroImageUrl = pick(heroImageUrl, other.heroImageUrl, "heroImageUrl")
        let newAesthetic: AestheticProfile?
        if aestheticProfile != nil {
            newAesthetic = aestheticProfile
        } else if other.aestheticProfile != nil {
            newAesthetic = other.aestheticProfile
            filled.append("aestheticProfile")
        } else {
            newAesthetic = nil
        }
        // Aliases come from the DB only; merge by taking the non-empty one
        // (mirrors the field rules above — never overwrite if we already have).
        let newColloquial: [String]? = {
            if let mine = colloquialNames, !mine.isEmpty { return mine }
            if let theirs = other.colloquialNames, !theirs.isEmpty {
                filled.append("colloquialNames")
                return theirs
            }
            return colloquialNames
        }()
        let merged = Building(
            bin: bin, bbl: bbl, name: name, address: address,
            architect: newArchitect, yearBuilt: newYearBuilt, style: newStyle,
            description: newDescription, aestheticProfile: newAesthetic,
            latitude: latitude, longitude: longitude, materials: newMaterials,
            use: newUse, landmark: newLandmark, historicDistrict: newHistoricDistrict,
            borough: newBorough, primaryAesthetic: newPrimaryAesthetic,
            secondaryAesthetic: newSecondaryAesthetic, heroImageUrl: newHeroImageUrl,
            colloquialNames: newColloquial
        )
        return (merged, filled)
    }

    func withName(_ newName: String) -> Building {
        Building(
            bin: bin, bbl: bbl, name: newName, address: address,
            architect: architect, yearBuilt: yearBuilt, style: style,
            description: description, aestheticProfile: aestheticProfile,
            latitude: latitude, longitude: longitude, materials: materials,
            use: use, landmark: landmark, historicDistrict: historicDistrict,
            borough: borough, primaryAesthetic: primaryAesthetic,
            secondaryAesthetic: secondaryAesthetic, heroImageUrl: heroImageUrl,
            colloquialNames: colloquialNames
        )
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bin, forKey: .bin)
        try c.encodeIfPresent(bbl, forKey: .bbl)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(address, forKey: .address)
        try c.encodeIfPresent(architect, forKey: .architect)
        try c.encodeIfPresent(yearBuilt, forKey: .yearBuilt)
        try c.encodeIfPresent(style, forKey: .style)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(aestheticProfile, forKey: .aestheticProfile)
        try c.encodeIfPresent(latitude, forKey: .latitude)
        try c.encodeIfPresent(longitude, forKey: .longitude)
        try c.encodeIfPresent(materials, forKey: .materials)
        try c.encodeIfPresent(use, forKey: .buildingType)
        try c.encodeIfPresent(landmark, forKey: .landmark)
        try c.encodeIfPresent(historicDistrict, forKey: .historicDistrict)
        try c.encodeIfPresent(borough, forKey: .borough)
        try c.encodeIfPresent(primaryAesthetic, forKey: .primaryAesthetic)
        try c.encodeIfPresent(secondaryAesthetic, forKey: .secondaryAesthetic)
        try c.encodeIfPresent(heroImageUrl, forKey: .heroImageUrl)
        try c.encodeIfPresent(colloquialNames, forKey: .colloquialNames)
        try c.encodeIfPresent(poiName, forKey: .poiName)
    }

    /// Strip a float tail ("1016004.0" → "1016004") from a BIN/BBL string.
    /// Suffix-anchored so it can only remove a trailing ".0"/".00", never
    /// digits from the middle of an id.
    nonisolated static func cleanIdString(_ s: String) -> String {
        s.replacingOccurrences(of: #"\.0+$"#, with: "", options: .regularExpression)
    }

    /// Is this BIN a real, usable cache/identity key? A BIN is the ONLY key the
    /// narrative cache uses, so a degenerate value (empty when the DB row had no
    /// bin, or the "0" junk sentinel the dataset carries) collapses every such
    /// building onto ONE key and serves one building's writeup for another (the
    /// Soho-shows-Brooklyn bug). A real NYC BIN is 7 digits, borough-prefixed
    /// (1–5), non-zero; require all-numeric and non-degenerate.
    var hasValidBin: Bool { Building.isValidBin(bin) }

    /// Static form for callers holding a raw bin string (RPC rows, cache keys).
    nonisolated static func isValidBin(_ raw: String) -> Bool {
        let b = cleanIdString(raw).trimmingCharacters(in: .whitespaces)
        guard !b.isEmpty else { return false }
        guard b.allSatisfy({ $0.isNumber }) else { return false }
        // "0", "00", … are the dataset's missing-bin sentinel — never a key.
        return Int(b) ?? 0 != 0
    }

    /// Factory method for placeholder/fallback instances
    nonisolated static func placeholder(
        bin: String,
        bbl: String? = nil,
        name: String,
        address: String,
        latitude: Double? = nil,
        longitude: Double? = nil,
        primaryAesthetic: String? = nil,
        secondaryAesthetic: String? = nil,
        storytelling: String? = nil,
        style: String? = nil,
        yearBuilt: String? = nil,
        architect: String? = nil,
        materials: String? = nil,
        use: String? = nil,
        landmark: String? = nil,
        historicDistrict: String? = nil,
        borough: String? = nil,
        heroImageUrl: String? = nil,
        aestheticProfile: AestheticProfile? = nil
    ) -> Building {
        let cleanBin = bin.replacingOccurrences(of: ".0", with: "")
        let cleanBbl = bbl?.replacingOccurrences(of: ".0", with: "")
        return Building(
            bin: cleanBin, bbl: cleanBbl, name: name, address: address,
            architect: architect, yearBuilt: yearBuilt, style: style, description: storytelling,
            aestheticProfile: aestheticProfile, latitude: latitude, longitude: longitude,
            materials: materials, use: use, landmark: landmark,
            historicDistrict: historicDistrict, borough: borough,
            primaryAesthetic: primaryAesthetic, secondaryAesthetic: secondaryAesthetic,
            heroImageUrl: heroImageUrl
        )
    }

    nonisolated init(bin: String, bbl: String?, name: String?, address: String?, architect: String?, yearBuilt: String?, style: String?, description: String?, aestheticProfile: AestheticProfile?, latitude: Double?, longitude: Double?, materials: String?, use: String?, landmark: String?, historicDistrict: String?, borough: String?, primaryAesthetic: String?, secondaryAesthetic: String?, heroImageUrl: String?, colloquialNames: [String]? = nil) {
        // Clean at the model boundary — EVERY construction path runs through
        // here (Decodable, placeholder, and direct callers), so a float-tail
        // bin ("1016004.0") from an RPC/search payload can never survive into
        // cache keys, grok_narratives rows, or R2 URLs.
        self.bin = Building.cleanIdString(bin)
        self.bbl = bbl.map(Building.cleanIdString)
        self.name = name
        self.address = address
        self.architect = architect
        self.yearBuilt = yearBuilt
        self.style = style
        self.description = description
        self.aestheticProfile = aestheticProfile
        self.latitude = latitude
        self.longitude = longitude
        self.materials = materials
        self.use = use
        self.landmark = landmark
        self.historicDistrict = historicDistrict
        self.borough = borough
        self.primaryAesthetic = primaryAesthetic
        self.secondaryAesthetic = secondaryAesthetic
        self.heroImageUrl = heroImageUrl
        self.colloquialNames = colloquialNames
        self.poiName = nil
    }
}

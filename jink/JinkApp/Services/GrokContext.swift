import Foundation
import CoreLocation
import Supabase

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

        // Identity. The DB `building_name` is frequently a thin legal/parcel
        // label, NOT the building's famous name — e.g. the Decker Building (NW
        // corner of Union Square, Warhol's Factory) is stored as "Union
        // Building". Presenting it as THE name anchored Grok's searches on the
        // wrong identity and produced generic lore. So label it as a hint, not
        // ground truth, and let the search-for-the-famous-name nudge below win.
        parts.append("Database name (may be incomplete, a legal/parcel label, or not the building's famous name): \(building.displayName)")
        if let addr = building.address { parts.append("Address: \(addr)") }

        // Curated alias / colloquial names when present — free signal that was
        // previously dropped before Grok. Additive: the fix below does not
        // depend on any row carrying these.
        if let aliases = building.colloquialNames?
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .filter({ !$0.isEmpty }),
           !aliases.isEmpty {
            parts.append("Also known as: \(aliases.joined(separator: ", "))")
        }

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

        // Find-the-famous-name nudge. The database name above is often NOT the
        // identity a building is famous under (legal/parcel labels, garment-era
        // names, generic "X Building"). Many NYC buildings are far more findable
        // and far more interesting under a colloquial or historic name (Jenga,
        // Lipstick, Vessel; the Decker Building vs. its "Union Building" parcel
        // name). Tell Grok to go find that name from the address + coordinates
        // and lead with it — this is what surfaces the real lore.
        parts.append(
            "Identify the name this building is MOST FAMOUS under. EVERY search query you " +
            "run must include the supplied street address AND borough above — search " +
            "\"<address> <borough> nickname\", \"<address> <borough> history\", etc. — so the " +
            "results stay pinned to THIS exact building. The database name may be a thin legal " +
            "or parcel label; if a more famous, historic, or colloquial name for the building " +
            "AT THIS ADDRESS surfaces, lead the narrative with it. Do NOT adopt a name, source, " +
            "or story that belongs to a building at a DIFFERENT address — a famous name that " +
            "resolves to another parcel is the wrong building, not this one. Geography (borough, " +
            "neighborhood, street) always comes only from the supplied context."
        )

        return parts.joined(separator: "\n")
    }

    /// Reverse-geocode lat/lng to a neighborhood name (subLocality).
    /// Returns nil quickly on failure — never blocks the Grok call. Capped at
    /// 3s: CLGeocoder has no built-in timeout and can hang under rate-limiting
    /// or connectivity loss, which would otherwise sit silently in front of
    /// the narrative's own (up to 90s) budget.
    static func reverseGeocodeNeighborhood(lat: Double, lng: Double) async -> String? {
        let location = CLLocation(latitude: lat, longitude: lng)
        let geocode: () async -> String? = {
            await withCheckedContinuation { continuation in
                CLGeocoder().reverseGeocodeLocation(location) { placemarks, _ in
                    continuation.resume(returning: placemarks?.first?.subLocality)
                }
            }
        }
        return await withTaskGroup(of: String??.self) { group in
            group.addTask { await geocode() }
            group.addTask {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? nil
        }
    }

    /// Hardening suffix added to every narrative system prompt.
    static let geographicGroundingInstruction = """
    All geographic claims (borough, neighborhood, street, district) must come \
    from the supplied building context. Do not infer borough or neighborhood \
    from the street address alone — a street name appears in multiple boroughs. \
    If the context omits a geographic detail you would normally mention, omit \
    it from your response too. Never substitute a different building or location. \
    \
    SOURCE DISCIPLINE — the building is fixed by the supplied address and borough. \
    Every web search query must include that street address and borough, and you \
    may ONLY use a source that is about a building at THAT address. If a search \
    returns a well-documented landmark at a different address (LPC reports and \
    Wikipedia pages for famous buildings are heavily indexed and easy to land on \
    by mistake), discard it — it is a different building, not this one. If no \
    source actually corroborates THIS address, write the narrative from the \
    supplied context alone and OMIT the SOURCES block entirely. Never cite, or \
    write about, a building other than the one at the supplied address.
    """

    // MARK: - Phase 4.3 — Orb memory
    //
    // Fetch the most recent saved conversation about a given building for a
    // given user, and format it as a compact "previously, Kit told you X"
    // system message. Injected into both the narrative path and the
    // AskMoreSheet streaming path so Kit can acknowledge prior chats
    // without re-treading them ("Last time you asked, I told you about
    // the cast iron — anything else, or here for something new?").
    //
    // Returns nil quickly when:
    //  - userId is nil (logged out)
    //  - bin is nil (legacy save without BIN, or a non-building chat)
    //  - no prior conversation matches
    //  - the Supabase fetch fails
    // Never throws — memory is decorative; failure must not block Kit.

    private struct PriorConversationRow: Decodable {
        let messages: [[String: String]]
        let created_at: String?
    }

    /// Max characters returned to the prompt. Keeps token cost bounded.
    private static let memoryCharBudget = 400

    static func priorConversations(forBin bin: String, userId: String) async -> String? {
        let rows: [PriorConversationRow]?
        do {
            rows = try await SupabaseService.shared.client
                .from("saved_conversations")
                .select("messages, created_at")
                .eq("user_id", value: userId)
                .eq("bin", value: bin)
                .order("created_at", ascending: false)
                .limit(1)
                .execute()
                .value
        } catch {
            return nil
        }
        guard let row = rows?.first else { return nil }

        // Take up to two Q&A pairs from the most recent saved chat. Strip
        // markdown bold so the excerpt reads cleanly inside a prompt.
        var lines: [String] = []
        var pairs = 0
        var pendingQ: String? = nil
        for m in row.messages {
            let role = m["role"]?.lowercased() ?? ""
            let raw = (m["content"] ?? "")
                .replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "*", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { continue }
            if role == "user" {
                pendingQ = String(raw.prefix(120))
            } else if role == "assistant", let q = pendingQ {
                let a = String(raw.prefix(220))
                lines.append("Q: \(q)\nA: \(a)")
                pendingQ = nil
                pairs += 1
                if pairs >= 2 { break }
            }
        }
        guard !lines.isEmpty else { return nil }

        var body = lines.joined(separator: "\n\n")
        if body.count > memoryCharBudget {
            body = String(body.prefix(memoryCharBudget)) + "…"
        }
        return """
        The user has previously asked you about this building. Acknowledge \
        the prior thread naturally — reference what you said before in one \
        short clause, then move on to fresh ground rather than repeating it. \
        Do not pretend this is a first encounter.

        Prior exchange (most recent):
        \(body)
        """
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

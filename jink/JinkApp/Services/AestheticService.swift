import Foundation
import Supabase

struct AestheticEventPayload: Encodable, Sendable {
    let userId: String
    let eventType: String
    let eventSubtype: String?
    let buildingBbl: String?
    let payload: [String: String]
    let aestheticVector: [String: Double]?
    let eventTimestamp: String

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case eventType = "event_type"
        case eventSubtype = "event_subtype"
        case buildingBbl = "building_bbl"
        case payload
        case aestheticVector = "aesthetic_vector"
        case eventTimestamp = "event_timestamp"
    }
}

final class AestheticService {
    static let shared = AestheticService()
    private init() {}

    // MARK: - Building key

    /// Every aesthetic event is keyed by **BIN**, normalized here and nowhere
    /// else.
    ///
    /// This used to vary by code path: like/dwell/share passed
    /// `building.bbl ?? building.bin` while save passed `bin`, so the same
    /// building was written under two different keys — and the `??` meant even
    /// one path flipped key type depending on whether that building had a BBL.
    /// Two consequences, both silent:
    ///   * the idempotency guard and the like/unlike opposing-delete both match
    ///     on the key, so they simply missed across paths;
    ///   * downstream aggregation groups by the key, so one building counted as
    ///     two entities with split weight.
    ///
    /// BIN is the right choice: `scans.confirmed_bin`, the building cache, and
    /// `choice_events` all key on BIN, and BIN identifies a *building* where BBL
    /// identifies a tax lot — several buildings can share one BBL, which is the
    /// wrong granularity for a taste signal about a building.
    ///
    /// A NYC BIN is 7 digits; a BBL is 10. That difference is what makes the
    /// guard below able to catch a regression.
    static func normalizedBIN(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = raw
            .replacingOccurrences(of: ".0", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard clean.count == 7, clean.allSatisfy(\.isNumber) else { return nil }
        return clean
    }

    /// Drains unprocessed aesthetic events via RPC, then fetches the updated profile.
    /// Returns nil if the RPC fails or no profile exists yet.
    func processProfile(userId: String) async -> AestheticProfile? {
        do {
            _ = try await SupabaseService.shared.client
                .rpc("process_aesthetic_events_for_user", params: ["p_user_id": AnyJSON.string(userId), "p_batch_size": AnyJSON.integer(50)])
                .execute()
            print("[AestheticService] ✓ RPC process_aesthetic_events_for_user succeeded")
        } catch {
            print("[AestheticService] ✗ RPC failed: \(error)")
        }
        let profile = await fetchProfile(userId: userId)
        if let p = profile {
            print("[AestheticService] ✓ Profile fetched — dominant: \(p.dominant?.name ?? "none")")
        } else {
            print("[AestheticService] ✗ Profile fetch returned nil")
        }
        return profile
    }

    func fetchProfile(userId: String) async -> AestheticProfile? {
        struct Row: Decodable {
            let normalizedScores: AestheticProfile?
            enum CodingKeys: String, CodingKey { case normalizedScores = "normalized_scores" }
        }
        let rows: [Row]? = try? await SupabaseService.shared.client
            .from("user_aesthetic_profiles")
            .select("normalized_scores")
            .eq("user_id", value: userId)
            .limit(1)
            .execute()
            .value
        return rows?.first?.normalizedScores
    }

    /// `buildingBin` must be a BIN. Pass `building.bin` — never
    /// `building.bbl ?? building.bin`, which is what caused the split-key bug.
    func insertScanEvent(
        userId: String,
        buildingBin: String?,
        aestheticVector: [String: Double]?,
        subtype: String? = nil
    ) async throws {

        // Subtype -> event_type only. The client no longer authors the weight.
        //
        // It used to send `base_weight` / `final_weight` on every insert, which
        // meant the coefficients of the taste model shipped as constants in the
        // binary and were forgeable — anyone holding the anon key could POST
        // `final_weight = 10000` and pin their own profile to an archetype.
        // The numbers now live in `aesthetic_event_weights` on MAIN, readable
        // only by the SECURITY DEFINER processor, and retuning is one UPDATE
        // plus `rebuild_aesthetic_profiles_preserving_quiz()` instead of an App
        // Store release plus a backfill migration.
        //
        // The event_type strings below are the join key into that table. A type
        // with no row there scores 0 — silently — so adding a new subtype here
        // means adding its row on MAIN in the same change.
        // See docs/aesthetic_weights_rollout.md.
        let type: String
        switch subtype {
        case "like":    type = "building_like"
        case "save":    type = "building_save"
        case "dislike": type = "building_unlike"
        case "dwell":   type = "dwell_time_15s"
        case "share":   type = "building_share"
        default:        type = "building_scan"
        }

        // Write-time assertion. A wrongly-keyed event is worse than a missing
        // one: it silently splits a building's history in two and there is no
        // way to tell afterwards which rows are wrong. So a key that isn't a
        // BIN drops the event loudly rather than corrupting the table.
        guard let cleanedBin = Self.normalizedBIN(buildingBin) else {
            let raw = buildingBin?.replacingOccurrences(of: ".0", with: "") ?? ""
            let shape = buildingBin.map { "\($0.count) chars" } ?? "nil"
            // A 10-digit key is a BBL, which can only come from a call site
            // passing the wrong field — a code regression, so trap it in debug.
            // Anything else is bad source data (25 of the 35,382 buildings have
            // a malformed bin), which is not the caller's fault and must not
            // crash a debug build.
            if raw.count == 10, raw.allSatisfy(\.isNumber) {
                assertionFailure("Aesthetic event keyed by BBL \(raw) — pass building.bin, not building.bbl")
            }
            print("""
                [AestheticService] ✗ DROPPED \(subtype ?? "scan") event — key \
                '\(raw)' is not a 7-digit BIN (\(shape)).
                """)
            return
        }

        // For like/unlike: delete the opposing event so they don't stack.
        // Goes through an RPC, not a table DELETE: user_aesthetic_events has only
        // INSERT and SELECT policies, so a direct .delete() matches zero rows and
        // PostgREST reports success anyway — it failed silently for months. The
        // RPC takes user_id from auth.uid() and whitelists the event type, so it
        // cannot be turned into a way to delete scan events.
        if type == "building_like" || type == "building_unlike" {
            let opposingType = type == "building_like" ? "building_unlike" : "building_like"
            do {
                try await SupabaseService.shared.client
                    .rpc("delete_opposing_aesthetic_event", params: [
                        "p_bin": cleanedBin,
                        "p_opposing_type": opposingType
                    ])
                    .execute()
            } catch {
                print("[AestheticService] ✗ Opposing delete failed: \(error)")
            }
        }

        // Idempotency guard: skip if an identical event already exists for this building
        if type == "building_like" || type == "building_save" {
            struct UUIDRow: Decodable { let event_uuid: String }
            let existing: [UUIDRow]? = try? await SupabaseService.shared.client
                .from("user_aesthetic_events")
                .select("event_uuid")
                .eq("user_id", value: userId)
                .eq("building_bbl", value: cleanedBin)
                .eq("event_type", value: type)
                .limit(1)
                .execute()
                .value
            if existing?.isEmpty == false {
                print("[AestheticService] ↩ Skipped duplicate event type=\(type) bin=\(cleanedBin)")
                return
            }
        }

        let event = AestheticEventPayload(
            userId: userId,
            eventType: type,
            eventSubtype: subtype,
            // Column is still named `building_bbl` on MAIN; item 6b renames it
            // to entity_id. The VALUE is a BIN.
            buildingBbl: cleanedBin,
            payload: [:],
            aestheticVector: aestheticVector,
            eventTimestamp: ISO8601DateFormatter().string(from: Date())
        )

        do {
            try await SupabaseService.shared.client
                .from("user_aesthetic_events")
                .insert(event)
                .execute()
            print("[AestheticService] ✓ Inserted event type=\(type) subtype=\(subtype ?? "nil") bin=\(cleanedBin) vector=\(aestheticVector?.keys.sorted().joined(separator: ",") ?? "nil")")
        } catch {
            print("[AestheticService] ✗ Insert failed: \(error)")
            throw error
        }
    }
}

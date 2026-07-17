import Foundation
import Supabase

struct AestheticEventPayload: Encodable, Sendable {
    let userId: String
    let eventType: String
    let eventSubtype: String?
    let buildingBbl: String?
    let payload: [String: String]
    let aestheticVector: [String: Double]?
    let baseWeight: Double
    let finalWeight: Double
    let eventTimestamp: String

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case eventType = "event_type"
        case eventSubtype = "event_subtype"
        case buildingBbl = "building_bbl"
        case payload
        case aestheticVector = "aesthetic_vector"
        case baseWeight = "base_weight"
        case finalWeight = "final_weight"
        case eventTimestamp = "event_timestamp"
    }
}

final class AestheticService {
    static let shared = AestheticService()
    private init() {}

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

    func insertScanEvent(
        userId: String,
        buildingBbl: String?,
        aestheticVector: [String: Double]?,
        subtype: String? = nil
    ) async throws {

        let type: String
        let weight: Double

        // Explicit intentional actions (like, save) outweigh the passive
        // default (scan) — a scan just means "looked at," a like/save means
        // "actually preferred." Keep these values in sync with the
        // retroactive backfill in 20260716_aesthetic_algorithm_rebalance_MAIN_DB.sql.
        switch subtype {
        case "like":
            type = "building_like"
            weight = 2.0
        case "save":
            type = "building_save"
            weight = 2.5
        case "dislike":
            type = "building_unlike"
            weight = -1.5
        case "dwell":
            type = "dwell_time_15s"
            weight = 0.5
        case "share":
            type = "building_share"
            weight = 1.5
        default:
            type = "building_scan"
            weight = 1.0
        }

        let cleanedBbl = buildingBbl.map { String($0.replacingOccurrences(of: ".0", with: "")) } ?? ""

        // For like/unlike: delete the opposing event so they don't stack
        if type == "building_like" || type == "building_unlike" {
            let opposingType = type == "building_like" ? "building_unlike" : "building_like"
            _ = try? await SupabaseService.shared.client
                .from("user_aesthetic_events")
                .delete()
                .eq("user_id", value: userId)
                .eq("building_bbl", value: cleanedBbl)
                .eq("event_type", value: opposingType)
                .execute()
        }

        // Idempotency guard: skip if an identical event already exists for this building
        if type == "building_like" || type == "building_save" {
            struct UUIDRow: Decodable { let event_uuid: String }
            let existing: [UUIDRow]? = try? await SupabaseService.shared.client
                .from("user_aesthetic_events")
                .select("event_uuid")
                .eq("user_id", value: userId)
                .eq("building_bbl", value: cleanedBbl)
                .eq("event_type", value: type)
                .limit(1)
                .execute()
                .value
            if existing?.isEmpty == false {
                print("[AestheticService] ↩ Skipped duplicate event type=\(type) bbl=\(cleanedBbl)")
                return
            }
        }

        let event = AestheticEventPayload(
            userId: userId,
            eventType: type,
            eventSubtype: subtype,
            buildingBbl: cleanedBbl.isEmpty ? nil : cleanedBbl,
            payload: [:],
            aestheticVector: aestheticVector,
            baseWeight: weight,
            finalWeight: weight,
            eventTimestamp: ISO8601DateFormatter().string(from: Date())
        )

        do {
            try await SupabaseService.shared.client
                .from("user_aesthetic_events")
                .insert(event)
                .execute()
            print("[AestheticService] ✓ Inserted event type=\(type) subtype=\(subtype ?? "nil") bbl=\(cleanedBbl) vector=\(aestheticVector?.keys.sorted().joined(separator: ",") ?? "nil")")
        } catch {
            print("[AestheticService] ✗ Insert failed: \(error)")
            throw error
        }
    }
}

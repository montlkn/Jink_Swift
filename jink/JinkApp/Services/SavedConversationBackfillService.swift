import Foundation
import Supabase
import PostgREST

enum SavedConversationBackfillService {
    /// Phase 4.1 — backfill `pull_quote` and `neighborhood` on legacy
    /// saved_conversations rows (saved before the on-save extractor existed).
    /// Run once per cold launch from AppState after login. Cheap when there's
    /// nothing to do (single SELECT). Capped at 50 rows/launch to bound LLM
    /// spend; >50 legacy rows take multiple launches.
    static func run(userId: String) async {
        struct LegacyRow: Decodable {
            let id: UUID
            let bin: String?
            let messages: [[String: String]]
        }
        let rows: [LegacyRow]
        do {
            rows = try await SupabaseService.shared.client
                .from("saved_conversations")
                .select("id, bin, messages")
                .eq("user_id", value: userId)
                .is("pull_quote", value: nil)
                .limit(50)
                .execute().value
        } catch {
            return
        }
        guard !rows.isEmpty else { return }

        for row in rows {
            let lastAssistant = row.messages
                .reversed()
                .first(where: { $0["role"] == "assistant" })?["content"] ?? ""
            guard !lastAssistant.isEmpty else { continue }

            let quote = await PullQuoteService.extract(from: lastAssistant)
                ?? PullQuoteService.heuristic(from: lastAssistant)

            var neighborhood: String? = nil
            if let bin = row.bin, let coord = await fetchCoord(forBin: bin) {
                neighborhood = await GrokContext.reverseGeocodeNeighborhood(
                    lat: coord.lat, lng: coord.lng
                )
            }

            struct Update: Encodable {
                let pull_quote: String?
                let neighborhood: String?
            }
            _ = try? await SupabaseService.shared.client
                .from("saved_conversations")
                .update(Update(pull_quote: quote, neighborhood: neighborhood))
                .eq("id", value: row.id)
                .execute()

            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private static func fetchCoord(forBin bin: String) async -> (lat: Double, lng: Double)? {
        // geocoded_lat/lng can land as Double OR String in the DB — match
        // Building.init's tolerance.
        struct Row: Decodable {
            let geocoded_lat: FlexDouble?
            let geocoded_lng: FlexDouble?
        }
        let rows: [Row]?
        do {
            rows = try await SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select("geocoded_lat, geocoded_lng")
                .eq("bin", value: bin)
                .limit(1)
                .execute().value
        } catch {
            return nil
        }
        guard let r = rows?.first,
              let lat = r.geocoded_lat?.value,
              let lng = r.geocoded_lng?.value else { return nil }
        return (lat, lng)
    }

    private struct FlexDouble: Decodable {
        let value: Double?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let d = try? c.decode(Double.self) { value = d }
            else if let s = try? c.decode(String.self) { value = Double(s) }
            else { value = nil }
        }
    }
}

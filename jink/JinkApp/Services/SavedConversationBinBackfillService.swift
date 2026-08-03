import Foundation
import Supabase
import PostgREST

/// Backfills missing `bin` on legacy saved_conversations rows. Older rows
/// were inserted with bin = NULL when BuildingDetailSheet used the shallow
/// `.building(...)` AskMore context (which had no BIN), so the map's
/// dog-ear overlay never knew about them. This service walks each NULL-bin
/// row, looks up the matching BIN via address against the buildings DB,
/// and patches the row in main. Idempotent: rows that already have a BIN
/// are skipped by the SELECT filter; rows that can't be resolved are left
/// alone for the next launch.
///
/// Runs once per cold launch from AppState after login. Capped at 50 rows
/// per launch to bound query volume.
enum SavedConversationBinBackfillService {
    static func run(userId: String) async {
        struct OrphanRow: Decodable {
            let id: UUID
            let context_subtitle: String?
        }
        let rows: [OrphanRow]
        do {
            rows = try await SupabaseService.shared.client
                .from("saved_conversations")
                .select("id, context_subtitle")
                .eq("user_id", value: userId)
                .eq("context_type", value: "building")
                .is("bin", value: nil)
                .limit(50)
                .execute().value
        } catch {
            return
        }
        guard !rows.isEmpty else { return }

        for row in rows {
            guard let address = row.context_subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !address.isEmpty else { continue }

            guard let bin = await resolveBin(forAddress: address) else { continue }

            struct Update: Encodable { let bin: String }
            _ = try? await SupabaseService.shared.client
                .from("saved_conversations")
                .update(Update(bin: bin))
                .eq("id", value: row.id)
                .execute()

            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    private static func resolveBin(forAddress address: String) async -> String? {
        struct Row: Decodable { let bin: FlexBin? }
        // ILIKE without wildcards is an exact match — the buildings DB stores
        // addresses in mixed case ("550 Madison Avenue") while
        // saved_conversations.context_subtitle is uppercased. Wrap with %
        // wildcards so we get the intended case-insensitive substring match.
        let pattern = "%\(address.trimmingCharacters(in: .whitespacesAndNewlines))%"
        let rows: [Row]?
        do {
            // Address-only match on purpose. A general text search would also
            // hit architect/style/name, which for a BIN backfill means quietly
            // writing the wrong building onto a saved conversation.
            rows = try await SupabaseService.shared.buildingsClient
                .rpc("buildings_by_facet", params: [
                    "p_facet": AnyJSON.string("address"),
                    "p_value": AnyJSON.string(address.trimmingCharacters(in: .whitespacesAndNewlines)),
                    "p_exact": AnyJSON.bool(false),
                    "p_limit": AnyJSON.integer(1),
                ])
                .execute().value
        } catch {
            return nil
        }
        return rows?.first?.bin?.cleanString
    }

    private struct FlexBin: Decodable {
        let cleanString: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let i = try? c.decode(Int.self) { cleanString = String(i) }
            else if let d = try? c.decode(Double.self) { cleanString = String(Int(d)) }
            else if let s = try? c.decode(String.self) {
                cleanString = s.replacingOccurrences(of: ".0", with: "")
            } else { cleanString = nil }
        }
    }
}

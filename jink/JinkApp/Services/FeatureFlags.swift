import Foundation
import Supabase

/// Gates for the phased relaunch. v1 ships to everyone; v1.1 surfaces (Spots
/// tags and visibility, Tonight, "Walk these") turn on only for accounts in
/// `beta_testers` on MAIN, so the test group can seed spots before anyone else
/// sees the layer. The table and its RLS live in
/// supabase/migrations/20261006_beta_testers.sql.
@Observable
@MainActor
final class FeatureFlags {
    static let shared = FeatureFlags()
    private init() {}

    /// True once the signed-in account is confirmed as a tester. Defaults to
    /// false, so a failed lookup hides v1.1 rather than leaking it.
    private(set) var isTester = false

    /// v1.1 surfaces. One switch for now; split only when a feature needs to
    /// ship on its own.
    var spotsV11: Bool { isTester }
    var tonight: Bool { isTester }
    var walkThese: Bool { isTester }

    private struct Row: Decodable { let user_id: String }

    func refresh(userId: String?) async {
        guard let userId else { isTester = false; return }
        do {
            let rows: [Row] = try await SupabaseService.shared.client
                .from("beta_testers")
                .select("user_id")
                .eq("user_id", value: userId)
                .limit(1)
                .execute()
                .value
            isTester = !rows.isEmpty
        } catch {
            isTester = false
        }
    }
}

import Foundation
import Supabase
import CoreLocation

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
    /// On for everyone since the Oct 2026 TestFlight relaunch: the whole
    /// TestFlight group is the test group. `isTester` is still read, so a
    /// feature can be gated again later by pointing it back at it.
    var spotsV11: Bool { true }
    var tonight: Bool { true }
    var walkThese: Bool { true }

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

/// Spots v1.1: public spots from other people stay hidden (blurred pin, no
/// detail) until you are within `radius` of them. Testers only. MapView
/// recomputes `lockedIds` when location or the loaded posts change; the pin
/// and the tap handler read it.
@Observable
@MainActor
final class SpotReveal {
    static let shared = SpotReveal()
    private init() {}

    static let radius: CLLocationDistance = 200

    private(set) var lockedIds: Set<String> = []

    func recompute(posts: [CommunityPost], userId: String?, location: CLLocation?) {
        guard FeatureFlags.shared.spotsV11 else { lockedIds = []; return }
        var locked: Set<String> = []
        for post in posts {
            // Only v1.1 spots (tagged), only other people's, only public.
            guard post.tag != nil,
                  (post.visibility ?? "public") == "public",
                  post.userId.lowercased() != userId?.lowercased(),
                  let lat = post.latitude, let lng = post.longitude else { continue }
            guard let location else { locked.insert(post.id); continue }
            if location.distance(from: CLLocation(latitude: lat, longitude: lng)) > Self.radius {
                locked.insert(post.id)
            }
        }
        lockedIds = locked
    }
}

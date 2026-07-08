import Foundation

// MARK: - Trust tier
//
// Decides whether a user's lore contribution auto-publishes or is staged for
// review. Trust is derived entirely from existing `profiles` signals (XP, level,
// account age) — there is no separate role/reputation system in v1.
//
// SECURITY NOTE: this decision runs client-side, so a determined user could
// forge a `published` status. That is accepted for v1 because every
// contribution still clears the corroboration gate in LoreContributionService
// (≥1 live source + self-score ≥ 6). v2 moves the publish transition
// server-side (RLS RPC / verifier) to make it authoritative.

enum TrustTier {
    /// Tunable thresholds. A user auto-publishes if they have meaningful XP AND
    /// a non-throwaway account age, OR they've reached a high enough level.
    static let minXP = 500
    static let minLevel = 5
    static let minAccountAgeDays: TimeInterval = 7

    static func autoPublishes(profile: Profile?) -> Bool {
        guard let profile else { return false }
        let xpOK = profile.totalXp >= minXP
        let levelOK = profile.level >= minLevel
        let ageOK = profile.createdAt.map {
            Date().timeIntervalSince($0) > minAccountAgeDays * 86_400
        } ?? false
        return (xpOK && ageOK) || levelOK
    }

    /// The moderation_status string the client writes on insert.
    static func moderationStatus(for profile: Profile?) -> String {
        autoPublishes(profile: profile) ? "published" : "pending"
    }
}

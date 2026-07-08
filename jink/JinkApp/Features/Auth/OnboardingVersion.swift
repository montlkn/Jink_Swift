import Foundation

/// Monotonic onboarding version. Bump `current` whenever the app changes enough
/// that already-onboarded users should be re-introduced to it.
///
/// History:
///   1 — walks-era onboarding (Scan / Walk / Passport, XP, achievements)
///   2 — reframe: map-first, Kit orb, jinks, no XP/achievements
///   3 — full-screen slide carousel (7 slides), dossier coach, walk coach
///
/// Gating lives in `RootView.checkOnboarding`. The stored value is an integer in
/// `UserDefaults` under `seenKey`. Three outcomes:
///   - stored >= current        → user is current, show nothing
///   - stored == 0 (truly new)  → full onboarding carousel + quiz
///   - 0 < stored < current     → one-time Kit manifesto card ("the app changed")
enum OnboardingVersion {
    /// The version this build expects users to have seen.
    static let current = 3

    private static let seenKey = "onboarding_version_seen"
    /// Legacy bool from the walks-era build. Its presence (== true) means the user
    /// completed onboarding version 1 before the version key existed.
    private static let legacySeenKey = "onboarding_seen"

    /// What onboarding version this device has already seen, applying the legacy
    /// migration: an old `onboarding_seen == true` with no version key counts as 1.
    static var seen: Int {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: seenKey) != nil {
            return defaults.integer(forKey: seenKey)
        }
        if defaults.bool(forKey: legacySeenKey) {
            return 1
        }
        return 0
    }

    /// Record that the user has seen the current onboarding/manifesto.
    static func markSeen() {
        UserDefaults.standard.set(current, forKey: seenKey)
    }

    /// What to present on launch given the seen version.
    enum Presentation {
        case none
        case fullOnboarding   // brand-new user
        case manifesto        // returning user, app changed under them
    }

    static var presentation: Presentation {
        let s = seen
        if s >= current { return .none }
        if s == 0 { return .fullOnboarding }
        return .manifesto
    }
}

import Foundation
import PostHog
import Sentry

/// Answers one question, at launch, for every third-party client: is it
/// actually running?
///
/// This exists because the codebase has now shipped three integrations that
/// were configured on paper and dead in the binary:
///   * PostHog — SDK never added via SPM, `capture` was a print. 16 events,
///     all no-ops, and the loss was only found months later.
///   * PostHog again — the shipped key was a `phx_` personal key, which the
///     ingestion API rejects. Configured, keyed, and still recording nothing.
///   * Sentry — init commented out and sentry-cocoa never added, while
///     SENTRY_DSN sat in Secrets.xcconfig, was mapped in jink-Info.plist, and
///     was documented in CLAUDE.md.
///
/// Every one of those looked healthy from the outside, because the check
/// everyone ran was "is the secret there?". A secret's presence says nothing
/// about whether a client was linked, started, or accepted.
///
/// So each integration reports three independent facts — key present, SDK
/// linked, client started — and disagreement between them is the bug. A key
/// with no SDK is the PostHog case; an SDK with no start is the Sentry case.
///
/// The report goes out through `AnalyticsMirror`, which writes to Postgres
/// first and unconditionally. That is deliberate: the mirror is the one path
/// proven to work independently of the clients being checked, so the health of
/// Sentry and PostHog is legible in SQL without holding the device:
///
///     select props->>'integration', props->>'state', count(*)
///     from app_events where event = 'integration_health'
///     group by 1, 2;
enum IntegrationHealth {

    struct Status {
        let name: String
        /// The value reached the binary via Info.plist `$(VAR)` substitution.
        let keyPresent: Bool
        /// The SDK is linked into this build at all.
        let sdkLinked: Bool
        /// The client actually started and will transmit.
        let started: Bool
        let error: String?

        /// One slug, so a SQL group-by tells the whole story.
        var state: String {
            if started { return "live" }
            if !sdkLinked { return "sdk_missing" }
            if !keyPresent { return "key_missing" }
            return "not_started"
        }
    }

    private static func hasInfoKey(_ key: String) -> Bool {
        guard let v = Bundle.main.infoDictionary?[key] as? String else { return false }
        // An unsubstituted `$(VAR)` means the xcconfig never supplied it —
        // Info.plist keeps the literal placeholder rather than failing, so a
        // non-empty string is not by itself evidence of a real value.
        return !v.isEmpty && !v.hasPrefix("$(")
    }

    static func current() -> [Status] {
        [
            Status(
                name: "sentry",
                // A DSN written as `https://...` in an xcconfig is cut at
                // `//` (a comment there) and arrives as "https:". The SDK then
                // starts with no host and drops every event, while
                // `isEnabled` still reads true. Require a real host.
                keyPresent: hasInfoKey("SENTRY_DSN")
                    && URL(string: Bundle.main.infoDictionary?["SENTRY_DSN"] as? String ?? "")?.host != nil,
                // The Objective-C class is only present when sentry-cocoa is
                // linked, so this catches the exact regression that shipped:
                // the init compiled away behind a comment with no package.
                // `import Sentry` above compiles only when sentry-cocoa is
                // linked, so reaching this line means it is. The old runtime
                // probe, NSClassFromString("SentrySDK"), returns nil on
                // current sentry-cocoa (no longer that Objective-C class) and
                // reported every build as unlinked while Sentry was live.
                sdkLinked: true,
                started: SentrySDK.isEnabled,
                error: nil
            ),
            Status(
                name: "posthog",
                keyPresent: hasInfoKey("POSTHOG_API_KEY"),
                sdkLinked: NSClassFromString("PostHogSDK") != nil,
                started: PostHogService.shared.isConfigured,
                error: PostHogService.shared.configurationError
            ),
            Status(
                name: "supabase",
                keyPresent: hasInfoKey("SUPABASE_URL") && hasInfoKey("SUPABASE_ANON_KEY"),
                sdkLinked: true,   // statically linked; a missing package fails the build
                started: SupabaseService.shared.configurationError == nil,
                error: SupabaseService.shared.configurationError
            ),
        ]
    }

    /// Call once at launch, after every `configure()`.
    static func report() {
        for s in current() {
            // Loud in the console, like the services themselves. A silent
            // degradation is the whole failure mode being guarded against.
            if s.state == "live" {
                print("[IntegrationHealth] \(s.name): live")
            } else {
                print("""
                    [IntegrationHealth] \(s.name.uppercased()) IS NOT LIVE — \(s.state)
                      key present: \(s.keyPresent)   sdk linked: \(s.sdkLinked)   started: \(s.started)
                      \(s.error ?? "")
                    """)
            }

            var props: [String: Any] = [
                "integration": s.name,
                "state": s.state,
                "key_present": s.keyPresent,
                "sdk_linked": s.sdkLinked,
                "started": s.started,
            ]
            if let e = s.error { props["error"] = e }
            // Straight to the mirror, not through PostHogService.capture: this
            // event reports on PostHog among others, so routing it through the
            // thing it is auditing would make a dead client unable to say so.
            AnalyticsMirror.shared.record("integration_health", properties: props, userId: nil)
        }
    }
}

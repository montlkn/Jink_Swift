import Foundation
import Supabase

final class SupabaseService {
    static let shared = SupabaseService()

    private(set) var client: SupabaseClient!
    private(set) var buildingsClient: SupabaseClient!
    private(set) var configurationError: String?

    fileprivate static let anonymousMinter = AnonymousSessionMinter()

    private init() {}

    func configure() {
        let info = Bundle.main.infoDictionary ?? [:]
        func resolved(_ key: String) -> String? {
            guard let v = info[key] as? String, !v.isEmpty, !v.hasPrefix("$(") else { return nil }
            return v
        }

        guard
            let supabaseURLString = resolved("SUPABASE_URL"),
            let supabaseKey = resolved("SUPABASE_ANON_KEY"),
            let supabaseURL = URL(string: supabaseURLString),
            let buildingsURLString = resolved("BUILDINGS_SUPABASE_URL"),
            let buildingsURL = URL(string: buildingsURLString),
            let buildingsKey = resolved("BUILDINGS_SUPABASE_ANON_KEY")
        else {
            configurationError = "App configuration is missing. Please reinstall the app."
            print("[SupabaseService] Missing Supabase config in Info.plist.")
            return
        }

        client = SupabaseClient(
            supabaseURL: supabaseURL,
            supabaseKey: supabaseKey,
            options: SupabaseClientOptions(
                auth: SupabaseClientOptions.AuthOptions(
                    redirectToURL: URL(string: "jink://auth/callback"),
                    emitLocalSessionAsInitialSession: true
                )
            )
        )
        // Anon key only. A service_role key bypasses RLS entirely, so shipping one
        // in the app would make every policy on the buildings project decorative.
        // Its one direct write (footprint_tile_misses) has an anon INSERT
        // policy. Scans go through the `record-scan` edge function instead.
        buildingsClient = SupabaseClient(
            supabaseURL: buildingsURL,
            supabaseKey: buildingsKey,
            options: SupabaseClientOptions(
                auth: SupabaseClientOptions.AuthOptions(
                    emitLocalSessionAsInitialSession: true
                )
            )
        )
        print("[SupabaseService] Configured")
    }
}

// MARK: - Guest sessions

/// Serialises anonymous sign-in. A cold guest launch can fire several Kit calls
/// at once (narrative, wheel, greeting); without this each would mint its own
/// throwaway user.
private actor AnonymousSessionMinter {
    private var inFlight: Task<String?, Never>?

    func token(_ make: @escaping @Sendable () async -> String?) async -> String? {
        if let inFlight { return await inFlight.value }
        let task = Task { await make() }
        inFlight = task
        let value = await task.value
        inFlight = nil
        return value
    }
}

extension SupabaseService {
    /// An access token the Worker proxy will accept, minting a throwaway
    /// anonymous session when nobody has signed in.
    ///
    /// The proxy verifies a real user token and rejects the anon key, so before
    /// this existed every Kit call returned nil for a guest — Kit, the thing the
    /// app is, was entirely dark on what is now the entry path. A Supabase
    /// anonymous sign-in produces a genuine `authenticated` JWT, so the proxy
    /// and every RLS policy written for `authenticated` work unchanged: no
    /// Worker release, and no anon write policy on shared content.
    ///
    /// The anonymous user is deliberately kept out of `AppState.currentUser`.
    /// Around forty call sites read `currentUser?.id` as "there is an account,
    /// write this" — community contributions, walks, likes, quiz results.
    /// Letting a throwaway uid through there would attribute real content to a
    /// user who can never sign back in. Guest work stays on-device in
    /// `GuestActivityStore` exactly as before; this token buys Kit and the
    /// BIN-keyed narrative cache, nothing else.
    func proxyAccessToken() async -> String? {
        if let existing = try? await client.auth.session.accessToken { return existing }
        return await Self.anonymousMinter.token { [client] in
            do {
                return try await client!.auth.signInAnonymously().accessToken
            } catch {
                print("[SupabaseService] anonymous sign-in failed: \(error)")
                return nil
            }
        }
    }

    /// Drop a throwaway guest session immediately before a real sign-in or
    /// signup. Supabase would otherwise have to reconcile two identities, and
    /// the upgrade path differs per provider (`updateUser` for email,
    /// `linkIdentity` for Google) — a fork in the one flow that must not break.
    /// Signing out first leaves the real auth flows exactly as they were, and
    /// costs nothing: guest work lives on-device in `GuestActivityStore`, and
    /// what the anonymous session wrote to the cache is keyed by BIN, not user.
    func discardAnonymousSession() async {
        guard let user = try? await client.auth.session.user, user.isAnonymous else { return }
        try? await client.auth.signOut()
    }
}

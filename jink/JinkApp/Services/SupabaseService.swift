import Foundation
import Supabase

final class SupabaseService {
    static let shared = SupabaseService()

    private(set) var client: SupabaseClient!
    private(set) var buildingsClient: SupabaseClient!
    private(set) var configurationError: String?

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
        // Both writes this client performs (scans, footprint_tile_misses) have
        // anon INSERT policies, so anon is sufficient.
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

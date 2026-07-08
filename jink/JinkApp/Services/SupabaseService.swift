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
            let buildingsURL = URL(string: buildingsURLString)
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
        let buildingsKey = resolved("BUILDINGS_SUPABASE_SERVICE_KEY") ?? resolved("BUILDINGS_SUPABASE_ANON_KEY")!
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

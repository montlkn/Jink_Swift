import Foundation
import Supabase

/// Every read of the BUILDINGS `scans` table goes through here.
///
/// Direct `.from("scans").select(...)` is gone on purpose. The table was
/// readable by anyone holding the anon key (which ships in the app binary):
/// the policy named "Anon can read scans by user_id" was `qual = true` and did
/// not filter by user, so an unfiltered GET returned every user's rows,
/// including the whole `user_photo_url` index. RLS cannot fix that here —
/// `buildingsClient` is anon-only and MAIN's JWT is not a valid identity on
/// the BUILDINGS project, so `auth.uid()` is always NULL.
///
/// The replacement is five SECURITY DEFINER RPCs that require a user_id
/// argument (see 20260803_scans_enumeration_fix_BUILDINGS_DB.sql). A caller
/// must already know a specific UUID and gets only that user's rows; the
/// user_id list itself is no longer enumerable, so there is nothing to iterate.
///
/// When the Railway proxy lands (server-verified MAIN JWT + service key), only
/// the bodies of these methods change. No call site moves again.
final class ScanQueryService {
    static let shared = ScanQueryService()
    private init() {}

    private var client: SupabaseClient { SupabaseService.shared.buildingsClient }

    /// `scans.created_at` is `timestamp without time zone`, so send naive
    /// timestamps. ISO8601 with a `Z` compares fine in Postgres but drifts by
    /// the UTC offset; this keeps the boundary honest.
    private static let pgTimestamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    struct HistoryRow: Decodable, Sendable {
        let confirmedBin: String?
        let userPhotoUrl: String?
        let userContributedAddress: String?
        /// Same `timestamp without time zone` column the old direct select
        /// decoded as `Date?`, so the configured decoder handles it unchanged.
        let createdAt: Date?

        enum CodingKeys: String, CodingKey {
            case confirmedBin = "confirmed_bin"
            case userPhotoUrl = "user_photo_url"
            case userContributedAddress = "user_contributed_address"
            case createdAt = "created_at"
        }
    }

    /// `scans.user_id` is text, compared exactly, and was written in two
    /// spellings: the app sent `UUID.uuidString` (UPPERCASE) before
    /// record-scan, which writes the auth id (lowercase). Every per-user read
    /// asks for both until BUILDINGS normalizes the column.
    private static func idSpellings(_ userId: String) -> (lower: String, upper: String) {
        (userId.lowercased(), userId.uppercased())
    }

    /// Distinct confirmed BINs for a user, already `.0`-stripped by the RPC.
    /// Optionally windowed by `created_at`.
    func scannedBins(userId: String, from: Date? = nil, to: Date? = nil) async -> Set<String> {
        let ids = Self.idSpellings(userId)
        async let lower = scannedBins(exactUserId: ids.lower, from: from, to: to)
        async let upper = scannedBins(exactUserId: ids.upper, from: from, to: to)
        return await lower.union(upper)
    }

    private func scannedBins(exactUserId userId: String, from: Date?, to: Date?) async -> Set<String> {
        struct Row: Decodable { let confirmed_bin: String? }
        var params: [String: AnyJSON] = ["p_user_id": .string(userId)]
        params["p_from"] = from.map { .string(Self.pgTimestamp.string(from: $0)) } ?? .null
        params["p_to"] = to.map { .string(Self.pgTimestamp.string(from: $0)) } ?? .null
        let rows: [Row]? = try? await client
            .rpc("scan_bins_for_user", params: params)
            .execute()
            .value
        return Set((rows ?? []).compactMap(\.confirmed_bin).filter { !$0.isEmpty })
    }

    /// Full scan history, newest first. BIN is `.0`-stripped by the RPC.
    func history(userId: String, limit: Int = 500) async throws -> [HistoryRow] {
        let ids = Self.idSpellings(userId)
        async let lower = history(exactUserId: ids.lower, limit: limit)
        async let upper = history(exactUserId: ids.upper, limit: limit)
        let merged = try await lower + upper
        return Array(merged
            .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
            .prefix(limit))
    }

    private func history(exactUserId userId: String, limit: Int) async throws -> [HistoryRow] {
        let params: [String: AnyJSON] = [
            "p_user_id": .string(userId),
            "p_limit": .integer(limit),
        ]
        return try await client
            .rpc("scan_history_for_user", params: params)
            .execute()
            .value
    }

    /// Newest photo URL per BIN, for a bounded set of BINs (RPC caps at 200).
    /// Keys are `.0`-stripped BINs. Cross-user by design — a building's photo
    /// should show the best available shot of the BUILDING, not gate on
    /// whether the current viewer personally scanned it.
    func photos(bins: [String]) async -> [String: String] {
        let cleaned = Array(Set(bins.map { $0.replacingOccurrences(of: ".0", with: "") }
            .filter { !$0.isEmpty })).prefix(200)
        guard !cleaned.isEmpty else { return [:] }
        struct Row: Decodable { let confirmed_bin: String?; let user_photo_url: String? }
        let params: [String: AnyJSON] = [
            "p_bins": .array(cleaned.map { AnyJSON.string($0) }),
        ]
        let rows: [Row]? = try? await client
            .rpc("scan_photos_for_bins_public", params: params)
            .execute()
            .value
        var out: [String: String] = [:]
        for row in rows ?? [] {
            guard let bin = row.confirmed_bin, let url = row.user_photo_url, !url.isEmpty else { continue }
            if out[bin] == nil { out[bin] = url }
        }
        return out
    }

    /// Newest photo URL for a single BIN across all users, or nil.
    func photo(bin: String) async -> String? {
        await photos(bins: [bin])[bin.replacingOccurrences(of: ".0", with: "")]
    }

    /// Recent photo URLs for one BIN across all users, newest first. Callers
    /// that probe for a live R2 object need more than one candidate: many
    /// pre-AR rows point at objects that no longer exist, and an older
    /// surviving photo beats none.
    func photoCandidates(bin: String, limit: Int = 5) async -> [String] {
        struct Row: Decodable { let user_photo_url: String? }
        let params: [String: AnyJSON] = [
            "p_bin": .string(bin),
            "p_limit": .integer(limit),
        ]
        let rows: [Row]? = try? await client
            .rpc("scan_photos_for_bin_public", params: params)
            .execute()
            .value
        return (rows ?? []).compactMap(\.user_photo_url).filter { !$0.isEmpty }
    }

    /// How many times this user has scanned this BIN, optionally since a date.
    func scanCount(userId: String, bin: String, since: Date? = nil) async -> Int {
        let ids = Self.idSpellings(userId)
        async let lower = scanCount(exactUserId: ids.lower, bin: bin, since: since)
        async let upper = scanCount(exactUserId: ids.upper, bin: bin, since: since)
        return await lower + upper
    }

    private func scanCount(exactUserId userId: String, bin: String, since: Date?) async -> Int {
        var params: [String: AnyJSON] = [
            "p_user_id": .string(userId),
            "p_bin": .string(bin),
        ]
        params["p_since"] = since.map { .string(Self.pgTimestamp.string(from: $0)) } ?? .null
        let count: Int? = try? await client
            .rpc("scan_count_for_bin", params: params)
            .execute()
            .value
        return count ?? 0
    }
}

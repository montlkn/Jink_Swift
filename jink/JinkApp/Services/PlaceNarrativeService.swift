import Foundation
import Supabase

// MARK: - PlaceNarrativeService
//
// Web-grounded Kit narrative for a Place (park / cemetery), mirroring
// `BuildingNarrativeService`: in-memory + `grok_narratives` DB cache, with a
// fresh Grok web-search generation on miss. The narrative is a stable,
// cacheable function of the place alone.
//
// Cache key is `place:<id>` so place rows never collide with building BINs in
// the shared `grok_narratives` table (MAIN project). The app already reads and
// writes that table via `SupabaseService.shared.client`.
enum PlaceNarrativeService {

    /// Distinguishes a real API/network failure (`.failed` → offer RETRY) from
    /// a place Grok genuinely had nothing usable to say about (`.empty`).
    enum Outcome: Equatable {
        case narrative(String)
        case empty
        case failed
    }

    /// Serialises the in-memory cache and de-dupes concurrent fetches for the
    /// same place (a prefetch racing an interactive tap).
    private actor Cache {
        var values: [String: String] = [:]
        var inFlight: [String: Task<Outcome, Never>] = [:]
        func get(_ k: String) -> String? { values[k] }
        func set(_ k: String, _ v: String) { values[k] = v }
        func existingOrStart(_ k: String, _ make: () -> Task<Outcome, Never>) -> Task<Outcome, Never> {
            if let t = inFlight[k] { return t }
            let t = make()
            inFlight[k] = t
            return t
        }
        func finish(_ k: String) { inFlight[k] = nil }
    }
    private static let cache = Cache()

    private static func cacheKey(for place: Place) -> String { "place:\(place.id)" }

    /// Returns Kit's narrative for a place — cached if available, else generated
    /// fresh and cached. The raw string may carry a spliced `SOURCES:` block;
    /// callers split it with `NarrativeParser.split`.
    static func fetchOutcome(for place: Place) async -> Outcome {
        let key = cacheKey(for: place)
        if let inMem = await cache.get(key) { return .narrative(inMem) }

        let task = await cache.existingOrStart(key) {
            Task {
                let outcome = await Self.generate(for: place, key: key)
                await cache.finish(key)
                return outcome
            }
        }
        return await task.value
    }

    private static func generate(for place: Place, key: String) async -> Outcome {
        struct NarrativeRow: Decodable { let narrative: String }
        let cachedRows: [NarrativeRow]? = try? await SupabaseService.shared.client
            .from("grok_narratives")
            .select("narrative")
            .eq("bin", value: key)
            .limit(1)
            .execute()
            .value
        if let cached = cachedRows?.first?.narrative, isUsable(cached) {
            await cache.set(key, cached)
            return .narrative(cached)
        }

        guard let raw = await KitAIService.generatePlaceNarrative(for: place) else {
            return .failed
        }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isUsable(cleaned) else { return .empty }

        await cache.set(key, cleaned)
        persist(key: key, narrative: cleaned)
        return .narrative(cleaned)
    }

    /// A usable narrative is more than a refusal/one-liner stub. Same spirit as
    /// BuildingNarrativeService's gate, sized for the shorter place prose.
    private static func isUsable(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespacesAndNewlines).count >= 80
    }

    /// Best-effort DB cache write. Fire-and-forget: if the schema rejects a
    /// bin/narrative-only upsert we simply regenerate next cold session.
    private static func persist(key: String, narrative: String) {
        struct Upsert: Encodable { let bin: String; let narrative: String }
        Task.detached {
            do {
                _ = try await SupabaseService.shared.client
                    .from("grok_narratives")
                    .upsert(Upsert(bin: key, narrative: narrative))
                    .execute()
            } catch {
                print("[PlaceNarrativeService] persist failed (non-fatal): \(error)")
            }
        }
    }
}

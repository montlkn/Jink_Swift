import Foundation
import Supabase

/// Choice-set logging for the map and search surfaces.
///
/// A like is one bit. A choice from a known set of twenty is ~4.3 bits, and it
/// is counterfactual: it records the nineteen things that were on screen and
/// were passed over. `scans` already captures this for the scan path
/// (num_candidates / was_correct); this covers the other two surfaces where the
/// app shows a ranked set and the user picks from it.
///
/// Every event is written twice, on purpose:
///   * PostHog  — for reading dashboards and funnels.
///   * Postgres — for the model. Training data must not live only in a
///     third-party tool with its own retention and export limits.
/// See 20260803_choice_events_BUILDINGS_DB.sql.
final class ChoiceEventService {
    static let shared = ChoiceEventService()
    private init() {}

    enum Surface: String {
        case map
        case search
        /// The similar-buildings list. Unlike map and search, this surface's
        /// ranking IS the model output, so a choice here labels the similarity
        /// ranking directly rather than a presentation layer on top of it.
        case similar
    }

    /// One shown item and its position in the set, 0-based.
    nonisolated struct Candidate: Encodable, Equatable {
        let id: String
        let rank: Int
    }

    /// Search results mix entity kinds with unrelated id spaces, so the logged
    /// key is namespaced by type. Both the impression and the tap must build it
    /// the same way or the tap can't be matched back to a rank — hence one
    /// function rather than two string interpolations that can drift apart.
    static func searchKey(type: String, id: String) -> String {
        "\(type):\(id.replacingOccurrences(of: ".0", with: ""))"
    }

    /// Groups a guest's events before they have a user_id. Regenerated per
    /// process launch, which is the right granularity: it is a session key, not
    /// a stable device identifier, and it is deliberately not persisted.
    private let sessionId = UUID().uuidString

    /// Set by `AppState` on every auth transition. Held here rather than passed
    /// in at each call site: the map's choice logging lives inside the MKMapView
    /// coordinator, which has no access to the environment, and threading an id
    /// through the representable just to attribute analytics would put an
    /// analytics concern into the map's public interface. Nil for guests, which
    /// is a valid row — the choice is real even when the chooser is anonymous.
    var currentUserId: String?

    /// Fraction of *unchosen* impressions that get written. Chosen sets are
    /// always written. The map re-syncs its pin set on every pan, so logging
    /// all of them would be volume without information — but dropping them
    /// entirely would erase the denominator, so a sample is kept and the rate
    /// is stored on the row for reweighting.
    private static let unchosenSampleRate = 0.05

    /// The set currently on screen per surface, not yet resolved into a row.
    /// A choice set becomes a row when the user taps (chosen) or when the set
    /// is replaced by a different one (unchosen, sampled).
    private struct Pending {
        let candidates: [Candidate]
        let query: String?
        let sourceId: String?
        let centerLat: Double?
        let centerLng: Double?
        let shownAt: Date
    }
    private var pending: [Surface: Pending] = [:]
    private let lock = NSLock()

    // MARK: - Recording

    /// A ranked set was shown. Cheap and safe to call often — it only mutates
    /// in-memory state, and a repeat of the identical set is ignored so map
    /// re-syncs during a pan don't churn.
    func recordImpression(
        surface: Surface,
        candidates: [Candidate],
        query: String? = nil,
        sourceId: String? = nil,
        centerLat: Double? = nil,
        centerLng: Double? = nil,
        spanMeters: Double? = nil
    ) {
        guard !candidates.isEmpty else { return }

        lock.lock()
        let previous = pending[surface]
        // Same set still on screen — nothing changed, so there is nothing new
        // to log and the original shownAt is the honest timestamp.
        if previous?.candidates == candidates, previous?.query == query {
            lock.unlock()
            return
        }
        pending[surface] = Pending(
            candidates: candidates,
            query: query,
            sourceId: sourceId,
            centerLat: centerLat,
            centerLng: centerLng,
            shownAt: Date()
        )
        lock.unlock()

        // The set it replaced was shown and never chosen from. That is an
        // impression with no conversion — signal, not a missing value.
        if let previous {
            flushUnchosen(surface: surface, pending: previous)
        }

        // Routed through the typed helpers rather than a raw `capture` so the
        // PostHog and Postgres copies can never describe different sets. This
        // is the ONLY place either surface's impression event is emitted —
        // firing it at the call site as well silently doubled every count.
        switch surface {
        case .map:
            PostHogService.shared.mapPinsRendered(
                bins: candidates.map(\.id),
                centerLat: centerLat,
                centerLng: centerLng,
                spanMeters: spanMeters
            )
        case .search:
            PostHogService.shared.searchPerformed(
                query: query ?? "",
                resultCount: candidates.count,
                resultIds: candidates.map(\.id)
            )
        case .similar:
            PostHogService.shared.similarShown(
                sourceBin: sourceId ?? "",
                resultBins: candidates.map(\.id)
            )
        }
    }

    /// The user chose `chosenId` out of the set currently shown on `surface`.
    /// Writes the full counterfactual row.
    func recordChoice(surface: Surface, chosenId: String) {
        lock.lock()
        let current = pending[surface]
        // The set stays pending: on the map, tapping a pin does not clear the
        // viewport, and the user may tap a second pin from the same set. Each
        // tap is its own choice from the same offered set.
        lock.unlock()

        guard let current else { return }
        let rank = current.candidates.first(where: { $0.id == chosenId })?.rank

        // `rank` is the free ranking label — the whole reason to log the set
        // rather than just the tap.
        switch surface {
        case .map:
            PostHogService.shared.mapPinTapped(
                bin: chosenId,
                rank: rank,
                outOf: current.candidates.count
            )
        case .search:
            PostHogService.shared.searchResultTapped(
                query: current.query ?? "",
                id: chosenId,
                rank: rank,
                outOf: current.candidates.count
            )
        case .similar:
            PostHogService.shared.similarOpened(
                sourceBin: current.sourceId ?? "",
                bin: chosenId,
                rank: rank,
                outOf: current.candidates.count
            )
        }

        write(
            surface: surface,
            pending: current,
            chosenId: chosenId,
            chosenRank: rank,
            sampleRate: 1.0
        )
    }

    /// Flush any still-pending set for a surface the user is leaving, so a
    /// final impression isn't silently dropped when the map or search closes.
    func endSurface(_ surface: Surface) {
        lock.lock()
        let current = pending.removeValue(forKey: surface)
        lock.unlock()
        guard let current else { return }
        flushUnchosen(surface: surface, pending: current)
    }

    // MARK: - Writing

    private func flushUnchosen(surface: Surface, pending: Pending) {
        guard Double.random(in: 0..<1) < Self.unchosenSampleRate else { return }
        write(
            surface: surface,
            pending: pending,
            chosenId: nil,
            chosenRank: nil,
            sampleRate: Self.unchosenSampleRate
        )
    }

    /// `nonisolated` because the insert runs on a detached task: the project
    /// defaults actor isolation to MainActor, which would otherwise make the
    /// synthesized `Encodable` conformance unusable off the main actor (a hard
    /// error under Swift 6).
    private nonisolated struct Row: Encodable {
        let user_id: String?
        let session_id: String
        let surface: String
        let query: String?
        let source_id: String?
        let candidates: [Candidate]
        let candidate_count: Int
        let chosen_id: String?
        let chosen_rank: Int?
        let center_lat: Double?
        let center_lng: Double?
        let occurred_at: String
        let sample_rate: Double
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private func write(
        surface: Surface,
        pending: Pending,
        chosenId: String?,
        chosenRank: Int?,
        sampleRate: Double
    ) {
        // The table caps the array at 200; trim here so an oversized viewport
        // degrades to a truncated row instead of a rejected insert.
        let candidates = Array(pending.candidates.prefix(200))
        let row = Row(
            user_id: currentUserId,
            session_id: sessionId,
            surface: surface.rawValue,
            query: surface == .search ? pending.query : nil,
            source_id: surface == .similar ? pending.sourceId : nil,
            candidates: candidates,
            candidate_count: pending.candidates.count,
            chosen_id: chosenId,
            chosen_rank: chosenRank,
            center_lat: pending.centerLat,
            center_lng: pending.centerLng,
            occurred_at: Self.iso.string(from: pending.shownAt),
            sample_rate: sampleRate
        )

        // Fire-and-forget: analytics must never sit on a UI path. The table is
        // INSERT-only for anon, so a failure here loses one row and nothing else.
        Task.detached(priority: .utility) {
            do {
                try await SupabaseService.shared.buildingsClient
                    .from("choice_events")
                    .insert(row)
                    .execute()
            } catch {
                print("[ChoiceEventService] insert failed: \(error)")
            }
        }
    }
}

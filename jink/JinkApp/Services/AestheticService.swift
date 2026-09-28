import Foundation
import Supabase

/// What a taste event is *about*.
///
/// Entities are things in the world; events are signals about them. The
/// distinction matters because getting it wrong fragments the profile: a
/// community post is an **event** (a signal about the place it is posted at),
/// not an entity — modelling it as one makes two posts about the same bar look
/// like two different things.
///
/// Post-level likes are deliberately absent. A like on someone's post is a
/// reputation signal about the author, not a taste signal about a place, and
/// blending the two corrupts both.
enum AestheticEntity: String, Encodable, Sendable {
    case building
    case place
    case loreEvent = "lore_event"
    case plaque
    case block
    /// An explicit stated preference (a lore category the user picked in
    /// TuneKitSheet), rather than something they encountered.
    case loreTheme = "lore_theme"
}

/// What a *deliberate act* on a saveable thing is worth, per kind.
///
/// Reads are deliberately not modelled here. Opening a card is ambiguous — you
/// opened it because it was the only pin nearby, or because the layer happened
/// to be on — whereas saving and sharing are statements. The one read event
/// that existed (`lore_open`) has been retired for that reason.
///
/// This mapping is the whole contract, in one place, because the alternative is
/// four sheets each inventing an event name. A pair missing from
/// `aesthetic_signal_map` is rejected by a foreign key, and every call site
/// swallows the throw, so an invented name is a *silent* no-op — the exact
/// failure that left `lore_open` at zero rows for three days.
///
/// `venue` and `raEvent` return nil on purpose: they have no entity identity on
/// MAIN, and folding them into `lore_event` would put nightlife listings into
/// the lore-category affinity that decides which history someone is shown.
extension SavedRef.Kind {
    var aestheticEntity: AestheticEntity? {
        switch self {
        case .building: return .building
        case .lore, .wiki: return .loreEvent
        case .plaque: return .plaque
        case .place: return .place
        case .venue, .raEvent, .culturalEvent: return nil
        }
    }

    /// Event name for a save ("want") on this kind.
    var saveEventType: String? {
        guard let e = aestheticEntity else { return nil }
        switch e {
        case .building: return "building_save"
        case .loreEvent: return "lore_save"
        case .plaque: return "plaque_save"
        case .place: return "place_save"
        default: return nil
        }
    }

    /// Event name for a share on this kind.
    var shareEventType: String? {
        guard let e = aestheticEntity else { return nil }
        switch e {
        case .building: return "building_share"
        case .loreEvent: return "lore_share"
        case .plaque: return "plaque_share"
        case .place: return "place_share"
        default: return nil
        }
    }
}

struct AestheticEventPayload: Encodable, Sendable {
    let userId: String
    let eventType: String
    let eventSubtype: String?
    /// Legacy mirror. The column is misnamed — it holds a BIN — and is written
    /// only for building events so that anything still reading it keeps working
    /// until old builds drain. `entityId` is the field that is actually true.
    let buildingBbl: String?
    let entityType: String
    let entityId: String
    let payload: [String: String]
    let aestheticVector: [String: Double]?
    let eventTimestamp: String

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case eventType = "event_type"
        case eventSubtype = "event_subtype"
        case buildingBbl = "building_bbl"
        case entityType = "entity_type"
        case entityId = "entity_id"
        case payload
        case aestheticVector = "aesthetic_vector"
        case eventTimestamp = "event_timestamp"
    }
}

/// The caller's own engagement mix, as returned by `get_user_taste_affinity`.
///
/// This is the fitted answer to "how much is a lore stop worth relative to a
/// landmark". It is deliberately shares and bands rather than the model's
/// weights — the same reason `kit_canon_near` returns bands and an order.
struct TasteAffinity: Decodable, Sendable {
    struct Slice: Decodable, Sendable {
        let key: String
        let share: Double
        let band: String

        enum CodingKeys: String, CodingKey {
            case entityType = "entity_type"
            case category
            case share, band
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decodeIfPresent(String.self, forKey: .entityType)
                ?? c.decodeIfPresent(String.self, forKey: .category)
                ?? ""
            share = try c.decodeIfPresent(Double.self, forKey: .share) ?? 0
            band = try c.decodeIfPresent(String.self, forKey: .band) ?? "low"
        }
    }

    /// False when there is too little behaviour to have learned anything.
    ///
    /// Callers must fall back to their neutral default here, **not** to a
    /// guess. A share derived from four taps is a number, not a measurement,
    /// and treating it as one reintroduces exactly the hand-set coefficient
    /// this whole mechanism exists to remove.
    let isFitted: Bool
    let eventCount: Int
    let entities: [Slice]
    let loreCategories: [Slice]

    enum CodingKeys: String, CodingKey {
        case isFitted = "is_fitted"
        case eventCount = "event_count"
        case entities
        case loreCategories = "lore_categories"
    }

    static let unfitted = TasteAffinity(isFitted: false, eventCount: 0, entities: [], loreCategories: [])

    init(isFitted: Bool, eventCount: Int, entities: [Slice], loreCategories: [Slice]) {
        self.isFitted = isFitted
        self.eventCount = eventCount
        self.entities = entities
        self.loreCategories = loreCategories
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isFitted = try c.decodeIfPresent(Bool.self, forKey: .isFitted) ?? false
        eventCount = try c.decodeIfPresent(Int.self, forKey: .eventCount) ?? 0
        entities = try c.decodeIfPresent([Slice].self, forKey: .entities) ?? []
        loreCategories = try c.decodeIfPresent([Slice].self, forKey: .loreCategories) ?? []
    }

    /// This user's share of engagement in a given entity type, or nil when the
    /// profile isn't fitted yet.
    func share(of entity: AestheticEntity) -> Double? {
        guard isFitted else { return nil }
        return entities.first { $0.key == entity.rawValue }?.share ?? 0
    }
}

final class AestheticService {
    static let shared = AestheticService()
    private init() {}

    // MARK: - Building key

    /// Every aesthetic event is keyed by **BIN**, normalized here and nowhere
    /// else.
    ///
    /// This used to vary by code path: like/dwell/share passed
    /// `building.bbl ?? building.bin` while save passed `bin`, so the same
    /// building was written under two different keys — and the `??` meant even
    /// one path flipped key type depending on whether that building had a BBL.
    /// Two consequences, both silent:
    ///   * the idempotency guard and the like/unlike opposing-delete both match
    ///     on the key, so they simply missed across paths;
    ///   * downstream aggregation groups by the key, so one building counted as
    ///     two entities with split weight.
    ///
    /// BIN is the right choice: `scans.confirmed_bin`, the building cache, and
    /// `choice_events` all key on BIN, and BIN identifies a *building* where BBL
    /// identifies a tax lot — several buildings can share one BBL, which is the
    /// wrong granularity for a taste signal about a building.
    ///
    /// A NYC BIN is 7 digits; a BBL is 10. That difference is what makes the
    /// guard below able to catch a regression.
    static func normalizedBIN(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = raw
            .replacingOccurrences(of: ".0", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard clean.count == 7, clean.allSatisfy(\.isNumber) else { return nil }
        return clean
    }

    /// Drains unprocessed aesthetic events via RPC, then fetches the updated profile.
    /// Returns nil if the RPC fails or no profile exists yet.
    func processProfile(userId: String) async -> AestheticProfile? {
        do {
            _ = try await SupabaseService.shared.client
                .rpc("process_aesthetic_events_for_user", params: ["p_user_id": AnyJSON.string(userId), "p_batch_size": AnyJSON.integer(50)])
                .execute()
            print("[AestheticService] ✓ RPC process_aesthetic_events_for_user succeeded")
        } catch {
            print("[AestheticService] ✗ RPC failed: \(error)")
        }
        let profile = await fetchProfile(userId: userId)
        if let p = profile {
            print("[AestheticService] ✓ Profile fetched — dominant: \(p.dominant?.name ?? "none")")
        } else {
            print("[AestheticService] ✗ Profile fetch returned nil")
        }
        return profile
    }

    /// The un-lifted vector, for similarity ranking. Falls back to nil rather
    /// than to the display profile: a caller that silently substitutes the
    /// lift-corrected one is the bug this column exists to prevent.
    func fetchRetrievalProfile(userId: String) async -> AestheticProfile? {
        struct Row: Decodable {
            let rawAffinityScores: AestheticProfile?
            enum CodingKeys: String, CodingKey { case rawAffinityScores = "raw_affinity_scores" }
        }
        let rows: [Row]? = try? await SupabaseService.shared.client
            .from("user_aesthetic_profiles")
            .select("raw_affinity_scores")
            .eq("user_id", value: userId)
            .limit(1)
            .execute()
            .value
        return rows?.first?.rawAffinityScores
    }

    /// Whether this ACCOUNT has finished the onboarding quiz. Account-level on
    /// purpose: the reveal's own flag is per device, so it cannot answer this
    /// for someone signing in on a new or reinstalled phone. Nil = unknown.
    func fetchQuizComplete(userId: String) async -> Bool? {
        struct Row: Decodable {
            let complete: Bool?
            enum CodingKeys: String, CodingKey { case complete = "onboarding_quiz_complete" }
        }
        struct Answer: Decodable { let id: String }
        // The flag alone under-reports: on MAIN, 6 of the 7 accounts with quiz
        // answers never had it set. Any saved answer counts as taken.
        async let flagRows: [Row]? = try? SupabaseService.shared.client
            .from("user_aesthetic_profiles")
            .select("onboarding_quiz_complete")
            .eq("user_id", value: userId)
            .limit(1)
            .execute()
            .value
        async let answerRows: [Answer]? = try? SupabaseService.shared.client
            .from("quiz_responses")
            .select("id")
            .eq("user_id", value: userId)
            .limit(1)
            .execute()
            .value
        let (flags, answers) = await (flagRows, answerRows)
        if flags?.first?.complete == true || !(answers ?? []).isEmpty { return true }
        // Both reads failed: unknown, so no prompt rather than a wrong one.
        if flags == nil && answers == nil { return nil }
        return false
    }

    func fetchProfile(userId: String) async -> AestheticProfile? {
        struct Row: Decodable {
            let normalizedScores: AestheticProfile?
            enum CodingKeys: String, CodingKey { case normalizedScores = "normalized_scores" }
        }
        let rows: [Row]? = try? await SupabaseService.shared.client
            .from("user_aesthetic_profiles")
            .select("normalized_scores")
            .eq("user_id", value: userId)
            .limit(1)
            .execute()
            .value
        return rows?.first?.normalizedScores
    }

    /// `buildingBin` must be a BIN. Pass `building.bin` — never
    /// `building.bbl ?? building.bin`, which is what caused the split-key bug.
    func insertScanEvent(
        userId: String,
        buildingBin: String?,
        aestheticVector: [String: Double]?,
        subtype: String? = nil
    ) async throws {

        // Subtype -> event_type only. The client no longer authors the weight.
        //
        // It used to send `base_weight` / `final_weight` on every insert, which
        // meant the coefficients of the taste model shipped as constants in the
        // binary and were forgeable — anyone holding the anon key could POST
        // `final_weight = 10000` and pin their own profile to an archetype.
        // The numbers now live in `aesthetic_event_weights` on MAIN, readable
        // only by the SECURITY DEFINER processor, and retuning is one UPDATE
        // plus `rebuild_aesthetic_profiles_preserving_quiz()` instead of an App
        // Store release plus a backfill migration.
        //
        // The event_type strings below are the join key into that table. There
        // is now a FK from user_aesthetic_events onto it, so an unmapped type
        // fails loudly at insert instead of scoring 0 in silence — but adding a
        // subtype here still means adding its row on MAIN in the same change.
        // See docs/aesthetic_weights_rollout.md.
        //
        // `default:` is NOT the scan path, despite the name of this method.
        // Every caller passes a subtype, so it was dead code and
        // `building_scan` — weight 1.0, the unit every other weight is
        // expressed relative to — had zero rows for the life of the table.
        // Real scans are recorded from ScanRecordService.recordConfirmedScan,
        // which is the one place that actually knows a scan was confirmed and
        // which the guest replay path also goes through. This branch now only
        // catches a caller passing an unrecognised subtype, and treating that
        // as a full-weight scan would be the worst possible guess.
        let type: String
        switch subtype {
        case "like":    type = "building_like"
        case "save":    type = "building_save"
        case "dislike": type = "building_unlike"
        case "dwell":   type = "dwell_time_15s"
        case "share":   type = "building_share"
        default:
            print("[AestheticService] ✗ DROPPED event — unrecognised subtype '\(subtype ?? "nil")'")
            return
        }

        // Write-time assertion. A wrongly-keyed event is worse than a missing
        // one: it silently splits a building's history in two and there is no
        // way to tell afterwards which rows are wrong. So a key that isn't a
        // BIN drops the event loudly rather than corrupting the table.
        guard let cleanedBin = Self.normalizedBIN(buildingBin) else {
            let raw = buildingBin?.replacingOccurrences(of: ".0", with: "") ?? ""
            let shape = buildingBin.map { "\($0.count) chars" } ?? "nil"
            // A 10-digit key is a BBL, which can only come from a call site
            // passing the wrong field — a code regression, so trap it in debug.
            // Anything else is bad source data (25 of the 35,382 buildings have
            // a malformed bin), which is not the caller's fault and must not
            // crash a debug build.
            if raw.count == 10, raw.allSatisfy(\.isNumber) {
                assertionFailure("Aesthetic event keyed by BBL \(raw) — pass building.bin, not building.bbl")
            }
            print("""
                [AestheticService] ✗ DROPPED \(subtype ?? "scan") event — key \
                '\(raw)' is not a 7-digit BIN (\(shape)).
                """)
            return
        }

        // For like/unlike: delete the opposing event so they don't stack.
        // Goes through an RPC, not a table DELETE: user_aesthetic_events has only
        // INSERT and SELECT policies, so a direct .delete() matches zero rows and
        // PostgREST reports success anyway — it failed silently for months. The
        // RPC takes user_id from auth.uid() and whitelists the event type, so it
        // cannot be turned into a way to delete scan events.
        if type == "building_like" || type == "building_unlike" {
            let opposingType = type == "building_like" ? "building_unlike" : "building_like"
            do {
                try await SupabaseService.shared.client
                    .rpc("delete_opposing_aesthetic_event", params: [
                        "p_bin": cleanedBin,
                        "p_opposing_type": opposingType
                    ])
                    .execute()
            } catch {
                print("[AestheticService] ✗ Opposing delete failed: \(error)")
            }
        }

        // Idempotency guard: skip if an identical event already exists for this building
        if type == "building_like" || type == "building_save" {
            if await hasEvent(userId: userId, entity: .building, entityId: cleanedBin, eventType: type) {
                print("[AestheticService] ↩ Skipped duplicate event type=\(type) bin=\(cleanedBin)")
                return
            }
        }

        try await record(
            userId: userId,
            entity: .building,
            entityId: cleanedBin,
            eventType: type,
            subtype: subtype,
            aestheticVector: aestheticVector
        )
    }

    // MARK: - Generic entity events

    /// Records a taste event about any entity.
    ///
    /// **Requires `20260810_aesthetic_entity_generalization_MAIN_DB.sql` to
    /// have been run.** Without it `entity_type` / `entity_id` do not exist and
    /// every insert fails with "column does not exist" — server expands first,
    /// always. The same ordering mistake had to be reverted once on the weights
    /// rollout.
    ///
    /// What an event is *worth* is not decided here. The server resolves
    /// `(entity_type, event_type)` against `aesthetic_signal_map`, which also
    /// decides which subspace it moves: a lore read cannot nudge an
    /// architectural archetype even if a vector is attached to it. An unmapped
    /// pair scores zero, silently, so a new `eventType` here means a new row on
    /// MAIN in the same change.
    func record(
        userId: String,
        entity: AestheticEntity,
        entityId: String,
        eventType: String,
        subtype: String? = nil,
        payload: [String: String] = [:],
        aestheticVector: [String: Double]? = nil
    ) async throws {
        let event = AestheticEventPayload(
            userId: userId,
            eventType: eventType,
            eventSubtype: subtype,
            // Mirrored only for buildings; a lore event has no BBL. The
            // server-side trigger fills whichever half is missing, so this
            // stays correct even against a row inserted by an older build.
            buildingBbl: entity == .building ? entityId : nil,
            entityType: entity.rawValue,
            entityId: entityId,
            payload: payload,
            aestheticVector: aestheticVector,
            eventTimestamp: ISO8601DateFormatter().string(from: Date())
        )

        do {
            try await SupabaseService.shared.client
                .from("user_aesthetic_events")
                .insert(event)
                .execute()
            print("[AestheticService] ✓ Inserted \(entity.rawValue) event type=\(eventType) id=\(entityId) vector=\(aestheticVector?.keys.sorted().joined(separator: ",") ?? "nil")")
        } catch {
            print("[AestheticService] ✗ Insert failed: \(error)")
            throw error
        }
    }

    /// Record a deliberate act — a save or a share — on any saveable thing.
    ///
    /// `category` is not decoration. `user_lore_category_affinity` is built by
    /// grouping on `payload->>'category'` and skips any row where it is empty,
    /// so a lore save that arrives without one lands on the events table,
    /// counts toward the entity mix, and contributes **nothing** to the lore
    /// taste it was collected for. Kinds with no lore category (buildings,
    /// places) pass nil and are excluded by that same filter, which is correct.
    ///
    /// Silent on failure and on unmapped kinds: no save should ever fail
    /// because the taste ledger was unreachable.
    func recordAction(
        userId: String,
        kind: SavedRef.Kind,
        entityId: String,
        eventType: String?,
        category: String? = nil
    ) async {
        guard let entity = kind.aestheticEntity, let eventType, !entityId.isEmpty else { return }
        var payload: [String: String] = [:]
        if let category, !category.isEmpty { payload["category"] = category }
        try? await record(
            userId: userId,
            entity: entity,
            entityId: entityId,
            eventType: eventType,
            payload: payload
        )
    }

    /// True when this exact (entity, event type) pair is already on record.
    private func hasEvent(userId: String, entity: AestheticEntity, entityId: String, eventType: String) async -> Bool {
        struct UUIDRow: Decodable { let event_uuid: String }
        let existing: [UUIDRow]? = try? await SupabaseService.shared.client
            .from("user_aesthetic_events")
            .select("event_uuid")
            .eq("user_id", value: userId)
            .eq("entity_type", value: entity.rawValue)
            .eq("entity_id", value: entityId)
            .eq("event_type", value: eventType)
            .limit(1)
            .execute()
            .value
        return existing?.isEmpty == false
    }

    // MARK: - Fitted engagement mix

    /// How this user actually splits their attention across buildings, lore and
    /// places.
    ///
    /// This exists so that the cross-type question — how much a lore stop is
    /// worth next to a landmark — is answered from behaviour instead of from a
    /// number someone picked. A lore event has no architectural merit and no
    /// block to be anomalous against, so there is no merit-based way to rank
    /// the two against each other; the only honest source for that coefficient
    /// is what the individual does.
    ///
    /// Returns `.unfitted` on any failure, which is the same thing the server
    /// returns when there is too little behaviour to have learned anything.
    /// Callers treat both identically: fall back to the neutral default.
    func fetchTasteAffinity() async -> TasteAffinity {
        do {
            let response = try await SupabaseService.shared.client
                .rpc("get_user_taste_affinity")
                .execute()
            return try JSONDecoder().decode(TasteAffinity.self, from: response.data)
        } catch {
            print("[AestheticService] ✗ taste affinity fetch failed: \(error)")
            return .unfitted
        }
    }
}

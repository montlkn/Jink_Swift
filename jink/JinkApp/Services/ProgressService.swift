import Foundation
import Supabase

final class ProgressService {
    static let shared = ProgressService()
    private init() {}

    /// What a scan actually earned — drives the reward toast.
    struct ScanRewards {
        var xpAwarded: Int = 0
        var stampSlugs: [String] = []
        var isEmpty: Bool { xpAwarded == 0 && stampSlugs.isEmpty }
    }

    /// Triggered after a successful building scan. Returns XP awarded and
    /// slugs of any stamps awarded during this scan.
    @discardableResult
    func processScan(userId: String, match: ScanMatch?) async -> ScanRewards {
        let bin = match?.bin ?? ""
        var rewards = ScanRewards()
        var awardedSlugs: [String] = []

        // 1. Check if this building was already scanned (scans are on buildingsClient)
        var isNewScan = true
        if !bin.isEmpty {
            isNewScan = await checkIsNewScan(userId: userId, bin: bin)
        }

        // 2. Award XP only for new buildings
        if isNewScan {
            await callRPC("award_xp", params: [
                "p_user_id": AnyJSON.string(userId),
                "p_amount": AnyJSON.integer(50),
                "p_reason": AnyJSON.string("scan")
            ])
            rewards.xpAwarded += 50
            print("[ProgressService] Awarded 50 XP for new scan (bin=\(bin))")
        } else {
            print("[ProgressService] Skipped XP — already scanned bin=\(bin)")
        }

        // 2b. Write enriched building metadata to main DB (needed for server-side achievement checks)
        if !bin.isEmpty {
            await upsertScanMetadata(userId: userId, bin: bin, match: match)
        }

        // 2c. Award Daily Featured Bonus — once per day
        if let slug = await checkAndAwardDailyFeaturedBonus(userId: userId, bin: bin) {
            awardedSlugs.append(slug)
            rewards.xpAwarded += 75
        }

        // 3. Update daily streak
        await callRPC("update_daily_streak", params: [
            "p_user_id": AnyJSON.string(userId)
        ])

        // 4. Check scan_count achievements client-side (buildings DB count can't cross projects)
        let clientSlugs = await checkAndAwardAchievements(userId: userId, triggerBin: bin.isEmpty ? nil : bin)
        awardedSlugs.append(contentsOf: clientSlugs)

        // 5. Check building-property achievements server-side (landmark, style, borough, specific_bin, etc.)
        // Snapshot user_stamps before, then diff after to find what the server awarded.
        if !bin.isEmpty {
            let before = await fetchUserStampSlugs(userId: userId)
            await callRPC("check_building_achievements", params: [
                "p_user_id": AnyJSON.string(userId)
            ])
            let after = await fetchUserStampSlugs(userId: userId)
            let serverAwarded = after.subtracting(before)
            awardedSlugs.append(contentsOf: serverAwarded)
        }

        // 6. Recalculate aesthetic profile
        await callRPC("process_aesthetic_events_for_user", params: [
            "p_user_id": AnyJSON.string(userId),
            "p_batch_size": AnyJSON.integer(50)
        ])

        rewards.stampSlugs = awardedSlugs
        return rewards
    }

    /// Triggered after a completed walk
    func processWalk(userId: String) async {
        await callRPC("process_aesthetic_events_for_user", params: [
            "p_user_id": AnyJSON.string(userId),
            "p_batch_size": AnyJSON.integer(50)
        ])
    }

    // MARK: - Direct XP award

    /// Award XP outside the scan path — proximity route stops, partial XP on
    /// walk quit, etc. Thin public wrapper over the `award_xp` RPC.
    func awardXP(userId: String, amount: Int, reason: String) async {
        guard amount > 0 else { return }
        await callRPC("award_xp", params: [
            "p_user_id": AnyJSON.string(userId),
            "p_amount": AnyJSON.integer(amount),
            "p_reason": AnyJSON.string(reason)
        ])
        print("[ProgressService] Awarded \(amount) XP for reason=\(reason)")
    }

    // MARK: - XP Deduction

    /// Deduct XP from user. Returns true on success, false if insufficient balance.
    func deductXP(userId: String, amount: Int, reason: String) async -> Bool {
        do {
            struct ProfileRow: Decodable {
                let totalXp: Int
                enum CodingKeys: String, CodingKey { case totalXp = "total_xp" }
            }
            let rows: [ProfileRow] = try await SupabaseService.shared.client
                .from("profiles")
                .select("total_xp")
                .eq("id", value: userId)
                .execute()
                .value
            guard let currentXP = rows.first?.totalXp, currentXP >= amount else {
                print("[ProgressService] deductXP: insufficient balance for reason=\(reason)")
                return false
            }
            await callRPC("award_xp", params: [
                "p_user_id": AnyJSON.string(userId),
                "p_amount": AnyJSON.integer(-amount),
                "p_reason": AnyJSON.string(reason)
            ])
            print("[ProgressService] deductXP: deducted \(amount) XP for reason=\(reason)")
            return true
        } catch {
            print("[ProgressService] deductXP error: \(error)")
            return false
        }
    }

    // MARK: - Private

    /// Check if user already scanned this BIN (queries buildings Supabase)
    private func checkIsNewScan(userId: String, bin: String) async -> Bool {
        let count = await ScanQueryService.shared.scanCount(userId: userId, bin: bin)
        // count <= 1 means this is the first (current) scan for this building.
        // A failed RPC returns 0, which reads as new — same as the old
        // `head: true` path returning a nil count.
        let isNew = count <= 1
        print("[ProgressService] checkIsNewScan bin=\(bin) count=\(count) isNew=\(isNew)")
        return isNew
    }

    /// Public entry point for retroactive achievement check.
    /// Returns the number of achievements newly awarded, so callers can skip a
    /// count re-fetch when nothing changed.
    @discardableResult
    func checkAndAwardAchievementsPublic(userId: String) async -> Int {
        await checkAndAwardAchievements(userId: userId, triggerBin: nil).count
    }

    /// Client-side scan_count achievement check. Returns slugs of any stamps awarded.
    private func checkAndAwardAchievements(userId: String, triggerBin: String?) async -> [String] {
        var awardedStampSlugs: [String] = []
        do {
            // RPC already returns distinct, `.0`-stripped, non-empty BINs.
            let scanCount = await ScanQueryService.shared.scannedBins(userId: userId).count
            print("[ProgressService] Achievement check: scanCount=\(scanCount)")

            let response = try await SupabaseService.shared.client
                .from("achievements_def")
                .select("id, slug, condition_type, condition_value, xp_reward, stamp_slug")
                .execute()

            struct RawAch: Decodable {
                let id: FlexId
                let slug: String
                let condition_type: String
                let condition_value: ConditionValue
                let xp_reward: Int
                let stamp_slug: String?
            }
            struct ConditionValue: Decodable { let min: Int? }

            let defs = try JSONDecoder().decode([RawAch].self, from: response.data)

            let awardedResponse = try await SupabaseService.shared.client
                .from("user_achievements")
                .select("achievement_id")
                .eq("user_id", value: userId)
                .execute()
            struct AwardedRaw: Decodable { let achievement_id: FlexId }
            let awardedIds = Set(
                try JSONDecoder().decode([AwardedRaw].self, from: awardedResponse.data).map { $0.achievement_id }
            )

            for def in defs {
                guard !awardedIds.contains(def.id) else { continue }
                guard def.condition_type == "scan_count", let minVal = def.condition_value.min, scanCount >= minVal else { continue }

                do {
                    try await SupabaseService.shared.client
                        .from("user_achievements")
                        .insert(["user_id": AnyJSON.string(userId), "achievement_id": def.id.jsonValue])
                        .execute()
                    print("[ProgressService] ✅ Awarded achievement: \(def.slug)")
                } catch {
                    print("[ProgressService] ❌ Failed to insert achievement '\(def.slug)': \(error)")
                    continue
                }

                if let stampSlug = def.stamp_slug, !stampSlug.isEmpty {
                    if await awardStampBySlug(userId: userId, slug: stampSlug, sourceId: def.id, bin: triggerBin) {
                        awardedStampSlugs.append(stampSlug)
                    }
                }

                if def.xp_reward > 0 {
                    await callRPC("award_xp", params: [
                        "p_user_id": AnyJSON.string(userId),
                        "p_amount": AnyJSON.integer(def.xp_reward),
                        "p_reason": AnyJSON.string("achievement_unlock")
                    ])
                }
            }
        } catch {
            print("[ProgressService] ❌ checkAndAwardAchievements failed: \(error)")
        }
        return awardedStampSlugs
    }

    /// Returns true if the stamp was newly inserted (false if already owned or error).
    @discardableResult
    private func awardStampBySlug(userId: String, slug: String, sourceId: FlexId, bin: String?) async -> Bool {
        do {
            let response = try await SupabaseService.shared.client
                .from("stamps_def")
                .select("id")
                .eq("slug", value: slug)
                .execute()
            struct StampDef: Decodable { let id: FlexId }
            let stamps = try JSONDecoder().decode([StampDef].self, from: response.data)
            guard let stampId = stamps.first?.id else {
                print("[ProgressService] No stamp_def found for slug=\(slug)")
                return false
            }

            var metadata: AnyJSON = .object([:])
            if let bin { metadata = .object(["bin": .string(bin)]) }

            // upsert with ignoreDuplicates so we can detect whether it was new
            let result = try await SupabaseService.shared.client
                .from("user_stamps")
                .upsert([
                    "user_id": AnyJSON.string(userId),
                    "stamp_id": stampId.jsonValue,
                    "source_type": AnyJSON.string("achievement_unlock"),
                    "source_id": sourceId.jsonValue,
                    "metadata": metadata
                ], onConflict: "user_id,stamp_id", ignoreDuplicates: true)
                .execute()
            let inserted = (result.count ?? 0) > 0 || result.data.count > 2 // non-empty response = new row
            print("[ProgressService] \(inserted ? "✅ Awarded" : "⏭ Already had") stamp: \(slug)")
            return inserted
        } catch {
            print("[ProgressService] ❌ awardStampBySlug failed for '\(slug)': \(error)")
            return false
        }
    }

    /// Returns the set of stamp slugs the user currently owns.
    private func fetchUserStampSlugs(userId: String) async -> Set<String> {
        do {
            struct Row: Decodable {
                let slug: String
                enum CodingKeys: String, CodingKey { case slug }
            }
            // Join via stamps_def to get slug
            let rows: [Row] = try await SupabaseService.shared.client
                .from("user_stamps")
                .select("stamps_def(slug)")
                .eq("user_id", value: userId)
                .execute()
                .value
            return Set(rows.map { $0.slug })
        } catch {
            // Fallback: parse manually
            do {
                let response = try await SupabaseService.shared.client
                    .from("user_stamps")
                    .select("stamps_def(slug)")
                    .eq("user_id", value: userId)
                    .execute()
                // Parse [{stamps_def: {slug: "..."}}]
                struct Outer: Decodable {
                    struct Inner: Decodable { let slug: String }
                    let stamps_def: Inner?
                }
                let rows = try JSONDecoder().decode([Outer].self, from: response.data)
                return Set(rows.compactMap { $0.stamps_def?.slug })
            } catch {
                print("[ProgressService] fetchUserStampSlugs failed: \(error)")
                return []
            }
        }
    }

    // MARK: - Scan Metadata

    /// Upsert enriched building fields into main DB so server-side achievement checks can query them.
    /// Uses data already in ScanMatch; fires async fetch from buildings DB to fill borough/district/architect.
    private func upsertScanMetadata(userId: String, bin: String, match: ScanMatch?) async {
        do {
            // Write what we have immediately from ScanMatch
            let isLandmark = match?.isLandmark ?? false
            let style = match?.style
            var row: [String: AnyJSON] = [
                "user_id":    .string(userId),
                "bin":        .string(bin),
                "is_landmark": .bool(isLandmark)
            ]
            if let style { row["style"] = .string(style) }

            try await SupabaseService.shared.client
                .from("scan_metadata")
                .upsert(row, onConflict: "user_id,bin", ignoreDuplicates: false)
                .execute()
            print("[ProgressService] Upserted scan_metadata bin=\(bin) landmark=\(isLandmark) style=\(style ?? "nil")")

            // Enrich with borough/district/architect from buildings DB asynchronously
            await enrichScanMetadata(userId: userId, bin: bin)
        } catch {
            print("[ProgressService] upsertScanMetadata error: \(error)")
        }
    }

    /// Fetches borough, historic_district, architect, year_built from buildings DB and patches scan_metadata.
    private func enrichScanMetadata(userId: String, bin: String) async {
        do {
            struct BuildingMeta: Decodable {
                let borough: String?
                let historic_district: String?
                let architect: String?
                let year_built: String?
                enum CodingKeys: String, CodingKey {
                    case borough
                    case historic_district
                    case architect
                    case year_built = "year_built"
                }
            }
            let rows: [BuildingMeta] = try await SupabaseService.shared.buildingsClient
                .rpc("buildings_by_bins", params: ["p_bins": AnyJSON.array([.string(bin.replacingOccurrences(of: ".0", with: ""))])])
                .execute()
                .value
            guard let meta = rows.first else { return }

            var patch: [String: AnyJSON] = [
                "user_id": .string(userId),
                "bin":     .string(bin)
            ]
            if let b = meta.borough,           !b.isEmpty  { patch["borough"]           = .string(b) }
            if let d = meta.historic_district, !d.isEmpty  { patch["historic_district"] = .string(d) }
            if let a = meta.architect,         !a.isEmpty  { patch["architect"]          = .string(a) }
            if let y = meta.year_built,        !y.isEmpty  { patch["year_built"]         = .string(y) }

            try await SupabaseService.shared.client
                .from("scan_metadata")
                .upsert(patch, onConflict: "user_id,bin", ignoreDuplicates: false)
                .execute()
            print("[ProgressService] Enriched scan_metadata bin=\(bin) borough=\(meta.borough ?? "nil") district=\(meta.historic_district ?? "nil")")
        } catch {
            print("[ProgressService] enrichScanMetadata error: \(error)")
        }
    }

    // MARK: - Daily Featured Bonus

    /// Returns "daily_find" stamp slug if it was newly awarded, else nil.
    private func checkAndAwardDailyFeaturedBonus(userId: String, bin: String) async -> String? {
        guard !bin.isEmpty else { return nil }

        do {
            let rows: [Building] = try await SupabaseService.shared.buildingsClient
                .rpc("buildings_with_storytelling", params: ["p_limit": AnyJSON.integer(50)])
                .execute()
                .value

            guard !rows.isEmpty else { return nil }

            let dayOfYear = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 0
            let dailyBin = rows[dayOfYear % rows.count].bin.replacingOccurrences(of: ".0", with: "")
            guard bin.replacingOccurrences(of: ".0", with: "") == dailyBin else { return nil }

            let today = ISO8601DateFormatter().string(from: Calendar.current.startOfDay(for: Date()))
            let check: [AnyJSON]? = try? await SupabaseService.shared.client
                .from("xp_transactions")
                .select("id")
                .eq("user_id", value: userId)
                .eq("reason", value: "daily_featured_bonus")
                .gte("created_at", value: today)
                .execute()
                .value

            guard check?.isEmpty ?? true else { return nil }

            await callRPC("award_xp", params: [
                "p_user_id": AnyJSON.string(userId),
                "p_amount": AnyJSON.integer(75),
                "p_reason": AnyJSON.string("daily_featured_bonus")
            ])
            print("[ProgressService] ✅ Awarded Daily Featured Bonus! (+75 XP)")

            let awarded = await awardStampBySlug(userId: userId, slug: "daily_find", sourceId: FlexId.string(userId), bin: bin)
            return awarded ? "daily_find" : nil
        } catch {
            print("[ProgressService] checkAndAwardDailyFeaturedBonus error: \(error)")
            return nil
        }
    }

    /// XP granted when a user's lore contribution is published to the map.
    static let contributionXP = 50

    /// Award XP for an accepted lore contribution. Reuses the same `award_xp`
    /// RPC the achievement system uses, with a distinct reason so it's auditable.
    func awardContributionXP(userId: String) async {
        await callRPC("award_xp", params: [
            "p_user_id": AnyJSON.string(userId),
            "p_amount": AnyJSON.integer(Self.contributionXP),
            "p_reason": AnyJSON.string("lore_contribution")
        ])
    }

    // MARK: - Community contribution XP

    /// What a single field-level contribution is worth. Weighted by effort so a
    /// one-tap year can't pay the same as a researched paragraph or a photo.
    /// `hadPriorValue` marks a correction — someone had already filled the field.
    static func communityContributionXP(fieldKey: String, hadPriorValue: Bool) -> Int {
        if fieldKey == ContributableFields.photo.key { return 25 }
        if fieldKey == ContributableFields.note.key { return 25 }
        if hadPriorValue { return 15 }
        return 10
    }

    /// The ledger key that makes contribution XP idempotent. One award per
    /// (user, entity, field) forever — re-adding, deleting and re-adding, or
    /// piling more values onto the same field all earn nothing extra.
    static func contributionXPReason(entityType: String, entityId: String, fieldKey: String) -> String {
        "contrib:\(entityType):\(entityId):\(fieldKey)"
    }

    /// Award XP for a community contribution, once per (user, entity, field).
    /// Returns the XP actually granted (0 when this field was already paid for),
    /// so callers can drive the reward toast off a real number.
    @discardableResult
    func awardCommunityContributionXP(
        userId: String,
        entityType: String,
        entityId: String,
        fieldKey: String,
        hadPriorValue: Bool
    ) async -> Int {
        let reason = Self.contributionXPReason(entityType: entityType, entityId: entityId, fieldKey: fieldKey)
        // `award_xp` has no server-side dedup — this lookup is what makes the
        // one-per-field rule real. A failed lookup skips rather than risking
        // a duplicate, the same stance as the quiz award.
        do {
            let existing: [AnyJSON] = try await SupabaseService.shared.client
                .from("xp_transactions")
                .select("id")
                .eq("user_id", value: userId)
                .eq("reason", value: reason)
                .limit(1)
                .execute()
                .value
            guard existing.isEmpty else {
                print("[ProgressService] Contribution XP already awarded for \(reason) — skipping")
                return 0
            }
        } catch {
            print("[ProgressService] Contribution XP guard lookup failed: \(error). Skipping award.")
            return 0
        }

        let amount = Self.communityContributionXP(fieldKey: fieldKey, hadPriorValue: hadPriorValue)
        await callRPC("award_xp", params: [
            "p_user_id": AnyJSON.string(userId),
            "p_amount": AnyJSON.integer(amount),
            "p_reason": AnyJSON.string(reason)
        ])
        print("[ProgressService] ✅ Awarded contribution XP +\(amount) (\(reason))")
        return amount
    }

    // MARK: - Event XP

    /// What a published event is worth. Matched to a photo contribution (25):
    /// an event is a photo plus a date, and it is the easiest thing in the app
    /// to fabricate — there is no GPS-and-building check behind it the way a
    /// scan has. Paying more would make papering the map with flyers the
    /// cheapest XP in the game.
    static let eventXP = 25

    /// One award per post, forever.
    static func eventXPReason(postId: String) -> String { "event:\(postId)" }

    /// Pay out events whose date has passed without being flagged. Deliberately
    /// NOT awarded at submission: XP for a promise is XP for a flyer that may
    /// name a party that never happens. Letting the date pass first makes the
    /// reward evidence of something real, and costs the honest user nothing but
    /// a wait they never see.
    ///
    /// Runs client-side on the user's own rows, which is enough because the
    /// `xp_transactions` reason key makes a double award impossible even if
    /// this is called on every launch.
    @discardableResult
    func reconcileEventXP(userId: String) async -> Int {
        struct EventRow: Decodable {
            let id: String
            let starts_at: String?
            let ends_at: String?
            let is_flagged: Bool?
        }

        let rows: [EventRow]
        do {
            rows = try await SupabaseService.shared.client
                .from("community_posts")
                .select("id, starts_at, ends_at, is_flagged")
                .eq("user_id", value: userId)
                .not("starts_at", operator: .is, value: "null")
                .lt("starts_at", value: Self.isoFormatter.string(from: Date()))
                .limit(50)
                .execute()
                .value
        } catch {
            print("[ProgressService] Event XP reconcile fetch failed: \(error)")
            return 0
        }

        // An event that names an end isn't over until that end passes, so a
        // party still running at 11pm doesn't pay out on its 9pm start.
        let now = Date()
        var totalAwarded = 0
        for row in rows where row.is_flagged != true {
            if let endsAt = row.ends_at.flatMap({ Self.isoFormatter.date(from: $0) }),
               endsAt > now {
                continue
            }
            let reason = Self.eventXPReason(postId: row.id)

            // Same guard the contribution award uses: `award_xp` has no
            // server-side dedup, so this lookup is what makes "once" true. A
            // failed lookup skips rather than risking a double payment.
            do {
                let existing: [AnyJSON] = try await SupabaseService.shared.client
                    .from("xp_transactions")
                    .select("id")
                    .eq("user_id", value: userId)
                    .eq("reason", value: reason)
                    .limit(1)
                    .execute()
                    .value
                guard existing.isEmpty else { continue }
            } catch {
                print("[ProgressService] Event XP guard lookup failed: \(error). Skipping.")
                continue
            }

            await callRPC("award_xp", params: [
                "p_user_id": AnyJSON.string(userId),
                "p_amount": AnyJSON.integer(Self.eventXP),
                "p_reason": AnyJSON.string(reason)
            ])
            totalAwarded += Self.eventXP
            print("[ProgressService] ✅ Awarded event XP +\(Self.eventXP) (\(reason))")
        }
        return totalAwarded
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Claw XP back when the user deletes a contribution they were paid for.
    /// Without this, delete-and-resubmit would launder around the one-per-field
    /// rule. The reversal carries the same key prefixed `revoke:` so the pair is
    /// auditable, and the original award row is deleted so a genuine future
    /// contribution to that field can earn again.
    func revokeCommunityContributionXP(
        userId: String,
        entityType: String,
        entityId: String,
        fieldKey: String
    ) async {
        let reason = Self.contributionXPReason(entityType: entityType, entityId: entityId, fieldKey: fieldKey)
        struct TxRow: Decodable { let id: String; let amount: Int }
        do {
            let rows: [TxRow] = try await SupabaseService.shared.client
                .from("xp_transactions")
                .select("id,amount")
                .eq("user_id", value: userId)
                .eq("reason", value: reason)
                .limit(1)
                .execute()
                .value
            guard let tx = rows.first, tx.amount > 0 else { return }
            _ = await deductXP(userId: userId, amount: tx.amount, reason: "revoke:" + reason)
            try await SupabaseService.shared.client
                .from("xp_transactions")
                .delete()
                .eq("id", value: tx.id)
                .execute()
            print("[ProgressService] Revoked contribution XP −\(tx.amount) (\(reason))")
        } catch {
            print("[ProgressService] revokeCommunityContributionXP failed: \(error)")
        }
    }

    /// XP granted the first time a user completes the aesthetic quiz.
    static let quizCompletionXP = 100

    /// Award XP for a first-time quiz completion. `award_xp` has no server-side
    /// dedup, so the `xp_transactions` check below is what makes retakes safe.
    /// Unlike the daily bonus, this is once per lifetime — a failed lookup skips
    /// the award rather than risking a duplicate.
    @discardableResult
    func awardQuizCompletionXP(userId: String) async -> Bool {
        do {
            let existing: [AnyJSON] = try await SupabaseService.shared.client
                .from("xp_transactions")
                .select("id")
                .eq("user_id", value: userId)
                .eq("reason", value: "quiz_completion")
                .limit(1)
                .execute()
                .value

            guard existing.isEmpty else {
                print("[ProgressService] Quiz XP already awarded — skipping")
                return false
            }
        } catch {
            print("[ProgressService] Quiz XP guard lookup failed: \(error). Skipping award.")
            return false
        }

        await callRPC("award_xp", params: [
            "p_user_id": AnyJSON.string(userId),
            "p_amount": AnyJSON.integer(Self.quizCompletionXP),
            "p_reason": AnyJSON.string("quiz_completion")
        ])
        print("[ProgressService] ✅ Awarded quiz completion (+\(Self.quizCompletionXP) XP)")
        return true
    }

    private func callRPC(_ name: String, params: [String: AnyJSON]) async {
        do {
            try await SupabaseService.shared.client
                .rpc(name, params: params)
                .execute()
            print("[ProgressService] \(name) succeeded")
        } catch {
            print("[ProgressService] \(name) failed: \(error)")
        }
    }
}

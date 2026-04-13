import Foundation
import Supabase

final class ProgressService {
    static let shared = ProgressService()
    private init() {}

    /// Triggered after a successful building scan
    func processScan(userId: String, match: ScanMatch?) async {
        let bin = match?.bin ?? ""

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
            print("[ProgressService] Awarded 50 XP for new scan (bin=\(bin))")
        } else {
            print("[ProgressService] Skipped XP — already scanned bin=\(bin)")
        }
        
        // 2b. Award Daily Featured Bonus (even if already scanned before, but only once per day?)
        // Let's award it every time they scan the featured building today, or just once?
        // Usually, quest-like bonuses are once per day.
        await checkAndAwardDailyFeaturedBonus(userId: userId, bin: bin)

        // 3. Update daily streak
        await callRPC("update_daily_streak", params: [
            "p_user_id": AnyJSON.string(userId)
        ])

        // 4. Check achievements client-side
        _ = await checkAndAwardAchievements(userId: userId, triggerBin: bin.isEmpty ? nil : bin)

        // 5. Recalculate aesthetic profile
        await callRPC("process_aesthetic_events_for_user", params: [
            "p_user_id": AnyJSON.string(userId),
            "p_batch_size": AnyJSON.integer(50)
        ])
    }

    /// Triggered after a completed walk
    func processWalk(userId: String) async {
        await callRPC("process_aesthetic_events_for_user", params: [
            "p_user_id": AnyJSON.string(userId),
            "p_batch_size": AnyJSON.integer(50)
        ])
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
        do {
            let data = try await SupabaseService.shared.buildingsClient
                .from("scans")
                .select("id", head: true, count: .exact)
                .eq("user_id", value: userId)
                .eq("confirmed_bin", value: bin)
                .execute()
            let count = data.count ?? 0
            // count <= 1 means this is the first (current) scan for this building
            let isNew = count <= 1
            print("[ProgressService] checkIsNewScan bin=\(bin) count=\(count) isNew=\(isNew)")
            return isNew
        } catch {
            print("[ProgressService] checkIsNewScan failed — skipping XP award: \(error)")
            return false
        }
    }

    /// Public entry point for retroactive achievement check. Returns number of newly awarded achievements.
    @discardableResult
    func checkAndAwardAchievementsPublic(userId: String) async -> Int {
        return await checkAndAwardAchievements(userId: userId, triggerBin: nil)
    }

    /// Client-side achievement check since scans and achievements are on different DBs. Returns count of newly awarded.
    private func checkAndAwardAchievements(userId: String, triggerBin: String?) async -> Int {
        var newlyAwarded = 0
        do {
            // Count scans from buildings Supabase
            struct CountRow: Decodable { let confirmedBin: String?
                enum CodingKeys: String, CodingKey { case confirmedBin = "confirmed_bin" }
            }
            let scanRows: [CountRow] = try await SupabaseService.shared.buildingsClient
                .from("scans")
                .select("confirmed_bin")
                .eq("user_id", value: userId)
                .not("confirmed_bin", operator: .is, value: "null")
                .execute()
                .value
            let uniqueBins = Set(scanRows.compactMap { $0.confirmedBin })
            let scanCount = uniqueBins.count
            print("[ProgressService] Achievement check: scanCount=\(scanCount)")

            // Fetch achievement definitions from main Supabase
            let response = try await SupabaseService.shared.client
                .from("achievements_def")
                .select("id, slug, condition_type, condition_value, xp_reward, stamp_slug")
                .execute()

            // Parse manually since condition_value is JSONB
            // Note: achievements_def.id may be UUID or bigint — decode flexibly
            struct RawAch: Decodable {
                let id: FlexId
                let slug: String
                let condition_type: String
                let condition_value: ConditionValue
                let xp_reward: Int
                let stamp_slug: String?
            }

            struct ConditionValue: Decodable {
                let min: Int?
            }

            let defs = try JSONDecoder().decode([RawAch].self, from: response.data)
            print("[ProgressService] Found \(defs.count) achievement definitions")

            // Get already-awarded achievements — achievement_id may be bigint or UUID
            let awardedResponse = try await SupabaseService.shared.client
                .from("user_achievements")
                .select("achievement_id")
                .eq("user_id", value: userId)
                .execute()
            struct AwardedRaw: Decodable { let achievement_id: FlexId }
            let awarded = try JSONDecoder().decode([AwardedRaw].self, from: awardedResponse.data)
            let awardedIds = Set(awarded.map { $0.achievement_id })
            print("[ProgressService] Already awarded: \(awardedIds.count) achievements")

            // Check each achievement
            for def in defs {
                guard !awardedIds.contains(def.id) else { continue }

                var met = false
                if def.condition_type == "scan_count", let minVal = def.condition_value.min {
                    met = scanCount >= minVal
                    if met {
                        print("[ProgressService] Achievement '\(def.slug)' condition met: \(scanCount) >= \(minVal)")
                    }
                }

                if met {
                    // Award achievement
                    do {
                        try await SupabaseService.shared.client
                            .from("user_achievements")
                            .insert([
                                "user_id": AnyJSON.string(userId),
                                "achievement_id": def.id.jsonValue
                            ])
                            .execute()
                        print("[ProgressService] ✅ Awarded achievement: \(def.slug)")
                        newlyAwarded += 1
                    } catch {
                        print("[ProgressService] ❌ Failed to insert achievement '\(def.slug)': \(error)")
                        continue
                    }

                    // Award stamp if linked
                    if let slug = def.stamp_slug, !slug.isEmpty {
                        await awardStampBySlug(userId: userId, slug: slug, sourceId: def.id, bin: triggerBin)
                    }

                    // Award XP for achievement
                    if def.xp_reward > 0 {
                        await callRPC("award_xp", params: [
                            "p_user_id": AnyJSON.string(userId),
                            "p_amount": AnyJSON.integer(def.xp_reward),
                            "p_reason": AnyJSON.string("achievement_unlock")
                        ])
                    }
                }
            }
        } catch {
            print("[ProgressService] ❌ checkAndAwardAchievements failed: \(error)")
        }
        return newlyAwarded
    }

    private func awardStampBySlug(userId: String, slug: String, sourceId: FlexId, bin: String?) async {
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
                return
            }

            var metadata: AnyJSON = .object([:])
            if let bin {
                metadata = .object(["bin": .string(bin)])
            }

            try await SupabaseService.shared.client
                .from("user_stamps")
                .insert([
                    "user_id": AnyJSON.string(userId),
                    "stamp_id": stampId.jsonValue,
                    "source_type": AnyJSON.string("achievement_unlock"),
                    "source_id": sourceId.jsonValue,
                    "metadata": metadata
                ])
                .execute()
            print("[ProgressService] ✅ Awarded stamp: \(slug), bin=\(bin ?? "nil")")
        } catch {
            print("[ProgressService] ❌ awardStampBySlug failed for '\(slug)': \(error)")
        }
    }

    private func checkAndAwardDailyFeaturedBonus(userId: String, bin: String) async {
        guard !bin.isEmpty else { return }
        
        do {
            // 1. Fetch the list of possible daily buildings (matches ViewModel logic)
            let fields = "bin"
            let rows: [Building] = try await SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select(fields)
                .not("storytelling", operator: .is, value: "null")
                .limit(50)
                .execute()
                .value
            
            guard !rows.isEmpty else { return }
            
            // 2. Determine daily BIN
            let dayOfYear = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 0
            let index = dayOfYear % rows.count
            let dailyBin = rows[index].bin.replacingOccurrences(of: ".0", with: "")
            
            // 3. Check for match
            if bin.replacingOccurrences(of: ".0", with: "") == dailyBin {
                // 4. Check if already awarded TODAY (prevent spam)
                let today = ISO8601DateFormatter().string(from: Calendar.current.startOfDay(for: Date()))
                let check: [AnyJSON]? = try? await SupabaseService.shared.client
                    .from("xp_transactions")
                    .select("id")
                    .eq("user_id", value: userId)
                    .eq("reason", value: "daily_featured_bonus")
                    .gte("created_at", value: today)
                    .execute()
                    .value
                
                if check?.isEmpty ?? true {
                    await callRPC("award_xp", params: [
                        "p_user_id": AnyJSON.string(userId),
                        "p_amount": AnyJSON.integer(75),
                        "p_reason": AnyJSON.string("daily_featured_bonus")
                    ])
                    print("[ProgressService] ✅ Awarded Daily Featured Bonus! (+75 XP)")
                }
            }
        } catch {
            print("[ProgressService] checkAndAwardDailyFeaturedBonus error: \(error)")
        }
    }

    func logScanTelemetry(userId: String, method: String, result: ScanAPIResponse, gpsAccuracy: Double) async {
        let top = result.topMatch
        var row: [String: AnyJSON] = [
            "user_id": .string(userId),
            "method": .string(method),
            "matched": .bool(result.verified),
            "gps_accuracy": .double(gpsAccuracy)
        ]
        if let confidence = top?.confidence { row["confidence"] = .double(confidence) }
        if let style = top?.style { row["top_archetype"] = .string(style) }
        if let totalMs = result.performance?.totalMs { row["total_ms"] = .integer(totalMs) }
        if let clipMs = result.performance?.clipMs { row["clip_ms"] = .integer(clipMs) }
        if let candidates = result.performance?.numCandidates { row["num_candidates"] = .integer(candidates) }
        do {
            try await SupabaseService.shared.client
                .from("scan_telemetry")
                .insert(row)
                .execute()
            print("[Telemetry] Logged scan: method=\(method) matched=\(result.verified) confidence=\(top?.confidence.map { String(format: "%.2f", $0) } ?? "nil")")
        } catch {
            print("[Telemetry] Failed to log scan: \(error)")
        }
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

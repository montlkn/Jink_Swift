import SwiftUI
import CoreLocation
import Supabase
import Auth
import PostgREST

// MARK: - Contribute lore sheet
//
// The "add this to the map" surface. Takes the user's AI-ask conversation as a
// lead, runs LoreContributionService (research → corroborate → format → gate),
// shows the drafted house-voice entry with its live sources and a quality read,
// and lets the user stage it via the server-side submit_lore RPC, which decides
// tier/publish/dedupe — nothing here declares its own trust or moderation
// status. The resolved building is shown with a "Not this building?" escape
// hatch so a wrong nearest-snap can be dropped before submit.

struct ContributeLoreSheet: View {
    let seedQuestion: String
    let seedAnswer: String
    /// Nearest resolved building. The user can disown it (wrong snap) — when
    /// disowned we submit a coordinate-only contribution (no bin/bbl anchor).
    let anchor: Building?
    let coordinate: CLLocationCoordinate2D

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    private enum Phase {
        case drafting
        case ready(LoreDraft)
        case failed(String)
        case submitting
        case done(LoreContributionService.SubmitResult)
    }

    @State private var phase: Phase = .drafting
    @State private var profile: Profile? = nil
    /// User kept the resolved building as the anchor. Toggled off by "Not this
    /// building?" — then the contribution stages coordinate-only.
    @State private var useAnchor = true

    private var effectiveAnchor: Building? { useAnchor ? anchor : nil }

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color(.systemGray4))
                .frame(width: 36, height: 4)
                .padding(.top, 10)
                .padding(.bottom, 12)

            TerminalHeader(title: "ADD TO THE MAP", context: .sheet)
                .padding(.horizontal, 20)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch phase {
                    case .drafting:
                        draftingView
                    case .ready(let draft):
                        readyView(draft)
                    case .failed(let message):
                        failedView(message)
                    case .submitting:
                        ProgressView("Fact-checking against sources…")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    case .done(let result):
                        doneView(result)
                    }
                }
                .padding(20)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
        .task {
            // Fetch the profile (trust signal) and run the draft in parallel.
            async let profileFetch: Void = loadProfile()
            await runDraft()
            await profileFetch
        }
    }

    // MARK: - Phases

    private var draftingView: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("Kit is researching and corroborating your lead…")
                .font(.appBody)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("Only well-sourced facts make it onto the map.")
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
    }

    private func readyView(_ draft: LoreDraft) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            // Resolved building + escape hatch
            anchorRow

            // Drafted prose
            VStack(alignment: .leading, spacing: 6) {
                Text("DRAFT ENTRY")
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(.secondary)
                Text(narrativeAttributed(draft.narrative))
                    .font(.appBody)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Sources (already verified live by the gate)
            SourcesDisclosure(sources: draft.sources)

            // Quality read
            qualityRow(draft)

            // Submit
            Button(action: { Task { await submit(draft) } }) {
                Text("SUBMIT TO THE MAP")
                    .font(.appMonospacedCaption(size: 13, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(AppColors.accent, in: RoundedRectangle(cornerRadius: 13))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }

    private var anchorRow: some View {
        Group {
            if let b = effectiveAnchor {
                VStack(alignment: .leading, spacing: 6) {
                    Text("BUILDING")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(2)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.displayName)
                                .font(.appHeadline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let addr = b.address, !addr.isEmpty {
                                Text(addr)
                                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Button("Not this building?") { useAnchor = false }
                            .font(.appCaption)
                            .foregroundStyle(AppColors.accent)
                    }
                }
            } else {
                HStack {
                    Text(anchor == nil ? "Pinned to this spot" : "Pinned to this spot (no building)")
                        .font(.appMonospacedCaption(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if anchor != nil {
                        Button("Use nearest building") { useAnchor = true }
                            .font(.appCaption)
                            .foregroundStyle(AppColors.accent)
                    }
                }
            }
        }
    }

    private func qualityRow(_ draft: LoreDraft) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 12))
                .foregroundStyle(AppColors.accent)
            Text("Corroboration \(draft.qualityScore)/10")
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
            if !draft.qualityReason.isEmpty {
                Text("· \(draft.qualityReason)")
                    .font(.appCaption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
        }
    }

    private func failedView(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text(message)
                .font(.appBody)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Close") { dismiss() }
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .foregroundStyle(AppColors.accent)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private func doneView(_ result: LoreContributionService.SubmitResult) -> some View {
        let icon: String
        let headline: String
        let body: String
        switch result {
        case .published:
            icon = "mappin.circle.fill"
            headline = "Live on the map"
            body = "Your contribution is on the map now. +\(ProgressService.contributionXP) XP."
        case .pending:
            icon = "clock.fill"
            headline = "Submitted for review"
            body = "Thanks — we'll review this and publish it if it checks out."
        case .duplicate:
            icon = "doc.on.doc.fill"
            headline = "This might already be here"
            body = "Something very similar is already on the map nearby, so this wasn't added again."
        }
        return VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 34))
                .foregroundStyle(AppColors.accent)
            Text(headline)
                .font(.appTitle2)
                .foregroundStyle(.primary)
            Text(body)
                .font(.appBody)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Done") { dismiss() }
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .foregroundStyle(AppColors.accent)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    // MARK: - Actions

    private func runDraft() async {
        do {
            let draft = try await LoreContributionService.draft(
                seedQuestion: seedQuestion,
                seedAnswer: seedAnswer,
                anchor: anchor,
                coordinate: coordinate
            )
            phase = .ready(draft)
        } catch let failure as LoreContributionService.DraftFailure {
            phase = .failed(message(for: failure))
        } catch {
            phase = .failed("Something went wrong drafting this. Try again.")
        }
    }

    private func submit(_ draft: LoreDraft) async {
        guard let userId = appState.currentUser?.id.uuidString else {
            phase = .failed("You need to be signed in to contribute.")
            return
        }
        phase = .submitting
        do {
            // Independent source-grounded fact-check before staging. Only a
            // trusted author WITH a supported verdict auto-publishes; everything
            // else (incl. a verifier outage) stages as pending for review.
            let verdict = await LoreContributionService.verify(draft: draft)
            let result = try await LoreContributionService.submit(
                draft: draft,
                verdict: verdict,
                userId: userId,
                profile: profile,
                anchor: effectiveAnchor,
                coordinate: coordinate
            )
            // Let the map repaint its lore overlay for a fresh publish.
            if result == .published { appState.passportRefreshTrigger += 1 }
            phase = .done(result)
        } catch {
            phase = .failed("Couldn't submit this. Try again.")
        }
    }

    private func loadProfile() async {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        // Decode into a tolerant local row: created_at is read as a raw string and
        // parsed here, so a timestamp-format mismatch can't throw and silently
        // demote a trusted user to "untrusted".
        struct TrustRow: Decodable {
            let id: String
            let username: String?
            let total_xp: Int?
            let level: Int?
            let level_title: String?
            let level_tier: String?
            let daily_streak_count: Int?
            let created_at: String?
        }
        do {
            let rows: [TrustRow] = try await SupabaseService.shared.client
                .from("profiles")
                .select("id, username, total_xp, level, level_title, level_tier, daily_streak_count, created_at")
                .eq("id", value: userId)
                .limit(1)
                .execute()
                .value
            guard let r = rows.first else { return }
            profile = Profile(
                id: r.id,
                username: r.username,
                totalXp: r.total_xp ?? 0,
                level: r.level ?? 1,
                levelTitle: r.level_title,
                levelTier: r.level_tier,
                dailyStreakCount: r.daily_streak_count ?? 0,
                createdAt: r.created_at.flatMap(Self.parseTimestamp)
            )
        } catch {
            print("[ContributeLoreSheet] profile fetch failed: \(error)")
        }
    }

    /// Parse a Postgres ISO8601 timestamp (with or without fractional seconds).
    private static func parseTimestamp(_ s: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: s) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: s)
    }

    private func message(for failure: LoreContributionService.DraftFailure) -> String {
        switch failure {
        case .generationFailed:
            return "Kit couldn't reach the research service. Try again in a moment."
        case .unusableProse, .lowQuality, .noLiveSources:
            return "Kit couldn't corroborate this well enough to publish. Try a more specific or well-documented fact."
        }
    }
}

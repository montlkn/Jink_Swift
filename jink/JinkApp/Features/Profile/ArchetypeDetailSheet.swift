import Supabase
import SwiftUI

// MARK: - Archetype Reading Cache

/// Persistent cache for the Grok generated "YOUR READING" paragraph.
///
/// Stored in `UserDefaults` keyed by (user, archetype), matching how the rest
/// of the app persists small per-user derived text (see `PassportViewModel`'s
/// JSON-in-UserDefaults cache). The MAIN `grok_narratives` table is keyed by
/// building identity and is shared across all users, so it is the wrong home
/// for a per-user paragraph, and adding a per-user table there would need a
/// hand-run migration for a few hundred bytes of throwaway copy.
enum ArchetypeReadingCache {

    /// Regenerate only when the user's affinity for this archetype has moved
    /// more than this much since the cached text was written. Scores are
    /// stored 0...1, so 0.05 is 5 percentage points.
    static let regenerationScoreDelta: Double = 0.05

    struct Entry: Codable {
        let text: String
        /// Score (0...1) the text was generated at.
        let score: Double
        let generatedAt: Date
    }

    private static func key(userId: String, archetype: String) -> String {
        "archetype_reading_\(userId)_\(archetype.lowercased())"
    }

    /// Cached text if one exists and the score has not diverged past the
    /// threshold; `nil` when a fresh generation is required.
    static func text(userId: String, archetype: String, score: Double) -> String? {
        guard let data = UserDefaults.standard.data(forKey: key(userId: userId, archetype: archetype)),
              let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        guard abs(score - entry.score) <= regenerationScoreDelta else { return nil }
        return entry.text
    }

    /// Writes (or replaces) the entry along with the score it was generated at.
    static func store(_ text: String, userId: String, archetype: String, score: Double) {
        let entry = Entry(text: text, score: score, generatedAt: Date())
        guard let data = try? JSONEncoder().encode(entry) else { return }
        UserDefaults.standard.set(data, forKey: key(userId: userId, archetype: archetype))
    }
}

// MARK: - Quiz Reference Images

/// Reference photos for an archetype, taken from the aesthetic quiz deck.
///
/// The quiz option whose `aesthetic_scores` vector is strongest for the
/// archetype is the best visual definition of it we have, and the images are
/// already hand-curated. Filtering and ordering run in PostgREST, so the
/// client only receives image URLs in rank order, never the score vectors
/// (see `QuestionOption`: the vector is the quiz answer key).
enum ArchetypeQuizImages {

    /// Minimum score (0...5 scale on `question_options`) for a card to count
    /// as a reference for the archetype.
    static let minScore = 3
    static let limit = 8

    struct Ref: Decodable, Identifiable {
        let id: Int
        let imageUrl: String
        let optionText: String?
        enum CodingKeys: String, CodingKey {
            case id
            case imageUrl = "image_url"
            case optionText = "option_text"
        }
        var url: URL? { URL(string: imageUrl) }
    }

    @MainActor private static var cache: [String: [Ref]] = [:]

    /// DB keys are snake_case (`pop_culturalist`); display names are spaced.
    static func key(for archetype: String) -> String {
        archetype.lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "-", with: "_")
    }

    @MainActor
    static func fetch(archetype: String) async -> [Ref] {
        let k = key(for: archetype)
        if let hit = cache[k] { return hit }
        let path = "aesthetic_scores->\(k)"
        do {
            let rows: [Ref] = try await SupabaseService.shared.client
                .from("question_options")
                .select("id, image_url, option_text")
                .eq("is_joke", value: false)
                .neq("image_url", value: "")
                .gte(path, value: minScore)
                .order(path, ascending: false)
                .order("id", ascending: true)
                .limit(limit)
                .execute()
                .value
            let clean = rows.filter { $0.url != nil }
            cache[k] = clean
            return clean
        } catch {
            return []
        }
    }
}

// MARK: - Archetype Detail Sheet

struct ArchetypeDetailSheet: View {
    let info: ArchetypeInfo
    /// Supplied by the presenting view so the reading cache is per-account.
    var userId: String? = nil

    @State private var personalBio: String? = nil
    @State private var loadingBio = false
    @State private var refs: [ArchetypeQuizImages.Ref] = []
    @State private var refsLoaded = false

    /// Accent is always derived from the archetype name so every surface
    /// (map pins, AR labels, this sheet) agrees on the same hue.
    private var accent: Color { AppColors.archetypeColor(for: info.name) }

    private static let tileSize = CGSize(width: 150, height: 200)

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: info.name.uppercased(),
                context: .sheet
            ) {
                AnyView(
                    Text(String(format: "%.0f%%", info.score * 100))
                        .font(.appMonospacedCaption(size: 14, weight: .bold))
                        .foregroundStyle(accent)
                )
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {

                    // ── TAGLINE + AFFINITY ───────────────────────
                    VStack(alignment: .leading, spacing: 10) {
                        Text(info.tagline.uppercased())
                            .font(.appCaptionBold)
                            .kerning(2)
                            .foregroundStyle(.secondary)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.08))
                                Rectangle()
                                    .fill(accent)
                                    .frame(width: geo.size.width * max(0, min(1, info.score)))
                            }
                        }
                        .frame(height: 3)
                    }
                    .padding(.horizontal, AppMetrics.hPad)
                    .padding(.top, 4)
                    .padding(.bottom, AppMetrics.sectionVPad)

                    // ── VISUAL REFERENCES (quiz deck) ────────────
                    referenceStrip
                        .padding(.bottom, AppMetrics.sectionVPad)

                    // ── DEFINITION + TAGS ────────────────────────
                    VStack(alignment: .leading, spacing: AppMetrics.labelGap) {
                        Text(info.coreConcept.withoutEmDashes)
                            .font(.appBody)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        FlowLayout(spacing: 6) {
                            ForEach(info.vibes, id: \.self) { vibe in
                                Text(vibe.uppercased())
                                    .font(.appCaptionBold)
                                    .kerning(1.2)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(accent, lineWidth: 1)
                                    )
                                    .foregroundStyle(accent)
                            }
                        }
                    }
                    .padding(.horizontal, AppMetrics.hPad)
                    .padding(.bottom, AppMetrics.sectionVPad)

                    // ── YOUR READING (short, personal) ───────────
                    if info.score > 0, personalBio != nil || loadingBio {
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("YOUR READING")
                                .font(.appCaptionBold)
                                .kerning(2)
                                .foregroundStyle(.secondary)
                            if let bio = personalBio {
                                Text(bio.withoutEmDashes)
                                    .font(.appBody)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text("...")
                                    .font(.appMonoFootnote)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, AppMetrics.hPad)
                        .padding(.vertical, AppMetrics.sectionVPad)
                    }

                    // ── CORE QUALITIES (open) ────────────────────
                    Divider()
                    CollapsibleSection(
                        label: "CORE QUALITIES",
                        trailing: "\(info.coreQualities.count)",
                        initiallyExpanded: true
                    ) {
                        VStack(alignment: .leading, spacing: AppMetrics.rowGap) {
                            ForEach(info.coreQualities.indices, id: \.self) { i in
                                let q = info.coreQualities[i]
                                HStack(alignment: .top, spacing: 0) {
                                    Text(String(format: "%02d", i + 1))
                                        .font(.appMonoFootnote)
                                        .foregroundStyle(.tertiary)
                                        .frame(width: AppMetrics.bulletGutter, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(q.title.uppercased())
                                            .font(.appCaptionBold)
                                            .kerning(1)
                                        Text(q.description.withoutEmDashes)
                                            .font(.appSubheadline)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }

                    // ── IN THE CITY (collapsed) ──────────────────
                    Divider()
                    CollapsibleSection(
                        label: "IN THE CITY",
                        trailing: "\(info.movements.count)",
                        initiallyExpanded: false
                    ) {
                        VStack(alignment: .leading, spacing: AppMetrics.rowGap) {
                            Text(info.urbanExpression.withoutEmDashes)
                                .font(.appBody)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            tagGroup(label: "MOVEMENTS", items: info.movements)
                        }
                    }
                    Divider()

                    Spacer().frame(height: AppMetrics.scrollBottomInset)
                }
            }
        }
        .terminalHeaderScreenChrome()
        .task(id: "refs-\(info.name)") {
            refs = await ArchetypeQuizImages.fetch(archetype: info.name)
            refsLoaded = true
        }
        .task(id: info.name) {
            guard info.score > 0 else { return }

            // Serve the cached reading with no network call and no loading
            // state unless the score has drifted past the threshold.
            if let userId,
               let cached = ArchetypeReadingCache.text(
                    userId: userId, archetype: info.name, score: info.score
               ) {
                personalBio = cached
                loadingBio = false
                return
            }

            loadingBio = true
            let prompt = """
            Write 2 sentences (max 40 words total) describing what it means that someone has \(Int(info.score * 100))% affinity \
            for \(info.name) architecture. Be personal and specific. Mention the \(info.vibes.prefix(3).joined(separator: ", ")) qualities \
            they're drawn to. Speak directly to them ("You are drawn to..."). Never use em dashes or en dashes; use commas or periods instead.
            """
            let generated = await KitAIService.generate(prompt: prompt, maxTokens: 100, temperature: 0.75)
            personalBio = generated
            loadingBio = false

            // A genuine regeneration replaces the entry and its stored score.
            if let userId, let generated, !generated.isEmpty {
                ArchetypeReadingCache.store(
                    generated, userId: userId, archetype: info.name, score: info.score
                )
            }
        }
    }

    // MARK: - Pieces

    @ViewBuilder
    private var referenceStrip: some View {
        if refsLoaded && refs.isEmpty {
            EmptyView()
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if refs.isEmpty {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.primary.opacity(0.06))
                                .frame(width: Self.tileSize.width, height: Self.tileSize.height)
                        }
                    } else {
                        ForEach(refs) { ref in
                            CachedAsyncImage(url: ref.url)
                                .frame(width: Self.tileSize.width, height: Self.tileSize.height)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                                )
                                .accessibilityLabel(ref.optionText ?? "\(info.name) reference")
                        }
                    }
                }
                .padding(.horizontal, AppMetrics.hPad)
            }
        }
    }

    private func tagGroup(label: String, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.appCaptionBold)
                .kerning(2)
                .foregroundStyle(.tertiary)
            FlowLayout(spacing: 6) {
                ForEach(items, id: \.self) { item in
                    Text(item)
                        .font(.appSubheadline)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.primary.opacity(0.06))
                        )
                        .foregroundStyle(.primary)
                }
            }
        }
    }
}

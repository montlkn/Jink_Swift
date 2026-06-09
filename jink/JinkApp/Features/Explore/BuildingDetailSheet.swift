import SwiftUI
import Supabase

// MARK: - Building Detail Sheet

struct BuildingDetailSheet: View {
    let building: Building
    let vm: ExploreViewModel
    /// Kit's per-pick component scores (merit / surprise / fame). Present
    /// when this building was opened from a Kit canon pick; nil otherwise.
    /// Drives the "Kit's read" line above the narrative.
    var kitComponents: KitCanonService.ScoreComponents? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var grokNarrative: String? = nil
    @State private var loadingNarrative = false
    @State private var showAddToList = false
    @State private var showAskMore = false
    @State private var userPhotoUrl: String? = nil
    @State private var redditPosts: [RedditPost] = []
    @State private var loadingReddit = false
    @State private var isSavedToList = false
    /// Phase 4.4 — the user's most recent saved conversation about this
    /// building, if any. Surfaced as a "YOUR FRAGMENT" card above the lore.
    @State private var priorConversation: SavedConversation? = nil
    @State private var showPriorConversation = false

    private var score: Double { vm.matchScore(for: building) }
    private var accentColor: Color { archetypeColor(for: building.primaryAesthetic ?? building.style) }

    private var displayName: String {
        guard let name = building.name, !name.isEmpty, name != "0" else {
            return building.address ?? "Unknown Building"
        }
        let cleaned = name.replacingOccurrences(of: "Court Name: ", with: "").replacingOccurrences(of: "Court Name:", with: "").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? (building.address ?? "Unknown Building") : cleaned
    }

    private var showAddressLine: Bool {
        let name = displayName
        return building.address != nil && name != building.address
    }

    /// "Also known as: X, Y" caption shown under the address. Aliases that
    /// duplicate the canonical name or address are filtered out so we don't
    /// echo what the user already sees above. Returns nil when there's
    /// nothing distinctive left to surface.
    private var aliasCaption: String? {
        guard let raw = building.colloquialNames, !raw.isEmpty else { return nil }
        let canonical: Set<String> = [
            displayName.lowercased(),
            (building.name ?? "").lowercased(),
            (building.address ?? "").lowercased()
        ]
        var seen = Set<String>()
        let filtered: [String] = raw.compactMap { alias in
            let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let key = trimmed.lowercased()
            guard !canonical.contains(key) else { return nil }
            guard seen.insert(key).inserted else { return nil }
            return trimmed
        }
        guard !filtered.isEmpty else { return nil }
        return "Also: " + filtered.joined(separator: ", ")
    }

    private var cleanYear: String? {
        guard let raw = building.yearBuilt, !raw.isEmpty, raw != "0" else { return nil }
        if let d = Double(raw), d > 1000 { return String(Int(d)) }
        return raw
    }

    private var headerTitle: String {
        if let dominant = building.aestheticProfile?.dominant?.name { return dominant }
        if let primary = building.primaryAesthetic, primary != "0" && !primary.isEmpty { return primary }
        if let style = building.style, style != "0" && !style.isEmpty { return style }
        return "Building"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // ── Header (Category) ────────────────────────
                HStack {
                    HStack(spacing: 6) {
                        Circle().fill(accentColor).frame(width: 8, height: 8)
                        Text(headerTitle.titleCasedFact().uppercased())
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .foregroundStyle(accentColor)
                    }
                    Spacer()
                }

                // ── Title & Thumbnail Row ─────────────────────────────
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayName)
                            .font(.appTitle2)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        if showAddressLine, let address = building.address {
                            Text(address)
                                .font(.appSubheadline)
                                .foregroundStyle(.secondary)
                        }
                        // Curated colloquial names (e.g. "Jenga Tower" /
                        // "56 Leonard"). Aliases are deduped against the
                        // canonical name + address so we don't echo what
                        // the user already sees above.
                        if let aliasLine = aliasCaption {
                            Text(aliasLine)
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                        }
                    }
                    Spacer()
                    
                    // Thumbnail — user photo first, then BuildingImageProvider
                    // (Apple Look Around → R2). All cache-deduped session-wide.
                    let userUrl = userPhotoUrl.flatMap { URL(string: $0) }
                    Group {
                        if let userUrl {
                            CachedFirstAvailableImage(urls: [userUrl], contentMode: .fill) {
                                LookAroundThumb(bin: building.bin, name: building.name, address: building.address, borough: building.borough, lat: building.latitude, lng: building.longitude)
                            }
                        } else {
                            LookAroundThumb(bin: building.bin, name: building.name, address: building.address, borough: building.borough, lat: building.latitude, lng: building.longitude)
                        }
                    }
                    .frame(width: 65, height: 65)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
                }

                // ── Meta grid ────────────────────────────────────────
                let facts: [(String, String)] = [
                    ("BUILT", cleanYear),
                    ("ARCHITECT", building.architect),
                    ("STYLE", building.style ?? building.secondaryAesthetic),
                    ("MATERIALS", building.materials),
                    ("USE", building.use),
                    ("BOROUGH", building.borough),
                    ("LANDMARK", building.landmark),
                    ("HISTORIC DISTRICT", building.historicDistrict),
                ].compactMap { label, val -> (String, String)? in
                    guard let v = val else { return nil }
                    let trimmed = v.trimmingCharacters(in: .whitespaces)
                    let lower = trimmed.lowercased()
                    if trimmed.isEmpty || lower == "0" || lower == "unknown" || lower == "nd"
                        || lower == "not determined" || lower == "n/a" || lower == "none" {
                        return nil
                    }
                    return (label, trimmed)
                }

                VStack(spacing: 0) {
                    ForEach(Array(facts.enumerated()), id: \.offset) { i, fact in
                        MetaRow(label: fact.0, value: fact.1)
                        if i < facts.count - 1 { Divider().opacity(0.2) }
                    }
                }
                .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))

                // ── Kit's read (deterministic, no LLM) ──────────────────
                if let line = kitComponents?.kitReadLine(for: building) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Kit's read —")
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .foregroundStyle(accentColor)
                        Text(line)
                            .font(.appCallout.italic())
                            .foregroundStyle(.primary.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                }

                // ── Your Passage (most recent saved chat about this building) ───
                if let convo = priorConversation {
                    PriorFragmentCard(
                        conversation: convo,
                        accent: accentColor,
                        onTap: { showPriorConversation = true }
                    )
                    .padding(.top, 4)
                }

                // ── Lore (Grok narrative — single source of truth) ───
                VStack(alignment: .leading, spacing: 10) {
                    if loadingNarrative {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(0..<3, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color.primary.opacity(0.1))
                                    .frame(height: 14)
                                    .frame(maxWidth: .infinity)
                            }
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.primary.opacity(0.1))
                                .frame(height: 14)
                                .frame(maxWidth: UIScreen.main.bounds.width * 0.6, alignment: .leading)
                        }
                        .redacted(reason: .placeholder)
                    } else if let narrative = grokNarrative {
                        let parts = NarrativeParser.split(narrative)
                        let paragraphs = narrativeParagraphs(parts.prose)
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, para in
                                Text(narrativeAttributed(para))
                                    .font(.appBody)
                                    .lineSpacing(4)
                                    .foregroundStyle(.primary.opacity(0.85))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if !parts.sources.isEmpty {
                            SourcesDisclosure(sources: parts.sources)
                        }
                    } else {
                        Text("Kit doesn't have anything on this one yet.")
                            .font(.appBody)
                            .foregroundStyle(.secondary)
                    }
                }

                // ── Match score ──────────────────────────────────────
                if !vm.userAestheticVector.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("MATCH")
                                .font(.appMonospacedCaption(size: 10, weight: .bold))
                                .foregroundStyle(accentColor)
                            Spacer()
                            Text("\(Int(score * 100))%")
                                .font(.appFootnoteBold)
                                .foregroundStyle(accentColor)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3).fill(Color(.systemGray5)).frame(height: 5)
                                RoundedRectangle(cornerRadius: 3).fill(accentColor)
                                    .frame(width: geo.size.width * score, height: 5)
                            }
                        }
                        .frame(height: 5)
                        if !topArchetypeNames.isEmpty {
                            Text("Reads \(topArchetypeNames) — your lens")
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                
                // ── Archival Photos ──────────────────────────────────
                if building.name != nil || (building.bbl != nil && !building.bbl!.isEmpty) {
                    ArchivalPhotoSection(building: building)
                }

                // ── Reddit Discussion ─────────────────────────────────
                if loadingReddit {
                    HStack(spacing: 8) {
                        ProgressView().scaleEffect(0.75)
                        Text("Reading…")
                            .font(.appSubheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if !redditPosts.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.appMicro)
                                .foregroundStyle(Color(hex: "#FF4500"))
                            Text("ON REDDIT")
                                .font(.appMonospacedCaption(size: 10, weight: .bold))
                                .foregroundStyle(Color(hex: "#FF4500"))
                        }
                        VStack(spacing: 0) {
                            ForEach(redditPosts.prefix(5)) { post in
                                Link(destination: post.url) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text("r/\(post.subreddit)")
                                                .font(.appMonospacedCaption(size: 10, weight: .semibold))
                                                .foregroundStyle(Color(hex: "#FF4500"))
                                            Spacer()
                                            HStack(spacing: 3) {
                                                Image(systemName: "arrow.up")
                                                    .font(.appMicro)
                                                Text("\(post.score)")
                                                    .font(.appMicroMedium)
                                            }
                                            .foregroundStyle(.secondary)
                                        }
                                        Text(post.title)
                                            .font(.appFootnoteMedium)
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        if !post.body.isEmpty {
                                            Text(post.body)
                                                .font(.appCaption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                }
                                .buttonStyle(.plain)

                                if post.id != redditPosts.prefix(5).last?.id {
                                    Divider().opacity(0.2)
                                }
                            }
                        }
                        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
                    }
                }

                // ── Action row ───────────────────────────────────────
                let isWishlisted = WishlistService.shared.wishlistedBins.contains(
                    building.bin.replacingOccurrences(of: ".0", with: "")
                )
                HStack(spacing: 10) {
                    // Ask More
                    Button { showAskMore = true } label: {
                        actionCell(
                            icon: "sparkles",
                            label: "Ask Kit",
                            fg: AppColors.accent,
                            bg: AppColors.accent.opacity(0.10)
                        )
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppColors.accent.opacity(0.25), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .sheet(isPresented: $showAskMore) {
                        AskMoreSheet(context: .building(
                            name: building.displayName,
                            address: building.address ?? "",
                            year: building.yearBuilt,
                            architect: building.architect,
                            style: building.style,
                            description: grokNarrative
                        ))
                        .environment(appState)
                    }

                    // Want to Visit
                    Button {
                        guard let userId = appState.currentUser?.id.uuidString else { return }
                        Task { await WishlistService.shared.toggle(building: building, userId: userId) }
                    } label: {
                        actionCell(
                            icon: isWishlisted ? "star.fill" : "star",
                            label: isWishlisted ? "Saved" : "Want to see",
                            fg: isWishlisted ? accentColor : .primary,
                            bg: isWishlisted ? accentColor.opacity(0.15) : Color(.systemGray5)
                        )
                    }
                    .buttonStyle(.plain)

                    // Save to List
                    Button { showAddToList = true } label: {
                        actionCell(
                            icon: isSavedToList ? "bookmark.fill" : "bookmark",
                            label: isSavedToList ? "Saved" : "Save List",
                            fg: .primary,
                            bg: Color(.systemGray5)
                        )
                    }
                    .buttonStyle(.plain)
                    .sheet(isPresented: $showAddToList) {
                        AddToListSheet(
                            bin: building.bin,
                            buildingName: building.displayName,
                            address: building.address ?? "",
                            aestheticVector: building.aestheticProfile.map { p in
                                Dictionary(uniqueKeysWithValues: p.all.map { ($0.name.lowercased(), $0.score) })
                            }
                        )
                        .environment(appState)
                    }
                    .onAppear { checkSavedState() }
                    .onChange(of: showAddToList) { _, _ in checkSavedState() }

                    // Directions
                    if let lat = building.latitude, let lng = building.longitude {
                        Button {
                            if let url = URL(string: "maps://?daddr=\(lat),\(lng)&dirflg=w") {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            actionCell(
                                icon: "arrow.triangle.turn.up.right.circle.fill",
                                label: "Directions",
                                fg: .white,
                                bg: accentColor
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                
                Spacer(minLength: 40)
            }
            .padding(22)
        }
        .task(id: building.bin) {
            if let userId = appState.currentUser?.id.uuidString {
                await fetchUserPhotoUrl(userId: userId)
                priorConversation = await SavedConversationBinsService.fetchMostRecent(
                    forBin: building.bin, userId: userId
                )
            }
            loadingNarrative = true
            grokNarrative = await BuildingNarrativeService.fetch(
                for: building,
                mood: appState.activeMood,
                userId: appState.currentUser?.id.uuidString
            )
            loadingNarrative = false
            let hasRealName = building.name.map { !$0.isEmpty && $0 != "0" && $0 != "Building" } ?? false
            if hasRealName {
                loadingReddit = true
                redditPosts = await LoreService.shared.fetchRedditPosts(for: building)
                loadingReddit = false
            }
        }
        .sheet(isPresented: $showPriorConversation) {
            if let convo = priorConversation {
                NavigationStack {
                    SavedConversationDetailView(conversation: convo)
                }
            }
        }
    }

    private func fetchUserPhotoUrl(userId: String) async {
        struct ScanRow: Decodable {
            let userPhotoUrl: String?
            enum CodingKeys: String, CodingKey { case userPhotoUrl = "user_photo_url" }
        }
        let cleanBin = building.bin.replacingOccurrences(of: ".0", with: "")
        let rows: [ScanRow]? = try? await SupabaseService.shared.buildingsClient
            .from("scans")
            .select("user_photo_url")
            .eq("user_id", value: userId)
            .eq("confirmed_bin", value: cleanBin)
            .not("user_photo_url", operator: .is, value: "null")
            .order("created_at", ascending: false)
            .limit(1)
            .execute()
            .value
        let url = rows?.first?.userPhotoUrl
        userPhotoUrl = url?.contains("/scans/") == true ? nil : url
    }

    private func checkSavedState() {
        isSavedToList = ListStorageService.shared.getAllLists().contains { list in
            ListStorageService.shared.getBuildings(for: list.id).contains { $0.bin == building.bin }
        }
    }

    private var topArchetypeNames: String {
        vm.userAestheticVector.sorted { $0.value > $1.value }.prefix(2).map { $0.key.capitalized }.joined(separator: " & ")
    }

    @ViewBuilder
    private func actionCell(icon: String, label: String, fg: Color, bg: Color) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
            Text(label)
                .font(.appCaption)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
        .foregroundStyle(fg)
        .background(bg, in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - Meta Row

struct MetaRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label).font(.appMonospacedCaption(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
            Text(value.titleCasedFact()).font(.appFootnoteMedium).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(.horizontal, 14).padding(.vertical, 10)
    }
}

// MARK: - Title casing for structured fields
//
// Building-DB values arrive in mixed conventions ("postmodern", "LIMESTONE",
// "MN", "LPC_LANDMARK") because the source table mixes scraped corpora.
// `titleCasedFact()` normalises them for display while leaving acronyms and
// codes alone. Used by MetaRow above and any other surface that renders
// raw building fields. Add new exception strings here as they come up.

extension String {
    /// Borough codes get expanded to full names so the user reads
    /// "Manhattan" instead of "MN" in the detail sheet.
    private static let boroughCodeMap: [String: String] = [
        "MN": "Manhattan",
        "BK": "Brooklyn",
        "BX": "Bronx",
        "QN": "Queens",
        "SI": "Staten Island"
    ]
    /// Values that should pass through untouched (acronyms / codes).
    private static let titleCaseExceptions: Set<String> = [
        "NYC", "USA", "NRHP", "LPC_LANDMARK", "NYC_LPC"
    ]

    func titleCasedFact() -> String {
        let trimmed = self.trimmingCharacters(in: .whitespaces)
        let upper = trimmed.uppercased()

        if let expanded = Self.boroughCodeMap[upper] { return expanded }
        if Self.titleCaseExceptions.contains(upper) { return trimmed }
        // All-caps + underscore looks like a code (e.g. LPC_LANDMARK).
        if trimmed.contains("_") && trimmed == upper { return trimmed }

        // Capitalise each whitespace-separated word, then each hyphen-separated
        // sub-segment within a word, so `free-standing house` becomes
        // `Free-Standing House` rather than `Free-standing house`.
        return trimmed
            .split(whereSeparator: { $0.isWhitespace })
            .map { word -> String in
                word.split(separator: "-", omittingEmptySubsequences: false)
                    .map { seg -> String in
                        let lower = seg.lowercased()
                        guard let f = lower.first else { return String(lower) }
                        return String(f).uppercased() + lower.dropFirst()
                    }
                    .joined(separator: "-")
            }
            .joined(separator: " ")
    }
}

// MARK: - Prior Fragment Card (Phase 4.4)

/// Surfaces the user's most recent saved conversation about this building.
/// Visual language matches the Passages `FragmentCard` so the saved-chat
/// surface reads as one consistent annotation layer across the app.
private struct PriorFragmentCard: View {
    let conversation: SavedConversation
    let accent: Color
    let onTap: () -> Void

    private var quote: String {
        if let q = conversation.pullQuote,
           !q.trimmingCharacters(in: .whitespaces).isEmpty {
            return q
        }
        let lastAssistant = conversation.messages
            .reversed()
            .first(where: { $0["role"] == "assistant" })?["content"] ?? ""
        return PullQuoteService.heuristic(from: lastAssistant) ?? "—"
    }

    private var dateLine: String {
        conversation.createdAt.formatted(.dateTime.month(.abbreviated).day().year())
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(accent)
                        .frame(width: 5, height: 5)
                    Text("YOUR PASSAGE")
                        .font(.appMonospacedCaption(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(dateLine.uppercased())
                        .font(.appMonospacedCaption(size: 10))
                        .foregroundStyle(.tertiary)
                }

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "quote.opening")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.top, 3)
                    Text(quote)
                        .font(.appBody.italic())
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }
}


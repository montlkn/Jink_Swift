import SwiftUI
import Supabase
import CoreLocation

// MARK: - Building Detail Sheet
//
// Visual language: "Dossier" — a tactical close-read of a building rendered as
// an archive index card. Hard ink rules (Color.primary hairlines) carry the
// section rhythm, metadata is a monospaced dotted-leader ledger, and the chrome
// borrows the terminal register of `TerminalHeader`. SF Symbols are replaced by
// bespoke `Shape` glyphs (see DossierGlyphs). Narrative body stays clean Atkinson
// for readability — loud in the chrome, calm in the prose.

struct BuildingDetailSheet: View {
    /// The Building handed in by whatever opened the sheet. Depending on the
    /// entry path this can be PARTIAL — a map pin from canon carries architect,
    /// but a search-suggestion placeholder hardcodes architect/year/materials to
    /// nil, and the nearby_buildings RPC sometimes times out and falls back to a
    /// thin row. So we never read `inputBuilding` directly for display; we
    /// hydrate the full row by BIN on appear (see `hydrated` / `building`).
    let inputBuilding: Building
    let vm: ExploreViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService

    /// Full building row fetched by BIN once the sheet opens. Until it lands we
    /// fall back to whatever the caller passed. This is the single fix for
    /// architect=nil / disappearing ledger rows / wrong hero image across ALL
    /// entry paths — the sheet always renders the complete record.
    @State private var hydrated: Building? = nil
    /// The building the whole view reads from — hydrated row when available.
    private var building: Building { hydrated ?? inputBuilding }

    @State private var grokNarrative: String? = nil
    @State private var loadingNarrative = false
    @State private var showAddToList = false
    @State private var showAskMore = false
    @State private var userPhotoUrl: String? = nil
    @State private var redditPosts: [RedditPost] = []
    @State private var loadingReddit = false
    @State private var isSavedToList = false
    @State private var priorConversation: SavedConversation? = nil
    @State private var showPriorConversation = false
    @State private var showAllMeta = false
    @State private var loreExpanded = true
    @State private var showVerifyScan = false

    private var score: Double { vm.matchScore(for: building) }
    private var accentColor: Color { archetypeColor(for: building.primaryAesthetic ?? building.style) }

    /// Distance from the user to this building, in metres. Nil if either
    /// location is unavailable.
    private var distanceToBuildingM: Double? {
        guard let lat = building.latitude, let lng = building.longitude,
              let userLoc = locationService.smoothedLocation ?? locationService.location else { return nil }
        let buildingCoord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
        return userLoc.coordinate.distance(to: buildingCoord)
    }

    /// Same proximity gate WalkNavView uses for its AR verify prompt.
    private let verifyProximityThresholdM: Double = 150

    private var canVerify: Bool {
        guard let dist = distanceToBuildingM else { return false }
        return dist <= verifyProximityThresholdM
    }

    private var verifyDistanceLabel: String {
        guard let dist = distanceToBuildingM else { return "VERIFY" }
        if dist >= 1000 { return String(format: "%.1fKM AWAY", dist / 1000) }
        return "\(Int(dist))M AWAY"
    }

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

    /// The archetype label shown in the badge, normalised for human display
    /// (DECO_MODERN → Deco Modern).
    private var badgeLabel: String { headerTitle.styleDisplayLabel() }

    /// Architect + subject for the `/facade` Worker citation fallback. Only
    /// non-nil when we have an architect to search and a building name/address
    /// to disambiguate — otherwise the Worker query has nothing to match.
    /// Build the `/facade` citation hint. Prefers the DB `architect` column but
    /// falls back to `fallbackArchitect` (parsed from the narrative's FACTS:
    /// trailer) when the column is null — so a building whose architect is only
    /// named in prose still gets the firm-page fallback citation.
    private func facadeHint(fallbackArchitect: String? = nil) -> (architect: String, subject: String)? {
        var architect = (building.architect ?? "").trimmingCharacters(in: .whitespaces)
        let lower = architect.lowercased()
        if architect.isEmpty || lower == "unknown" || architect == "0" {
            architect = (fallbackArchitect ?? "").trimmingCharacters(in: .whitespaces)
        }
        guard !architect.isEmpty, architect.lowercased() != "unknown", architect != "0" else { return nil }
        let subject: String = {
            if let n = building.name, !n.isEmpty, n != "0" { return n }
            return building.address ?? ""
        }()
        guard !subject.isEmpty else { return nil }
        return (architect, subject)
    }

    // ── Metadata ledger ───────────────────────────────────────────────
    // STYLE is dropped when it merely echoes the archetype badge above it.

    private var priorityFacts: [(String, String)] {
        let styleVal = building.style ?? building.secondaryAesthetic
        let styleEchoesBadge = (styleVal?.styleDisplayLabel().lowercased() == badgeLabel.lowercased())
        return [
            ("BUILT", cleanYear),
            ("ARCHITECT", building.architect),
            (styleEchoesBadge ? nil : "STYLE", styleEchoesBadge ? nil : styleVal),
        ].compactMap { label, val -> (String, String)? in
            guard let label, let v = val else { return nil }
            let t = v.trimmingCharacters(in: .whitespaces)
            let l = t.lowercased()
            guard !t.isEmpty, l != "0", l != "unknown", l != "nd",
                  l != "not determined", l != "n/a", l != "none" else { return nil }
            return (label, t.styleDisplayLabel())
        }
    }

    private var expandedFacts: [(String, String)] {
        [
            ("MATERIALS", building.materials?.titleCasedFact()),
            ("USE", building.use?.titleCasedFact()),
            ("BOROUGH", building.borough?.titleCasedFact()),
            ("LANDMARK", building.landmark?.landmarkStatusLabel()),
            ("HISTORIC DIST.", building.historicDistrict?.titleCasedFact()),
        ].compactMap { label, val -> (String, String)? in
            guard let v = val else { return nil }
            let t = v.trimmingCharacters(in: .whitespaces)
            let l = t.lowercased()
            guard !t.isEmpty, l != "0", l != "unknown", l != "nd",
                  l != "not determined", l != "n/a", l != "none" else { return nil }
            return (label, t)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {

                // ── Hero plate ───────────────────────────────────────────
                heroImage
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .clipped()
                Rectangle().fill(Color.primary).frame(height: 2)  // hard plate rule

                VStack(alignment: .leading, spacing: 14) {

                    // ── Archetype mark + match datum ─────────────────────
                    HStack(alignment: .center, spacing: 8) {
                        Rectangle()
                            .fill(accentColor)
                            .frame(width: 10, height: 10)
                        Text(badgeLabel.uppercased())
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .tracking(1.5)
                            .foregroundStyle(accentColor)
                        Spacer()
                        if !vm.userAestheticVector.isEmpty {
                            Text("\(Int(score * 100))% MATCH")
                                .font(.appMonospacedCaption(size: 11, weight: .semibold))
                                .tracking(1)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)

                    // ── Title block (punk: tight, large, heavy rule) ─────
                    VStack(alignment: .leading, spacing: 3) {
                        Text(displayName)
                            .font(.appTitle2)
                            .tracking(-0.5)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        if showAddressLine, let address = building.address {
                            Text(address.uppercased())
                                .font(.appMonospacedCaption(size: 11, weight: .regular))
                                .tracking(0.5)
                                .foregroundStyle(.secondary)
                        }
                        if let aliasLine = aliasCaption {
                            Text(aliasLine)
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                        }
                    }

                    // ── Metadata ledger ──────────────────────────────────
                    if !priorityFacts.isEmpty {
                        sectionRule
                        metadataLedger
                    }

                    // ── Prior passage ────────────────────────────────────
                    if let convo = priorConversation {
                        sectionRule
                        PriorFragmentCard(
                            conversation: convo,
                            accent: accentColor,
                            onTap: { showPriorConversation = true }
                        )
                    }

                    // ── Lore narrative ───────────────────────────────────
                    sectionRule
                    narrativeSection

                    // ── Archival Photos ──────────────────────────────────
                    if building.name != nil || (building.bbl != nil && !building.bbl!.isEmpty) {
                        sectionRule
                        ArchivalPhotoSection(building: building)
                    }

                    // ── Reddit Discussion ────────────────────────────────
                    if !redditPosts.isEmpty {
                        sectionRule
                        redditSection
                    }

                    // ── Actions ──────────────────────────────────────────
                    sectionRule
                    actionSection

                    Spacer(minLength: 40)
                }
                .padding(.horizontal, 22)
                .padding(.top, 16)
            }
        }
        .task(id: inputBuilding.bin) {
            // Hydrate the FULL building row by BIN before anything else reads it.
            // The caller's Building may be a thin placeholder (architect/year/
            // materials nil) — without this the ledger drops rows and the image
            // resolver skips the architect-site tier. BuildingCacheService.fetch
            // returns the complete row (and caches it). Only replace when the
            // fetch actually enriches (keeps the caller's value if fetch fails).
            if let full = await BuildingCacheService.shared.fetchFull(bin: inputBuilding.bin) {
                hydrated = full
                print("[JINKDIAG] hydrated bin=\(full.bin) architect=\(full.architect ?? "nil") year=\(full.yearBuilt ?? "nil")")
            } else {
                print("[JINKDIAG] hydrate MISS bin=\(inputBuilding.bin) — kept caller building")
            }

            if let userId = appState.currentUser?.id.uuidString {
                await fetchUserPhotoUrl(userId: userId)
                priorConversation = await SavedConversationBinsService.fetchMostRecent(
                    forBin: building.bin, userId: userId
                )
            }
            loadingNarrative = true
            grokNarrative = await BuildingNarrativeService.fetch(
                for: building,
                aesthetic: appState.aestheticProfile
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
        .fullScreenCover(isPresented: $showVerifyScan) {
            ScanView(showDismissButton: true, onVerified: { match in
                Task {
                    guard let userId = appState.currentUser?.id.uuidString else { return }
                    await ProgressService.shared.processScan(userId: userId, match: match)
                    await MainActor.run {
                        appState.passportRefreshTrigger += 1
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        showVerifyScan = false
                    }
                }
            })
            .environment(appState)
            .environment(locationService)
        }
    }

    // MARK: - Section rule (hard ink hairline)

    private var sectionRule: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.85))
            .frame(height: 1)
            .padding(.vertical, 2)
    }

    private func eyebrow(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.appMonospacedCaption(size: 10, weight: .bold))
            .tracking(2)
            .foregroundStyle(.secondary)
    }

    // MARK: - Hero image

    @ViewBuilder
    private var heroImage: some View {
        let userUrl = userPhotoUrl.flatMap { URL(string: $0) }
        if let userUrl {
            CachedFirstAvailableImage(urls: [userUrl], contentMode: .fill) {
                LookAroundThumb(bin: building.bin, name: building.name, address: building.address, borough: building.borough, lat: building.latitude, lng: building.longitude, architect: building.architect)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            LookAroundThumb(bin: building.bin, name: building.name, address: building.address, borough: building.borough, lat: building.latitude, lng: building.longitude, architect: building.architect)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Metadata ledger

    private var metadataLedger: some View {
        let rows = showAllMeta ? priorityFacts + expandedFacts : priorityFacts
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(rows, id: \.0) { label, value in
                LedgerRow(label: label, value: value)
            }
            if !expandedFacts.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { showAllMeta.toggle() }
                } label: {
                    Text(showAllMeta ? "[ − LESS ]" : "[ + MORE ]")
                        .font(.appMonospacedCaption(size: 10, weight: .semibold))
                        .tracking(1)
                        .foregroundStyle(accentColor)
                }
                .buttonStyle(.plain)
                .padding(.top, 1)
            }
        }
    }

    // MARK: - Narrative

    private var narrativeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if loadingNarrative {
                eyebrow("Lore")
                KitLoadingView(accentColor: accentColor)
            } else if let narrative = grokNarrative {
                // Tappable "LORE" eyebrow with a [ − ]/[ + ] collapse toggle.
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { loreExpanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        eyebrow("Lore")
                        Text(loreExpanded ? "[ − ]" : "[ + ]")
                            .font(.appMonospacedCaption(size: 10, weight: .semibold))
                            .tracking(1)
                            .foregroundStyle(accentColor)
                        Spacer()
                    }
                }
                .buttonStyle(.plain)

                let parts = NarrativeParser.split(narrative)
                if loreExpanded {
                    let paragraphs = narrativeParagraphs(parts.prose)
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, para in
                            Text(narrativeAttributed(para))
                                .font(.appBody)
                                .lineSpacing(4)
                                .foregroundStyle(.primary.opacity(0.88))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                SourcesDisclosure(
                    sources: parts.sources,
                    facadeHint: facadeHint(fallbackArchitect: parts.facts["architect"]),
                    subject: building.displayName,
                    accent: accentColor
                )
            } else {
                eyebrow("Lore")
                Text("Kit doesn't have anything on this one yet.")
                    .font(.appBody)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Reddit

    private var redditSection: some View {
        DisclosureGroup {
            VStack(spacing: 0) {
                ForEach(Array(redditPosts.prefix(5).enumerated()), id: \.element.id) { idx, post in
                    Link(destination: post.url) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text("r/\(post.subreddit)")
                                    .font(.appMonospacedCaption(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                HStack(spacing: 3) {
                                    DossierGlyphs.Caret()
                                        .stroke(Color.secondary, lineWidth: 1.3)
                                        .frame(width: 8, height: 6)
                                    Text("\(post.score)")
                                        .font(.appMicroMedium)
                                        .foregroundStyle(.secondary)
                                }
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
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)

                    if idx < min(redditPosts.count, 5) - 1 {
                        Rectangle().fill(Color.primary.opacity(0.15)).frame(height: 1)
                    }
                }
            }
            .padding(.top, 6)
        } label: {
            eyebrow("On Reddit")
        }
        .tint(.secondary)
    }

    // MARK: - Actions

    @ViewBuilder
    private var actionSection: some View {
        let isWishlisted = WishlistService.shared.wishlistedBins.contains(
            building.bin.replacingOccurrences(of: ".0", with: "")
        )
        VStack(spacing: 14) {
            // Utility strip — bespoke glyphs + mono labels, ink-rule separators
            HStack(spacing: 0) {
                utilityButton(
                    glyph: AnyView(DossierGlyphs.Diamond(filled: isWishlisted)
                        .frame(width: 16, height: 16)),
                    label: isWishlisted ? "SAVED" : "WANT",
                    active: isWishlisted
                ) {
                    guard let userId = appState.currentUser?.id.uuidString else { return }
                    Task { await WishlistService.shared.toggle(building: building, userId: userId) }
                }

                utilityDivider

                utilityButton(
                    glyph: AnyView(DossierGlyphs.Postmark(stamped: isSavedToList)
                        .frame(width: 16, height: 16)),
                    label: isSavedToList ? "IN LIST" : "SAVE",
                    active: isSavedToList
                ) { showAddToList = true }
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

                if let lat = building.latitude, let lng = building.longitude {
                    utilityDivider
                    utilityButton(
                        glyph: AnyView(DossierGlyphs.Route()
                            .stroke(Color.primary, lineWidth: 1.6)
                            .frame(width: 16, height: 16)),
                        label: "ROUTE",
                        active: false
                    ) {
                        if let url = URL(string: "maps://?daddr=\(lat),\(lng)&dirflg=w") {
                            UIApplication.shared.open(url)
                        }
                    }
                }

                if building.latitude != nil, building.longitude != nil {
                    utilityDivider
                    utilityButton(
                        glyph: AnyView(DossierGlyphs.Crosshair()
                            .stroke(Color.primary, lineWidth: 1.6)
                            .frame(width: 16, height: 16)),
                        label: canVerify ? "VERIFY" : verifyDistanceLabel,
                        active: false,
                        disabled: !canVerify
                    ) {
                        showVerifyScan = true
                    }
                }
            }
            .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))

            // Ask Kit — the one inked block on the page
            Button { showAskMore = true } label: {
                HStack(spacing: 8) {
                    DossierGlyphs.Spark()
                        .fill(Color.white)
                        .frame(width: 15, height: 15)
                    Text("ASK KIT")
                        .font(.appMonospacedCaption(size: 15, weight: .bold))
                        .tracking(2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .foregroundStyle(.white)
                .background(AppColors.accent)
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
        }
    }

    private var utilityDivider: some View {
        Rectangle().fill(Color.primary.opacity(0.85)).frame(width: 1)
    }

    @ViewBuilder
    private func utilityButton(glyph: AnyView, label: String, active: Bool, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                glyph
                    .foregroundStyle(active ? accentColor : .primary)
                Text(label)
                    .font(.appMonospacedCaption(size: 10, weight: .semibold))
                    .tracking(1)
                    .lineLimit(1)
                    .foregroundStyle(active ? accentColor : .primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(active ? accentColor.opacity(0.07) : Color.clear)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }

    // MARK: - Helpers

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
}

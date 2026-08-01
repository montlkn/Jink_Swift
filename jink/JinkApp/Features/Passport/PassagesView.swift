import SwiftUI
import Supabase
import Auth
import PostgREST
import CoreLocation

struct PassagesView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var count: Int = 0

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: "Passages",
                    count: count,
                    backAction: { dismiss() }
                )

                ConvosTabView(count: $count)
                    .environment(appState)
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
    }
}

// MARK: - Convos Tab

private struct ConvosTabView: View {
    @Binding var count: Int
    @Environment(AppState.self) private var appState
    @State private var conversations: [SavedConversation] = []
    @State private var isLoading = false
    @State private var query = ""
    /// Clean BIN -> building coordinate, resolved from the buildings DB. Passages
    /// carry no coordinate of their own, so location comes from their building.
    @State private var binCoordinates: [String: CLLocationCoordinate2D] = [:]
    /// Normalised context subtitle (the address the passage was saved against)
    /// -> building coordinate. Only `context_type == "building"` rows ever get a
    /// BIN, and legacy rows can miss it too, so the address is the second key.
    @State private var addressCoordinates: [String: CLLocationCoordinate2D] = [:]

    var body: some View {
        Group {
            if isLoading && conversations.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if conversations.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10, pinnedViews: []) {
                        if conversations.count > 5 {
                            PassageSearchField(text: $query)
                                .padding(.bottom, 4)
                        }

                        if filtered.isEmpty {
                            Text("No passage matches “\(query)”.")
                                .font(.appBody)
                                .foregroundStyle(AppColors.ink.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 60)
                        }

                        ForEach(clusters) { cluster in
                            Section {
                                ForEach(cluster.conversations) { convo in
                                    NavigationLink {
                                        SavedConversationDetailView(conversation: convo)
                                    } label: {
                                        PassageCard(conversation: convo)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button(role: .destructive) { delete(convo) } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                }
                            } header: {
                                VStack(alignment: .leading, spacing: 4) {
                                    DossierSectionLabel(text: cluster.headerLabel)
                                    Text(cluster.secondaryLine)
                                        .font(.appMonospacedCaption(size: 10))
                                        .foregroundStyle(AppColors.ink.tertiary)
                                }
                                .padding(.top, 18)
                                .padding(.bottom, 6)
                            }
                        }
                        Color.clear.frame(height: 40)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                }
                .refreshable { await loadConversations() }
            }
        }
        .task { await loadConversations() }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "quote.opening")
                .font(.appLargeTitle)
                .foregroundStyle(AppColors.ink.tertiary)
            Text("Nothing kept here yet.")
                .font(.appBody)
                .foregroundStyle(AppColors.ink.secondary)
            Text("Ask Kit about a building, then keep the answer. It lands here, filed by where you were standing.")
                .font(.appCaption)
                .foregroundStyle(AppColors.ink.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // Search across subject, question and answer so a passage is findable by
    // whatever the user remembers about it.
    private var filtered: [SavedConversation] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return conversations }
        return conversations.filter { convo in
            if convo.contextTitle.lowercased().contains(q) { return true }
            if convo.neighborhood?.lowercased().contains(q) == true { return true }
            return convo.messages.contains { ($0["content"] ?? "").lowercased().contains(q) }
        }
    }

    /// Greedy proximity clustering: a passage joins the nearest cluster whose
    /// running centroid is within `PassageCluster.radiusMeters`, otherwise it
    /// seeds a new one. Distances come from CLLocation, never degree math.
    private var clusters: [PassageCluster] {
        var located: [(convo: SavedConversation, coord: CLLocationCoordinate2D)] = []
        var unlocated: [SavedConversation] = []
        for convo in filtered {
            if let coord = coordinate(for: convo) {
                located.append((convo, coord))
            } else {
                unlocated.append(convo)
            }
        }

        var centroids: [CLLocationCoordinate2D] = []
        var sums: [(lat: Double, lng: Double)] = []
        var members: [[SavedConversation]] = []

        for entry in located {
            let here = CLLocation(latitude: entry.coord.latitude, longitude: entry.coord.longitude)
            var bestIndex: Int? = nil
            var bestDistance = PassageCluster.radiusMeters
            for (i, c) in centroids.enumerated() {
                let d = here.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
                if d <= bestDistance {
                    bestDistance = d
                    bestIndex = i
                }
            }
            if let i = bestIndex {
                members[i].append(entry.convo)
                sums[i].lat += entry.coord.latitude
                sums[i].lng += entry.coord.longitude
                let n = Double(members[i].count)
                centroids[i] = CLLocationCoordinate2D(latitude: sums[i].lat / n, longitude: sums[i].lng / n)
            } else {
                centroids.append(entry.coord)
                sums.append((entry.coord.latitude, entry.coord.longitude))
                members.append([entry.convo])
            }
        }

        var out: [PassageCluster] = centroids.indices.map { i in
            PassageCluster(centroid: centroids[i], conversations: members[i])
        }
        out.sort {
            ($0.conversations.map(\.createdAt).max() ?? .distantPast) >
            ($1.conversations.map(\.createdAt).max() ?? .distantPast)
        }

        // Passages we could not put on the map still know *where* they were
        // saved when they carry a neighborhood. Group those by name rather
        // than dumping every one of them into NO FIX.
        var named: [String: [SavedConversation]] = [:]
        var trulyUnlocated: [SavedConversation] = []
        for convo in unlocated {
            if let hood = Self.normalizedNeighborhood(convo) {
                named[hood, default: []].append(convo)
            } else {
                trulyUnlocated.append(convo)
            }
        }
        out += named
            .map { PassageCluster(centroid: nil, name: $0.key, conversations: $0.value) }
            .sorted {
                ($0.conversations.map(\.createdAt).max() ?? .distantPast) >
                ($1.conversations.map(\.createdAt).max() ?? .distantPast)
            }

        if !trulyUnlocated.isEmpty {
            out.append(PassageCluster(centroid: nil, conversations: trulyUnlocated))
        }
        return out
    }

    /// A passage's coordinate: its building's BIN first, then whatever place
    /// string it carries.
    ///
    /// Only `.fullBuilding` and anchored `.mapPin` chats ever write a BIN, so
    /// keying on BIN alone sent every lore, plaque and event passage to NO FIX.
    /// And their `context_subtitle` is NOT an address — for `.lore` it is the
    /// source ("WIKIPEDIA"), for `.mapPin` the literal "DROPPED PIN". The
    /// building name lives in `context_title`, so that is the key we resolve.
    private func coordinate(for convo: SavedConversation) -> CLLocationCoordinate2D? {
        if let raw = convo.bin?.replacingOccurrences(of: ".0", with: ""), !raw.isEmpty,
           let coord = binCoordinates[raw] {
            return coord
        }
        for key in Self.placeKeys(convo) {
            if let coord = addressCoordinates[key] { return coord }
        }
        return nil
    }

    /// Place strings worth resolving, most specific first: the title (a
    /// building or lore name) then the subtitle (an address on building rows).
    private static func placeKeys(_ convo: SavedConversation) -> [String] {
        // The profile chat is about the user, not a place. Nothing to resolve.
        guard convo.contextType != "aesthetic_profile" else { return [] }
        return [convo.contextTitle, convo.contextSubtitle].compactMap { placeKey($0) }
    }

    /// Normalises a place string into an ILIKE-safe lowercase key, or nil when
    /// the string is too generic to geolocate.
    ///
    /// A single bare word is refused: "Manhattan" ILIKEs into 81 unrelated
    /// addresses on Manhattan Avenue in two boroughs. Two or more tokens
    /// ("Cooper Union", "AT&T corporate building") name a specific place, and
    /// so does anything containing a house number. This is a structural rule,
    /// not a list of banned words.
    private static func placeKey(_ raw: String) -> String? {
        // Strip PostgREST's filter punctuation (comma and parens break the
        // `or=(...)` grammar) and anything else that cannot appear in a name.
        let cleaned = raw.lowercased().map { ch -> Character in
            if ch.isLetter || ch.isNumber || ch == "&" || ch == "-" || ch == "'" { return ch }
            return " "
        }
        let tokens = String(cleaned).split(separator: " ").map(String.init).filter { $0.count > 1 || $0.allSatisfy(\.isNumber) }
        guard !tokens.isEmpty else { return nil }
        let hasDigit = tokens.contains { $0.contains(where: \.isNumber) }
        guard tokens.count >= 2 || hasDigit else { return nil }
        return tokens.joined(separator: " ")
    }

    private static func normalizedNeighborhood(_ convo: SavedConversation) -> String? {
        let raw = convo.neighborhood?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? nil : raw
    }

    private func loadConversations() async {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        isLoading = true
        do {
            let data: [SavedConversation] = try await SupabaseService.shared.client
                .from("saved_conversations")
                .select()
                .eq("user_id", value: userId)
                .order("created_at", ascending: false)
                .execute()
                .value
            conversations = data
            count = data.count
            await loadCoordinates(for: data)
        } catch {
            print("Failed to load conversations:", error)
        }
        isLoading = false
    }

    /// Resolves each passage's building coordinate so the list can cluster by
    /// place. Missing coords simply land in the no-location cluster.
    private func loadCoordinates(for convos: [SavedConversation]) async {
        let bins = Set(convos.compactMap { convo -> String? in
            guard let raw = convo.bin?.replacingOccurrences(of: ".0", with: ""), !raw.isEmpty else { return nil }
            return raw
        })
        let missing = bins.subtracting(binCoordinates.keys)
        if !missing.isEmpty {
            let buildings = await SavedConversationBinsService.fetchBuildings(forBins: missing)
            var map = binCoordinates
            for b in buildings {
                guard let lat = b.latitude, let lng = b.longitude else { continue }
                let clean = b.bin.replacingOccurrences(of: ".0", with: "")
                map[clean] = CLLocationCoordinate2D(latitude: lat, longitude: lng)
            }
            binCoordinates = map
        }
        await loadPlaceCoordinates(for: convos)
        logUnresolved(convos)
    }

    /// Second pass for passages with no usable BIN: resolve their place string
    /// against the buildings DB by name, colloquial name or address, then fall
    /// back to Apple geocoding for real street addresses the DB doesn't hold.
    ///
    /// Runs concurrently. The previous version awaited one lookup at a time
    /// under a 24-key cap, so on a long history the cap was spent on the newest
    /// passages and older ones were never queried at all.
    private func loadPlaceCoordinates(for convos: [SavedConversation]) async {
        var keys: [String] = []
        var seen = Set(addressCoordinates.keys)
        for convo in convos {
            if let raw = convo.bin?.replacingOccurrences(of: ".0", with: ""),
               !raw.isEmpty, binCoordinates[raw] != nil { continue }
            for key in Self.placeKeys(convo) where !seen.contains(key) {
                seen.insert(key)
                keys.append(key)
            }
        }
        guard !keys.isEmpty else { return }

        // Pass 1 — buildings DB, 8 in flight at a time.
        var resolved = addressCoordinates
        var dbMisses: [String] = []
        await withTaskGroup(of: (String, CLLocationCoordinate2D?).self) { group in
            var iterator = keys.makeIterator()
            var inFlight = 0
            while inFlight < 8, let key = iterator.next() {
                group.addTask { (key, await Self.geocodePlace(key)) }
                inFlight += 1
            }
            while let (key, coord) = await group.next() {
                if let coord { resolved[key] = coord } else { dbMisses.append(key) }
                if let key = iterator.next() {
                    group.addTask { (key, await Self.geocodePlace(key)) }
                }
            }
        }
        if resolved.count != addressCoordinates.count { addressCoordinates = resolved }

        // Pass 2 — Apple geocoding for street addresses absent from the DB.
        // "6 Doyers Street" is a real Chinatown address that does not exist in
        // buildings_full_merge_scanning under any column, so no ILIKE can ever
        // find it. CLGeocoder is rate limited, hence the small serial budget.
        let street = dbMisses.filter { $0.contains(where: \.isNumber) }
        guard !street.isEmpty else { return }
        var geocoded = addressCoordinates
        for key in street.prefix(8) {
            guard let coord = await Self.appleGeocode(key) else { continue }
            geocoded[key] = coord
        }
        if geocoded.count != addressCoordinates.count { addressCoordinates = geocoded }
    }

    /// Apple forward-geocode. The city is appended to the query so a bare
    /// street name cannot resolve to the same street in another state.
    private static func appleGeocode(_ key: String) async -> CLLocationCoordinate2D? {
        do {
            let marks = try await CLGeocoder().geocodeAddressString("\(key), New York, NY")
            guard let coord = marks.first?.location?.coordinate else {
                print("[KITFIX] appleGeocode MISS key=\(key)")
                return nil
            }
            print("[KITFIX] appleGeocode HIT key=\(key) -> \(coord.latitude),\(coord.longitude)")
            return coord
        } catch {
            print("[KITFIX] appleGeocode ERROR key=\(key): \(error.localizedDescription)")
            return nil
        }
    }

    /// One place-string -> coordinate lookup against the buildings DB.
    ///
    /// Tokens are joined with `%` so the match is ordered-subsequence rather
    /// than literal substring: the stored name is "AT&T Corporate Headquarters
    /// Building", so `%at&t%corporate%building%` hits while a plain
    /// `%at&t corporate building%` returns zero rows. Searched across
    /// building_name, colloquial_names_text and address — "Cooper Union" only
    /// exists as a colloquial name, never in the address column.
    private static func geocodePlace(_ key: String) async -> CLLocationCoordinate2D? {
        struct Row: Decodable {
            let geocoded_lat: FlexNumber?
            let geocoded_lng: FlexNumber?
            let latitude: FlexNumber?
            let longitude: FlexNumber?
        }
        let pattern = "%" + key.split(separator: " ").joined(separator: "%") + "%"
        do {
            let rows: [Row] = try await SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select("geocoded_lat,geocoded_lng,latitude,longitude")
                .or("building_name.ilike.\(pattern),colloquial_names_text.ilike.\(pattern),address.ilike.\(pattern)")
                .limit(1)
                .execute().value
            guard let row = rows.first else {
                print("[KITFIX] geocodePlace MISS pattern=\(pattern)")
                return nil
            }
            // Both coordinate pairs are stored as text and either can be null.
            guard let lat = row.geocoded_lat?.value ?? row.latitude?.value,
                  let lng = row.geocoded_lng?.value ?? row.longitude?.value else {
                print("[KITFIX] geocodePlace HIT-BUT-NULL-COORDS pattern=\(pattern)")
                return nil
            }
            print("[KITFIX] geocodePlace HIT pattern=\(pattern) -> \(lat),\(lng)")
            return CLLocationCoordinate2D(latitude: lat, longitude: lng)
        } catch {
            print("[KITFIX] geocodePlace ERROR pattern=\(pattern): \(error)")
            return nil
        }
    }

    /// Temporary field diagnostics: prints every passage that still has no
    /// coordinate and the stage it failed at, so a device run can be reported
    /// back without guessing at the data.
    private func logUnresolved(_ convos: [SavedConversation]) {
        for convo in convos {
            guard coordinate(for: convo) == nil else { continue }
            let bin = convo.bin ?? "nil"
            let keys = Self.placeKeys(convo)
            let stage: String
            if keys.isEmpty {
                stage = "no-usable-place-key"
            } else if Self.normalizedNeighborhood(convo) != nil {
                stage = "lookup-miss(grouped-by-neighborhood)"
            } else {
                stage = "lookup-miss(UNPLACED)"
            }
            print("""
            [KITFIX] unresolved title=\"\(convo.contextTitle)\" type=\(convo.contextType) \
            bin=\(bin) subtitle=\"\(convo.contextSubtitle)\" \
            neighborhood=\(convo.neighborhood ?? "nil") keys=\(keys) stage=\(stage)
            """)
        }
    }

    /// The buildings DB stores every coordinate column as `text`, and older
    /// rows can come back as numbers.
    private struct FlexNumber: Decodable {
        let value: Double?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let d = try? c.decode(Double.self) { value = d }
            else if let s = try? c.decode(String.self) { value = Double(s) }
            else { value = nil }
        }
    }

    private func delete(_ convo: SavedConversation) {
        conversations.removeAll { $0.id == convo.id }
        count = conversations.count
        Task {
            _ = try? await SupabaseService.shared.client
                .from("saved_conversations")
                .delete()
                .eq("id", value: convo.id)
                .execute()
            await MainActor.run { appState.passportRefreshTrigger += 1 }
        }
    }
}

// MARK: - Proximity cluster

/// A set of passages whose buildings sit within ~1000 ft of a shared centroid.
/// The header is the snapped centroid coordinate, not a place name.
private struct PassageCluster: Identifiable {
    /// Cluster join radius: ~1000 ft.
    static let radiusMeters: CLLocationDistance = 304.8
    /// Header coordinate snapping precision: ~500 ft.
    static let snapMeters: CLLocationDistance = 152.4
    private static let metersPerDegreeLatitude: Double = 111_320

    let centroid: CLLocationCoordinate2D?
    /// Set for clusters grouped by neighborhood name instead of by coordinate.
    var name: String? = nil
    let conversations: [SavedConversation]

    var id: String {
        if let centroid { return "\(centroid.latitude),\(centroid.longitude)" }
        if let name { return "name:\(name)" }
        return "no-location"
    }

    /// Coordinate clusters read as a fix; name clusters read as a place.
    var headerLabel: String {
        if centroid == nil, let name { return name.uppercased() }
        return coordinateLabel ?? "UNPLACED"
    }

    /// True for the bucket of passages we could not put on the map at all.
    var isUnplaced: Bool { centroid == nil && name == nil }

    /// Centroid snapped to ~500 ft and formatted as a signed-hemisphere pair.
    private var coordinateLabel: String? {
        guard let centroid else { return nil }
        let latStep = Self.snapMeters / Self.metersPerDegreeLatitude
        let cosLat = max(0.01, cos(centroid.latitude * .pi / 180))
        let lngStep = latStep / cosLat
        let lat = (centroid.latitude / latStep).rounded() * latStep
        let lng = (centroid.longitude / lngStep).rounded() * lngStep
        return String(
            format: "%.4f°%@ %.4f°%@",
            abs(lat), lat >= 0 ? "N" : "S",
            abs(lng), lng >= 0 ? "E" : "W"
        )
    }

    /// Secondary line: the place name behind the fix, how many passages here
    /// and when the latest was kept.
    var secondaryLine: String {
        var parts: [String] = []
        if isUnplaced {
            // Say why, rather than presenting a bare failure label.
            parts.append("no address on record")
        } else if centroid != nil, let hood = dominantNeighborhood {
            parts.append(hood)
        }
        let n = conversations.count
        parts.append("\(n) \(n == 1 ? "passage" : "passages")")
        if let latest = conversations.map(\.createdAt).max() {
            parts.append("latest \(latest.formatted(.dateTime.month(.abbreviated).day().year()))")
        }
        return parts.joined(separator: " · ")
    }

    /// The neighborhood most of this cluster's passages agree on, if any.
    private var dominantNeighborhood: String? {
        var tally: [String: Int] = [:]
        for convo in conversations {
            let hood = convo.neighborhood?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !hood.isEmpty else { continue }
            tally[hood, default: 0] += 1
        }
        return tally.max(by: { $0.value < $1.value })?.key
    }
}

// MARK: - Search field

private struct PassageSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.appCaption)
                .foregroundStyle(AppColors.ink.tertiary)
            TextField("Search passages", text: $text)
                .font(.appSubheadline)
                .foregroundStyle(AppColors.ink.primary)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.appCaption)
                        .foregroundStyle(AppColors.ink.tertiary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(AppColors.paper.inset, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1)
        )
    }
}

// MARK: - Passage Card

private struct PassageCard: View {
    let conversation: SavedConversation

    // The subject is the anchor: what the passage is about. The old card buried
    // it under the quote, so the list read as anonymous italics.
    private var subject: String {
        let t = conversation.contextTitle.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "Untitled" : t
    }

    // The question the user actually asked — the thing that makes a saved
    // passage findable later.
    private var question: String? {
        let q = conversation.messages
            .first(where: { $0["role"] == "user" })?["content"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let q, !q.isEmpty else { return nil }
        return q
    }

    private var quote: String {
        if let q = conversation.pullQuote, !q.trimmingCharacters(in: .whitespaces).isEmpty {
            return q
        }
        let lastAssistant = conversation.messages
            .reversed()
            .first(where: { $0["role"] == "assistant" })?["content"] ?? ""
        return PullQuoteService.heuristic(from: lastAssistant) ?? "—"
    }

    private var exchanges: Int {
        conversation.messages.filter { $0["role"] == "user" }.count
    }

    private var dateStr: String {
        conversation.createdAt.formatted(.dateTime.month(.abbreviated).day().year())
    }

    private var kindIcon: String {
        // Values come from AskMoreContext.contextType — "map_pin" and
        // "lore_event", not "pin"/"lore" alone, so the old switch never matched.
        switch conversation.contextType {
        case "lore", "lore_event": return "book.closed"
        case "map_pin": return "mappin"
        case "plaque": return "seal"
        case "ra_event": return "music.note.list"
        case "aesthetic_profile": return "person.crop.circle"
        default: return "building.2"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Subject line
            HStack(spacing: 8) {
                Image(systemName: kindIcon)
                    .font(.appCaption2)
                    .foregroundStyle(AppColors.accent)
                Text(subject)
                    .font(.appFootnoteBold)
                    .foregroundStyle(AppColors.ink.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.appCaption2)
                    .foregroundStyle(AppColors.ink.tertiary)
            }

            // The question asked
            if let question {
                Text(question)
                    .font(.appSubheadlineSemi)
                    .foregroundStyle(AppColors.ink.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Kit's answer, pulled to one line
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "quote.opening")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppColors.accent)
                    .padding(.top, 3)
                Text(quote)
                    .font(.appCaption)
                    .foregroundStyle(AppColors.ink.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)

            // Meta
            HStack(spacing: 6) {
                Text(dateStr.uppercased())
                Text("·")
                Text(exchanges == 1 ? "1 QUESTION" : "\(exchanges) QUESTIONS")
            }
            .font(.appMonospacedCaption(size: 10))
            .foregroundStyle(AppColors.ink.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dossierCard()
    }
}

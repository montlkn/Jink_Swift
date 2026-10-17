import SwiftUI
import UIKit
import MapKit
import CoreLocation
import Auth
import Supabase

// Shared community-post compose sheet + place search, extracted from the
// deleted shutter ScanView. Used by the AR overlay's community mode and the
// wrong-building correction flow.

// MARK: - Combined Place Searcher

struct PlaceResult: Hashable {
    let title: String
    let subtitle: String
    var bin: String? = nil  // non-nil for DB results, nil for MapKit results
    /// Carried only for MapKit-sourced results (nil `bin`) so a caller can
    /// still geocode a coordinate for them. Not part of equality/hashing —
    /// MKLocalSearchCompletion isn't Hashable.
    var mapKitCompletion: MKLocalSearchCompletion? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.subtitle == rhs.subtitle && lhs.bin == rhs.bin
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(title)
        hasher.combine(subtitle)
        hasher.combine(bin)
    }
}

@Observable
final class PlaceSearcher: NSObject, MKLocalSearchCompleterDelegate {
    var query = "" {
        didSet {
            let q = query.trimmingCharacters(in: .whitespaces)
            completer.queryFragment = q
            if q.isEmpty {
                dbResults = []
            } else {
                searchDB(q)
            }
        }
    }
    
    var results: [PlaceResult] {
        var merged = dbResults
        // Filter out MapKit results that roughly match DB results by title
        let mapKitConverted = mapKitResults.map {
            PlaceResult(title: $0.title, subtitle: $0.subtitle, mapKitCompletion: $0)
        }
        for mk in mapKitConverted {
            if !merged.contains(where: { $0.title.lowercased() == mk.title.lowercased() }) {
                merged.append(mk)
            }
        }
        return merged
    }

    private var completer = MKLocalSearchCompleter()
    private var mapKitResults: [MKLocalSearchCompletion] = []
    private var dbResults: [PlaceResult] = []
    private var searchTask: Task<Void, Never>? = nil

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = .pointOfInterest
    }
    
    func setRegion(latitude: Double, longitude: Double) {
        completer.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            latitudinalMeters: 500, longitudinalMeters: 500
        )
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        self.mapKitResults = completer.results
    }
    
    private func searchDB(_ q: String) {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000) // debounce
            if Task.isCancelled { return }
            let p = "%\(q)%"
            struct SimpleBuilding: Decodable {
                let bin: String?
                let building_name: String?
                let address: String?
            }
            if let rows: [SimpleBuilding] = try? await SupabaseService.shared.buildingsClient
                .rpc("buildings_text_search", params: [
                    "p_query": AnyJSON.string(q),
                    "p_limit": AnyJSON.integer(10),
                ])
                .execute().value {

                let mapped = rows.compactMap { row -> PlaceResult? in
                    let name = row.building_name ?? row.address ?? ""
                    guard !name.isEmpty else { return nil }
                    let subtitle = row.building_name != nil ? (row.address ?? "Jink Database") : "Jink Database"
                    let cleanBin = row.bin.map { $0.replacingOccurrences(of: ".0", with: "") }
                    return PlaceResult(title: name, subtitle: subtitle, bin: cleanBin)
                }
                
                await MainActor.run {
                    if !Task.isCancelled {
                        self.dbResults = mapped
                    }
                }
            }
        }
    }
}

// MARK: - Community Post Compose Sheet

/// What the user is filing. The photo is taken before this is chosen, because
/// people photograph a flyer because it caught their eye, not because they set
/// out to file an event.
enum ComposeMode: String, CaseIterable {
    case post = "POST"
    case event = "EVENT"
}

struct CommunityPostSheet: View {
    let image: UIImage
    let latitude: Double
    let longitude: Double
    /// Resolved nearest building, if any (AR's confirmed candidate, or the
    /// map/passport nearest-building lookup). Cleared by "Not this?" so a
    /// wrong guess doesn't silently attach to the post.
    var buildingBin: String? = nil
    var buildingAddress: String? = nil
    /// Set by ContributeFlow, which already asked PHOTO vs. EVENT via its own
    /// kind chips — the sheet's internal POST/EVENT switch would otherwise
    /// ask the same question twice.
    var initialMode: ComposeMode = .post
    var hideModeSwitch: Bool = false
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var resolvedBin: String? = nil
    @State private var caption: String = ""
    /// Names picked from the mention list, shown orange in the caption box.
    @State private var captionMentions: Set<String> = []
    @State private var placeName: String = ""
    @State private var linkUrl: String = ""
    @State private var mode: ComposeMode = .post
    @State private var eventDate: Date = Self.defaultEventDate()
    /// A flyer that names a day but no time shouldn't claim the party starts at
    /// midnight, so the time half of the picker is opt-in.
    @State private var includeTime = false
    /// Only the clock time is meaningful here — the day is derived from the
    /// start, because an end is always "that party, later", and asking for a
    /// second date invites someone to file a 4am finish on the wrong night.
    @State private var endTime: Date = Self.defaultEventEndTime()
    /// Optional. Without it the event still expires, just on a guess.
    @State private var includeEnd = false
    /// One artist per row. A comma-joined string looked tidy in the DB and was
    /// unusable for anything else — you can't link, search or filter on
    /// "aaa, bbb, ccc".
    @State private var lineup: [String] = []
    @State private var lineupDraft: String = ""
    /// The wheel is tall enough to push everything else off screen, so it stays
    /// collapsed behind its own summary until asked for.
    @State private var showDateWheel = false
    @State private var showEndWheel = false
    @State private var isReadingFlyer = false
    /// OCR runs once per image, on the first switch to EVENT — never on the
    /// post path, which has nothing to read.
    @State private var didReadFlyer = false
    /// Spots v1.1 (testers only, see FeatureFlags): optional tag and who sees it.
    @State private var spotTag: SpotTag? = nil
    /// "Other": a category the list doesn't have, typed by the poster.
    @State private var customTag = ""
    @State private var showCustomTag = false
    @State private var spotVisibility: SpotVisibility = .everyone
    @State private var isSubmitting = false
    @State private var errorMessage: String? = nil
    @State private var imageExpanded = false
    
    @State private var placeSearcher = PlaceSearcher()
    @State private var showCompletions = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case place, caption, link, lineup }

    var body: some View {
        ZStack {
            // Tap anywhere off an input to drop the keyboard. Same idiom as
            // ContributeSheet — without it the keyboard covers the Post button
            // with no way back.
            AppColors.paper.background
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismissKeyboard() }

            VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // What this is, then where it's pinned, always as a
                    // field so it reads as changeable.
                    Text(mode == .event ? "NEW EVENT" : "NEW SPOT")
                        .font(.appMonospacedCaption(size: 12, weight: .medium))
                        .tracking(1)
                        .foregroundStyle(AppColors.ink.secondary)
                        .padding(.top, 28)

                    sectionLabel("LOCATION").padding(.top, 16)
                    placeSearchField.padding(.top, 8)

                    // Photo + caption, side by side.
                    HStack(alignment: .top, spacing: 12) {
                        Color.clear
                            .frame(width: 96, height: 96)
                            .overlay {
                                Image(uiImage: image)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            }
                            .background(AppColors.paper.inset)
                            .clipShape(Rectangle())
                            .contentShape(Rectangle())
                            .onTapGesture { imageExpanded = true }

                        MentionTextView(
                            text: $caption,
                            confirmed: captionMentions,
                            placeholder: mode == .event ? "What's it called?" : "Best bench for sunset, nobody bothers you after 9"
                        )
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
                        .background(Color.white, in: Rectangle())
                        .overlay(Rectangle().stroke(AppColors.ink.hairline, lineWidth: 1))
                    }
                    .padding(.top, 16)
                    // "@" in the caption offers people to mention; a mention
                    // notifies them (notify_mention trigger on MAIN).
                    MentionSuggestions(text: $caption, confirmed: $captionMentions)
                        .padding(.top, 8)

                    if FeatureFlags.shared.spotsV11 {
                        sectionLabel("TAG").padding(.top, 22)
                        FlowLayout(spacing: 6) {
                            ForEach(SpotTag.allCases) { tag in
                                spotChip(tag.label, selected: spotTag == tag) {
                                    spotTag = (spotTag == tag) ? nil : tag
                                    if spotTag != nil { showCustomTag = false; customTag = "" }
                                }
                            }
                            spotChip(showCustomTag ? "Other ✓" : "+ Other", selected: showCustomTag) {
                                showCustomTag.toggle()
                                if showCustomTag { spotTag = nil } else { customTag = "" }
                            }
                        }
                        .padding(.top, 14)
                        if showCustomTag {
                            TextField("Your own category, e.g. late night bodega", text: $customTag)
                                .font(.workSans(size: 15))
                                .textInputAutocapitalization(.never)
                                .submitLabel(.done)
                                .onChange(of: customTag) { _, v in
                                    if v.count > 24 { customTag = String(v.prefix(24)) }
                                }
                                .dossierField()
                                .padding(.top, 10)
                        }
                    }

                    // "Happening at a time?" turns the spot into an event:
                    // a dated spot also shows in Tonight.
                    if !hideModeSwitch || mode == .event {
                        VStack(spacing: 0) {
                            Rectangle().fill(AppColors.ink.hairline).frame(height: 1)
                            Button {
                                guard !hideModeSwitch else { return }
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    mode = mode == .event ? .post : .event
                                }
                                if mode == .event { readFlyerIfNeeded() }
                            } label: {
                                HStack {
                                    Text("Happening at a time?")
                                        .font(.workSans(size: 16))
                                        .foregroundStyle(AppColors.ink.secondary)
                                    Spacer(minLength: 8)
                                    Text(mode == .event ? "REMOVE DATE" : "ADD DATE · SHOWS IN TONIGHT")
                                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                                        .tracking(0.8)
                                        .foregroundStyle(AppColors.accent)
                                }
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Rectangle().fill(AppColors.ink.hairline).frame(height: 1)
                        }
                        .padding(.top, 16)
                    }

                    if mode == .event {
                        eventFields.padding(.top, 14)
                        VStack(alignment: .leading, spacing: 8) {
                            sectionLabel("TICKETS / LINK (OPTIONAL)")
                            TextField("https://…", text: $linkUrl)
                                .focused($focusedField, equals: .link)
                                .submitLabel(.done)
                                .onSubmit { dismissKeyboard() }
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .dossierField()
                            if !linkUrl.isEmpty && !Self.isPlausibleURL(linkUrl) {
                                Text("Needs a full link, starting with http:// or https://")
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 14)
                    }

                    if FeatureFlags.shared.spotsV11 {
                        sectionLabel("WHO SEES IT").padding(.top, 16)
                        HStack(spacing: 6) {
                            ForEach(SpotVisibility.allCases) { option in
                                spotChip(option.label, selected: spotVisibility == option) {
                                    spotVisibility = option
                                }
                            }
                        }
                        .padding(.top, 14)
                        Text("Public spots stay hidden until someone is within 200 m.")
                            .font(.workSans(size: 12))
                            .foregroundStyle(AppColors.ink.tertiary)
                            .padding(.top, 16)
                    }

                    if let err = errorMessage {
                        Text(err)
                            .font(.appCaption)
                            .foregroundStyle(.red)
                            .padding(.top, 12)
                    }

                    Button(action: submitPost) {
                        HStack {
                            if isSubmitting { ProgressView().tint(.white) }
                            Text(submitButtonTitle)
                        }
                        .font(.workSans(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(caption.trimmingCharacters(in: .whitespaces).isEmpty ? AppColors.ink.tertiary : AppColors.ink.primary,
                                    in: Rectangle())
                        .foregroundStyle(.white)
                    }
                    .disabled(caption.trimmingCharacters(in: .whitespaces).isEmpty || isSubmitting)
                    .padding(.top, 16)
                    .padding(.bottom, 20)
                }
                .padding(.horizontal, 24)
            }
            // The ScrollView covers nearly the whole screen and sits above the
            // background in the ZStack, so the tap-to-dismiss gesture up there
            // never actually receives most taps. Put it here too, where taps
            // outside a field land.
            .simultaneousGesture(TapGesture().onEnded { dismissKeyboard() })
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .terminalHeaderScreenChrome()
        .fullScreenCover(isPresented: $imageExpanded) {
            FullScreenImageViewer(image: Image(uiImage: image), onDismiss: { imageExpanded = false })
        }
        // The nearest-building lookup can still be in flight when this sheet
        // first appears (map `+` resolves it after presenting), so a plain
        // onAppear would miss it. Only apply it while the user hasn't yet
        // picked or explicitly cleared a building themselves.
        .onChange(of: buildingBin) { _, new in
            if resolvedBin == nil { resolvedBin = new }
        }
        .onChange(of: buildingAddress) { _, new in
            if placeName.isEmpty, let new { placeName = new }
        }
        .onAppear {
            mode = initialMode
            resolvedBin = buildingBin
            if placeName.isEmpty, let buildingAddress {
                placeName = buildingAddress
            }
            placeSearcher.setRegion(latitude: latitude, longitude: longitude)
            Task {
                let loc = CLLocation(latitude: latitude, longitude: longitude)
                guard let placemark = try? await CLGeocoder().reverseGeocodeLocation(loc).first else { return }
                let street = [placemark.subThoroughfare, placemark.thoroughfare].compactMap { $0 }.joined(separator: " ")
                let resolved = placemark.name.flatMap { $0.isEmpty ? nil : $0 }
                    ?? (street.isEmpty ? nil : street)
                    ?? placemark.locality
                if let resolved, placeName.isEmpty {
                    placeName = resolved
                }
            }
        }
    }

    // MARK: - Mode switch

    /// Two states, so a segmented control would be a default iOS component
    /// doing less than these two buttons do. POST is the default and behaves
    /// exactly as it did before EVENT existed.
    // MARK: - Spot fields (v1.1)

    private var spotFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Tag")
                    .font(.appMonospacedCaption(size: 10, weight: .bold)).tracking(1.5).textCase(.uppercase).foregroundStyle(AppColors.ink.tertiary)
                FlowLayout(spacing: 8) {
                    ForEach(SpotTag.allCases) { tag in
                        spotChip(tag.label, selected: spotTag == tag) {
                            spotTag = (spotTag == tag) ? nil : tag
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Who sees it")
                    .font(.appMonospacedCaption(size: 10, weight: .bold)).tracking(1.5).textCase(.uppercase).foregroundStyle(AppColors.ink.tertiary)
                HStack(spacing: 8) {
                    ForEach(SpotVisibility.allCases) { option in
                        spotChip(option.label, selected: spotVisibility == option) {
                            spotVisibility = option
                        }
                    }
                }
            }
        }
    }

    /// Chip: hard corners like the rest of the app, ink when selected.
    private func spotChip(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.workSans(size: 14, weight: .semibold))
                .foregroundStyle(selected ? Color.white : AppColors.ink.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(selected ? AppColors.ink.primary : Color.white, in: Rectangle())
                .overlay(Rectangle().stroke(selected ? Color.clear : AppColors.ink.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.appMonospacedCaption(size: 12, weight: .medium))
            .tracking(1)
            .foregroundStyle(AppColors.ink.tertiary)
    }

    /// Change where the spot is pinned: nearby buildings and places.
    private var placeSearchField: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "mappin")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppColors.accent)
                TextField("Search nearby places...", text: $placeName)
                    .focused($focusedField, equals: .place)
                    .submitLabel(.next)
                    .onChange(of: placeName) { _, newValue in
                        placeSearcher.query = newValue
                        showCompletions = !newValue.isEmpty
                    }
            }
            .dossierField()
            // Tapping into the location selects the whole thing, so a new
            // place replaces the old one in one go. Double-tap does the same.
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                guard focusedField == .place, let field = note.object as? UITextField else { return }
                DispatchQueue.main.async { field.selectAll(nil) }
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                focusedField = .place
                UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
            })
            if showCompletions && !placeSearcher.results.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(placeSearcher.results, id: \.self) { result in
                            Button {
                                placeName = result.title
                                resolvedBin = result.bin
                                showCompletions = false
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(result.title)
                                        .foregroundStyle(.primary)
                                    if !result.subtitle.isEmpty {
                                        Text(result.subtitle)
                                            .font(.appCaption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 8)
                                .padding(.horizontal, 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 150)
                .background(AppColors.paper.card, in: Rectangle())
                .overlay(Rectangle().stroke(Color.secondary.opacity(0.2), lineWidth: 1))
            }
        }
    }

    private var modeSwitch: some View {
        HStack(spacing: 0) {
            ForEach(ComposeMode.allCases, id: \.self) { candidate in
                Button {
                    guard mode != candidate else { return }
                    withAnimation(.easeInOut(duration: 0.18)) { mode = candidate }
                    if candidate == .event { readFlyerIfNeeded() }
                } label: {
                    Text(candidate.rawValue)
                        .font(.appMonospacedCaption(size: 12, weight: .bold))
                        .foregroundStyle(mode == candidate ? .white : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(mode == candidate ? AppColors.accent : Color.clear)
                }
            }
        }
        .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
    }

    // MARK: - Event fields

    @ViewBuilder
    private var eventFields: some View {
        VStack(alignment: .leading, spacing: 14) {

            // ── When ─────────────────────────────────────────────────
            // A summary row that opens the wheel, rather than the wheel
            // itself. Collapsed it costs one line; the value shown is always
            // the one that will be submitted, so it is never a blank prompt.
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("When")
                        .font(.appMonospacedCaption(size: 10, weight: .bold)).tracking(1.5).textCase(.uppercase).foregroundStyle(AppColors.ink.tertiary)
                    if isReadingFlyer {
                        ProgressView().controlSize(.small)
                        Text("reading flyer…")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    dismissKeyboard()
                    withAnimation(.easeInOut(duration: 0.2)) { showDateWheel.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Text(eventDateSummary)
                            .font(.appMonospacedCaption(size: 12, weight: .bold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down")
                            .font(.appCaption2)
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(showDateWheel ? 180 : 0))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
                }

                if showDateWheel {
                    DatePicker(
                        "",
                        selection: $eventDate,
                        in: Self.earliestEventDate...,
                        displayedComponents: includeTime ? [.date, .hourAndMinute] : [.date]
                    )
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
                    .transition(.opacity.combined(with: .move(edge: .top)))

                    Button {
                        includeTime.toggle()
                        if !includeTime { includeEnd = false; showEndWheel = false }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: includeTime ? "checkmark.square" : "square")
                                .font(.appCaption)
                            Text("Add a start time")
                                .font(.appCaption)
                        }
                        .foregroundStyle(.primary)
                    }
                }

                // ── Ends (optional) ──────────────────────────────
                // An end is what keeps the pin honest: with one, the event
                // leaves the map when it's actually over instead of at the
                // moment it begins. Offered only once there's a start time,
                // since "ends at 4am" means nothing against a bare date.
                if includeTime {
                    Button {
                        dismissKeyboard()
                        if includeEnd {
                            withAnimation(.easeInOut(duration: 0.2)) { showEndWheel.toggle() }
                        } else {
                            includeEnd = true
                            withAnimation(.easeInOut(duration: 0.2)) { showEndWheel = true }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: includeEnd ? "checkmark.square" : "square")
                                .font(.appCaption)
                            Text(includeEnd ? "Ends \(eventEndSummary)" : "Add an end time")
                                .font(.appCaption)
                            Spacer(minLength: 8)
                            if includeEnd {
                                Image(systemName: "chevron.down")
                                    .font(.appCaption2)
                                    .foregroundStyle(.secondary)
                                    .rotationEffect(.degrees(showEndWheel ? 180 : 0))
                            }
                        }
                        .foregroundStyle(.primary)
                    }

                    if includeEnd && showEndWheel {
                        DatePicker(
                            "",
                            selection: $endTime,
                            displayedComponents: [.hourAndMinute]
                        )
                        .datePickerStyle(.wheel)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
                        .transition(.opacity.combined(with: .move(edge: .top)))

                        Button {
                            includeEnd = false
                            withAnimation(.easeInOut(duration: 0.2)) { showEndWheel = false }
                        } label: {
                            Text("Remove end time")
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // ── Lineup ───────────────────────────────────────────────
            VStack(alignment: .leading, spacing: 8) {
                Text("Lineup (optional)")
                    .font(.appMonospacedCaption(size: 10, weight: .bold)).tracking(1.5).textCase(.uppercase).foregroundStyle(AppColors.ink.tertiary)

                ForEach(Array(lineup.enumerated()), id: \.offset) { index, artist in
                    HStack(spacing: 8) {
                        Text(artist)
                            .font(.appCaption)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            lineup.remove(at: index)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.appCaption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .overlay(Rectangle().stroke(Color.primary.opacity(0.35), lineWidth: 1))
                }

                HStack(spacing: 8) {
                    TextField("Add an artist…", text: $lineupDraft)
                        .dossierField()
                        .focused($focusedField, equals: .lineup)
                        // Return commits the row and keeps the field focused,
                        // so a four-name lineup is four taps of return rather
                        // than four round trips to the keyboard.
                        .submitLabel(.next)
                        .onSubmit {
                            commitLineupDraft()
                            focusedField = .lineup
                        }
                    Button {
                        commitLineupDraft()
                    } label: {
                        Image(systemName: "plus")
                            .font(.appCaption)
                            .foregroundStyle(canCommitLineupDraft ? .primary : .secondary)
                            .frame(width: 34, height: 34)
                            .overlay(Rectangle().stroke(Color.primary.opacity(0.5), lineWidth: 1))
                    }
                    .disabled(!canCommitLineupDraft)
                }
            }
        }
    }

    private var canCommitLineupDraft: Bool {
        !lineupDraft.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Commit the typed name as its own row. Splitting on commas here means a
    /// user who pastes "aaa, bbb, ccc" out of habit still gets three rows
    /// rather than one row with commas in it.
    private func commitLineupDraft() {
        let parts = lineupDraft
            .split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return }
        for part in parts where !lineup.contains(part) {
            lineup.append(part)
        }
        lineupDraft = ""
    }

    /// What the collapsed row says. "TONIGHT" and "TOMORROW" beat a date for
    /// the two cases that cover most flyers someone photographs on the street.
    private var eventDateSummary: String {
        let cal = Calendar.current
        let day: String
        if cal.isDateInToday(eventDate) {
            day = "TONIGHT"
        } else if cal.isDateInTomorrow(eventDate) {
            day = "TOMORROW"
        } else {
            let f = DateFormatter()
            f.dateFormat = "EEE d MMM"
            day = f.string(from: eventDate).uppercased()
        }
        guard includeTime else { return day }
        let t = DateFormatter()
        t.dateFormat = "h:mm a"
        return "\(day) · \(t.string(from: eventDate).uppercased())"
    }

    /// The end as the row shows it. "+1" is the whole point of the line: a
    /// party that starts at 9pm and ends at 4am ends the NEXT day, and the
    /// user needs to see that we understood that.
    private var eventEndSummary: String {
        guard let end = resolvedEndsAt else { return "" }
        let t = DateFormatter()
        t.dateFormat = "h:mm a"
        let text = t.string(from: end).uppercased()
        return Calendar.current.isDate(end, inSameDayAs: eventDate) ? text : "\(text) (+1)"
    }

    /// The chosen clock time hung on the event's own day, rolled to the next
    /// day when it lands at or before the start. That rollover is what makes
    /// 9pm → 4am mean tomorrow morning rather than an end 17 hours before the
    /// start, and it never touches the start date the user set.
    private var resolvedEndsAt: Date? {
        guard mode == .event, includeTime, includeEnd else { return nil }
        let cal = Calendar.current
        let hm = cal.dateComponents([.hour, .minute], from: endTime)
        guard let sameDay = cal.date(
            bySettingHour: hm.hour ?? 0, minute: hm.minute ?? 0, second: 0, of: eventDate
        ) else { return nil }
        return sameDay > eventDate ? sameDay : cal.date(byAdding: .day, value: 1, to: sameDay)
    }

    private var submitButtonTitle: String {
        if isSubmitting { return mode == .event ? "Posting event..." : "Posting..." }
        return mode == .event ? "Post event" : "Post spot"
    }

    /// Events can't be filed into the past — a flyer for last night is either a
    /// misread date or a post, and both are better handled as a post.
    private static let earliestEventDate = Calendar.current.startOfDay(for: Date())

    /// Tonight, rounded to something a party would plausibly start at, so the
    /// wheel opens on a sane value rather than the current minute.
    private static func defaultEventDate() -> Date {
        let cal = Calendar.current
        return cal.date(bySettingHour: 21, minute: 0, second: 0, of: Date()) ?? Date()
    }

    /// Only the hour and minute are read off this. 2am is the ordinary answer
    /// for the flyers this sheet exists to photograph.
    private static func defaultEventEndTime() -> Date {
        let cal = Calendar.current
        return cal.date(bySettingHour: 2, minute: 0, second: 0, of: Date()) ?? Date()
    }

    private func dismissKeyboard() {
        focusedField = nil
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
        )
    }

    // MARK: - Flyer OCR

    /// Read the photo once, on the first switch to EVENT. Vision is on-device
    /// and costs nothing but a moment of CPU, but there is no reason to spend
    /// it on the post path, which has no fields to fill.
    private func readFlyerIfNeeded() {
        guard !didReadFlyer else { return }
        didReadFlyer = true
        isReadingFlyer = true

        Task {
            let draft = await FlyerParser.parse(image: image)
            await MainActor.run {
                isReadingFlyer = false
                apply(draft)
            }
        }
    }

    /// Fill only what the user hasn't already typed. A pre-fill that overwrites
    /// a person's own words is worse than no pre-fill at all.
    private func apply(_ draft: EventDraft) {
        if let title = draft.title, caption.trimmingCharacters(in: .whitespaces).isEmpty {
            caption = title
        }
        if let venue = draft.venue, placeName.trimmingCharacters(in: .whitespaces).isEmpty {
            placeName = venue
            // Run it through the place search so a matched venue can carry a
            // real location rather than just a string.
            placeSearcher.query = venue
        }
        if let lineupText = draft.lineup, lineup.isEmpty {
            lineup = lineupText
                .split(whereSeparator: { ",•|/".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        if let startsAt = draft.startsAt, startsAt >= Self.earliestEventDate {
            eventDate = startsAt
            includeTime = draft.hasTime
        }
    }

    private static func isPlausibleURL(_ s: String) -> Bool {
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && url.host?.contains(".") == true
    }

    private func submitPost() {
        guard appState.currentUser?.id.uuidString != nil else {
            errorMessage = "Not signed in"
            return
        }
        let trimmedLink = linkUrl.trimmingCharacters(in: .whitespaces)
        if !trimmedLink.isEmpty && !Self.isPlausibleURL(trimmedLink) {
            errorMessage = "That link doesn't look valid."
            return
        }
        isSubmitting = true
        let source = image
        let isEvent = mode == .event
        let spotsOn = FeatureFlags.shared.spotsV11
        Task {
            do {
                // Resize + JPEG encode off the main actor. On the main thread a
                // 12MP encode froze the button for the better part of a second
                // before anything appeared to happen.
                let imageData: Data = try await Task.detached(priority: .userInitiated) {
                    // Posts are square. Event flyers keep their shape.
                    let shaped = isEvent ? source : source.centerSquareCropped()
                    let resized = shaped.resizedToFit(maxDimension: 1920)
                    guard let data = resized.jpegData(compressionQuality: 0.75) else {
                        throw CommunityPostImageError.encodeFailed
                    }
                    return data
                }.value

                // A date-only event is stored at the start of its day, so the
                // map can't claim a party began at midnight and the expiry
                // check doesn't drop it hours early.
                let startsAt: Date? = isEvent
                    ? (includeTime ? eventDate : Calendar.current.startOfDay(for: eventDate))
                    : nil
                // Anything still sitting in the draft field counts — losing
                // a name because the user didn't tap + would be silent.
                commitLineupDraft()
                let artists = lineup

                try await CommunityPostService.shared.submitPost(
                    userId: appState.currentUser!.id.uuidString,
                    imageData: imageData,
                    caption: caption.trimmingCharacters(in: .whitespaces),
                    latitude: latitude,
                    longitude: longitude,
                    buildingBin: resolvedBin,
                    placeName: placeName.trimmingCharacters(in: .whitespaces),
                    linkUrl: trimmedLink.isEmpty ? nil : trimmedLink,
                    startsAt: startsAt,
                    startsAtHasTime: isEvent && includeTime,
                    endsAt: isEvent ? resolvedEndsAt : nil,
                    lineup: isEvent && !artists.isEmpty ? artists : nil,
                    tag: spotsOn ? (spotTag?.rawValue ?? (showCustomTag ? SpotTag.custom(customTag) : nil)) : nil,
                    visibility: spotsOn ? spotVisibility.rawValue : nil
                )
                // No XP here, deliberately. An event earns once its date has
                // passed unflagged — see ProgressService.reconcileEventXP.
                PostHogService.shared.capture(isEvent ? "community_event_submitted" : "community_post_submitted")
                // A post is the first thing that can be liked or commented
                // on, so this is when a notification permission ask means
                // something. No-op once the user has answered.
                PushNotificationService.shared.requestAuthorizationIfNeeded()
                dismiss()
            } catch {
                errorMessage = "Failed to post. \(error.userMessage)"
                isSubmitting = false
            }
        }
    }
}

enum CommunityPostImageError: LocalizedError {
    case encodeFailed
    var errorDescription: String? { "The photo could not be prepared." }
}

// MARK: - Full Screen Image Viewer
struct FullScreenImageViewer: View {
    let image: Image
    let onDismiss: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            image
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(20)
            }
        }
    }
}

// MARK: - Capture Notification

private extension UIImage {
    /// Center crop to a square. Drawn through a renderer so the photo's EXIF
    /// orientation is baked in rather than lost with the crop.
    func centerSquareCropped() -> UIImage {
        let side = min(size.width, size.height)
        guard side > 0, size.width != size.height else { return self }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let origin = CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            draw(at: origin)
        }
    }

    func resizedToFit(maxDimension: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxDimension else { return self }
        let scale = maxDimension / longest
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}


// MARK: - Dossier text field

private struct SpotFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.appSubheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(AppColors.paper.card, in: Rectangle())
            .overlay(Rectangle().stroke(AppColors.ink.hairline, lineWidth: 1))
    }
}

private extension View {
    /// Hard-cornered paper input with a hairline (Field Dossier), replacing
    /// the system rounded-border field.
    func dossierField() -> some View { modifier(SpotFieldStyle()) }
}

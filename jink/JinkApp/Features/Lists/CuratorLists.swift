import SwiftUI
import Supabase

// Curator lists: anything you can search for, on lists, with a public toggle.
// Design: nyc_scan/backend/docs/VIBE_SEARCH.md, "Curator lists".
//
// A public list is a curator. Each venue, building and place (park, cemetery,
// landmark) on it carries 1-5 short descriptors
// (and an optional comment), which the search backend reads as local
// knowledge. Private lists never leave the phone's owner; they only feed an
// anonymous "saved by" count once five different people save a place.

// MARK: - Reads (MAIN RPCs)

enum CuratorListService {
    struct Suggestion: Decodable, Hashable {
        let descriptor: String
        let uses: Int
        let for_this_place: Bool
    }

    struct PublicListEntry: Decodable, Identifiable {
        let list_id: String
        let list_name: String
        let mood: String?
        let author: String?
        let descriptors: [String]
        let comment: String?
        let place_count: Int
        var id: String { list_id }
    }

    private static var client: SupabaseClient { SupabaseService.shared.client }

    /// What others used for this place first, then what is common across lists.
    static func suggestions(venueId: String) async -> [Suggestion] {
        do {
            let r = try await client.rpc("venue_descriptor_suggestions",
                                         params: ["p_venue_id": AnyJSON.string(venueId)]).execute()
            return try JSONDecoder().decode([Suggestion].self, from: r.data)
        } catch {
            print("[CuratorLists] suggestions failed: \(error)")
            return []
        }
    }

    static func publicLists(venueId: String) async -> [PublicListEntry] {
        do {
            let r = try await client.rpc("venue_public_lists",
                                         params: ["p_venue_id": AnyJSON.string(venueId)]).execute()
            return try JSONDecoder().decode([PublicListEntry].self, from: r.data)
        } catch {
            print("[CuratorLists] public lists failed: \(error)")
            return []
        }
    }

    /// Returns the RPC's status ("recorded", "already_flagged", "unpublished").
    static func flag(listId: String, userId: String) async -> String? {
        do {
            let r = try await client.rpc("flag_user_list", params: [
                "p_list_id": AnyJSON.string(listId),
                "p_user_id": AnyJSON.string(userId),
                "p_reason": AnyJSON.string("user_flag"),
            ]).execute()
            return try? JSONDecoder().decode(String.self, from: r.data)
        } catch {
            print("[CuratorLists] flag failed: \(error)")
            return nil
        }
    }
}

// MARK: - What can be described

/// One list entry that takes descriptors. Lore, plaques and wiki entries don't.
struct DescribeTarget: Identifiable {
    enum Kind { case venue, building, place }
    let kind: Kind
    let rowId: String
    /// The id MAIN's list RPCs know this entry by: the venue id as is,
    /// "bin:<bin>" for buildings, "place:<id>" for places.
    let key: String
    let name: String
    let descriptors: [String]
    let comment: String?

    var id: String { rowId }
    var isDescribed: Bool { !descriptors.isEmpty }

    init(venue v: StoredVenue) {
        kind = .venue; rowId = v.id; key = v.venueId; name = v.name
        descriptors = v.descriptors; comment = v.comment
    }
    init(building b: DisplayBuilding) {
        kind = .building; rowId = b.id; key = "bin:\(b.bin)"; name = b.name
        descriptors = b.descriptors; comment = b.comment
    }
    /// Before it is on a list: the row id is the one it will be stored under.
    init(building b: StoredBuilding) {
        kind = .building; rowId = b.id; key = "bin:\(b.bin)"; name = b.name
        descriptors = b.descriptors; comment = b.comment
    }
    init(storedLore l: StoredLore) {
        kind = .place; rowId = l.id; key = "place:\(l.loreEventId)"; name = l.title
        descriptors = l.descriptors; comment = l.comment
    }
    init(lore l: DisplayLore) {
        kind = .place; rowId = l.id; key = "place:\(l.loreEventId)"; name = l.title
        descriptors = l.descriptors; comment = l.comment
    }
}

// MARK: - Shared chip

struct DescriptorChip: View {
    let text: String
    var isOn: Bool = false
    var accent: Color = AppColors.accent
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            Text(text.uppercased())
                .font(.appMonospacedCaption(size: 10, weight: .bold))
                .tracking(1)
                .lineLimit(1)
            if let trailing {
                Text(trailing)
                    .font(.appMonospacedCaption(size: 9, weight: .regular))
                    .opacity(0.7)
            }
        }
        .fixedSize()
        .foregroundStyle(isOn ? .white : AppColors.ink.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isOn ? accent : Color.clear)
        .overlay(Rectangle().stroke(AppColors.ink.primary.opacity(0.85), lineWidth: 1))
    }
}

// MARK: - Descriptor + comment editor

/// The publish gate for one place. `required` (the list is public) means at
/// least one descriptor before it can be saved.
struct VenueNotesEditorSheet: View {
    let target: DescribeTarget
    let listName: String
    let required: Bool
    let onSave: (_ descriptors: [String], _ comment: String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var picked: [String] = []
    @State private var draft = ""
    @State private var comment = ""
    @State private var suggestions: [CuratorListService.Suggestion] = []
    @State private var draftError: String? = nil
    @FocusState private var draftFocused: Bool

    private var canSave: Bool { !required || !picked.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "DESCRIBE",
                status: "\(picked.count)/\(ListDescriptor.maxCount)",
                backAction: { dismiss() },
                context: .sheet,
                rightView: {
                    AnyView(
                        Button(action: save) {
                            Text("SAVE")
                                .font(.appCaptionBold).tracking(1)
                                .foregroundStyle(canSave ? AppColors.accent : AppColors.ink.tertiary)
                        }
                        .disabled(!canSave)
                    )
                }
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(target.name)
                            .font(.appMonospacedCaption(size: 22, weight: .bold))
                            .foregroundStyle(AppColors.ink.primary)
                        Text("ON \(listName.uppercased())")
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .tracking(1.5)
                            .foregroundStyle(AppColors.ink.tertiary)
                    }

                    DossierSectionLabel(text: required ? "WHAT'S IT LIKE · 1 TO 5 WORDS OR SHORT PHRASES"
                                                       : "WHAT'S IT LIKE · OPTIONAL")
                    Text("Say what is specific to this place. The list's name already covers the rest.")
                        .font(.appCaption)
                        .foregroundStyle(AppColors.ink.secondary)

                    if !picked.isEmpty {
                        FlowLayout(spacing: 8) {
                            ForEach(picked, id: \.self) { d in
                                Button { picked.removeAll { $0 == d } } label: {
                                    DescriptorChip(text: d, isOn: true, trailing: "×")
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if picked.count < ListDescriptor.maxCount {
                        HStack(spacing: 8) {
                            TextField("e.g. cutty, loud, candlelit", text: $draft)
                                .font(.appMonospacedCaption(size: 14))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($draftFocused)
                                .onSubmit(addDraft)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .overlay(Rectangle().stroke(AppColors.ink.primary.opacity(0.85), lineWidth: 1))
                            Button(action: addDraft) {
                                Text("ADD")
                                    .font(.appMonospacedCaption(size: 11, weight: .bold)).tracking(1)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14).padding(.vertical, 11)
                                    .background(AppColors.accent)
                            }
                            .buttonStyle(.plain)
                        }
                        if let draftError {
                            Text(draftError)
                                .font(.appCaption)
                                .foregroundStyle(AppColors.error)
                        }
                    }

                    let here = suggestions.filter { $0.for_this_place && !picked.contains($0.descriptor) }
                    let common = suggestions.filter { !$0.for_this_place && !picked.contains($0.descriptor) }
                    if !here.isEmpty { suggestionBlock("OTHERS SAID", here) }
                    if !common.isEmpty { suggestionBlock("USED ON OTHER LISTS", common) }

                    DossierSectionLabel(text: "COMMENT · OPTIONAL")
                    TextField("What's it like?", text: $comment, axis: .vertical)
                        .font(.appBody)
                        .lineLimit(3...6)
                        .padding(12)
                        .overlay(Rectangle().stroke(AppColors.ink.primary.opacity(0.85), lineWidth: 1))
                        .onChange(of: comment) { _, new in
                            if new.count > ListDescriptor.maxCommentChars {
                                comment = String(new.prefix(ListDescriptor.maxCommentChars))
                            }
                        }
                    Text("\(comment.count)/\(ListDescriptor.maxCommentChars)")
                        .font(.appMonospacedCaption(size: 10))
                        .foregroundStyle(AppColors.ink.tertiary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(20)
            }
        }
        .background(AppColors.paper.background.ignoresSafeArea())
        .terminalHeaderScreenChrome()
        .onAppear {
            picked = target.descriptors
            comment = target.comment ?? ""
        }
        .task { suggestions = await CuratorListService.suggestions(venueId: target.key) }
    }

    private func suggestionBlock(_ title: String, _ items: [CuratorListService.Suggestion]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.appMonospacedCaption(size: 10, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(AppColors.ink.tertiary)
            FlowLayout(spacing: 8) {
                ForEach(items, id: \.self) { s in
                    Button { add(s.descriptor) } label: {
                        DescriptorChip(text: s.descriptor, trailing: "\(s.uses)")
                    }
                    .buttonStyle(.plain)
                    .disabled(picked.count >= ListDescriptor.maxCount)
                }
            }
        }
    }

    private func addDraft() {
        let raw = draft.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return }
        guard ListDescriptor.normalize(raw) != nil else {
            draftError = "Up to \(ListDescriptor.maxWords) words and \(ListDescriptor.maxChars) characters."
            return
        }
        add(raw)
        draft = ""
        draftFocused = true
    }

    private func add(_ raw: String) {
        guard let d = ListDescriptor.normalize(raw), !picked.contains(d),
              picked.count < ListDescriptor.maxCount else { return }
        draftError = nil
        picked.append(d)
    }

    private func save() {
        guard canSave else { return }
        onSave(picked, comment)
        dismiss()
    }
}

// MARK: - Save one thing to a list (venue, building, place or lore pages)

/// The one "add to list" sheet every detail page opens. On a public list a
/// venue, building or place gets its descriptors first, since an undescribed
/// entry stays out of search.
struct SaveToListSheet: View {
    let item: ListAddition
    /// Runs after the item lands on a list (the building page records it as a
    /// taste signal).
    var onAdded: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var vm = ListsViewModel()
    @State private var isCreatingNew = false
    @State private var newListName = ""
    /// A public list needs descriptors first, so the editor opens before the add.
    @State private var describing: (list: DisplayList, target: DescribeTarget)? = nil
    @FocusState private var newListFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: { dismiss() }) {
                    Image(systemName: "xmark")
                        .font(.appHeadline.bold())
                        .foregroundStyle(AppColors.accent)
                        .frame(width: 32, height: 32, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                Text("ADD_TO_LIST")
                    .font(.appMonospacedCaption(size: 14, weight: .bold))
                    .foregroundStyle(AppColors.ink.primary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    newListRow
                    ForEach(vm.lists) { list in
                        listRow(list)
                    }
                }
                .padding(20)
            }
        }
        .background(AppColors.paper.background.ignoresSafeArea())
        .onAppear { vm.load() }
        .sheet(isPresented: Binding(get: { describing != nil }, set: { if !$0 { describing = nil } })) {
            if let d = describing {
                VenueNotesEditorSheet(target: d.target, listName: d.list.name, required: true) { descs, comment in
                    store(item.described(descs, comment), in: d.list.id)
                }
            }
        }
    }

    @ViewBuilder
    private var newListRow: some View {
        if isCreatingNew {
            HStack(spacing: 8) {
                TextField("List name", text: $newListName)
                    .font(.appMonospacedCaption(size: 14))
                    .focused($newListFieldFocused)
                    .onSubmit(createAndAdd)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .overlay(Rectangle().stroke(AppColors.ink.primary.opacity(0.85), lineWidth: 1))
                Button(action: createAndAdd) {
                    Text("ADD")
                        .font(.appMonospacedCaption(size: 11, weight: .bold)).tracking(1)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        .background(AppColors.accent)
                }
                .buttonStyle(.plain)
                .disabled(newListName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } else {
            Button {
                isCreatingNew = true
                newListFieldFocused = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                    Text("NEW LIST").tracking(1)
                    Spacer()
                }
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .foregroundStyle(AppColors.accent)
                .padding(14)
                .overlay(Rectangle().stroke(AppColors.accent, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    private func listRow(_ list: DisplayList) -> some View {
        let inList = item.isOn(list)
        return Button { add(to: list) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(list.name)
                        .font(.appSubheadlineSemi)
                        .foregroundStyle(inList ? AppColors.ink.tertiary : AppColors.ink.primary)
                    Text(inList ? "ALREADY ADDED"
                                : "\(list.entryCount) ENTRIES\(list.isPublic ? " · PUBLIC" : "")")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(AppColors.ink.tertiary)
                }
                Spacer()
                Image(systemName: inList ? "checkmark" : "plus")
                    .foregroundStyle(inList ? AppColors.ink.tertiary : AppColors.accent)
            }
            .padding(14)
            .dossierCard(radius: 0)
        }
        .buttonStyle(.plain)
        .disabled(inList)
    }

    /// A new list is private, so no descriptors are asked for yet.
    private func createAndAdd() {
        let trimmed = newListName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let list = ListStorageService.shared.createList(name: trimmed)
        store(item, in: list.id)
        dismiss()
    }

    private func add(to list: DisplayList) {
        guard !item.isOn(list) else { return }
        if list.isPublic, let target = item.describeTarget {
            describing = (list, target)
        } else {
            store(item, in: list.id)
        }
    }

    private func store(_ addition: ListAddition, in listId: String) {
        switch addition {
        case .building(let b): vm.addBuilding(b, to: listId)
        case .venue(let v):    vm.addVenue(v, to: listId)
        case .lore(let l):     vm.addLore(l, to: listId)
        }
        onAdded?()
    }
}

// MARK: - Thumbnail for non-building list entries

/// The same 56pt square the building cards use: the entry's own photo first,
/// else a Look Around still of where it is, else a plain tile.
struct ListEntryThumb: View {
    let name: String
    let photoURL: String?
    let lat: Double?
    let lng: Double?

    var body: some View {
        Group {
            if let url = photoURL.flatMap(URL.init(string:)) {
                CachedFirstAvailableImage(urls: [url], contentMode: .fill) { lookAround }
            } else {
                lookAround
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var lookAround: some View {
        if lat != nil, lng != nil {
            // No BIN: the provider keys these by coordinates.
            LookAroundThumb(bin: "", name: name, lat: lat, lng: lng)
        } else {
            AppColors.paper.inset
        }
    }
}

// MARK: - Venue card inside a list

struct ListVenueCard: View {
    let venue: StoredVenue
    /// On a public list an undescribed place is what blocks search, so it asks.
    let needsDescriptors: Bool
    let onDescribe: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
        ListEntryThumb(name: venue.name, photoURL: venue.photoURL, lat: venue.latitude, lng: venue.longitude)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Rectangle().fill(VenueCategory.color(for: venue.category)).frame(width: 8, height: 8)
                Text((venue.category ?? "Venue").uppercased())
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .foregroundStyle(VenueCategory.color(for: venue.category))
                    .lineLimit(1)
                Spacer()
                Button(action: onDescribe) {
                    Text(venue.isDescribed ? "EDIT" : "DESCRIBE")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(needsDescriptors ? .white : AppColors.accent)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(needsDescriptors ? AppColors.accent : Color.clear)
                }
                .buttonStyle(.plain)
            }

            Text(venue.name)
                .font(.appSubheadlineSemi)
                .foregroundStyle(AppColors.ink.primary)
                .lineLimit(2)

            if venue.isDescribed {
                FlowLayout(spacing: 6) {
                    ForEach(venue.descriptors, id: \.self) { DescriptorChip(text: $0) }
                }
            } else if needsDescriptors {
                Text("Needs a descriptor to be public.")
                    .font(.appCaption)
                    .foregroundStyle(AppColors.accent)
            }

            if let comment = venue.comment, !comment.isEmpty {
                Text("\u{201C}\(comment)\u{201D}")
                    .font(.appCaption)
                    .italic()
                    .foregroundStyle(AppColors.ink.secondary)
                    .lineLimit(3)
            }
        }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dossierCard()
    }
}

// MARK: - Descriptors on building and place cards

/// Descriptor chips and an EDIT/DESCRIBE button, under a building or place
/// card. Borderless style so the tap doesn't fall through to the row's link.
struct ListDescriptorStrip: View {
    let descriptors: [String]
    let comment: String?
    let onDescribe: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                if descriptors.isEmpty {
                    Text("NO DESCRIPTORS")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(AppColors.ink.tertiary)
                } else {
                    FlowLayout(spacing: 6) {
                        ForEach(descriptors, id: \.self) { DescriptorChip(text: $0) }
                    }
                }
                Spacer(minLength: 0)
                Button(action: onDescribe) {
                    Text(descriptors.isEmpty ? "DESCRIBE" : "EDIT")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(AppColors.accent)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .overlay(Rectangle().stroke(AppColors.accent, lineWidth: 1))
                }
                .buttonStyle(.borderless)
            }
            if let comment, !comment.isEmpty {
                Text("\u{201C}\(comment)\u{201D}")
                    .font(.appCaption)
                    .italic()
                    .foregroundStyle(AppColors.ink.secondary)
                    .lineLimit(3)
            }
        }
    }
}

// MARK: - Public toggle (list hero)

struct ListPublishControl: View {
    let list: DisplayList
    let vm: ListsViewModel
    /// Called after the list's visibility changed, so the host can redraw.
    var onChanged: () -> Void = {}
    /// Opens the editor on the first place still missing descriptors.
    let onDescribeNext: (DescribeTarget) -> Void

    @Environment(AppState.self) private var appState
    @State private var isWorking = false
    @State private var error: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(list.isPublic ? "PUBLIC" : "PRIVATE")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(list.isPublic ? AppColors.accent : AppColors.ink.secondary)
                Spacer()
                if isWorking { ProgressView().scaleEffect(0.7) }
                Button(action: toggle) {
                    Text(list.isPublic ? "MAKE PRIVATE" : "MAKE PUBLIC")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(list.isPublic ? AppColors.ink.primary : .white)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(list.isPublic ? Color.clear : AppColors.accent)
                        .overlay(Rectangle().stroke(list.isPublic ? AppColors.ink.primary.opacity(0.85) : AppColors.accent,
                                                    lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isWorking)
            }
            Text(list.describables.isEmpty
                 ? "Places, buildings, parks and venues on a public list help search find them. Add some with +."
                 : list.isPublic
                 ? "Anyone can see this list. Its places and descriptors help search find them."
                 : "Only you can see this list. If five or more people save a place, it counts toward an anonymous \u{201C}saved by\u{201D} number; nothing else leaves it.")
                .font(.appCaption)
                .foregroundStyle(AppColors.ink.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error)
                    .font(.appCaption)
                    .foregroundStyle(AppColors.error)
            }
        }
    }

    private func toggle() {
        error = nil
        let goingPublic = !list.isPublic
        if goingPublic {
            guard appState.requireAccount(toDo: "publish lists") else { return }
            if let next = list.undescribed.first {
                let n = list.undescribed.count
                error = "\(n) place\(n == 1 ? "" : "s") need\(n == 1 ? "s" : "") a descriptor first."
                onDescribeNext(next)
                return
            }
        }
        isWorking = true
        Task {
            do {
                try await vm.setPublic(goingPublic, listId: list.id)
                onChanged()
                if goingPublic { PostHogService.shared.capture("list_published", properties: ["venues": list.venues.count]) }
            } catch {
                self.error = error.localizedDescription
            }
            isWorking = false
        }
    }
}

// MARK: - "On these lists" (venue, building and place pages)

/// `venueId` is the list key: a venue id, "bin:<bin>" or "place:<id>".

struct VenueOnListsSection: View {
    let venueId: String
    @Environment(AppState.self) private var appState
    @State private var entries: [CuratorListService.PublicListEntry] = []
    @State private var flagged: Set<String> = []

    // A VStack, not a Group: a Group with nothing in it is no view at all, so
    // its .task never ran and the section could never load itself.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Zero-height anchor so the stack always has a child to appear.
            Color.clear.frame(height: 0)
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("ON \(entries.count) LIST\(entries.count == 1 ? "" : "S")")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(2)
                        .foregroundStyle(.secondary)
                    ForEach(entries) { e in row(e) }
                }
            }
        }
        .task(id: venueId) { entries = await CuratorListService.publicLists(venueId: venueId) }
    }

    private func row(_ e: CuratorListService.PublicListEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.list_name)
                        .font(.appSubheadlineSemi)
                        .foregroundStyle(.primary)
                    Text([e.author.map { "BY \($0.uppercased())" }, "\(e.place_count) PLACES", e.mood?.uppercased()]
                            .compactMap { $0 }.joined(separator: " · "))
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { flag(e) } label: {
                    Text(flagged.contains(e.list_id) ? "REPORTED" : "REPORT")
                        .font(.appMonospacedCaption(size: 9, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(flagged.contains(e.list_id))
            }
            FlowLayout(spacing: 6) {
                ForEach(e.descriptors, id: \.self) { DescriptorChip(text: $0) }
            }
            if let c = e.comment, !c.isEmpty {
                Text("\u{201C}\(c)\u{201D}")
                    .font(.appBody)
                    .italic()
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private func flag(_ e: CuratorListService.PublicListEntry) {
        guard appState.requireAccount(toDo: "report lists"),
              let userId = appState.currentUser?.id.uuidString else { return }
        flagged.insert(e.list_id)
        Task { _ = await CuratorListService.flag(listId: e.list_id, userId: userId) }
    }
}

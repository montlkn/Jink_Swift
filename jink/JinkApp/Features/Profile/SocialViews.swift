import SwiftUI
import Supabase

/// A profile to open over whatever is on screen. RootView presents it, so
/// any author, commenter or Activity row can open one without its own sheet.
struct ProfileRoute: Identifiable, Hashable {
    let id: String
}

// MARK: - Person row

/// A person in a list. The dot is their dominant archetype colour, the same
/// read as their orb, without running a GPU orb for every row.
struct PersonRowView<Trailing: View>: View {
    let person: PersonRow
    @ViewBuilder var trailing: () -> Trailing

    private var archetype: String? {
        guard let raw = person.primaryArchetype, !raw.isEmpty else { return nil }
        return raw.styleDisplayLabel()
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(String(person.displayName.prefix(1)).uppercased())
                .font(.appCaptionBold)
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(AppColors.archetypeColor(for: archetype ?? ""), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text("@" + person.displayName)
                        .font(.appSubheadlineSemi)
                        .foregroundStyle(AppColors.ink.primary)
                        .lineLimit(1)
                    if person.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.appMicro)
                            .foregroundStyle(AppColors.ink.tertiary)
                            .accessibilityLabel("Private account")
                    }
                }
                if let archetype {
                    Text(archetype)
                        .font(.appCaption)
                        .foregroundStyle(AppColors.ink.tertiary)
                }
            }

            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dossierCard()
    }
}

extension PersonRowView where Trailing == EmptyView {
    init(person: PersonRow) {
        self.init(person: person, trailing: { EmptyView() })
    }
}

// MARK: - People search lane

/// The search bar's dropdown for an @ query: usernames, live as you type.
struct PeopleSuggestionsLane: View {
    /// The raw field text, leading @ included.
    let query: String
    let onSelect: (PersonRow) -> Void

    @State private var results: [PersonRow] = []
    @State private var searching = false

    private var term: String {
        String(query.drop(while: { $0 == "@" })).trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DossierSectionLabel(text: "PEOPLE")
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

            if term.count < 2 {
                hint("Type at least two letters of a username.")
            } else if results.isEmpty {
                hint(searching ? "Searching…" : "No one by that name.")
            } else {
                ForEach(results) { person in
                    Button { onSelect(person) } label: { row(person) }
                        .buttonStyle(.plain)
                }
            }
        }
        .task(id: term) {
            guard term.count >= 2 else {
                results = []
                return
            }
            searching = true
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            results = await SocialService.shared.search(term)
            searching = false
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.appCaption)
            .foregroundStyle(AppColors.ink.tertiary)
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
    }

    private func row(_ person: PersonRow) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(AppColors.archetypeColor(for: person.primaryArchetype?.styleDisplayLabel() ?? ""))
                .frame(width: 10, height: 10)
            Text("@" + person.displayName)
                .font(.appSubheadlineSemi)
                .foregroundStyle(AppColors.ink.primary)
            if person.isPrivate {
                Image(systemName: "lock.fill")
                    .font(.appMicro)
                    .foregroundStyle(AppColors.ink.tertiary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }
}

// MARK: - Liked by

/// Who liked a post. A sheet with its own navigation, so tapping a person
/// pushes their Passport here instead of fighting the sheet for the screen.
struct LikersView: View {
    let postId: String

    @Environment(\.dismiss) private var dismiss
    @State private var people: [PersonRow] = []
    @State private var loading = true
    @State private var selected: PersonRow? = nil

    var body: some View {
        NavigationStack {
            ZStack {
                AppColors.paper.background.ignoresSafeArea()

                VStack(spacing: 0) {
                    TerminalHeader(title: "Liked by", count: loading ? nil : people.count,
                                   backAction: { dismiss() }, context: .sheet)

                    if loading {
                        ProgressView()
                            .tint(AppColors.accent)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if people.isEmpty {
                        Text("No likes yet.")
                            .font(.appSubheadline)
                            .foregroundStyle(AppColors.ink.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 8) {
                                ForEach(people) { person in
                                    Button { selected = person } label: {
                                        PersonRowView(person: person) {
                                            Image(systemName: "chevron.right")
                                                .font(.appCaption2)
                                                .foregroundStyle(AppColors.ink.tertiary)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                            .padding(.vertical, 8)
                        }
                    }
                }
            }
            .navigationBarHidden(true)
            .navigationDestination(item: $selected) { person in
                UserProfileView(profileId: person.id)
            }
        }
        .task {
            people = await SocialService.shared.likers(of: postId)
            loading = false
        }
    }
}

// MARK: - Followers / following

struct FollowListView: View {
    enum Mode {
        case followers, following
        var title: String { self == .followers ? "Followers" : "Following" }
    }

    let ownerId: String
    let mode: Mode

    @Environment(\.dismiss) private var dismiss
    @State private var people: [PersonRow] = []
    @State private var loading = true
    @State private var selected: PersonRow? = nil

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(title: mode.title, count: loading ? nil : people.count, backAction: { dismiss() })

                if loading {
                    ProgressView()
                        .tint(AppColors.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if people.isEmpty {
                    Text(mode == .followers ? "No followers yet." : "Not following anyone yet.")
                        .font(.appSubheadline)
                        .foregroundStyle(AppColors.ink.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(people) { person in
                                Button { selected = person } label: {
                                    PersonRowView(person: person) {
                                        Image(systemName: "chevron.right")
                                            .font(.appCaption2)
                                            .foregroundStyle(AppColors.ink.tertiary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                }
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .navigationDestination(item: $selected) { person in
            UserProfileView(profileId: person.id)
        }
        .task {
            people = mode == .followers
                ? await SocialService.shared.followers(of: ownerId)
                : await SocialService.shared.following(of: ownerId)
            loading = false
        }
    }
}

// MARK: - Public lists

struct PublicListsView: View {
    let ownerId: String
    let ownerHandle: String

    @Environment(\.dismiss) private var dismiss
    @State private var lists: [ProfileListSummary] = []
    @State private var loading = true
    @State private var selected: ProfileListSummary? = nil

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(title: "Lists", count: loading ? nil : lists.count, backAction: { dismiss() })

                if loading {
                    ProgressView()
                        .tint(AppColors.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if lists.isEmpty {
                    Text("\(ownerHandle) has no public lists yet.")
                        .font(.appSubheadline)
                        .foregroundStyle(AppColors.ink.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(lists) { list in
                                Button { selected = list } label: { card(list) }
                                    .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                }
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .navigationDestination(item: $selected) { list in
            PublicListDetailView(list: list)
        }
        .task {
            lists = await SocialService.shared.lists(of: ownerId)
            loading = false
        }
    }

    private func card(_ list: ProfileListSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(list.name)
                    .font(.appSubheadlineSemi)
                    .foregroundStyle(AppColors.ink.primary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.appCaption2)
                    .foregroundStyle(AppColors.ink.tertiary)
            }
            if let tagline = list.tagline, !tagline.isEmpty {
                Text(tagline)
                    .font(.appCaption)
                    .foregroundStyle(AppColors.ink.secondary)
                    .lineLimit(2)
            }
            Text("\(list.itemCount) \(list.itemCount == 1 ? "place" : "places")")
                .font(.appCaption)
                .foregroundStyle(AppColors.ink.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dossierCard()
    }
}

struct PublicListDetailView: View {
    let list: ProfileListSummary

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var items: [ProfileListItem] = []
    @State private var loading = true
    @State private var selectedBuilding: SavedRef? = nil
    @State private var presentedDetail: SavedDetail? = nil
    @State private var presentedVenue: VenueHit? = nil

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(title: list.name, count: loading ? nil : items.count, backAction: { dismiss() })

                if loading {
                    ProgressView()
                        .tint(AppColors.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if items.isEmpty {
                    Text("This list is empty.")
                        .font(.appSubheadline)
                        .foregroundStyle(AppColors.ink.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if let tagline = list.tagline, !tagline.isEmpty {
                                Text(tagline)
                                    .font(.appSubheadline)
                                    .foregroundStyle(AppColors.ink.secondary)
                                    .padding(.bottom, 4)
                            }
                            ForEach(items) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    Button { open(item) } label: {
                                        SavedRefCard(ref: item.savedRef)
                                    }
                                    .buttonStyle(.plain)
                                    if let descriptors = item.descriptors, !descriptors.isEmpty {
                                        FlowLayout(spacing: 6) {
                                            ForEach(descriptors, id: \.self) { DescriptorChip(text: $0) }
                                        }
                                    }
                                    if let comment = item.comment, !comment.isEmpty {
                                        Text(comment)
                                            .font(.appCaption)
                                            .foregroundStyle(AppColors.ink.secondary)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                }
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .task {
            items = await SocialService.shared.listItems(listId: list.id)
            loading = false
        }
        .sheet(item: $selectedBuilding) { ref in
            BuildingInfoView(
                bin: ref.refId,
                name: ref.title,
                address: ref.address ?? "",
                latitude: ref.lat,
                longitude: ref.lng,
                preloadedBuilding: BuildingCacheService.shared.cachedBuilding(for: ref.refId)
            )
            .presentationDetents([.large])
        }
        .sheet(item: $presentedDetail) { detail in
            switch detail {
            case .lore(let event):    LoreEventSheet(event: event).environment(appState)
            case .plaque(let plaque): PlaqueSheet(plaque: plaque).environment(appState)
            case .wiki(let wikiItem): LoreDetailSheet(item: wikiItem).environment(appState)
            case .place(let place):   PlaceDetailSheet(place: place).environment(appState)
            }
        }
        .sheet(item: $presentedVenue) { venue in
            VenueDetailSheet(venue: venue)
                .environment(appState)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    /// Same routing as the Liked page: buildings and lore reopen their real
    /// record, venues open the in-app venue page.
    private func open(_ item: ProfileListItem) {
        let ref = item.savedRef
        switch ref.kind {
        case .building:
            selectedBuilding = ref
        case .venue:
            presentedVenue = VenueHit(saved: ref)
        default:
            Task {
                let events: [LoreEvent]? = try? await SupabaseService.shared.client
                    .from("lore_events")
                    .select("id,title,summary,category,lat,lng,address,year,source_url,image_url,status,media,contributed_by")
                    .eq("id", value: ref.refId)
                    .limit(1)
                    .execute()
                    .value
                if let event = events?.first { presentedDetail = .lore(event) }
            }
        }
    }
}

// MARK: - Follow requests

/// People asking to follow your private account.
struct FollowRequestsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var people: [PersonRow] = []
    @State private var loading = true
    @State private var working: String? = nil
    @State private var selected: PersonRow? = nil

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(title: "Requests", count: loading ? nil : people.count, backAction: { dismiss() })

                if loading {
                    ProgressView()
                        .tint(AppColors.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if people.isEmpty {
                    Text("No requests right now.")
                        .font(.appSubheadline)
                        .foregroundStyle(AppColors.ink.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(people) { person in
                                Button { selected = person } label: {
                                    PersonRowView(person: person) {
                                        RequestButtons(
                                            isWorking: working == person.id,
                                            onAccept: { Task { await respond(person, accept: true) } },
                                            onDecline: { Task { await respond(person, accept: false) } }
                                        )
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                }
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .navigationDestination(item: $selected) { person in
            UserProfileView(profileId: person.id)
        }
        .task {
            people = await SocialService.shared.followRequests()
            loading = false
        }
    }

    private func respond(_ person: PersonRow, accept: Bool) async {
        guard working == nil else { return }
        working = person.id
        defer { working = nil }
        if (try? await SocialService.shared.respond(to: person.id, accept: accept)) != nil {
            people.removeAll { $0.id == person.id }
            if let uid = appState.currentUser?.id.uuidString {
                await appState.passportVM.fetchSocialCounts(userId: uid)
            }
        }
    }
}

/// Accept / Decline pair, shared by the Requests page and Activity.
struct RequestButtons: View {
    let isWorking: Bool
    let onAccept: () -> Void
    let onDecline: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onAccept) {
                Text("Accept")
                    .font(.appCaptionSemi)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(AppColors.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            Button(action: onDecline) {
                Text("Decline")
                    .font(.appCaptionSemi)
                    .foregroundStyle(AppColors.ink.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .overlay(Capsule().stroke(AppColors.ink.hairline.opacity(0.6), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .disabled(isWorking)
        .opacity(isWorking ? 0.5 : 1)
    }
}

// MARK: - Blocked accounts

struct BlockedUsersView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var people: [PersonRow] = []
    @State private var loading = true
    @State private var working: String? = nil

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(title: "Blocked", count: loading ? nil : people.count, backAction: { dismiss() })

                if loading {
                    ProgressView()
                        .tint(AppColors.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if people.isEmpty {
                    Text("You haven't blocked anyone.")
                        .font(.appSubheadline)
                        .foregroundStyle(AppColors.ink.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(people) { person in
                                PersonRowView(person: person) {
                                    Button {
                                        Task { await unblock(person) }
                                    } label: {
                                        Text(working == person.id ? "…" : "Unblock")
                                            .font(.appCaptionSemi)
                                            .foregroundStyle(AppColors.accent)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .overlay(Capsule().stroke(AppColors.accent.opacity(0.5), lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(working != nil)
                                }
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                }
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .task {
            people = await SocialService.shared.blockedUsers()
            loading = false
        }
    }

    private func unblock(_ person: PersonRow) async {
        working = person.id
        defer { working = nil }
        if (try? await SocialService.shared.unblock(person.id)) != nil {
            people.removeAll { $0.id == person.id }
        }
    }
}

// MARK: - Username prompt

/// Following needs a username, so follower lists and Activity always show a
/// real name. Uses the same `set_username` path as the Passport header.
struct UsernamePromptSheet: View {
    let reason: String
    let onSaved: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var error: String? = nil
    @State private var saving = false
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 14) {
                TerminalHeader(title: "Pick a username", backAction: { dismiss() }, context: .sheet)

                VStack(alignment: .leading, spacing: 12) {
                    Text(reason)
                        .font(.appSubheadline)
                        .foregroundStyle(AppColors.ink.secondary)

                    HStack(spacing: 4) {
                        Text("@")
                            .font(.appBody)
                            .foregroundStyle(AppColors.ink.tertiary)
                        TextField("username", text: $draft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focused)
                            .submitLabel(.done)
                            .onSubmit { save() }
                    }
                    .dossierFieldStyle()

                    Text(error ?? "3 to 20 characters: letters, numbers, underscore.")
                        .font(.appCaption)
                        .foregroundStyle(error == nil ? AppColors.ink.tertiary : AppColors.error)

                    Button(action: save) {
                        HStack(spacing: 6) {
                            if saving { ProgressView().tint(.white) }
                            Text("Save and follow")
                                .font(.appCalloutSemi)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .foregroundStyle(.white)
                        .background(canSave ? AppColors.accent : AppColors.ink.hairline,
                                    in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSave)
                }
                .padding(.horizontal, 20)

                Spacer()
            }
        }
        .onAppear { focused = true }
    }

    private var canSave: Bool {
        !saving && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        guard canSave else { return }
        saving = true
        error = nil
        Task {
            let failure = await appState.passportVM.setUsername(draft)
            saving = false
            if let failure {
                error = failure
            } else {
                dismiss()
                onSaved()
            }
        }
    }
}

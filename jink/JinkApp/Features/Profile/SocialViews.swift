import SwiftUI
import Supabase

/// A profile to open over whatever is on screen. RootView presents it, so
/// any author, commenter or Activity row can open one without its own sheet.
struct ProfileRoute: Identifiable, Hashable {
    let id: String
    /// A shared sticker link (/c/<user>/<bin>): open on that cutout.
    var focusBin: String? = nil
    /// A shared list link (/li/<user>/<list>): open on that list.
    var focusListId: String? = nil
}

// MARK: - Person row

/// A person in a list. The card is their archetype colour and the avatar is
/// their orb, the same read as their Passport.
struct PersonRowView<Trailing: View>: View {
    let person: PersonRow
    @ViewBuilder var trailing: () -> Trailing

    private var archetype: String? {
        guard let raw = person.primaryArchetype, !raw.isEmpty else { return nil }
        return raw.styleDisplayLabel()
    }

    var body: some View {
        let tint = AppColors.archetypeColor(for: archetype ?? "")
        let ink: Color = archetype == nil ? AppColors.ink.primary : (tint.prefersDarkText ? .black : .white)
        HStack(spacing: 12) {
            MiniOrb(archetype: archetype, size: 40)
                .overlay(Circle().stroke(ink.opacity(0.25), lineWidth: 1))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text("@" + person.displayName)
                        .font(.appSubheadlineSemi)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                    if person.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.appMicro)
                            .foregroundStyle(ink.opacity(0.7))
                            .accessibilityLabel("Private account")
                    }
                }
                if let archetype {
                    Text(archetype.uppercased())
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(ink.opacity(0.75))
                }
            }

            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if archetype == nil {
                Rectangle().fill(AppColors.paper.card)
            } else {
                // Lit from the same corner as the orb.
                Rectangle().fill(LinearGradient(
                    colors: [tint.opacity(0.88), tint],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))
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
            MiniOrb(archetype: person.primaryArchetype?.styleDisplayLabel(), size: 24)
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
    /// Set by callers that show profiles as a full page. The caller closes
    /// this sheet and opens the page; nil pushes inside the sheet instead.
    var onOpenProfile: ((String) -> Void)? = nil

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
                                    Button {
                                        if let onOpenProfile { onOpenProfile(person.id) } else { selected = person }
                                    } label: {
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
    /// Opened from a shared list link: pushes that list once loaded.
    var focusListId: String? = nil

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
            PublicListDetailView(list: list, ownerId: ownerId, ownerHandle: ownerHandle) {
                // Back to their profile: pop the list, then their Lists page.
                selected = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { dismiss() }
            }
        }
        .task {
            lists = await SocialService.shared.lists(of: ownerId)
            loading = false
            if let focusListId, selected == nil {
                selected = lists.first { $0.id.lowercased() == focusListId.lowercased() }
            }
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
    /// Whose list it is: the byline, and whether ADD TO MY LISTS shows.
    var ownerId: String? = nil
    var ownerHandle: String? = nil
    /// Opens the owner's profile. The caller knows how to get there (back
    /// out of their profile's Lists, or present it from your saved lists).
    var onOpenOwner: (() -> Void)? = nil

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var items: [ProfileListItem] = []
    @State private var loading = true
    @State private var presentedPage: SavedRefPage? = nil
    @State private var loadingKey: String? = nil
    @State private var saved = false
    @State private var saving = false

    private var isMine: Bool {
        guard let ownerId else { return false }
        return ownerId.lowercased() == appState.currentUser?.id.uuidString.lowercased()
    }

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(title: list.name, count: loading ? nil : items.count, backAction: { dismiss() })
                listBar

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
                            RouteListButton(stops: items.compactMap(RouteStop.init(listItem:)))
                                .padding(.bottom, 4)
                            ForEach(items) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    Button { open(item) } label: {
                                        SavedRefCard(ref: item.savedRef, isLoading: loadingKey == item.savedRef.key)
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
            async let fetched = SocialService.shared.listItems(listId: list.id)
            if let me = appState.currentUser?.id.uuidString, !isMine {
                saved = await SocialService.shared.isListSaved(list.id, userId: me)
            }
            items = await fetched
            loading = false
        }
        .savedRefSheet($presentedPage)
    }

    /// "BY @HANDLE" (opens their profile) and ADD TO MY LISTS.
    @ViewBuilder private var listBar: some View {
        if ownerHandle != nil || (ownerId != nil && !isMine) {
            HStack(spacing: 12) {
                if let ownerHandle {
                    Button { onOpenOwner?() } label: {
                        Text("BY @" + ownerHandle.trimmingCharacters(in: CharacterSet(charactersIn: "@")).uppercased())
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(AppColors.ink.primary)
                            .underline()
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .disabled(onOpenOwner == nil)
                    .accessibilityHint("Opens their profile")
                }
                Spacer(minLength: 8)
                if ownerId != nil, !isMine {
                    Button(action: toggleSave) {
                        Text(saved ? "✓ IN YOUR LISTS" : "+ ADD TO MY LISTS")
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(saved ? AppColors.ink.secondary : AppColors.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .overlay(Rectangle().stroke(saved ? AppColors.ink.hairline : AppColors.accent, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(saving)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }

    private func toggleSave() {
        guard appState.requireAccount(toDo: "save lists"),
              let me = appState.currentUser?.id.uuidString else { return }
        saving = true
        Task {
            let ok = saved
                ? await SocialService.shared.unsaveList(list.id, userId: me)
                : await SocialService.shared.saveList(list.id)
            if ok { saved.toggle() }
            saving = false
        }
    }

    /// Same routing as the Liked page: every kind opens its in-app sheet.
    private func open(_ item: ProfileListItem) {
        // A spot opens its post on the map (closing this profile page).
        if item.itemType == "spot" {
            appState.presentedProfile = nil
            appState.requestedTab = "map"
            appState.focusPostId = item.refId
            return
        }
        let ref = item.savedRef
        guard loadingKey == nil else { return }
        loadingKey = ref.key
        Task {
            let page = await SavedRefResolver.page(for: ref)
            loadingKey = nil
            presentedPage = page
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

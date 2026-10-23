import SwiftUI
import Auth

struct ListsView: View {
    @State private var vm = ListsViewModel()
    @State private var selectedList: DisplayList? = nil
    /// Other people's public lists you added. Live: their edits show here.
    @State private var savedLists: [ProfileListSummary] = []
    @State private var selectedSaved: ProfileListSummary? = nil
    @State private var editMode = false
    @State private var showRoutes = false
    @State private var routeStore = SavedRouteService.shared
    @State private var showWishlist = false
    @State private var showLiked = false
    @State private var showPassages = false
    private var wishlist: WishlistService { .shared }
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: "LISTS",
                    backAction: { dismiss() },
                    rightView: {
                        AnyView(
                            Group {
                                if !vm.lists.isEmpty {
                                    Button(action: {
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                            editMode.toggle()
                                        }
                                    }) {
                                        Text(editMode ? "Done" : "Edit")
                                            .fontWeight(.medium)
                                    }
                                }
                            }
                        )
                    }
                )

                // Two plain sections. What the app keeps for you on its own,
                // then the lists you make. Each row says how things get in,
                // because "what's the difference between these" was the
                // confusing part.
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        sectionHeader("SAVED FOR YOU", note: "These fill themselves as you use Jink.")
                        builtInCollections

                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .firstTextBaseline) {
                                sectionHeader("YOUR LISTS", note: "Group buildings, stories and spots. Keep them or share them.")
                                Spacer(minLength: 8)
                                if !editMode {
                                    Button { vm.showCreateSheet = true } label: {
                                        Text("+ NEW LIST")
                                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                                            .tracking(1)
                                            .foregroundStyle(AppColors.accent)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            if editMode {
                                Text("TAP A LIST TO DELETE IT")
                                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                                    .tracking(1)
                                    .foregroundStyle(AppColors.accent)
                            }
                            if vm.isLoading {
                                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
                            } else if vm.lists.isEmpty {
                                emptyState
                            } else {
                                LazyVGrid(columns: columns, spacing: 16) {
                                    ForEach(vm.lists) { list in
                                        ListCardView(list: list, isEditing: editMode) {
                                            if editMode {
                                                confirmDelete(list)
                                            } else {
                                                selectedList = list
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        if !savedLists.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                sectionHeader("SAVED FROM OTHERS", note: "Their lists, kept live. Edits they make show here.")
                                ForEach(savedLists) { list in
                                    Button { selectedSaved = list } label: { savedRow(list) }
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 24)
                }
            }
        }
        .terminalHeaderScreenChrome()
        .sheet(isPresented: $vm.showCreateSheet) {
            CreateListSheet(vm: vm)
        }
        .navigationDestination(isPresented: $showRoutes) {
            SavedRoutesView()
        }
        .navigationDestination(isPresented: $showWishlist) {
            LikedView(title: "Want to see", source: .wishlist)
        }
        .navigationDestination(isPresented: $showLiked) {
            LikedView()
        }
        .navigationDestination(isPresented: $showPassages) {
            PassagesView()
        }
        .navigationDestination(item: $selectedList) { list in
            ListDetailView(listId: list.id, vm: vm)
        }
        .navigationDestination(item: $selectedSaved) { list in
            PublicListDetailView(list: list, ownerId: list.ownerId, ownerHandle: list.ownerUsername) {
                if let id = list.ownerId { appState.presentedProfile = ProfileRoute(id: id) }
            }
        }
        // Again on return, so an unsave on the list page drops it here.
        .task(id: selectedSaved == nil) {
            if selectedSaved == nil { savedLists = await SocialService.shared.savedLists() }
        }
        .onAppear { vm.load() }
        // The folder's count reads the live store; load it in case the
        // Passport stat row didn't warm it first.
        .task {
            guard wishlist.wishlisted.isEmpty,
                  let uid = appState.currentUser?.id.uuidString else { return }
            await wishlist.loadAll(userId: uid)
        }
    }

    private func sectionHeader(_ title: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.appMonospacedCaption(size: 11, weight: .black))
                .tracking(1.5)
                .foregroundStyle(AppColors.ink.primary)
            Text(note)
                .font(.appCaption)
                .foregroundStyle(AppColors.ink.tertiary)
        }
    }

    /// Liked and Want to see. Each reads its live store, so
    /// a count here can never drift from the page it opens, and each says in
    /// one line how things land in it.
    private var builtInCollections: some View {
        VStack(spacing: 0) {
            collectionRow(icon: "heart", title: "Liked",
                          how: "Buildings you tapped LIKE on",
                          count: LikesService.shared.liked.count) { showLiked = true }
            collectionRow(icon: "star", title: "Want to see",
                          how: "Places you tapped WANT on",
                          count: wishlist.wishlisted.count, last: true) { showWishlist = true }
        }
        .background(AppColors.paper.card, in: Rectangle())
        .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))
    }

    private func collectionRow(icon: String, title: String, how: String, count: Int,
                               last: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.appCallout)
                    .foregroundStyle(AppColors.accent)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.appHeadline)
                        .foregroundStyle(AppColors.ink.primary)
                    Text(how)
                        .font(.appCaption)
                        .foregroundStyle(AppColors.ink.tertiary)
                }
                Spacer(minLength: 8)
                Text("\(count)")
                    .font(.appMonospacedCaption(size: 13, weight: .medium))
                    .foregroundStyle(AppColors.ink.secondary)
                Image(systemName: "chevron.right")
                    .font(.appCaption2Bold)
                    .foregroundStyle(AppColors.ink.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                if !last {
                    Rectangle().fill(AppColors.ink.hairline.opacity(0.35)).frame(height: 1).padding(.leading, 48)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        Button(action: { vm.showCreateSheet = true }) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Make your first list")
                    .font(.appHeadline)
                    .foregroundStyle(AppColors.ink.primary)
                Text("A date route, the best stoops in Fort Greene, buildings you'd live in. Add to it from any building, story or spot with LIST.")
                    .font(.appCaption)
                    .foregroundStyle(AppColors.ink.secondary)
                    .multilineTextAlignment(.leading)
                Text("+ NEW LIST")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(AppColors.accent)
                    .padding(.top, 4)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(Rectangle().stroke(AppColors.ink.hairline, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }
        .buttonStyle(.plain)
    }

    private func confirmDelete(_ list: DisplayList) {
        let alert = UIAlertController(
            title: "Delete List?",
            message: "Remove \"\(list.name)\" from your passport? This action cannot be undone.",
            preferredStyle: .alert
        )
        
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { _ in
            vm.deleteList(id: list.id)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        })
        
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let root = scene.windows.first?.rootViewController {
            root.present(alert, animated: true)
        }
    }
}

// MARK: - List Card

struct ListCardView: View {
    let list: DisplayList
    let isEditing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(list.name)
                        .font(.appCalloutBold)
                        .foregroundStyle(AppColors.ink.primary)
                        .lineLimit(2)

                    if !list.tagline.isEmpty {
                        Text(list.tagline)
                            .font(.appFootnote)
                            .italic()
                            .foregroundStyle(AppColors.ink.secondary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 0)

                    Rectangle()
                        .fill(AppColors.ink.hairline.opacity(0.45))
                        .frame(height: 1)

                    HStack {
                        Text("\(list.entryCount) SAVED")
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(AppColors.ink.tertiary)
                        if list.isPublic {
                            Text("PUBLIC")
                                .font(.appMonospacedCaption(size: 10, weight: .bold))
                                .tracking(1)
                                .foregroundStyle(AppColors.accent)
                        }
                        Spacer()
                        Image(systemName: "arrow.right")
                            .font(.appCaption2Bold)
                            .foregroundStyle(AppColors.accent)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
                .dossierCard()

                if isEditing {
                    Image(systemName: "trash.fill")
                        .foregroundStyle(.white)
                        .padding(7)
                        .background(Color.red)
                        .clipShape(Circle())
                        .offset(x: 6, y: -6)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct DashedStrokeModifier: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active {
            content.overlay(
                Rectangle()
                    .stroke(AppColors.accent, style: StrokeStyle(lineWidth: 2, dash: [5]))
            )
        } else {
            content
        }
    }
}

// MARK: - Create List Sheet

struct CreateListSheet: View {
    @Bindable var vm: ListsViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 24) {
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
                    Text("NEW_LIST")
                        .font(.appMonospacedCaption(size: 14, weight: .bold))
                        .foregroundStyle(AppColors.ink.primary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 20)

                VStack(alignment: .leading, spacing: 8) {
                    DossierSectionLabel(text: "LIST DETAILS", tint: AppColors.accent)
                        .padding(.horizontal, 20)

                    VStack(spacing: 0) {
                        TacticalField(label: "NAME", text: $vm.newListName, placeholder: "e.g. Modernist Masterpieces")
                        Rectangle()
                            .fill(AppColors.ink.hairline.opacity(0.45))
                            .frame(height: 1)
                            .padding(.leading, 16)
                        TacticalField(label: "TAGLINE", text: $vm.newListTagline, placeholder: "A short summary")
                        Rectangle()
                            .fill(AppColors.ink.hairline.opacity(0.45))
                            .frame(height: 1)
                            .padding(.leading, 16)
                        TacticalField(label: "DETAILS", text: $vm.newListMood, placeholder: "e.g. Bold geometry and raw concrete", isMultiline: true)
                    }
                    .dossierCard()
                    .padding(.horizontal, 20)
                }

                Spacer()

                Button(action: {
                    vm.createList()
                    dismiss()
                }) {
                    Text("CREATE LIST")
                        .font(.appHeadline)
                        .tracking(1)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            vm.newListName.isEmpty ? AppColors.ink.tertiary : AppColors.accent,
                            in: Rectangle()
                        )
                }
                .disabled(vm.newListName.isEmpty)
                .padding(20)
            }
        }
    }
}

struct TacticalField: View {
    let label: String
    @Binding var text: String
    let placeholder: String
    var isMultiline: Bool = false
    
    var body: some View {
        HStack(alignment: isMultiline ? .top : .center, spacing: 16) {
            Text(label)
                .font(.appMicroBold)
                .tracking(1)
                .foregroundStyle(AppColors.ink.tertiary)
                .frame(width: 80, alignment: .leading)
                .padding(.top, isMultiline ? 12 : 0)
            
            if isMultiline {
                TextField(placeholder, text: $text, axis: .vertical)
                    .font(.appMonospacedCaption(size: 14))
                    .lineLimit(3...5)
                    .padding(.vertical, 12)
            } else {
                TextField(placeholder, text: $text)
                    .font(.appMonospacedCaption(size: 14))
                    .frame(height: 44)
            }
        }
        .padding(.horizontal, 16)
    }
}

extension ListsView {
    fileprivate func savedRow(_ list: ProfileListSummary) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(list.name)
                    .font(.appBodyBold)
                    .foregroundStyle(AppColors.ink.primary)
                    .lineLimit(1)
                Text(([list.ownerUsername.map { "BY @" + $0.uppercased() }, "\(list.itemCount) PLACES"]
                        .compactMap { $0 }).joined(separator: " · "))
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(AppColors.ink.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppColors.ink.tertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.paper.card, in: Rectangle())
        .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.55), lineWidth: 1))
        .contentShape(Rectangle())
    }
}

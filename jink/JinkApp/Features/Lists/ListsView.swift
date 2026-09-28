import SwiftUI
import Auth

struct ListsView: View {
    @State private var vm = ListsViewModel()
    @State private var selectedList: DisplayList? = nil
    @State private var editMode = false
    @State private var showRoutes = false
    @State private var routeStore = SavedRouteService.shared
    @State private var showWishlist = false
    private var wishlist: WishlistService { .shared }
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: "SAVED_LISTS",
                    // +1: the Wishlist folder is a list too, just not a deletable one.
                    count: vm.lists.count + 1,
                    status: "SYNCED",
                    backAction: { dismiss() },
                    rightView: {
                        AnyView(
                            Button(action: {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                    editMode.toggle()
                                }
                            }) {
                                Text(editMode ? "Done" : "Edit")
                                    .fontWeight(.medium)
                            }
                        )
                    }
                )

                if editMode {
                    Text("SELECT TO DELETE")
                        .font(.appCaptionBold)
                        .foregroundStyle(AppColors.accent)
                        .tracking(1)
                        .padding(.vertical, 8)
                }

                // Routes sit above the grid as ONE fixed row, not as another
                // card in it: there is exactly one route list, the user never
                // makes or names it, and it holds walks rather than places.
                wishlistRow
                routesRow

                Group {
                    if vm.isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if vm.lists.isEmpty {
                        emptyState
                    } else {
                        ScrollView {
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
                            .padding(16)
                        }
                    }
                }
            }
            
            // Floating Create Button
            if !editMode && !vm.lists.isEmpty {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button(action: { vm.showCreateSheet = true }) {
                            Image(systemName: "plus")
                                .font(.appTitle2)
                                .foregroundStyle(.white)
                                .frame(width: 56, height: 56)
                                .background(AppColors.accent)
                                .clipShape(Circle())
                                .shadow(color: AppColors.ink.primary.opacity(0.2), radius: 6, x: 0, y: 3)
                        }
                        .padding(24)
                    }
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
            LikedView(title: "Wishlist", source: .wishlist)
        }
        .navigationDestination(item: $selectedList) { list in
            ListDetailView(listId: list.id, vm: vm)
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

    /// The default folder. Backed by `user_wishlist` (WishlistService), the
    /// same store the map's wishlist pins and the Liked page read, so it is
    /// never a copy that can drift. Sits outside the grid like Routes, so edit
    /// mode can't delete it and it shows even when the user has no lists.
    private var wishlistRow: some View {
        Button { showWishlist = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "star.fill")
                    .font(.appCalloutBold)
                    .foregroundStyle(AppColors.accent)

                VStack(alignment: .leading, spacing: 3) {
                    Text("WISHLIST")
                        .font(.appMonospacedCaption(size: 12, weight: .black))
                        .tracking(1.5)
                        .foregroundStyle(AppColors.ink.primary)
                    Text(wishlist.wishlisted.isEmpty
                         ? "Places you want to see"
                         : "\(wishlist.wishlisted.count) saved")
                        .font(.appCaption)
                        .foregroundStyle(AppColors.ink.tertiary)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.appCaptionBold)
                    .foregroundStyle(AppColors.ink.tertiary)
            }
            .padding(14)
            .dossierCard(radius: 10)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var routesRow: some View {
        Button { showRoutes = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.appCalloutBold)
                    .foregroundStyle(AppColors.accent)

                VStack(alignment: .leading, spacing: 3) {
                    Text("ROUTES")
                        .font(.appMonospacedCaption(size: 12, weight: .black))
                        .tracking(1.5)
                        .foregroundStyle(AppColors.ink.primary)
                    Text(routeStore.routes.isEmpty
                         ? "Walks you keep from the wheel"
                         : "\(routeStore.routes.count) saved")
                        .font(.appCaption)
                        .foregroundStyle(AppColors.ink.tertiary)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.appCaptionBold)
                    .foregroundStyle(AppColors.ink.tertiary)
            }
            .padding(14)
            .dossierCard(radius: 10)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "albums")
                .font(.appNumericMD)
                .foregroundStyle(AppColors.ink.tertiary)

            Text("NO LISTS YET")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(AppColors.ink.secondary)

            Text("Create your first list")
                .font(.appSubheadline)
                .foregroundStyle(AppColors.ink.tertiary)

            Button(action: { vm.showCreateSheet = true }) {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.appFootnoteBold)
                    Text("CREATE LIST")
                        .font(.appFootnoteBold)
                        .tracking(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(AppColors.accent, in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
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

                    Text(list.tagline.isEmpty ? "No description" : list.tagline)
                        .font(.appFootnote)
                        .italic()
                        .foregroundStyle(AppColors.ink.secondary)
                        .lineLimit(2)

                    Spacer(minLength: 0)

                    Rectangle()
                        .fill(AppColors.ink.hairline.opacity(0.45))
                        .frame(height: 1)

                    HStack {
                        Text("\(list.entryCount) ENTRIES")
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
                RoundedRectangle(cornerRadius: 12)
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
                                .foregroundStyle(AppColors.ink.primary)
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
                                in: RoundedRectangle(cornerRadius: 14)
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

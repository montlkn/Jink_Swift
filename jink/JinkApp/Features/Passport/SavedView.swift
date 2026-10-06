import SwiftUI

/// One home for everything the user kept. Before the v1 redesign these were
/// four separate Passport stats (Liked, Lists, Passages, plus Want inside
/// Lists); each still opens its own page, this just gathers the doors.
struct SavedView: View {
    let listCount: Int
    let conversationCount: Int

    @Environment(\.dismiss) private var dismiss
    @State private var routes = SavedRouteService.shared

    private var likedCount: Int { LikesService.shared.liked.count }
    private var wantCount: Int { WishlistService.shared.wishlisted.count }

    static func total(listCount: Int, conversationCount: Int) -> Int {
        LikesService.shared.liked.count
            + WishlistService.shared.wishlisted.count
            + listCount
            + conversationCount
            + SavedRouteService.shared.routes.count
    }

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: "SAVED",
                    count: Self.total(listCount: listCount, conversationCount: conversationCount),
                    backAction: { dismiss() }
                )

                ScrollView {
                    VStack(spacing: 10) {
                        NavigationLink(destination: LikedView()) {
                            row(kind: "BUILDINGS", title: "Liked", count: likedCount)
                        }
                        NavigationLink(destination: LikedView(title: "Want to see", source: .wishlist)) {
                            row(kind: "PLACES", title: "Want to see", count: wantCount)
                        }
                        NavigationLink(destination: ListsView()) {
                            row(kind: "COLLECTIONS", title: "Lists", count: listCount)
                        }
                        NavigationLink(destination: PassagesView()) {
                            row(kind: "KIT", title: "Passages", count: conversationCount)
                        }
                        NavigationLink(destination: SavedRoutesView()) {
                            row(kind: "WALKS", title: "Saved routes", count: routes.routes.count)
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(16)
                }
            }
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
    }

    private func row(kind: String, title: String, count: Int) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind)
                    .font(.appMonospacedCaption(size: 10, weight: .medium))
                    .tracking(1)
                    .foregroundStyle(AppColors.ink.tertiary)
                Text(title)
                    .font(.appHeadline)
                    .foregroundStyle(AppColors.ink.primary)
            }
            Spacer()
            Text("\(count)")
                .font(.appMonospacedCaption(size: 13, weight: .medium))
                .foregroundStyle(AppColors.ink.secondary)
            Image(systemName: "chevron.right")
                .font(.appCaption)
                .foregroundStyle(AppColors.ink.tertiary)
        }
        .padding(16)
        .background(AppColors.paper.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))
    }
}

import SwiftUI

/// One home for what the user kept that isn't a list: liked buildings, want
/// to see, Kit passages and saved routes. Lists keep their own Passport door.
struct SavedView: View {
    let conversationCount: Int

    @Environment(\.dismiss) private var dismiss
    @State private var routes = SavedRouteService.shared

    private var likedCount: Int { LikesService.shared.liked.count }
    private var wantCount: Int { WishlistService.shared.wishlisted.count }

    static func total(conversationCount: Int) -> Int {
        LikesService.shared.liked.count
            + WishlistService.shared.wishlisted.count
            + conversationCount
            + SavedRouteService.shared.routes.count
    }

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: "SAVED",
                    count: Self.total(conversationCount: conversationCount),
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

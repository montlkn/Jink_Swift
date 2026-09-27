import SwiftUI
import UserNotifications

/// Likes and comments on the user's posts. Lives inside the Posts surface
/// (the ACTIVITY tab of the expanded feed), not as a floating button on the
/// map: it is part of the social layer, so it sits with it.
///
/// Card layout matches `CommunityPostFeed` on the Passport (Features/
/// Passport/PostsView.swift): a vertical ScrollView of full-width cards
/// separated by a hairline divider, not a compact row list.
struct NotificationsList: View {
    let onOpenPost: (String) -> Void
    /// Called once rows have been marked read, so the strip badge can clear.
    var onMarkedRead: () -> Void = {}

    @State private var notifications: [AppNotification] = []
    @State private var actorNames: [String: String] = [:]
    @State private var isLoading = false

    var body: some View {
        LazyVStack(spacing: 12) {
            if isLoading && notifications.isEmpty {
                ProgressView().padding(.vertical, 40)
            } else if notifications.isEmpty {
                Text("No activity yet. Likes and comments on your posts show up here.")
                    .font(.appSubheadline)
                    .foregroundStyle(AppColors.ink.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 40)
                    .padding(.horizontal, 32)
            } else {
                ForEach(notifications) { notif in
                    NotificationCard(
                        notification: notif,
                        actorName: notif.actorId.flatMap { actorNames[$0] } ?? "Someone",
                        onTap: { if let postId = notif.postId { onOpenPost(postId) } }
                    )
                    Divider().background(AppColors.ink.hairline.opacity(0.3))
                        .padding(.horizontal, 16)
                }
            }
        }
        .padding(.top, 4)
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        guard let fetched = try? await NotificationsService.shared.fetchRecent() else { return }
        notifications = fetched
        let actorIds = Set(fetched.compactMap { $0.actorId })
        if !actorIds.isEmpty {
            actorNames = (try? await CommunityPostService.shared.fetchCommenterProfiles(userIds: Array(actorIds))) ?? [:]
        }
        // Mark read both locally (instant badge clear, no round trip needed
        // for the count the user just saw) and remotely (so it stays clear
        // next launch and on other devices).
        let unreadIds = fetched.filter { $0.readAt == nil }.map(\.id)
        if !unreadIds.isEmpty {
            let now = Date()
            if await NotificationsService.shared.markAllRead() {
                for index in notifications.indices where unreadIds.contains(notifications[index].id) {
                    notifications[index].readAt = now
                }
            }
        }
        // Cleared unconditionally, not only when this visit had something
        // NEW to mark: gating it on `!unreadIds.isEmpty` meant that once the
        // rows were marked read exactly once, every later visit saw an
        // already-empty unreadIds and the OS badge clear became unreachable
        // — so if it ever drifted out of sync again (any push, any missed
        // write), nothing could clear it a second time. Viewing Activity
        // with nothing left unread should always leave the badge at zero.
        onMarkedRead()
        try? await UNUserNotificationCenter.current().setBadgeCount(0)
    }
}

private struct NotificationCard: View {
    let notification: AppNotification
    let actorName: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: notification.type == "like" ? "heart.fill" : "text.bubble.fill")
                        .font(.appCaption2)
                        .foregroundStyle(AppColors.accent)
                    if let date = notification.createdAt {
                        Text(shortAge(date))
                            .font(.appMonospacedCaption(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if notification.readAt == nil {
                        Circle().fill(AppColors.accent).frame(width: 7, height: 7)
                    }
                }

                Text(notification.type == "like"
                     ? "\(actorName) liked your post"
                     : "\(actorName) commented on your post")
                    .font(.appBodySemibold)
                    .foregroundStyle(notification.readAt == nil ? AppColors.ink.primary : AppColors.ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Rectangle()
                    .fill(AppColors.accent.opacity(0.3))
                    .frame(height: 1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

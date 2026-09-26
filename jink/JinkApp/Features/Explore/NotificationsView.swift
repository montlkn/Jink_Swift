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
        // next launch and on other devices). The remote write is verified,
        // not fire-and-forget: if it fails (e.g. an RLS grant regression),
        // the badge is left alone instead of quietly relying on a write that
        // never took — that mismatch (badge clears, then comes back on the
        // next poll) was the reported bug.
        let unreadIds = fetched.filter { $0.readAt == nil }.map(\.id)
        guard !unreadIds.isEmpty else { return }
        let now = Date()
        let ok = await NotificationsService.shared.markAllRead()
        if ok {
            for index in notifications.indices where unreadIds.contains(notifications[index].id) {
                notifications[index].readAt = now
            }
            onMarkedRead()
            // The in-app strip badge (onMarkedRead, above) and the OS Home
            // Screen icon badge are two separate counters — nothing else in
            // the app ever cleared the second one, so it stuck at whatever a
            // push last set it to even after the user read everything here.
            try? await UNUserNotificationCenter.current().setBadgeCount(0)
        }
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

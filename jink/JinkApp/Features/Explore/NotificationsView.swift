import SwiftUI

/// Likes and comments on the user's posts. Lives inside the Posts surface
/// (the ACTIVITY tab of the expanded feed), not as a floating button on the
/// map: it is part of the social layer, so it sits with it.
struct NotificationsList: View {
    let onOpenPost: (String) -> Void
    /// Called once rows have been marked read, so the strip badge can clear.
    var onMarkedRead: () -> Void = {}

    @State private var notifications: [AppNotification] = []
    @State private var actorNames: [String: String] = [:]
    @State private var isLoading = false

    var body: some View {
        LazyVStack(spacing: 0) {
            if isLoading && notifications.isEmpty {
                ProgressView().padding(.vertical, 40)
            } else if notifications.isEmpty {
                Text("No activity yet. Likes and comments on your posts show up here.")
                    .font(.appCaption)
                    .foregroundStyle(AppColors.ink.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 40)
                    .padding(.horizontal, 32)
            } else {
                ForEach(notifications) { notif in
                    NotificationRow(
                        notification: notif,
                        actorName: notif.actorId.flatMap { actorNames[$0] } ?? "Someone",
                        onTap: { if let postId = notif.postId { onOpenPost(postId) } }
                    )
                    Divider().background(AppColors.ink.hairline.opacity(0.25))
                        .padding(.horizontal, 16)
                }
            }
        }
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
        // Rows keep their unread dot for this viewing; the DB is marked now.
        if fetched.contains(where: { $0.readAt == nil }) {
            await NotificationsService.shared.markAllRead()
            onMarkedRead()
        }
    }
}

private struct NotificationRow: View {
    let notification: AppNotification
    let actorName: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: notification.type == "like" ? "heart.fill" : "text.bubble.fill")
                    .font(.appCaption)
                    .foregroundStyle(AppColors.accent)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notification.type == "like"
                         ? "\(actorName) liked your post"
                         : "\(actorName) commented on your post")
                        .font(.appCaption)
                        .foregroundStyle(notification.readAt == nil ? AppColors.ink.primary : AppColors.ink.secondary)
                    if let date = notification.createdAt {
                        Text(shortAge(date))
                            .font(.appMonospacedCaption(size: 10, weight: .medium))
                            .foregroundStyle(AppColors.ink.tertiary)
                    }
                }
                Spacer()
                if notification.readAt == nil {
                    Circle().fill(AppColors.accent).frame(width: 7, height: 7)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

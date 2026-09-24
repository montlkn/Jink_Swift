import SwiftUI

/// Bell button + sheet listing like/comment notifications. Floats over the
/// map so activity on your posts is reachable without hunting for a menu.
struct NotificationsBell: View {
    @Environment(AppState.self) private var appState
    @State private var unreadCount = 0
    @State private var showSheet = false
    @State private var pollTask: Task<Void, Never>? = nil

    var body: some View {
        Button {
            showSheet = true
            PushNotificationService.shared.requestAuthorizationIfNeeded()
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: unreadCount > 0 ? "bell.badge.fill" : "bell")
                    .font(.appHeadline)
                    .foregroundStyle(AppColors.ink.primary)
                    .frame(width: 40, height: 40)
                    .background(AppColors.paper.background, in: Circle())
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                if unreadCount > 0 {
                    Text(unreadCount > 9 ? "9+" : "\(unreadCount)")
                        .font(.appMonospacedCaption(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(3)
                        .background(Color.red, in: Circle())
                        .offset(x: 4, y: -4)
                }
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showSheet, onDismiss: { Task { await refreshCount() } }) {
            NotificationsSheet(onOpenPost: { postId in
                showSheet = false
                appState.focusPostId = postId
            })
        }
        .task {
            await refreshCount()
            pollTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                    await refreshCount()
                }
            }
        }
        .onDisappear { pollTask?.cancel() }
    }

    private func refreshCount() async {
        unreadCount = (try? await NotificationsService.shared.unreadCount()) ?? unreadCount
    }
}

private struct NotificationsSheet: View {
    let onOpenPost: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var notifications: [AppNotification] = []
    @State private var actorNames: [String: String] = [:]
    @State private var isLoading = false

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(title: "Notifications", count: notifications.count, backAction: { dismiss() })
            ScrollView {
                LazyVStack(spacing: 0) {
                    if isLoading && notifications.isEmpty {
                        ProgressView().padding(.vertical, 40)
                    } else if notifications.isEmpty {
                        Text("No notifications yet.")
                            .font(.appCaption)
                            .foregroundStyle(AppColors.ink.tertiary)
                            .padding(.vertical, 40)
                    } else {
                        ForEach(notifications) { notif in
                            NotificationRow(
                                notification: notif,
                                actorName: notif.actorId.flatMap { actorNames[$0] } ?? "Someone",
                                onTap: {
                                    if let postId = notif.postId { onOpenPost(postId) }
                                }
                            )
                            Divider().background(AppColors.ink.hairline.opacity(0.25))
                                .padding(.horizontal, 16)
                        }
                    }
                }
            }
        }
        .terminalHeaderScreenChrome()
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
        await NotificationsService.shared.markAllRead()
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
                    .foregroundStyle(notification.type == "like" ? Color.red : AppColors.accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notification.type == "like"
                         ? "\(actorName) liked your post"
                         : "\(actorName) commented on your post")
                        .font(.appCaption)
                        .foregroundStyle(notification.readAt == nil ? AppColors.ink.primary : AppColors.ink.secondary)
                    if let date = notification.createdAt {
                        Text(date, style: .relative)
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

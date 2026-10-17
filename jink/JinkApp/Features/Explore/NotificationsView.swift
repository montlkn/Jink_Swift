import SwiftUI
import UserNotifications
import Auth

/// Likes and comments on the user's posts, plus follows, follow requests and
/// accepted requests. Lives inside the Posts surface (the Activity tab of the
/// expanded feed), not as a floating button on the map: it is part of the
/// social layer, so it sits with it.
///
/// Card layout matches `CommunityPostFeed` on the Passport (Features/
/// Passport/PostsView.swift): a vertical ScrollView of full-width cards
/// separated by a hairline divider, not a compact row list.
struct NotificationsList: View {
    let onOpenPost: (String) -> Void
    /// Called once rows have been marked read, so the strip badge can clear.
    var onMarkedRead: () -> Void = {}

    @Environment(AppState.self) private var appState
    @State private var notifications: [AppNotification] = []
    @State private var actorNames: [String: String] = [:]
    /// Each person's dominant archetype, for their orb.
    @State private var actorArchetypes: [String: String] = [:]
    @State private var isLoading = false
    @State private var responding: String? = nil

    var body: some View {
        LazyVStack(spacing: 12) {
            if isLoading && notifications.isEmpty {
                ProgressView().padding(.vertical, 40)
            } else if notifications.isEmpty {
                Text("No activity yet. Likes, comments and new followers show up here.")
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
                        actorArchetype: notif.actorId.flatMap { actorArchetypes[$0] },
                        isResponding: responding == notif.id,
                        onTap: { open(notif) },
                        onOpenProfile: {
                            if let actorId = notif.actorId {
                                appState.presentedProfile = ProfileRoute(id: actorId)
                            }
                        },
                        onRespond: { accept in Task { await respond(to: notif, accept: accept) } }
                    )
                    Divider().background(AppColors.ink.hairline.opacity(0.3))
                        .padding(.horizontal, 16)
                }
            }
        }
        .padding(.top, 4)
        .task { await load() }
    }

    /// Posts open on the map; follow events open the person's Passport.
    private func open(_ notif: AppNotification) {
        if let postId = notif.postId {
            onOpenPost(postId)
        } else if let actorId = notif.actorId {
            appState.presentedProfile = ProfileRoute(id: actorId)
        }
    }

    /// Accept or decline from the row. The server turns an accepted request
    /// into a "follow" row and deletes a declined one; mirror that locally.
    private func respond(to notif: AppNotification, accept: Bool) async {
        guard let actorId = notif.actorId, responding == nil else { return }
        responding = notif.id
        defer { responding = nil }
        guard (try? await SocialService.shared.respond(to: actorId, accept: accept)) != nil else { return }
        if accept, let index = notifications.firstIndex(where: { $0.id == notif.id }) {
            notifications[index].type = "follow"
        } else {
            notifications.removeAll { $0.id == notif.id }
        }
        if let uid = appState.currentUser?.id.uuidString {
            await appState.passportVM.fetchSocialCounts(userId: uid)
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        guard let fetched = try? await NotificationsService.shared.fetchRecent() else { return }
        notifications = fetched
        let actorIds = Set(fetched.compactMap { $0.actorId })
        if !actorIds.isEmpty {
            actorNames = (try? await CommunityPostService.shared.fetchCommenterProfiles(userIds: Array(actorIds))) ?? [:]
            // Orbs fill in after the names; a row never waits on them.
            Task {
                let found = await withTaskGroup(of: (String, String?).self) { group in
                    for id in actorIds.prefix(40) {
                        group.addTask { @MainActor in (id, await SocialService.shared.orb(of: id)?.dominant?.name) }
                    }
                    var out: [String: String] = [:]
                    for await (id, name) in group { if let name { out[id] = name } }
                    return out
                }
                actorArchetypes = found
            }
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
    let actorArchetype: String?
    let isResponding: Bool
    let onTap: () -> Void
    let onOpenProfile: () -> Void
    let onRespond: (Bool) -> Void

    private var icon: String {
        switch notification.type {
        case "like":            return "heart.fill"
        case "comment":         return "text.bubble.fill"
        case "follow_request":  return "person.crop.circle.badge.questionmark"
        case "follow_accepted": return "person.crop.circle.badge.checkmark"
        case "mention":         return "at"
        case "comment_thread":  return "bubble.left.and.bubble.right.fill"
        default:                return "person.crop.circle.badge.plus"
        }
    }

    /// What happened, without the name: the name is its own button above.
    private var action: String {
        switch notification.type {
        case "like":            return "liked your post"
        case "comment":         return "commented on your post"
        case "follow_request":  return "wants to follow you"
        case "follow_accepted": return "accepted your follow request"
        case "mention":         return "mentioned you on a spot"
        case "comment_thread":  return "also commented on a spot you commented on"
        default:                return "started following you"
        }
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    // Name and initial open the person; the rest of the row
                    // opens the post (or the person, for follow events).
                    Button(action: onOpenProfile) {
                        HStack(spacing: 8) {
                            // Their orb, the same read as their Passport.
                            MiniOrb(archetype: actorArchetype, size: 28)
                            Text("@" + actorName)
                                .font(.appSubheadlineSemi)
                                .foregroundStyle(AppColors.ink.primary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens their Passport")

                    Image(systemName: icon)
                        .font(.appCaption2)
                        .foregroundStyle(AppColors.accent)
                    if let date = notification.createdAt {
                        Text(shortAge(date))
                            .font(.appCaption2Semi)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if notification.readAt == nil {
                        Circle().fill(AppColors.accent).frame(width: 7, height: 7)
                    }
                }

                Text(action)
                    .font(.appBodySemibold)
                    .foregroundStyle(notification.readAt == nil ? AppColors.ink.primary : AppColors.ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if notification.type == "follow_request" {
                    RequestButtons(
                        isWorking: isResponding,
                        onAccept: { onRespond(true) },
                        onDecline: { onRespond(false) }
                    )
                }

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

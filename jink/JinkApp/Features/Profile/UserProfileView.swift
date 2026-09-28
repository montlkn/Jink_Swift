import SwiftUI

/// Viewing someone else's profile. Does not exist yet on `main` -- this is a
/// layout skeleton for the follow/privacy design (see CLAUDE.md's task note
/// and `supabase/migrations/20260928_social_graph_MAIN_DB.sql`). Real data
/// wiring is stubbed with TODOs against `FollowService`; the structure and
/// design-system usage are real.
///
/// Out of scope for this pass: `AuthView`, `PostsFeedSheet`, `BuildingInfoView`
/// and anything already shipped -- this is a new screen only.
struct UserProfileView: View {
    let profileId: String
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var profile: Profile?
    @State private var aestheticProfile: AestheticProfile?
    @State private var relationship: FollowRelationship = .notFollowing
    @State private var followsViewer = false
    @State private var followerCount = 0
    @State private var followingCount = 0
    @State private var posts: [CommunityPost] = []
    @State private var stamps: [StampWithDefinition] = []
    @State private var isLoading = true
    @State private var loadError: String?

    private var isOwnProfile: Bool { profileId == appState.currentUser?.id.uuidString }

    /// A private profile's content is withheld client-side too, not just by
    /// RLS -- so a `.pending` viewer sees a clear "this account is private"
    /// state instead of an empty grid that reads as "no posts yet".
    private var contentIsLocked: Bool {
        (profile?.isPrivate ?? false) && relationship != .following && !isOwnProfile
    }

    var body: some View {
        ZStack {
            AppColors.paper.background.ignoresSafeArea()

            VStack(spacing: 0) {
                TerminalHeader(
                    title: profile?.username?.uppercased() ?? "PROFILE",
                    status: isLoading ? "LOADING" : nil,
                    backAction: { dismiss() }
                )

                if isLoading {
                    ProgressView()
                        .tint(AppColors.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError {
                    errorState(loadError)
                } else {
                    ScrollView {
                        VStack(spacing: 20) {
                            headerSection
                            if contentIsLocked {
                                lockedState
                            } else {
                                stampsSection
                                postsSection
                            }
                        }
                        .padding(.bottom, 32)
                    }
                }
            }
        }
        .task { await load() }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(spacing: 16) {
            // The orb IS the identity here, not a stand-in for a photo avatar
            // — there is no photo upload in this app, and there shouldn't be
            // one bolted onto profiles either. Static glow (not the animated
            // pulse Passport uses) since this is a small, incidental instance
            // on a screen that isn't about the orb the way Passport is.
            // Falls back to an initial in a plain ring only when the user
            // hasn't taken the aesthetic quiz yet, so a nil profile doesn't
            // render as a "broken" empty orb.
            if let aestheticProfile {
                ArchetypeOrb(aesthetic: aestheticProfile, size: 72, animatedGlow: false)
            } else {
                Circle()
                    .fill(AppColors.paper.inset)
                    .frame(width: 96, height: 96)
                    .overlay(
                        Circle().stroke(AppColors.ink.hairline.opacity(0.5), lineWidth: 1)
                    )
                    .overlay(
                        Text(String(profile?.username?.first ?? "?").uppercased())
                            .font(.appMonospacedCaption(size: 28, weight: .bold))
                            .foregroundStyle(AppColors.ink.secondary)
                    )
            }

            VStack(spacing: 4) {
                Text(profile?.username ?? "Explorer")
                    .font(.appHeadline.bold())
                    .foregroundStyle(AppColors.ink.primary)

                if profile?.isPrivate == true {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill").font(.appCaption2)
                        Text("PRIVATE ACCOUNT")
                            .font(.appMonospacedCaption(size: 10, weight: .bold))
                            .tracking(1.2)
                    }
                    .foregroundStyle(AppColors.ink.tertiary)
                }

                if followsViewer {
                    Text("Follows you")
                        .font(.appFootnote)
                        .foregroundStyle(AppColors.ink.tertiary)
                }
            }

            if let bio = profile?.bio, !bio.isEmpty {
                Text(bio)
                    .font(.appSubheadline)
                    .foregroundStyle(AppColors.ink.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            HStack(spacing: 28) {
                countStat(followerCount, label: "FOLLOWERS")
                countStat(followingCount, label: "FOLLOWING")
            }

            if !isOwnProfile {
                followButton
            }
        }
        .padding(.top, 12)
        .padding(.horizontal, 20)
    }

    private func countStat(_ value: Int, label: String) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.appHeadline.bold())
                .foregroundStyle(AppColors.ink.primary)
            Text(label)
                .font(.appMonospacedCaption(size: 9, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(AppColors.ink.tertiary)
        }
    }

    @ViewBuilder
    private var followButton: some View {
        Button {
            Task { await handleFollowTap() }
        } label: {
            HStack(spacing: 6) {
                if FollowService.shared.isBusy {
                    ProgressView().tint(buttonForeground)
                }
                Text(followButtonTitle)
                    .font(.appMonospacedCaption(size: 12, weight: .bold))
                    .tracking(1.0)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .foregroundStyle(buttonForeground)
            .background(buttonBackground, in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(AppColors.ink.hairline.opacity(relationship == .notFollowing ? 0 : 0.5), lineWidth: 1)
            )
        }
        .disabled(FollowService.shared.isBusy)
        .padding(.horizontal, 40)
    }

    private var followButtonTitle: String {
        switch relationship {
        case .notFollowing: return "FOLLOW"
        case .requested: return "REQUESTED"
        case .following: return "FOLLOWING"
        case .followsViewer: return "FOLLOW BACK" // not reached directly -- followsViewer is reported alongside another case
        }
    }

    private var buttonBackground: Color {
        relationship == .notFollowing ? AppColors.accent : AppColors.paper.inset
    }

    private var buttonForeground: Color {
        relationship == .notFollowing ? .white : AppColors.ink.primary
    }

    // MARK: - Locked state (private account, not yet an accepted follower)

    private var lockedState: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .font(.appLargeTitle)
                .foregroundStyle(AppColors.ink.tertiary)
            Text(relationship == .requested ? "REQUEST SENT" : "THIS ACCOUNT IS PRIVATE")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(AppColors.ink.secondary)
            Text(relationship == .requested
                 ? "You'll see their stamps and posts once they accept."
                 : "Follow to see their stamps and posts.")
                .font(.appFootnote)
                .foregroundStyle(AppColors.ink.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 40)
        .padding(.top, 40)
    }

    // MARK: - Stamps

    private var stampsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DossierSectionLabel(text: "STAMPS").padding(.horizontal, 20)
            if stamps.isEmpty {
                Text("No stamps yet")
                    .font(.appFootnote)
                    .foregroundStyle(AppColors.ink.tertiary)
                    .padding(.horizontal, 20)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(stamps) { stamp in
                            VintageStampCard(
                                title: stamp.title,
                                rarity: stamp.rarity,
                                iconName: StampsViewModel.iconName(for: stamp.stampSlug),
                                size: CGSize(width: 110, height: 138)
                            )
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    // MARK: - Posts

    private var postsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DossierSectionLabel(text: "POSTS").padding(.horizontal, 20)
            if posts.isEmpty {
                Text("No posts yet")
                    .font(.appFootnote)
                    .foregroundStyle(AppColors.ink.tertiary)
                    .padding(.horizontal, 20)
            } else {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 3) {
                    ForEach(posts) { post in
                        CachedAsyncImage(url: URL(string: post.imageUrl))
                            .aspectRatio(1, contentMode: .fill)
                            .clipped()
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 8) {
            Text(message)
                .font(.appFootnote)
                .foregroundStyle(AppColors.ink.secondary)
            Button("Retry") { Task { await load() } }
                .font(.appFootnote.bold())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Data

    private func load() async {
        isLoading = true
        loadError = nil
        do {
            // TODO: replace with a real `ProfileService.fetchProfile(id:)` once
            // one exists -- today profiles are only fetched inline per-screen.
            // Wiring sketch:
            //   profile = try await SupabaseService.shared.client
            //       .from("profiles").select(...).eq("id", value: profileId).single().execute().value

            if let viewerId = appState.currentUser?.id.uuidString, !isOwnProfile {
                let (rel, viewerFollowed) = try await FollowService.shared.followState(
                    viewerId: viewerId, profileId: profileId)
                relationship = rel
                followsViewer = viewerFollowed
            }

            // `AestheticService.fetchProfile(userId:)` takes any userId in its
            // signature, but every existing call site passes the signed-in
            // user's own id — reading a STRANGER's `user_aesthetic_profiles`
            // row through it is untested territory. TODO: confirm that
            // table's RLS actually permits this before shipping; if it
            // doesn't, this needs the same `can_view_user_content` gate the
            // stamps RPC TODO below already calls out.
            aestheticProfile = await AestheticService.shared.fetchProfile(userId: profileId)

            let counts = try await FollowService.shared.followCounts(profileId: profileId)
            followerCount = counts.followers
            followingCount = counts.following

            // TODO: gate this fetch itself on `!contentIsLocked` once `profile`
            // is real -- fetching posts for a locked profile is wasted work,
            // and RLS returns zero rows for it anyway (see the migration).
            posts = try await CommunityPostService.shared.fetchUserPosts(userId: profileId)

            // TODO: stamps -- StampsViewModel currently loads only the signed-in
            // user's stamps via `get_passport_stamps` (authenticated-only RPC,
            // no p_user_id override). Needs either a new
            // `get_passport_stamps_for(p_user_id)` definer RPC (assert_self does
            // NOT apply here -- this one must read someone ELSE's stamps, so it
            // needs its own guard: public profile, or private + accepted
            // follower, i.e. call `can_view_user_content(p_user_id)` instead of
            // `assert_self`), or reuse `can_view_user_content` inline.
            stamps = []

            isLoading = false
        } catch {
            loadError = "Couldn't load this profile."
            isLoading = false
        }
    }

    private func handleFollowTap() async {
        guard let viewerId = appState.currentUser?.id.uuidString else {
            appState.requireAccount(toDo: "follow people")
            return
        }
        FollowService.shared.isBusy = true
        defer { FollowService.shared.isBusy = false }
        do {
            switch relationship {
            case .notFollowing:
                let status = try await FollowService.shared.follow(followerId: viewerId, followeeId: profileId)
                relationship = status == .pending ? .requested : .following
                if status == .accepted { followerCount += 1 }
            case .requested:
                try await FollowService.shared.cancelRequest(followerId: viewerId, followeeId: profileId)
                relationship = .notFollowing
            case .following:
                try await FollowService.shared.unfollow(followerId: viewerId, followeeId: profileId)
                relationship = .notFollowing
                followerCount = max(0, followerCount - 1)
            case .followsViewer:
                break // not reached -- see followButtonTitle
            }
        } catch {
            // TODO: surface via the app's existing error toast pattern
            // (see App/ErrorHelpers.swift) instead of swallowing silently.
        }
    }
}

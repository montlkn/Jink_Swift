import SwiftUI
import CoreLocation
import UserNotifications
// `appState.currentUser` is a Supabase `Auth.User`; reaching `.id` needs its
// defining module in scope (same as CommunityContributionSection/ContributeSheet).
import Auth

// MARK: - Profile Detail View

struct ProfileDetailView: View {
    let profile: Profile
    let aestheticProfile: AestheticProfile
    /// Opened from the Passport header's SETTINGS chip: settings only, open.
    /// The archetype page (settingsOnly false) no longer carries settings.
    var settingsOnly: Bool = false
    @Environment(\.dismiss) var dismiss
    @Environment(AppState.self) private var appState
    @State private var selectedArchetype: ArchetypeInfo? = nil
    @State private var showQuiz = false
    @State private var showRetakeConfirm = false
    @State private var showSignOutConfirm = false
    @State private var showTuneKit = false
    @State private var showAskKit = false
    @State private var showDeleteAccountConfirm = false
    @State private var isDeletingAccount = false
    @State private var deleteAccountError: String? = nil
    /// The background (Always) upgrade — off by default, since it's the
    /// permission escalation, not the feature itself. The foreground map
    /// bubble works without this at all.
    @State private var notifyNearbyEnabled = UserDefaults.standard.bool(forKey: WishlistProximityService.enabledKey)
    /// nil until first read. Re-read on foreground, since the only way back
    /// from `.denied` is a trip to iOS Settings.
    @State private var pushStatus: UNAuthorizationStatus? = nil
    @Environment(\.scenePhase) private var scenePhase

    private static let legalBaseURL = "https://www.jink.quest/legal/"
    private static let legalLinks: [(title: String, path: String)] = [
        ("Privacy policy", "privacy-policy"),
        ("Terms of service", "terms"),
        ("Cookie policy", "cookies"),
        ("Disclaimer", "disclaimer"),
    ]

    private var pushIsOn: Bool {
        pushStatus == .authorized || pushStatus == .provisional || pushStatus == .ephemeral
    }

    private var pushStatusLabel: String {
        switch pushStatus {
        case nil: return ""
        case .denied: return "OFF"
        case .notDetermined: return "TURN ON"
        default: return "ON"
        }
    }

    var sortedArchetypes: [(name: String, score: Double, color: Color, bio: String)] {
        aestheticProfile.all.sorted { $0.score > $1.score }
    }

    /// The top score, used to scale the ranked bars.
    ///
    /// Drawing each bar as a fraction of the FULL width made the tail unreadable:
    /// with a top archetype near 30%, the bottom four rendered as four identical
    /// slivers even though their values differ. Scaling to the leader keeps the
    /// bars proportional to each other -- the percentage beside each one is still
    /// the absolute value, so nothing is overstated.
    private var topScore: Double { max(sortedArchetypes.first?.score ?? 0, 0.0001) }

    private var summaryText: String {
        guard let dom = sortedArchetypes.first else {
            return "Your architectural sensibility is taking shape. Scan buildings and take the quiz to refine it."
        }
        // Sanitized at render time so DB / Grok sourced copy is covered too.
        return dom.bio.withoutEmDashes
    }

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: settingsOnly ? "Settings" : "Your lens",
                backAction: { dismiss() },
                context: .screen
            )
            Divider()

            ScrollView {
                VStack(spacing: 0) {

                    if !settingsOnly {
                    // ── ORB ──────────────────────────────────────
                    ArchetypeOrb(aesthetic: aestheticProfile)
                        .padding(.vertical, 28)
                        .padding(.horizontal, AppMetrics.hPad)
                    Divider()

                    // ── SUMMARY ──────────────────────────────────
                    VStack(alignment: .leading, spacing: AppMetrics.labelGap) {
                        Text("ESSENCE")
                            .font(.appCaptionBold)
                            .kerning(2)
                            .foregroundStyle(.secondary)
                        Text(summaryText)
                            .font(.appBody)
                            .fixedSize(horizontal: false, vertical: true)

                        // Inline affordance replaces the old bottom Ask Kit button.
                        Button {
                            showAskKit = true
                        } label: {
                            HStack(spacing: 6) {
                                Text("Ask Kit more")
                                    .font(.appSubheadlineSemi)
                                Text("→")
                                    .font(.appSubheadlineSemi)
                            }
                            .foregroundStyle(AppColors.accent)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppMetrics.hPad)
                    .padding(.vertical, AppMetrics.sectionVPad)
                    Divider()

                    // ── TOP 3 ─────────────────────────────────────
                    VStack(spacing: 0) {
                        HStack {
                            Text("LEAD ARCHETYPES")
                                .font(.appCaptionBold)
                                .kerning(2)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, AppMetrics.hPad)
                        .padding(.top, AppMetrics.sectionVPad)
                        .padding(.bottom, 4)

                        // What the orb's colour means (the beta's one written
                        // request): it is these three inks, mixed by score.
                        Text("Your orb mixes the colours of these three, weighted by how much of each you are. It shifts as you scan, like and save.")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, AppMetrics.hPad)
                            .padding(.bottom, 8)

                        ForEach(sortedArchetypes.prefix(3).indices, id: \.self) { idx in
                            let arch = sortedArchetypes[idx]
                            let info = ArchetypeInfo.all[arch.name]
                            Button {
                                if let info = info {
                                    selectedArchetype = ArchetypeInfo(
                                        name: arch.name, color: arch.color, score: arch.score,
                                        tagline: info.tagline, vibes: info.vibes,
                                        coreConcept: info.coreConcept, coreQualities: info.coreQualities,
                                        movements: info.movements, urbanExpression: info.urbanExpression
                                    )
                                }
                            } label: {
                                PrimaryArchetypeRow(
                                    rank: idx + 1,
                                    name: arch.name,
                                    tagline: info?.tagline ?? "",
                                    score: arch.score,
                                    color: arch.color,
                                    bio: arch.bio
                                )
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                    .padding(.bottom, 4)
                    Divider()

                    // ── FULL LIST ─────────────────────────────────
                    VStack(spacing: 0) {
                        HStack {
                            Text("FULL READING")
                                .font(.appCaptionBold)
                                .kerning(2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(sortedArchetypes.count)")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, AppMetrics.hPad)
                        .padding(.top, AppMetrics.sectionVPad)
                        .padding(.bottom, 4)

                        ForEach(sortedArchetypes.indices, id: \.self) { idx in
                            let arch = sortedArchetypes[idx]
                            Button {
                                if let info = ArchetypeInfo.all[arch.name] {
                                    selectedArchetype = ArchetypeInfo(
                                        name: arch.name, color: arch.color, score: arch.score,
                                        tagline: info.tagline, vibes: info.vibes,
                                        coreConcept: info.coreConcept, coreQualities: info.coreQualities,
                                        movements: info.movements, urbanExpression: info.urbanExpression
                                    )
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Text(String(format: "%02d", idx + 1))
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 24, alignment: .leading)
                                    Text(arch.name)
                                        .font(.appSubheadlineBold)
                                    Spacer()
                                    // inline score bar
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Rectangle()
                                                .fill(Color(.systemFill))
                                                .frame(height: 2)
                                            Rectangle()
                                                .fill(arch.color)
                                                .frame(width: geo.size.width * (arch.score / topScore), height: 2)
                                        }
                                        .frame(maxHeight: .infinity)
                                    }
                                    .frame(width: 60, height: 16)
                                    Text(String(format: "%.1f%%", arch.score * 100))
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 44, alignment: .trailing)
                                }
                                .padding(.horizontal, AppMetrics.hPad)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if idx < sortedArchetypes.count - 1 {
                                Divider().padding(.leading, AppMetrics.hPad)
                            }
                        }
                        .padding(.bottom, 4)
                    }
                    Divider()

                    } // !settingsOnly
                    if settingsOnly {
                    // ── SETTINGS (collapsed by default) ───────────
                    CollapsibleSection(label: "SETTINGS", initiallyExpanded: true, alwaysPadContent: false) {
                        VStack(spacing: 0) {
                            Divider()

                            Button {
                                showTuneKit = true
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Tune Kit")
                                            .font(.appSubheadlineBold)
                                        tuneKitSubtitle
                                            .font(.appCaption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "slider.horizontal.3")
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, AppMetrics.hPad)
                                .padding(.vertical, AppMetrics.rowGap)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()

                            Button {
                                Task { pushStatus = await PushNotificationService.shared.enableFromSettings() }
                            } label: {
                                HStack(alignment: .center, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Notifications")
                                            .font(.appSubheadlineBold)
                                        Text(pushStatus == .denied
                                             ? "Off in iOS Settings. Tap to open them."
                                             : "Likes, comments and follows.")
                                            .font(.appCaption)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 0)
                                    Text(pushStatusLabel)
                                        .font(.appMonospacedCaption(size: 11, weight: .semibold))
                                        .foregroundStyle(pushIsOn ? AppColors.text : AppColors.accent)
                                }
                                .padding(.horizontal, AppMetrics.hPad)
                                .padding(.vertical, AppMetrics.rowGap)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Notifications, \(pushStatusLabel)")
                            .task { pushStatus = await PushNotificationService.shared.authorizationStatus() }
                            .onChange(of: scenePhase) { _, phase in
                                guard phase == .active else { return }
                                Task { pushStatus = await PushNotificationService.shared.authorizationStatus() }
                            }
                            Divider()

                            NavigationLink(destination: BlockedUsersView()) {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Blocked accounts")
                                            .font(.appSubheadlineBold)
                                        Text("People you've blocked, and a way to unblock them.")
                                            .font(.appCaption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "hand.raised")
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, AppMetrics.hPad)
                                .padding(.vertical, AppMetrics.rowGap)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()

                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Notify me when I'm near")
                                        .font(.appSubheadlineBold)
                                    Text("A quiz building you missed, or one on your list, even with the app closed.")
                                        .font(.appCaption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                                JinkSwitch(isOn: $notifyNearbyEnabled)
                                    .accessibilityLabel("Notify me when I'm near")
                            }
                            .padding(.horizontal, AppMetrics.hPad)
                            .padding(.vertical, AppMetrics.rowGap)
                            .onChange(of: notifyNearbyEnabled) { _, on in
                                UserDefaults.standard.set(on, forKey: WishlistProximityService.enabledKey)
                                if on {
                                    // Own manager, not the map's — a permission
                                    // request only needs one to exist, and
                                    // wiring this to the map's LocationService
                                    // would mean threading it through the
                                    // environment just for this one call.
                                    CLLocationManager().requestAlwaysAuthorization()
                                    WishlistProximityService.shared.start()
                                } else {
                                    WishlistProximityService.shared.stop()
                                }
                            }
                            Divider()

                            Button {
                                showRetakeConfirm = true
                            } label: {
                                HStack {
                                    Text("Retake the quiz")
                                        .font(.appSubheadlineBold)
                                    Spacer()
                                    Image(systemName: "arrow.clockwise")
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, AppMetrics.hPad)
                                .padding(.vertical, AppMetrics.rowGap)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .confirmationDialog("Retake the quiz?", isPresented: $showRetakeConfirm, titleVisibility: .visible) {
                                Button("Retake") { showQuiz = true }
                                Button("Cancel", role: .cancel) { }
                            } message: {
                                Text("This replaces your current aesthetic profile with new answers to all questions.")
                            }
                            Divider()

                            Button {
                                showSignOutConfirm = true
                            } label: {
                                HStack {
                                    Text("Sign out")
                                        .font(.appSubheadlineBold)
                                        .foregroundStyle(.red)
                                    Spacer()
                                    Image(systemName: "rectangle.portrait.and.arrow.right")
                                        .foregroundStyle(.red)
                                }
                                .padding(.horizontal, AppMetrics.hPad)
                                .padding(.vertical, AppMetrics.rowGap)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .confirmationDialog("Sign Out?", isPresented: $showSignOutConfirm, titleVisibility: .visible) {
                                Button("Sign Out", role: .destructive) { Task { try? await appState.signOut() } }
                                Button("Cancel", role: .cancel) { }
                            }

                            Divider()

                            // Apple requires in-app account deletion for any app
                            // that offers signup. Deliberately quieter than Sign
                            // out — it is rarer and irreversible, so it should
                            // not compete for the same glance.
                            Button {
                                showDeleteAccountConfirm = true
                            } label: {
                                HStack {
                                    Text(isDeletingAccount ? "Deleting account…" : "Delete account")
                                        .font(.appSubheadline)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    if isDeletingAccount {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Image(systemName: "trash")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, AppMetrics.hPad)
                                .padding(.vertical, AppMetrics.rowGap)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isDeletingAccount)
                            .confirmationDialog(
                                "Delete account?",
                                isPresented: $showDeleteAccountConfirm,
                                titleVisibility: .visible
                            ) {
                                Button("Delete account", role: .destructive) {
                                    Task {
                                        isDeletingAccount = true
                                        defer { isDeletingAccount = false }
                                        do {
                                            try await appState.deleteAccount()
                                        } catch {
                                            deleteAccountError = error.userMessage
                                        }
                                    }
                                }
                                Button("Cancel", role: .cancel) { }
                            } message: {
                                Text("This permanently deletes your account, your passport, stamps, walks and saved places. It cannot be undone.")
                            }
                            .alert(
                                "Could not delete account",
                                isPresented: Binding(
                                    get: { deleteAccountError != nil },
                                    set: { if !$0 { deleteAccountError = nil } }
                                )
                            ) {
                                Button("OK", role: .cancel) { deleteAccountError = nil }
                            } message: {
                                Text(deleteAccountError ?? "")
                            }

                            Divider()

                            // What lists share. The curator-lists design
                            // promised this is stated in settings.
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Lists")
                                    .font(.appLabelSM)
                                    .foregroundStyle(.tertiary)
                                Text("Private lists stay private. The only thing they share is an anonymous \u{201C}saved by\u{201D} count on a place, and only once 5 or more people have saved it, so no one person's list can be worked out. Public lists, with their names, descriptors and comments, can be seen by anyone and help search.")
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, AppMetrics.hPad)
                            .padding(.vertical, AppMetrics.rowGap)

                            Divider()

                            // Apple requires the privacy policy to be reachable
                            // from inside the app, not only from App Store
                            // metadata. Built from one base URL and one list so
                            // a domain move is a single edit, not four.
                            VStack(alignment: .leading, spacing: 0) {
                                Text("Legal")
                                    .font(.appLabelSM)
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, AppMetrics.hPad)
                                    .padding(.top, AppMetrics.rowGap)

                                ForEach(Self.legalLinks, id: \.path) { item in
                                    if let url = URL(string: Self.legalBaseURL + item.path) {
                                        Link(destination: url) {
                                            HStack {
                                                Text(item.title)
                                                    .font(.appSubheadline)
                                                    .foregroundStyle(.secondary)
                                                Spacer()
                                                Image(systemName: "arrow.up.right")
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundStyle(.tertiary)
                                            }
                                            .padding(.horizontal, AppMetrics.hPad)
                                            .padding(.vertical, AppMetrics.rowGap)
                                            .contentShape(Rectangle())
                                        }
                                    }
                                }
                            }
                        }
                    }
                    } // settingsOnly

                    Spacer().frame(height: AppMetrics.scrollBottomInset)
                }
            }
        }
        .background(Color.clear)
        .terminalHeaderScreenChrome()
        .sheet(item: $selectedArchetype) { info in
            ArchetypeDetailSheet(info: info, userId: appState.currentUser?.id.uuidString)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showQuiz) {
            OnboardingQuizView(isPresented: $showQuiz, retake: true)
        }
        .sheet(isPresented: $showAskKit) {
            AskMoreSheet(context: .aestheticProfile(profile: aestheticProfile))
                .environment(appState)
        }
        .sheet(isPresented: $showTuneKit) {
            TuneKitSheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var tuneKitSubtitle: Text {
        let picks = appState.loreTaste?.picks ?? []
        if picks.isEmpty {
            return Text("Tell Kit what kind of lore you want first")
        }
        return Text(picks.map { "\($0.icon) \($0.label)" }.joined(separator: " · "))
    }
}

// MARK: - Primary Archetype Row (top 3)

private struct PrimaryArchetypeRow: View {
    let rank: Int
    let name: String
    let tagline: String
    let score: Double
    let color: Color
    let bio: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(String(format: "%02d", rank))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.tertiary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name.uppercased())
                        .font(.appSubheadlineBold)
                        .kerning(0.5)
                    Text(tagline)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(String(format: "%.0f%%", score * 100))
                    .font(.system(size: 22, weight: .black, design: .monospaced))
                    .foregroundStyle(color)
            }
            .padding(.horizontal, AppMetrics.hPad)
            .padding(.top, 16)

            if !bio.isEmpty {
                Text(bio.withoutEmDashes)
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, AppMetrics.hPad)
                    .padding(.top, 8)
            }

            // score bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color(.systemFill))
                    Rectangle().fill(color).frame(width: geo.size.width * score)
                }
            }
            .frame(height: 2)
            .padding(.top, 14)
        }
        .padding(.bottom, 16)
        .contentShape(Rectangle())
    }
}

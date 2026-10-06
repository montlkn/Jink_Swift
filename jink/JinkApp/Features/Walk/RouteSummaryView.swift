import SwiftUI
import CoreLocation
import Auth

/// What the wheel gave you, before you commit to any of it.
///
/// This is the screen that replaces `WalkStartView`. The old flow asked for a
/// duration and a mood *first* and showed the route after — a commitment
/// ceremony in front of the payoff, which is exactly the part that was too
/// optimistic about how much time and interest a stranger has. Here the route
/// exists before you are asked for anything, and the only decision left is
/// whether to walk it.
///
/// Deliberately readable as a whole rather than paged: it is meant to survive a
/// screenshot. Somebody who never taps GO should still be able to send this to
/// a friend and have it make sense.
struct RouteSummaryView: View {
    let route: DiscoveryRoute
    let intent: JinkIntent
    /// Walk it. Carries the route currently on screen rather than the one
    /// this view was created with — after a reroll those are different, and
    /// starting the discarded one is the obvious bug to write here.
    let onStart: (DiscoveryRoute) -> Void
    let onDismiss: () -> Void
    /// Rebuild the route, keeping `pinned` and never returning anything in
    /// `excluding`. Owned by the caller because the build needs a location and
    /// the user's vector, neither of which this screen should be reaching for.
    /// Nil disables the reroll controls entirely.
    var onReroll: ((_ pinned: [RouteStop], _ excluding: Set<String>) async -> DiscoveryRoute?)? = nil

    /// The route currently on screen. Nil until the first reroll, so the
    /// unrerolled case keeps rendering the value it was handed.
    @State private var liveRoute: DiscoveryRoute? = nil
    /// Stops the user paid to keep.
    @State private var lockedIds: Set<String> = []
    /// Everything this session has rejected. Accumulates across rerolls —
    /// a reroll that could hand back the stop you rejected two taps ago is
    /// a shuffle, not an answer.
    @State private var rejectedIds: Set<String> = []
    @State private var rerolling = false
    @State private var rerollNote: String? = nil
    @State private var economy = XPEconomy.shared
    @Environment(AppState.self) private var appState

    /// What the list renders. One accessor so no subview can disagree with
    /// another about which route is on screen after a reroll.
    private var shown: DiscoveryRoute { liveRoute ?? route }

    /// Stops whose writeup the reader has opened.
    ///
    /// Wiki stops arrive with a raw Wikipedia extract — several hundred words
    /// about seat counts and ownership changes. Printed in full it buries the
    /// route: five stops became a scroll where the shape of the walk was
    /// invisible and the CTA sat below a page of prose about a theatre's
    /// carriage entrance. The summary's job is to show the WALK; the
    /// encyclopaedia is opt-in.
    @State private var expanded: Set<String> = []

    /// Kit's why-this-fits line per stop, filled in after the route is already
    /// on screen.
    ///
    /// Deliberately NOT awaited before rendering. Blocking the summary on a
    /// model call would put two more seconds of dead time in front of the
    /// payoff, which is the exact failure the whole wheel exists to undo. The
    /// route appears complete and factual; Kit's read arrives on top of it.
    @State private var vibes: [String: String] = [:]
    /// Revealed one at a time so the lines read as arriving rather than
    /// appearing all at once in a block.
    @State private var revealed: Set<String> = []

    @Environment(LocationService.self) private var locationService
    @State private var savedRoutes = SavedRouteService.shared

    /// Tracks the route ON SCREEN, so a reroll drops the saved state with the
    /// stops it belonged to instead of claiming the new chain is already kept.
    private var isSaved: Bool { savedRoutes.contains(routeId: shown.id) }

    /// Walking pace, matching DiscoveryRouteService so the summary and the
    /// route's own header can never quote different numbers for the same walk.
    private let metresPerMinute = 80.0

    /// How far this stop is from the previous one, or from the user for the
    /// first. Nil when there is nothing to measure against.
    ///
    /// A numbered list says the order; it does not say whether stop four is
    /// across the street or a quarter mile on. That is the difference between
    /// reading a route and deciding to walk it.
    private func leg(to index: Int) -> String? {
        let stops = shown.stops
        guard index < stops.count else { return nil }
        let here = stops[index].coordinate

        let from: CLLocationCoordinate2D?
        let label: String
        if index == 0 {
            from = locationService.location?.coordinate
            label = "from you"
        } else {
            from = stops[index - 1].coordinate
            // Was "on", which rendered as "250 ft on · 1 min" — a sentence
            // fragment that reads as a bug. Name the anchor, the way the route
            // preview card does.
            label = "from stop \(index)"
        }
        guard let from else { return nil }

        let metres = here.distance(to: from)
        guard metres.isFinite, metres >= 1 else { return nil }
        let minutes = max(1, Int((metres / metresPerMinute).rounded()))
        return "\(Self.distance(metres)) \(label) · \(minutes) min"
    }

    /// Feet under a quarter mile, miles above it. NYC walks in feet and blocks,
    /// and "0.1 mi" is a worse answer than "530 ft" for a distance you are
    /// about to cover on foot.
    private static func distance(_ metres: Double) -> String {
        let feet = metres * 3.28084
        if feet < 1_320 {
            return "\(Int((feet / 10).rounded() * 10)) ft"
        }
        return String(format: "%.1f mi", feet / 5_280)
    }

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                // "A DRINK" over a list of coffee shops is the same
                // bait-and-switch the dial hint fixes. Name what the route
                // actually is.
                title: (TimeContext().resolvedNoun(for: intent) ?? intent.label).uppercased(),
                context: .sheet,
                rightView: {
                    AnyView(HStack(spacing: 14) {
                        // Keeping the route is a header action, not a footer
                        // one: the footer is the commitment (GO), and saving
                        // is the opposite — the way out that isn't losing it.
                        Button {
                            savedRoutes.toggle(shown, intent: intent)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                                    .font(.appCaptionBold)
                                Text(isSaved ? "SAVED" : "SAVE")
                                    .font(.appMonospacedCaption(size: 10, weight: .black))
                                    .tracking(1)
                            }
                            .foregroundStyle(isSaved ? AppColors.accent : .secondary)
                        }
                        .buttonStyle(.plain)

                        Button("Close", action: onDismiss)
                            .font(.appCaptionBold)
                            .foregroundStyle(.secondary)
                    })
                }
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    ForEach(Array(shown.stops.enumerated()), id: \.element.id) { i, stop in
                        stopRow(index: i, stop: stop)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }

            footer
        }
        .terminalHeaderScreenChrome()
        .task { await loadVibes() }
    }

    private func loadVibes() async {
        guard vibes.isEmpty else { return }
        let lines = await RouteVibeService.lines(for: shown.stops, intent: intent)
        guard !lines.isEmpty else { return }
        vibes = lines
        // What the rating log will quote back as "what Kit said".
        RouteRatingService.shared.updateShown(route: shown, pitches: lines)
        // Paced off the line's own length so stops type one after another
        // rather than all at once. Four lines typing in parallel reads as a
        // glitch, not as Kit working down the list.
        for stop in shown.stops {
            guard let line = lines[stop.id] else { continue }
            _ = revealed.insert(stop.id)
            let typing = Double(line.count) * 0.012 + 0.25
            try? await Task.sleep(nanoseconds: UInt64(typing * 1_000_000_000))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(headerStats)
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .tracking(1)
            Text(shown.isLocal
                 ? "All of this is within a few blocks."
                 : "Nothing much right here. This starts \(shown.walkMinutesFromUser) min away.")
                .font(.appTitle5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 12)
        .padding(.bottom, 18)
    }

    private func stopRow(index: Int, stop: RouteStop) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                // The number doubles as the keep control. A locked stop wears
                // its lock in place of its index: a route where the kept stops
                // are visibly different from the disposable ones is the whole
                // reason to keep one.
                Button { toggleLock(stop) } label: {
                    Group {
                        if lockedIds.contains(stop.id) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10, weight: .black))
                        } else {
                            Text("\(index + 1)")
                                .font(.appMonospacedCaption(size: 11, weight: .black))
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(
                        lockedIds.contains(stop.id) ? AppColors.ink.primary : AppColors.accent,
                        in: Circle()
                    )
                }
                .buttonStyle(.plain)
                .disabled(onReroll == nil || rerolling)
                // The thread between stops — this is a chain, not a list.
                if index < shown.stops.count - 1 {
                    Rectangle()
                        .fill(AppColors.ink.hairline)
                        .frame(width: 1)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(minHeight: 64)

            VStack(alignment: .leading, spacing: 5) {
                Text(stop.title)
                    .font(.appHeadlineSM)
                    .fixedSize(horizontal: false, vertical: true)

                if let leg = leg(to: index) {
                    Text(leg)
                        .font(.appMonospacedCaption(size: 9, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(.tertiary)
                }

                // For a venue the badge IS the link: the category names the
                // place and the arrow says it opens. It used to print the
                // title again next to it, which repeated the line directly
                // above for no gain and made the row look busier than it is.
                HStack(spacing: 6) {
                    if stop.source == .venue {
                        Button {
                            Task { await stop.openInAppleMaps() }
                        } label: {
                            HStack(spacing: 3) {
                                Text((stop.venueCategory ?? "venue").uppercased())
                                    .font(.appMonospacedCaption(size: 8, weight: .black))
                                    .tracking(1)
                                Image(systemName: "arrow.up.forward")
                                    .font(.system(size: 7, weight: .black))
                            }
                            .foregroundStyle(AppColors.accent)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(badgeText(for: stop))
                            .font(.appMonospacedCaption(size: 8, weight: .black))
                            .tracking(1)
                            .foregroundStyle(.secondary)

                        if let url = stop.sourceURL {
                            Text("|")
                                .font(.appMonospacedCaption(size: 8, weight: .black))
                                .foregroundStyle(.tertiary)
                            Link(destination: url) {
                                HStack(spacing: 3) {
                                    Text("SOURCE")
                                        .font(.appMonospacedCaption(size: 8, weight: .black))
                                        .tracking(1)
                                    Image(systemName: "arrow.up.forward")
                                        .font(.system(size: 7, weight: .black))
                                }
                                .foregroundStyle(AppColors.accent)
                            }
                        }
                    }
                }

                // Kit's read, when it has landed. Sits above the factual line
                // because it is the reason to go; the facts are the backup.
                if let vibe = vibes[stop.id], revealed.contains(stop.id) {
                    TypewriterText(text: vibe)
                        .font(.appSubheadline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(2)
                }

                // The factual line. For a venue this names the anchor building,
                // which is the part no other app can say.
                if let writeup = stop.writeup, !writeup.isEmpty {
                    let isOpen = expanded.contains(stop.id)
                    Text(writeup)
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(2)
                        // Once Kit has spoken, the encyclopaedia drops to two
                        // lines. It is corroboration at that point, not the
                        // pitch, and two of them stacked at full length is the
                        // wall of text again by another route.
                        .lineLimit(isOpen ? nil : (revealed.contains(stop.id) ? 2 : 3))

                    // Only offered when there is actually more to read. A
                    // "More" that expands one extra line is worse than none.
                    if writeup.count > 170 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if isOpen { expanded.remove(stop.id) } else { expanded.insert(stop.id) }
                            }
                        } label: {
                            Text(isOpen ? "Less" : "More")
                                .font(.appMonospacedCaption(size: 10, weight: .black))
                                .tracking(1)
                                .foregroundStyle(AppColors.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.bottom, 18)

            Spacer(minLength: 0)

            stopThumb(stop)
        }
    }

    /// Photo for a stop, on the trailing edge so the number thread stays clean.
    /// Same source chain as the route preview card: buildings go through
    /// LookAroundThumb (the app-wide image chain), lore/wiki use their own URL.
    /// Venues use their photo, else Look Around. Square corners.
    @ViewBuilder
    private func stopThumb(_ stop: RouteStop) -> some View {
        let size: CGFloat = 76
        if stop.source == .building, let bin = stop.bin {
            LookAroundThumb(
                bin: bin,
                name: stop.title,
                address: stop.address,
                lat: stop.latitude,
                lng: stop.longitude,
                architect: stop.architect,
                snapshotSize: CGSize(width: 240, height: 240)
            )
            .id(stop.id)
            .frame(width: size, height: size)
            .clipped()
        } else if let imageURL = stop.imageURL {
            CachedAsyncImage(url: imageURL, contentMode: .fill)
                .frame(width: size, height: size)
                .clipped()
        } else if stop.source == .venue {
            // No venue photo on file: Look Around at the venue's own
            // coordinate. The stop id stands in for a BIN, which a venue
            // does not have of its own (its `bin` is the host building's).
            LookAroundThumb(
                bin: stop.id,
                name: stop.title,
                lat: stop.latitude,
                lng: stop.longitude,
                snapshotSize: CGSize(width: 240, height: 240)
            )
            .id(stop.id)
            .frame(width: size, height: size)
            .clipped()
        }
    }

    /// Stats, plus New York's clock when the user is hours away from it.
    ///
    /// A route built at 6:42 in the morning will contain places that have not
    /// opened. The app has no opening-hours data — Apple's API does not return
    /// any — so the least it can do is say what time it is in the city, rather
    /// than let a shut restaurant read as a broken recommendation.
    private var headerStats: String {
        let base = "\(shown.stops.count) stops · \(shown.tourMinutes) min · \(shown.tourDistanceLabel)"
        guard TimeContext.deviceIsFarFromCity else { return base }
        return base + " · \(TimeContext().cityClock) in nyc"
    }

    /// Badge for non-venue stops. Venues render their own tappable category
    /// above, and the open/closed branch that used to live here is gone with
    /// the hours feature: no source we have — Apple's or Foursquare's — ships
    /// opening hours, so nothing claims a place is open.
    // MARK: - Keep / reroll

    /// The reroll control, plus whatever the last action needs to say.
    ///
    /// Three free a day, then XP. Almost nobody will ever pay it — which is
    /// the point. The price exists so the free ones read as something rather
    /// than as a button, and so the route the user finally walks is one they
    /// chose instead of the first one they were handed.
    @ViewBuilder
    private var rerollRow: some View {
        if onReroll != nil {
            VStack(spacing: 6) {
                if let rerollNote {
                    Text(rerollNote)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Button { reroll() } label: {
                    HStack(spacing: 7) {
                        if rerolling {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.appCaptionBold)
                        }
                        Text(rerolling ? "REBUILDING" : rerollLabel)
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .tracking(0.8)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .overlay(Capsule().stroke(Color(.systemGray4), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(rerolling)
            }
            .padding(.bottom, 2)
        }
    }

    private var rerollLabel: String {
        let kept = lockedIds.count
        let free = economy.freeRemaining(.routeReroll)
        // No price shown: XP spending is off in the v1 redesign.
        if !XPEconomy.spendingEnabled { return kept > 0 ? "SWAP THE REST" : "NOT THESE" }
        let price = free > 0 ? "\(free) FREE" : "\(XPEconomy.Sink.routeReroll.cost) XP"
        return kept > 0 ? "SWAP THE REST · \(price)" : "NOT THESE · \(price)"
    }

    /// Keeping a stop costs XP — the first on any route is free.
    ///
    /// Unlocking is always free and never refunds. Charging to undo would make
    /// the lock a trap rather than a choice, and refunding would make locking
    /// and unlocking a free way to read the price twice.
    private func toggleLock(_ stop: RouteStop) {
        if lockedIds.contains(stop.id) {
            withAnimation(.easeOut(duration: 0.15)) { lockedIds.remove(stop.id) }
            return
        }
        rerollNote = nil
        Task { @MainActor in
            let outcome = await economy.spendLock(
                routeId: shown.id,
                stopId: stop.id,
                userId: appState.currentUser?.id.uuidString
            )
            switch outcome {
            case .needsAccount:
                rerollNote = "Keeping a stop costs XP, and XP needs an account."
            case .short(let by):
                rerollNote = "\(by) XP short of keeping that one."
            case .free, .paid:
                withAnimation(.easeOut(duration: 0.15)) { _ = lockedIds.insert(stop.id) }
            }
        }
    }

    /// Charge, rebuild, and swap the list under the user.
    ///
    /// Everything currently on screen that is NOT kept goes onto the reject
    /// list before the rebuild, so a reroll can never hand back a stop the
    /// user has already turned down on this route.
    private func reroll() {
        guard let onReroll, !rerolling else { return }
        rerollNote = nil
        rerolling = true
        Task { @MainActor in
            defer { rerolling = false }
            let userId = appState.currentUser?.id.uuidString
            let outcome = await economy.spend(.routeReroll, userId: userId, context: intent.rawValue)
            switch outcome {
            case .needsAccount:
                rerollNote = "Out of free rerolls today. Sign in to spend XP on more."
                return
            case .short(let by):
                rerollNote = "\(by) XP short. A new building scan is 50."
                return
            case .paid, .free:
                break
            }

            let kept = shown.stops.filter { lockedIds.contains($0.id) }
            var rejects = rejectedIds
            for stop in shown.stops where !lockedIds.contains(stop.id) {
                rejects.insert(stop.id)
            }

            guard let fresh = await onReroll(kept, rejects) else {
                // Same contract as the ping: a reroll that produced nothing
                // costs nothing, in XP or in the day's free allowance.
                await economy.refund(outcome, sink: .routeReroll, userId: userId)
                rerollNote = outcome == .paid(XPEconomy.Sink.routeReroll.cost)
                    ? "Nothing else nearby to swap in — XP refunded."
                    : "Nothing else nearby to swap in. That one didn't count."
                return
            }

            rejectedIds = rejects
            withAnimation(.easeOut(duration: 0.25)) { liveRoute = fresh }
            RouteRatingService.shared.updateShown(route: fresh, pitches: [:])
            // Kit's per-stop lines belong to the stops that are gone. Clear
            // and refetch rather than leave a reason attached to a stop it
            // was never written about.
            vibes = [:]
            revealed = []
            await loadVibes()
        }
    }

    private func badgeText(for stop: RouteStop) -> String {
        stop.source.badgeLabel.uppercased()
    }

    private var footer: some View {
        VStack(spacing: 8) {
            rerollRow
            Button { onStart(shown) } label: {
                Text("TAKE ME TO THE FIRST ONE")
                    .font(.appHeadline.bold())
                    .kerning(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .foregroundStyle(.white)
                    .background(AppColors.accent, in: Capsule())
            }
            // No second commitment. Screenshotting this and walking it yourself
            // is a legitimate way to use the feature, not a funnel leak.
            Button("I've got it", action: onDismiss)
                .font(.appSubheadlineBold)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 24)
        .background(.regularMaterial)
    }
}

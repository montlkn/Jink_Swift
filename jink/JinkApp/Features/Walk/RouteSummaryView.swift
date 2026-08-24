import SwiftUI
import CoreLocation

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
    let onStart: () -> Void
    let onDismiss: () -> Void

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
        let stops = route.stops
        guard index < stops.count else { return nil }
        let here = stops[index].coordinate

        let from: CLLocationCoordinate2D?
        let label: String
        if index == 0 {
            from = locationService.location?.coordinate
            label = "from you"
        } else {
            from = stops[index - 1].coordinate
            label = "on"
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
                    AnyView(Button("Close", action: onDismiss)
                        .font(.appCaptionBold)
                        .foregroundStyle(.secondary))
                }
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    ForEach(Array(route.stops.enumerated()), id: \.element.id) { i, stop in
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
        let lines = await RouteVibeService.lines(for: route.stops, intent: intent)
        guard !lines.isEmpty else { return }
        vibes = lines
        // Paced off the line's own length so stops type one after another
        // rather than all at once. Four lines typing in parallel reads as a
        // glitch, not as Kit working down the list.
        for stop in route.stops {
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
            Text(route.isLocal
                 ? "All of this is within a few blocks."
                 : "Nothing much right here. This starts \(route.walkMinutesFromUser) min away.")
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
                Text("\(index + 1)")
                    .font(.appMonospacedCaption(size: 11, weight: .black))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(AppColors.accent, in: Circle())
                // The thread between stops — this is a chain, not a list.
                if index < route.stops.count - 1 {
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

                // Badge, then the way out to Apple Maps when there is one. A
                // venue the user cannot open is a claim they have to take on
                // trust; the arrow says this is checkable.
                HStack(spacing: 6) {
                    // OPEN NOW is earned, not assumed: it appears only when
                    // the server actually returned Apple's verdict. Everything
                    // else shows the category, which is a fact we hold.
                    Text(badgeText(for: stop))
                        .font(.appMonospacedCaption(size: 8, weight: .black))
                        .tracking(1)
                        .foregroundStyle(.secondary)

                    if stop.source == .venue {
                        Text("|")
                            .font(.appMonospacedCaption(size: 8, weight: .black))
                            .foregroundStyle(.tertiary)
                        Button {
                            // Open the exact point Apple returned. A
                            // maps.apple.com/?q=<name> link is a SEARCH, and it
                            // resolved to a different business on a different
                            // block often enough to be useless.
                            Task { await stop.openInAppleMaps() }
                        } label: {
                            HStack(spacing: 2) {
                                Text(stop.title)
                                    .font(.appMonospacedCaption(size: 8, weight: .black))
                                    .tracking(1)
                                    .lineLimit(1)
                                Image(systemName: "arrow.up.forward")
                                    .font(.system(size: 7, weight: .black))
                            }
                            .foregroundStyle(AppColors.accent)
                        }
                        .buttonStyle(.plain)
                    } else if let url = stop.sourceURL {
                        Text("|")
                            .font(.appMonospacedCaption(size: 8, weight: .black))
                            .foregroundStyle(.tertiary)
                        Link(destination: url) {
                            HStack(spacing: 2) {
                                Text("source")
                                    .font(.appMonospacedCaption(size: 8, weight: .black))
                                    .tracking(1)
                                Image(systemName: "arrow.up.forward")
                                    .font(.system(size: 7, weight: .black))
                            }
                            .foregroundStyle(AppColors.accent)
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
        }
    }

    /// Stats, plus New York's clock when the user is hours away from it.
    ///
    /// A route built at 6:42 in the morning will contain places that have not
    /// opened. The app has no opening-hours data — Apple's API does not return
    /// any — so the least it can do is say what time it is in the city, rather
    /// than let a shut restaurant read as a broken recommendation.
    private var headerStats: String {
        let base = "\(route.stops.count) stops · \(route.tourMinutes) min · \(route.tourDistanceLabel)"
        guard TimeContext.deviceIsFarFromCity else { return base }
        return base + " · \(TimeContext().cityClock) in nyc"
    }

    private func badgeText(for stop: RouteStop) -> String {
        if stop.openNow == true {
            if let p = stop.hoursPhrase, !p.isEmpty { return "OPEN NOW · \(p)".uppercased() }
            return "OPEN NOW"
        }
        return (stop.venueCategory ?? stop.source.badgeLabel).uppercased()
    }

    private var footer: some View {
        VStack(spacing: 8) {
            Button(action: onStart) {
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

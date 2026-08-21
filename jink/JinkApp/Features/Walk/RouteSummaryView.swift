import SwiftUI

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

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: intent.label.uppercased(),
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
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(route.stops.count) stops · \(route.tourMinutes) min · \(route.tourDistanceLabel)")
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

                // Badge, then the way out to Apple Maps when there is one. A
                // venue the user cannot open is a claim they have to take on
                // trust; the arrow says this is checkable.
                HStack(spacing: 6) {
                    Text(stop.source.badgeLabel)
                        .font(.appMonospacedCaption(size: 8, weight: .black))
                        .tracking(1)
                        .foregroundStyle(.secondary)

                    if let url = stop.sourceURL {
                        Text("|")
                            .font(.appMonospacedCaption(size: 8, weight: .black))
                            .foregroundStyle(.tertiary)
                        Link(destination: url) {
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
                    }
                }

                // Why this one, in Kit's words. For a venue this is the anchor
                // building — the part no other app can say.
                if let writeup = stop.writeup, !writeup.isEmpty {
                    let isOpen = expanded.contains(stop.id)
                    Text(writeup)
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(2)
                        .lineLimit(isOpen ? nil : 3)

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

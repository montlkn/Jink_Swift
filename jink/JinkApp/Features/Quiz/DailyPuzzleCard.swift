import SwiftUI

/// The daily puzzle's entry point, above the featured building in Passport.
///
/// Reads as a punch card: five slots that fill in once played. That shape does
/// three jobs a generic card could not — it says how long this takes before you
/// tap, it makes an unplayed day look visibly unfinished, and the filled state
/// IS the shareable result rather than a separate screen. It also sits inside
/// the passport metaphor the whole tab is built on, where the reward for doing
/// something is a mark on a page.
///
/// Deliberately not a hero image like `DailyFeaturedCard` directly below it:
/// that card is something to look at, this is something to do, and two
/// full-bleed photos stacked would read as a feed.
struct DailyPuzzleCard: View {
    let onPlay: () -> Void

    @State private var service = DailyQuizService.shared

    private var result: DailyQuizResult? { service.result() }
    private var streak: Int { service.streak }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    var body: some View {
        Button(action: onPlay) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider()
                    .background(AppColors.ink.primary.opacity(0.5))
                    .padding(.top, 8)

                body_
                    .padding(.top, 16)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dossierCard()
        }
        .buttonStyle(.plain)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("TODAY'S PUZZLE")
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .foregroundStyle(.primary)
                .tracking(1.2)

            Spacer()

            // The streak, always, and loudest when it is about to break.
            //
            // It used to appear only at two days and read "3d", which made the
            // one number the daily is actually played for invisible on the day
            // it starts and easy to miss on the day it matters. A streak the
            // player cannot see is a streak they will not cross town to keep —
            // and keeping it is what a hint is bought with.
            if streak > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 9, weight: .bold))
                    Text(result == nil ? "\(streak) AT RISK" : "\(streak) DAY\(streak == 1 ? "" : "S")")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(0.6)
                }
                .foregroundStyle(result == nil ? Color.orange : AppColors.accent)
            }

            Text(Self.dayFormatter.string(from: Date()).uppercased())
                .font(.appMonospacedCaption(size: 9, weight: .regular))
                .foregroundStyle(.tertiary)
                .tracking(0.8)
        }
    }

    // MARK: Body

    @ViewBuilder
    private var body_: some View {
        if let result {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(result.correct)")
                        .font(.appTitle3)
                        .monospacedDigit()
                    + Text(" / \(result.total)")
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)

                    Text(result.xpEarned > 0
                         ? "+\(result.xpEarned) XP · back tomorrow."
                         : "Back tomorrow for six more.")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("SHARE")
                    .font(.appMonospacedCaption(size: 10, weight: .black))
                    .tracking(1.2)
                    .foregroundStyle(AppColors.accent)
            }
        } else {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Six questions. Five buildings, one story.")
                        .font(.appTitle5)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Same five for everyone today.")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 5) {
                    Text("PLAY")
                        .font(.appMonospacedCaption(size: 10, weight: .black))
                        .tracking(1.2)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(AppColors.accent, in: Capsule())
            }
        }
    }
}

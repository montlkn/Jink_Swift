import SwiftUI

/// The daily puzzle's entry point, sitting above the featured building in
/// Passport. Deliberately the first thing under the stat row: the featured
/// building is something to read, this is something to *do*, and the whole
/// point of the daily is that it gives a reason to open the app on a day with
/// no walk, no time and no NYC.
struct DailyPuzzleCard: View {
    let onPlay: () -> Void

    @State private var service = DailyQuizService.shared

    private var result: DailyQuizResult? { service.result() }
    private var streak: Int { service.streak }

    var body: some View {
        Button(action: onPlay) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("TODAY'S PUZZLE")
                        .font(.appMonospacedCaption(size: 10, weight: .black))
                        .foregroundStyle(AppColors.accent)
                        .tracking(1.5)
                    Spacer()
                    if streak > 1 {
                        Text("\(streak) DAY STREAK")
                            .font(.appMonospacedCaption(size: 9, weight: .bold))
                            .foregroundStyle(.tertiary)
                            .tracking(1)
                    }
                }

                if let result {
                    // Played. Show the shareable row rather than a score alone —
                    // the squares are the thing that travels.
                    VStack(alignment: .leading, spacing: 8) {
                        Text(result.answers.sorted { $0.qIndex < $1.qIndex }
                                .map(\.shareSquare).joined(separator: " "))
                            .font(.system(size: 22))
                        Text("\(result.total) of \(result.maxTotal)")
                            .font(.appTitle5)
                        Text("Everyone gets the same five. Come back tomorrow.")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Five buildings. When did they go up?")
                            .font(.appTitle5)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Same five for everyone today.")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 6) {
                        Text("PLAY")
                            .font(.appMonospacedCaption(size: 11, weight: .black))
                            .tracking(1.2)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(AppColors.accent, in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dossierCard()
        }
        .buttonStyle(.plain)
    }
}

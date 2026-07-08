import SwiftUI

/// Ranked bar ledger showing archetype scores in dossier register style.
/// Filters to archetypes with any meaningful score; each row is tappable.
struct ArchetypeLedger: View {
    let profile: AestheticProfile
    var onTap: ((String) -> Void)? = nil

    private var ranked: [(name: String, score: Double, color: Color, bio: String)] {
        profile.all
            .filter { $0.score > 0.01 }
            .sorted { $0.score > $1.score }
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(ranked.enumerated()), id: \.element.name) { index, item in
                row(item: item, rank: index)
                if index < ranked.count - 1 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.12))
                        .frame(height: 1)
                }
            }
        }
        .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
    }

    @ViewBuilder
    private func row(item: (name: String, score: Double, color: Color, bio: String), rank: Int) -> some View {
        let isDominant = rank == 0
        let pct = Int((item.score * 100).rounded())

        Button {
            onTap?(item.name)
        } label: {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    // Fill bar
                    Rectangle()
                        .fill(item.color.opacity(isDominant ? 0.13 : 0.07))
                        .frame(width: geo.size.width * item.score)

                    HStack(spacing: 0) {
                        Text(item.name.uppercased())
                            .font(.appMonospacedCaption(size: isDominant ? 11 : 10, weight: isDominant ? .bold : .regular))
                            .tracking(1.2)
                            .foregroundStyle(isDominant ? item.color : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Text("\(pct)%")
                            .font(.appMonospacedCaption(size: 10, weight: isDominant ? .bold : .regular))
                            .tracking(0.5)
                            .foregroundStyle(isDominant ? item.color : .secondary)
                    }
                    .padding(.horizontal, 12)
                }
            }
            .frame(height: isDominant ? 40 : 34)
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    ArchetypeLedger(profile: AestheticProfile(
        classicist: 0.4,
        romantic: 0.1,
        stylist: 0.2,
        modernist: 0.6,
        industrialist: 0.3,
        visionary: 0.5,
        popCulturalist: 0.05,
        vernacularist: 0.15,
        austerist: 0.35
    ))
    .padding()
}

import SwiftUI

// Share card for lore-family items (lore events, plaques, wiki/Atlas entries).
// Mirrors BuildingShareCard's register so a shared image reads as one family.
struct LoreShareCard: View {
    let title: String
    let subtitle: String          // category / source / "HISTORIC PLAQUE"
    let address: String?
    let summary: String?
    let heroImage: UIImage?
    let accent: Color

    private var excerpt: String? {
        guard let n = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty else { return nil }
        if n.count <= 160 { return n }
        return String(n.prefix(160)) + "…"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let img = heroImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 390, height: 200)
                    .clipped()
            } else {
                Rectangle()
                    .fill(accent.opacity(0.18))
                    .frame(width: 390, height: 200)
                    .overlay(
                        Image(systemName: "book.closed")
                            .font(.system(size: 40))
                            .foregroundStyle(accent.opacity(0.6))
                    )
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(subtitle.uppercased())
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .foregroundStyle(accent)

                Text(title)
                    .font(.appHeadlineSM)
                    .foregroundStyle(Color(red: 0.12, green: 0.10, blue: 0.08))
                    .lineLimit(3)

                if let address, !address.isEmpty {
                    Text(address)
                        .font(.appBody)
                        .foregroundStyle(Color(red: 0.35, green: 0.30, blue: 0.25))
                        .lineLimit(1)
                }

                if let excerpt {
                    Text(excerpt)
                        .font(.appBodyItalic)
                        .foregroundStyle(Color(red: 0.40, green: 0.35, blue: 0.30))
                        .lineLimit(4)
                        .padding(.top, 2)
                }
            }
            .padding(20)

            Divider()
                .background(Color(red: 0.75, green: 0.70, blue: 0.64))

            HStack {
                Spacer()
                Text("Discover more on ")
                    .font(.appMonospacedCaption(size: 11))
                    .foregroundStyle(Color(red: 0.45, green: 0.40, blue: 0.35))
                + Text("jink.quest")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .foregroundStyle(Color(red: 0.25, green: 0.20, blue: 0.15))
                Spacer()
            }
            .padding(.vertical, 12)
        }
        .frame(width: 390)
        .background(Color(red: 0.94, green: 0.92, blue: 0.88))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

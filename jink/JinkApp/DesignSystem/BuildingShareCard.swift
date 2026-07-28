import SwiftUI

struct BuildingShareCard: View {
    let building: Building
    let heroImage: UIImage?
    let narrative: String?

    // A genuine one-line blurb: the narrative's first sentence, capped so it
    // stays on a single line in the card.
    private var bioExcerpt: String? {
        guard let raw = narrative?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        // Strip the SOURCES/FACTS/QUALITY trailers, citation tokens, and stray
        // `*`/`**` markdown markers before slicing a sentence out — otherwise a
        // bold span can get cut mid-token and leave unpaired asterisks on screen.
        let prose = NarrativeParser.split(raw).prose
        let n = scrubEmDashes(InlineCitations.extract(from: prose).clean)
            .replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        let firstSentence: String
        if let end = n.firstIndex(where: { ".!?".contains($0) }) {
            firstSentence = String(n[...end])
        } else {
            firstSentence = n
        }
        if firstSentence.count <= 90 { return firstSentence }
        return String(firstSentence.prefix(88)).trimmingCharacters(in: .whitespaces) + "…"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Hero image
            if let img = heroImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 390, height: 200)
                    .clipped()
            } else {
                Rectangle()
                    .fill(Color(red: 0.82, green: 0.79, blue: 0.74))
                    .frame(width: 390, height: 200)
                    .overlay(
                        Image(systemName: "building.2")
                            .font(.system(size: 40))
                            .foregroundStyle(Color(red: 0.55, green: 0.50, blue: 0.45))
                    )
            }

            VStack(alignment: .leading, spacing: 8) {
                // Name + year
                HStack(alignment: .firstTextBaseline) {
                    Text(building.displayName)
                        .font(.appHeadlineSM)
                        .foregroundStyle(Color(red: 0.12, green: 0.10, blue: 0.08))
                        .lineLimit(2)
                    Spacer()
                    if let year = building.yearBuilt, !year.isEmpty, year != "0" {
                        Text(year)
                            .font(.appMonospacedCaption(size: 11, weight: .semibold))
                            .foregroundStyle(Color(red: 0.45, green: 0.40, blue: 0.35))
                    }
                }

                // Address
                if let address = building.address, !address.isEmpty {
                    Text(address)
                        .font(.appBody)
                        .foregroundStyle(Color(red: 0.35, green: 0.30, blue: 0.25))
                        .lineLimit(1)
                }

                // One-line blurb
                if let bio = bioExcerpt {
                    Text(bio)
                        .font(.appBodyItalic)
                        .foregroundStyle(Color(red: 0.40, green: 0.35, blue: 0.30))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.top, 2)
                }

                // Style + archetype pills
                HStack(spacing: 8) {
                    if let style = building.style, !style.isEmpty {
                        Text(style)
                            .font(.appMonospacedCaption(size: 10, weight: .medium))
                            .foregroundStyle(Color(red: 0.30, green: 0.25, blue: 0.20))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(red: 0.86, green: 0.83, blue: 0.78))
                            .clipShape(Capsule())
                    }
                    if let archetype = building.primaryAesthetic, !archetype.isEmpty {
                        let color = AppColors.archetypeColor(for: archetype)
                        Text(archetype.replacingOccurrences(of: "_", with: " ").capitalized)
                            .font(.appMonospacedCaption(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(color)
                            .clipShape(Capsule())
                    }
                }
                .padding(.top, 2)
            }
            .padding(20)

            // Footer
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

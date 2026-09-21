import SwiftUI
import UIKit

// MARK: - Share cards
//
// One family, three cards. Every share in the app renders one of these and
// hands the image to `SharePresenter` alongside a `JinkLink` URL.
//
// The register is BuildingInfoView's, not a separate "share" look: paper
// ground, hard 1pt rules, tracked mono eyebrows, the archetype accent square,
// and the ledger's dotted-leader rows (`LedgerRow`). A building share is meant
// to read as the info sheet cut off mid-scroll — hence the 3-line lore teaser
// and the literal READ MORE… line where the sheet would continue.
//
// Cards are always light: they are printed objects, and the ground is paper.
// `ShareCardRenderer` pins the color scheme so a device in dark mode doesn't
// render white-on-white.

private let shareCardWidth: CGFloat = 400

// MARK: - Chrome

/// Paper plate + hard border. Everything shareable sits in one of these.
struct ShareCardChrome<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(width: shareCardWidth)
            .background(AppColors.paper.background)
            .overlay(Rectangle().stroke(AppColors.ink.primary.opacity(0.85), lineWidth: 1))
    }
}

/// Wordmark left, accent square + kind label right — the same pairing the info
/// sheet opens with, over TerminalHeader's mono wordmark.
struct ShareCardHeader: View {
    let kindLabel: String
    let accent: Color

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("JINK")
                    .font(.appMonospacedCaption(size: 14, weight: .bold))
                    .tracking(3)
                    .foregroundStyle(AppColors.ink.primary)

                Spacer(minLength: 12)

                Rectangle()
                    .fill(accent)
                    .frame(width: 10, height: 10)

                Text(kindLabel.uppercased())
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .tracking(2)
                    .lineLimit(1)
                    .foregroundStyle(AppColors.ink.secondary)
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Rectangle()
                .fill(AppColors.ink.primary.opacity(0.85))
                .frame(height: 2)
        }
    }
}

/// jink.quest plus the entity's path, from the same `JinkLink` builder the
/// shared URL comes from. Note the printed path is always the real one, while
/// the shared link points at the root until the pages exist — see
/// `JinkLink.deepPagesLive`.
struct ShareCardFooter: View {
    let path: String
    let accent: Color

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(AppColors.ink.primary.opacity(0.85))
                .frame(height: 1)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(JinkLink.host)
                    .font(.appMonospacedCaption(size: 13, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(AppColors.ink.primary)
                Text(path)
                    .font(.appMonospacedCaption(size: 13, weight: .semibold))
                    .tracking(1)
                    .foregroundStyle(accent)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
    }
}

/// Tracked mono eyebrow — copied register from BuildingInfoView.eyebrow.
struct ShareEyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.appMonospacedCaption(size: 10, weight: .bold))
            .tracking(2)
            .foregroundStyle(AppColors.ink.tertiary)
    }
}

struct ShareRule: View {
    var body: some View {
        Rectangle()
            .fill(AppColors.ink.primary.opacity(0.85))
            .frame(height: 1)
    }
}

/// Hero band, or a paper-toned well when there is no picture.
struct ShareCardHero: View {
    let image: UIImage?
    var glyph: String = "building.2"
    var height: CGFloat = 260

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                AppColors.paper.inset
                    .overlay(
                        Image(systemName: glyph)
                            .font(.system(size: 44))
                            .foregroundStyle(AppColors.ink.tertiary)
                    )
            }
        }
        .frame(width: shareCardWidth, height: height)
        .clipped()
    }
}

/// The cut-off: three lines of prose, then the line where the sheet would have
/// continued. Deliberately a separate Text so the truncation never eats it.
struct ShareTeaser: View {
    let eyebrow: String
    let text: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ShareEyebrow(eyebrow)

            Text(text)
                .font(.appBody)
                .foregroundStyle(AppColors.ink.secondary)
                .lineLimit(3)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            Text("READ MORE…")
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(accent)
        }
    }
}

// MARK: - Prose cleaning

enum ShareProse {
    /// Narrative text as a human should read it: SOURCES/FACTS trailers gone,
    /// citation tokens extracted, em dashes scrubbed, markdown markers stripped
    /// (a bold span cut mid-token otherwise leaves unpaired asterisks).
    static func clean(_ raw: String?, limit: Int = 260) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty
        else { return nil }
        let prose = NarrativeParser.split(raw).prose
        var n = scrubEmDashes(InlineCitations.extract(from: prose).clean)
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        if n.count > limit {
            // Cut on a word boundary so the ellipsis doesn't land mid-word.
            let cut = String(n.prefix(limit))
            if let space = cut.lastIndex(of: " ") {
                n = String(cut[..<space])
            } else {
                n = cut
            }
            n = n.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return n
    }
}

// MARK: - Building card

struct BuildingShareCard: View {
    let building: Building
    let heroImage: UIImage?
    let narrative: String?

    private var accent: Color {
        AppColors.archetypeColor(for: building.primaryAesthetic ?? building.style ?? "")
    }

    private var kindLabel: String {
        let raw = building.primaryAesthetic ?? building.style ?? ""
        let label = raw.styleDisplayLabel()
        return label.isEmpty ? "Building" : label
    }

    /// Same fields, same order, same cleaning rules as the info sheet's ledger
    /// (BuildingInfoView.ledgerFacts) — trimmed to what fits a card.
    private var facts: [(String, String)] {
        [
            ("ARCHITECT", building.architect),
            ("STYLE", building.style),
            ("MATERIALS", building.materials),
            ("USE", building.use),
            ("BUILT", building.yearBuilt?.replacingOccurrences(of: ".0", with: "")),
        ].compactMap { label, val -> (String, String)? in
            guard let v = val?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
            let lower = v.lowercased()
            if ["unknown", "nd", "not determined", "n/a", "0"].contains(lower) { return nil }
            return (label, v.titleCasedFact())
        }
        .prefix(4)
        .map { $0 }
    }

    var body: some View {
        ShareCardChrome {
            ShareCardHeader(kindLabel: kindLabel, accent: accent)

            ShareCardHero(image: heroImage)

            VStack(alignment: .leading, spacing: 14) {
                // Title block — BuildingInfoView's, verbatim register.
                VStack(alignment: .leading, spacing: 6) {
                    Text(building.displayName)
                        .font(.appTitle2)
                        .tracking(-0.5)
                        .foregroundStyle(AppColors.ink.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if let address = building.address, !address.isEmpty {
                        Text(address.uppercased())
                            .font(.appMonospacedCaption(size: 11, weight: .medium))
                            .tracking(1)
                            .foregroundStyle(AppColors.ink.secondary)
                            .lineLimit(1)
                    }
                }

                if !facts.isEmpty {
                    ShareRule()
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(facts, id: \.0) { label, value in
                            LedgerRow(label: label, value: value)
                        }
                    }
                }

                if let teaser = ShareProse.clean(narrative) {
                    ShareRule()
                    ShareTeaser(eyebrow: "Lore", text: teaser, accent: accent)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 20)

            ShareCardFooter(path: JinkLink.path(building: building.bin), accent: accent)
        }
    }
}

// MARK: - Lore / plaque / wiki / place card

struct LoreShareCard: View {
    let title: String
    let subtitle: String
    let address: String?
    let summary: String
    let heroImage: UIImage?
    let accent: Color
    let path: String

    var body: some View {
        ShareCardChrome {
            ShareCardHeader(kindLabel: subtitle, accent: accent)

            ShareCardHero(image: heroImage, glyph: "book.closed")

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.appTitle2)
                        .tracking(-0.5)
                        .foregroundStyle(AppColors.ink.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if let address, !address.isEmpty {
                        Text(address.uppercased())
                            .font(.appMonospacedCaption(size: 11, weight: .medium))
                            .tracking(1)
                            .foregroundStyle(AppColors.ink.secondary)
                            .lineLimit(1)
                    }
                }

                if let teaser = ShareProse.clean(summary) {
                    ShareRule()
                    ShareTeaser(eyebrow: "Story", text: teaser, accent: accent)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 20)

            ShareCardFooter(path: path, accent: accent)
        }
    }
}

// MARK: - Stamp card
//
// The stamp, its info, the link. Nothing else — no hero, no teaser. The artwork
// IS the content here.

struct StampShareCard: View {
    let title: String
    let rarity: StampRarity
    let iconName: String
    let earnedAt: Date?
    let accent: Color
    let slug: String

    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    private var stampSize: CGSize { CGSize(width: 260, height: 325) }

    var body: some View {
        ShareCardChrome {
            ShareCardHeader(kindLabel: rarity.displayName, accent: accent)

            VStack(spacing: 20) {
                VintageStampCard(
                    title: title,
                    rarity: rarity,
                    iconName: iconName,
                    size: stampSize
                )
                .frame(width: stampSize.width, height: stampSize.height)

                VStack(spacing: 6) {
                    Text(title)
                        .font(.appTitle2)
                        .tracking(-0.5)
                        .foregroundStyle(AppColors.ink.primary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(stampMeta)
                        .font(.appMonospacedCaption(size: 11, weight: .semibold))
                        .tracking(1.5)
                        .foregroundStyle(AppColors.ink.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 22)
            .padding(.top, 28)
            .padding(.bottom, 26)

            ShareCardFooter(path: JinkLink.path(stamp: slug), accent: accent)
        }
    }

    private var stampMeta: String {
        let rarityLabel = rarity.displayName.uppercased()
        guard let earnedAt else { return rarityLabel }
        return "\(rarityLabel) · ISSUED \(Self.dateFormat.string(from: earnedAt).uppercased())"
    }
}

// MARK: - Rendering

enum ShareCardRenderer {
    /// Renders a card to an image. Light scheme is pinned and the context is
    /// opaque: these cards are paper, and a device in dark mode would otherwise
    /// render ink-on-ink or hand back a transparent plate that reads as blank.
    @MainActor
    static func image<V: View>(_ card: V) -> UIImage? {
        let renderer = ImageRenderer(content: card.environment(\.colorScheme, .light))
        renderer.scale = UIScreen.main.scale
        renderer.isOpaque = true
        let image = renderer.uiImage
        if let image {
            print("[SHARE] card rendered \(Int(image.size.width))×\(Int(image.size.height)) @\(image.scale)x")
        } else {
            print("[SHARE] card FAILED to render — sharing link only")
        }
        return image
    }
}

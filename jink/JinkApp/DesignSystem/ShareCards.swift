import SwiftUI
import UIKit

// MARK: - Share cards
//
// One family, three cards. Every share in the app renders one of these and
// hands the image to `SharePresenter` alongside a `JinkLink` URL.
//
// The register is BuildingInfoView's, not a separate "share" look: paper
// ground, hard 1pt rules, tracked mono eyebrows, the archetype accent square.
// A building share leads with the photo and the story, not the fact ledger:
// what gets sent to a friend should read as "look at this", not a data sheet.
// Hence the 3-line lore teaser and the literal READ MORE… line.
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
/// sheet opens with, over TerminalHeader's mono wordmark. This is the card's
/// only branding: the address is in the share text beside it, so printing it
/// again in a footer was saying the same thing twice.
struct ShareCardHeader: View {
    let kindLabel: String
    let accent: Color

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("JINK")
                    .font(.appMonospacedCaption(size: 14, weight: .bold))
                    .tracking(3)
                    .foregroundStyle(AppColors.accent)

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
    /// A collected building's cutout: shown whole on paper with a die-cut
    /// edge instead of cropped edge to edge.
    var isSticker: Bool = false

    var body: some View {
        Group {
            if let image, isSticker {
                AppColors.paper.inset
                    .overlay(
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .padding(24)
                            .shadow(color: .white, radius: 1.2)
                            .shadow(color: .white, radius: 1.2)
                            .shadow(color: .white, radius: 1.2)
                            .shadow(color: .black.opacity(0.25), radius: 6, x: 0, y: 3)
                    )
            } else if let image {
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
    /// Set when the building is in the sharer's collection.
    var sticker: UIImage? = nil

    private var accent: Color {
        AppColors.archetypeColor(for: building.primaryAesthetic ?? building.style ?? "")
    }

    private var kindLabel: String {
        let raw = building.primaryAesthetic ?? building.style ?? ""
        let label = raw.styleDisplayLabel()
        return label.isEmpty ? "Building" : label
    }

    var body: some View {
        ShareCardChrome {
            ShareCardHeader(kindLabel: kindLabel, accent: accent)

            if let sticker {
                ShareCardHero(image: sticker, isSticker: true)
            } else {
                ShareCardHero(image: heroImage)
            }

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

                if let teaser = ShareProse.clean(narrative) {
                    ShareRule()
                    ShareTeaser(eyebrow: "Lore", text: teaser, accent: accent)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 20)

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

        }
    }

    private var stampMeta: String {
        let rarityLabel = rarity.displayName.uppercased()
        guard let earnedAt else { return rarityLabel }
        return "\(rarityLabel) · ISSUED \(Self.dateFormat.string(from: earnedAt).uppercased())"
    }
}

// MARK: - Orb card (profile share)
//
// A still of someone's orb. The live orb is Metal, which ImageRenderer can't
// capture, so this paints the same top three archetype colours, weighted the
// same way, as layered gradients: a swirl, a tinted edge, a highlight, a rim.

struct OrbShareCard: View {
    let aesthetic: AestheticProfile
    /// A frame captured from the live Metal orb. When present the card shows
    /// the real orb; the painted gradient below is only the fallback.
    var orbImage: UIImage? = nil

    private let side: CGFloat = 360
    private let orb: CGFloat = 240

    /// Top three archetypes, as the live orb picks them.
    private var ranked: [(color: Color, weight: Double)] {
        let top = aesthetic.all.sorted { $0.score > $1.score }.prefix(3)
        let total = top.reduce(0) { $0 + $1.score }
        guard total > 0 else { return [(AppColors.accent, 1)] }
        return top.map { (color: $0.color, weight: $0.score / total) }
    }

    /// Angular stops sized by weight, closing back on the first colour.
    private var stops: [Gradient.Stop] {
        var out: [Gradient.Stop] = []
        var position = 0.0
        for entry in ranked {
            out.append(.init(color: entry.color, location: position))
            position += entry.weight
        }
        out.append(.init(color: ranked[0].color, location: 1))
        return out
    }

    var body: some View {
        let dominant = ranked[0].color
        ZStack {
            AppColors.paper.background

            Circle()
                .fill(dominant.opacity(0.18))
                .frame(width: orb + 70, height: orb + 70)
                .blur(radius: 30)

            if let orbImage {
                Image(uiImage: orbImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: orb, height: orb)
                    .clipShape(Circle())
            } else {
                paintedOrb(dominant: dominant)
            }
        }
        .frame(width: side, height: side)
    }

    private func paintedOrb(dominant: Color) -> some View {
        ZStack {
            Circle()
                .fill(AngularGradient(gradient: Gradient(stops: stops), center: .center))
                .blur(radius: 26)
            Circle()
                .fill(RadialGradient(colors: [.clear, dominant.opacity(0.55)],
                                     center: .center, startRadius: orb * 0.15, endRadius: orb * 0.55))
            Circle()
                .fill(RadialGradient(colors: [.white.opacity(0.85), .white.opacity(0)],
                                     center: UnitPoint(x: 0.32, y: 0.28),
                                     startRadius: 0, endRadius: orb * 0.22))
        }
        .frame(width: orb, height: orb)
        .clipShape(Circle())
        .overlay(
            Circle().strokeBorder(
                LinearGradient(colors: [.white.opacity(0.8), .white.opacity(0.05)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 3)
        )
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

// MARK: - Profile share

/// Shares a Passport: the orb as an image, plus "Find @name on jink".
/// Goes through UIActivityViewController, not ShareLink: a ShareLink carrying
/// a SwiftUI Image only offered AirDrop.
enum ProfileSharer {
    @MainActor
    static func share(username: String?, aesthetic: AestheticProfile, snapshotter: OrbSnapshotter?) async {
        let frame = await snapshotter?.capture()
        let card = ShareCardRenderer.image(OrbShareCard(aesthetic: aesthetic, orbImage: frame))
        let name = username?.trimmingCharacters(in: .whitespaces) ?? ""
        let text = name.isEmpty ? "Find me on jink" : "Find @\(name) on jink"
        var items: [Any] = []
        if let card { items.append(card) }
        items.append(text)
        SharePresenter.present(items)
    }
}

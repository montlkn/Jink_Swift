import SwiftUI

// MARK: - Dossier sheet parts
//
// The building sheet's look, pulled out so every bottom sheet (posts, lore,
// Wikipedia, plaques) reads as the same object: a full-bleed photo plate,
// a hairline, a kind row (square swatch + mono caps), a Syne title with a
// mono caps line under it, and 16pt margins. Hard corners throughout.

enum DossierSheet {
    /// Side margin for sheet content. Same as the building sheet.
    static let margin: CGFloat = 16
    /// Gap between blocks in the body.
    static let spacing: CGFloat = 16
    static let heroHeight: CGFloat = 260
    /// Top inset when a sheet has no photo: clears the grab handle with air.
    static let noHeroTop: CGFloat = 40
}

/// Full-bleed photo at the top of a sheet, with the plate hairline under it.
/// Runs under the sheet's top edge like the building sheet's carousel.
struct DossierHero: View {
    let url: URL?
    var height: CGFloat = DossierSheet.heroHeight
    /// Overrides the default tap, which opens the photo full screen.
    var onTap: (() -> Void)? = nil
    @State private var gallery: ViewerGallery? = nil

    var body: some View {
        VStack(spacing: 0) {
            // The photo is an overlay on a fixed-size box, so a wide image
            // can't report its own width to the layout. Placed directly, a
            // wide "fill" image (a logo, a panorama) widened the whole sheet
            // and cut the text off on both sides.
            Color.clear
                .frame(height: height)
                .frame(maxWidth: .infinity)
                .overlay { CachedAsyncImage(url: url, contentMode: .fill) }
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture {
                    if let onTap { onTap() }
                    else if let url { gallery = ViewerGallery(images: [.url(url)]) }
                }
            Rectangle().fill(AppColors.ink.hairline).frame(height: 1)
        }
        .imageViewer($gallery)
    }
}

/// What this is: a square swatch and a mono caps label in its colour, with
/// optional meta (a year, a date) on the right.
struct DossierKindRow: View {
    let label: String
    let color: Color
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Rectangle().fill(color).frame(width: 10, height: 10)
            Text(label.uppercased())
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(color)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing.uppercased())
                    .font(.appMonospacedCaption(size: 11, weight: .semibold))
                    .tracking(1)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

/// Syne title with an optional mono caps line under it (address, place).
struct DossierTitleBlock: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.appTitle2)
                .tracking(-0.5)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle.uppercased())
                    .font(.appMonospacedCaption(size: 11, weight: .regular))
                    .tracking(0.5)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Mono caps section label.
struct DossierEyebrow: View {
    let text: String
    var color: Color = AppColors.ink.tertiary

    var body: some View {
        Text(text.uppercased())
            .font(.appMonospacedCaption(size: 10, weight: .bold))
            .tracking(1.5)
            .foregroundStyle(color)
    }
}

/// 1px warm hairline between sections.
struct DossierRule: View {
    var body: some View {
        Rectangle().fill(AppColors.ink.hairline).frame(height: 1).padding(.vertical, 4)
    }
}

extension View {
    /// The building sheet's story card: card surface, hairline, hard corners.
    func dossierPlate() -> some View {
        self
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppColors.paper.card, in: Rectangle())
            .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))
    }

    /// Sheet body margins. Without a photo the body sits at the very top of
    /// the sheet, so it gets room to clear the grab handle.
    func dossierSheetBody(hasHero: Bool = true) -> some View {
        self
            .padding(.horizontal, DossierSheet.margin)
            .padding(.top, hasHero ? DossierSheet.spacing + 4 : DossierSheet.noHeroTop)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Never wider than the sheet, whatever a child asks for.
            .containerRelativeFrame(.horizontal)
    }

    /// Paper background behind the whole sheet, edge to edge.
    func dossierSheetBackground() -> some View {
        self.background(AppColors.paper.background.ignoresSafeArea())
    }
}

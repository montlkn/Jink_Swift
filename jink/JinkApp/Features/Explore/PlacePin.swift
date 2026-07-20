import SwiftUI

// MARK: - Place layer visuals
//
// Parks + cemeteries render as a distinct area-pin family, visibly not a
// building pill and not a lore dot: a rounded tag with a leading glyph + the
// place name. Colour encodes kind (park = green, cemetery = stone).

extension Place.Kind {
    var pinColor: Color {
        switch self {
        case .park:     return Color(hex: "#2F6B3D")   // park green
        case .cemetery: return Color(hex: "#5B5563")   // headstone stone-grey
        }
    }

    var glyph: String {
        switch self {
        case .park:     return "🌳"
        case .cemetery: return "🪦"
        }
    }
}

// MARK: - PlacePin

struct PlacePin: View {
    let place: Place

    private var color: Color { place.kind.pinColor }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(place.kind.glyph)
                    .font(.system(size: 11))
                Text(place.name)
                    .font(.appNanoBold)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 0.5, x: 0, y: 0.5)
                    .lineLimit(1)
            }
            .frame(maxWidth: 130)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(.white.opacity(0.3), lineWidth: 1)
            )
            Triangle().fill(color).frame(width: 8, height: 6)
        }
        .shadow(color: .black.opacity(0.25), radius: 1.5, x: 0, y: 1)
    }
}

// MARK: - PlaceDetailSheet

struct PlaceDetailSheet: View {
    let place: Place

    private var kitRead: String {
        switch place.kind {
        case .park:
            if let a = place.acres, a > 0 {
                let acres = Int(a.rounded())
                return "\(acres) acres of designed landscape — one of the city's green anchors."
            }
            return "A designed landscape — one of the city's green anchors."
        case .cemetery:
            return "A necropolis in the living city — read it as a museum you can walk through."
        }
    }

    /// The place reduced to the app's shared saveable-lore shape, so it rides
    /// the same SAVE-to-list / WANT / SHARE strip as lore, plaques, and wiki
    /// entries. `category` = the kind, which maps back to `.place` on reopen.
    private var storedLore: StoredLore {
        StoredLore(
            loreEventId: place.id,
            title: place.name,
            summary: kitRead,
            category: place.kind.rawValue,
            address: place.borough,
            latitude: place.latitude,
            longitude: place.longitude,
            sourceURL: place.wikipediaURL?.absoluteString,
            imageURL: nil
        )
    }

    @State private var rawNarrative: String? = nil
    @State private var narrativeLoading = true

    private var parts: NarrativeParser.Parts? {
        rawNarrative.map { NarrativeParser.split($0) }
    }

    /// Prose to show: the generated narrative once loaded, else the deterministic
    /// one-liner as a graceful placeholder / fallback.
    private var proseText: String { parts?.prose ?? kitRead }

    /// Links / sources at the end of the writeup. The place's own Wikipedia
    /// article is always guaranteed present (appended when the web-search
    /// citations didn't already surface it), matching every other lore surface.
    private var displaySources: [(label: String, url: URL)] {
        var out = parts?.sources ?? []
        if let w = place.wikipediaURL, !out.contains(where: { $0.url == w }) {
            out.append((label: "wikipedia", url: w))
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TerminalHeader(title: place.kind.label, context: .sheet)
                .padding(.horizontal, 20)
                .padding(.top, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(place.name)
                        .font(.appTitle2)
                        .foregroundStyle(.primary)

                    HStack(spacing: 8) {
                        Text(place.kind.glyph)
                        if let b = place.borough {
                            Text(b.uppercased())
                                .font(.appMonoCaption)
                                .foregroundStyle(.secondary)
                        }
                        if let a = place.acres, a > 0 {
                            Text("· \(Int(a.rounded())) ACRES")
                                .font(.appMonoCaption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Kit's read — web-grounded narrative (Grok + web_search),
                    // cached. Shows the deterministic one-liner while loading or
                    // if generation comes back empty, so it's never blank.
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("KIT'S READ —")
                                .font(.appMonoCaption)
                                .foregroundStyle(place.kind.pinColor)
                            if narrativeLoading { ProgressView().scaleEffect(0.7) }
                        }
                        Text(narrativeAttributed(proseText))
                            .font(.appBody)
                            .foregroundStyle(.primary)
                            .opacity(narrativeLoading ? 0.6 : 1)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(place.kind.pinColor.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    // Links / sources — end of the writeup, same component the
                    // building and lore sheets use. Carries the Wikipedia article
                    // whenever one exists.
                    if !displaySources.isEmpty {
                        SourcesDisclosure(
                            sources: displaySources,
                            subject: place.name,
                            accent: place.kind.pinColor
                        )
                    }

                    // Shared utility strip: SAVE to a list, WANT (wishlist +
                    // proximity), SHARE — the same register lore/plaque/wiki
                    // sheets use, via SavedRef/StoredLore.
                    DossierActionStrip(
                        lore: storedLore,
                        kind: .place,
                        accent: place.kind.pinColor,
                        sourceURL: place.wikipediaURL,
                        shareSubtitle: place.kind.label,
                        shareImageURL: nil
                    )
                    .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
            .task(id: place.id) {
                narrativeLoading = true
                if case .narrative(let s) = await PlaceNarrativeService.fetchOutcome(for: place) {
                    rawNarrative = s
                }
                narrativeLoading = false
            }
        }
    }
}

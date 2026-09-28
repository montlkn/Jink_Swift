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
        case .landmark: return Color(hex: "#8A6D3B")   // aged copper/verdigris
        }
    }

    var glyph: String {
        switch self {
        case .park:     return "🌳"
        case .cemetery: return "🪦"
        case .landmark: return "🌉"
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
                // Same treatment as the building pills, with a little more room:
                // a place pin also carries a glyph, and a place has no dot form
                // to fall back to, so the label has to fit here.
                // Paper body, ink text, kind on the edge — same as every other
                // pin on the map.
                MapPillLabel(text: shortMapLabel(place.name))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(AppColors.paper.card)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(color, lineWidth: 1.75)
            )
            Triangle().fill(AppColors.paper.card).frame(width: 8, height: 6)
        }
        .shadow(color: .black.opacity(0.25), radius: 1.5, x: 0, y: 1)
    }
}

/// Measuring faces for map labels, scaled the way SwiftUI scales the drawn
/// face. `Font.custom(_:size:)` follows Dynamic Type (relative to `.body`), so
/// a label measured on a fixed 9pt UIFont and then boxed to that width was
/// squeezed and shrunk on any phone with a larger text size. Measuring on the
/// scaled face keeps the measured width and the drawn width in agreement.
enum MapLabelFont {
    private static var cache: [String: UIFont] = [:]
    private static let lock = NSLock()

    static func scaled(_ name: String, size: CGFloat) -> UIFont {
        let category = UITraitCollection.current.preferredContentSizeCategory
        let key = "\(name)|\(size)|\(category.rawValue)"
        lock.lock(); defer { lock.unlock() }
        if let f = cache[key] { return f }
        let base = UIFont(name: name, size: size) ?? .boldSystemFont(ofSize: size)
        let f = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: base, compatibleWith: UITraitCollection(preferredContentSizeCategory: category)
        )
        cache[key] = f
        return f
    }

    /// `.appNanoBold`: Atkinson Hyperlegible Bold 11pt.
    static var nanoBold: UIFont { scaled("AtkinsonHyperlegible-Bold", size: 11) }
    /// `.appMicroSemi`, measured on the bold cut (semibold is synthesised on
    /// the regular cut, so bold is the safe side).
    static var microSemi: UIFont { scaled("AtkinsonHyperlegible-Bold", size: 10) }
}

/// Pill label that is dropped, never truncated, when it cannot fit `maxWidth`
/// at `minScale`. Measured with the same face the label draws with, the same
/// test `BuildingCallout.labelFits` uses. Default is the pill face (Atkinson
/// Hyperlegible Bold 9pt, `.appNanoBold`).
///
/// `wraps` is for labels that must never be dropped (event pills): a label
/// too long for one line breaks onto a second line instead of disappearing.
struct MapPillLabel: View {
    let text: String
    var maxWidth: CGFloat = 104
    var minScale: CGFloat = 0.85
    var font: Font = .appNanoBold
    var measureFont: UIFont = MapLabelFont.nanoBold
    var wraps: Bool = false

    static var nanoBold: UIFont { MapLabelFont.nanoBold }

    static func width(of text: String, font: UIFont = MapLabelFont.nanoBold) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1
    }

    /// Width the label will occupy, or nil when it will be dropped. The map's
    /// declutter pass reserves room from this, so it must agree with `body`.
    static func fittedWidth(of text: String, maxWidth: CGFloat = 104, minScale: CGFloat = 0.85, font: UIFont = MapLabelFont.nanoBold) -> CGFloat? {
        let w = width(of: text, font: font)
        return w * minScale <= maxWidth ? min(w, maxWidth) : nil
    }

    /// Size of a wrapping label: one line when it fits, else two lines at
    /// `maxWidth`. Never nil.
    static func wrappedSize(of text: String, maxWidth: CGFloat, font: UIFont) -> CGSize {
        let w = width(of: text, font: font)
        if w <= maxWidth { return CGSize(width: w, height: ceil(font.lineHeight)) }
        let r = (text as NSString).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin], attributes: [.font: font], context: nil
        )
        return CGSize(width: maxWidth, height: min(ceil(r.height), ceil(font.lineHeight * 2)))
    }

    var body: some View {
        if wraps {
            let s = Self.wrappedSize(of: text, maxWidth: maxWidth, font: measureFont)
            Text(text)
                .font(font)
                .foregroundStyle(AppColors.ink.primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(minScale)
                .frame(width: s.width)
                .fixedSize(horizontal: false, vertical: true)
        } else if let w = Self.fittedWidth(of: text, maxWidth: maxWidth, minScale: minScale, font: measureFont) {
            Text(text)
                .font(font)
                .foregroundStyle(AppColors.ink.primary)
                .lineLimit(1)
                .minimumScaleFactor(minScale)
                .frame(width: w)
        }
    }
}

// MARK: - PlaceDetailSheet

struct PlaceDetailSheet: View {
    let place: Place

    /// Deterministic one-liner, no LLM. Seeded off the place's own id so the
    /// same place always lands on the same variant. Keyed off kind + borough
    /// + an acres band so parks and cemeteries across the city don't all
    /// read near-identically.
    private var kitRead: String {
        let seed: Int = place.id.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        func pick(_ options: [String]) -> String {
            let filtered = options.filter { !$0.isEmpty }
            guard !filtered.isEmpty else { return "" }
            return filtered[abs(seed) % filtered.count]
        }
        let trimmedBorough = place.borough?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bo = (trimmedBorough?.isEmpty == false) ? trimmedBorough! : nil

        switch place.kind {
        case .park:
            if let a = place.acres, a > 0 {
                let acres = Int(a.rounded())
                switch acres {
                case ..<5:
                    var lines = [
                        "A pocket park, \(acres) acres, easy to miss and worth the detour.",
                        "\(acres) acres, small enough to know by heart.",
                        "A tight \(acres)-acre green, tucked into the block."
                    ]
                    if let bo { lines.append("\(acres) acres of green, one of \(bo)'s smaller anchors.") }
                    return pick(lines)
                case 5..<50:
                    var lines = [
                        "\(acres) acres of designed landscape, a solid neighborhood anchor.",
                        "A \(acres)-acre green, big enough to lose an afternoon in.",
                        "\(acres) acres, planned rather than leftover."
                    ]
                    if let bo { lines.append("\(acres) acres, one of \(bo)'s everyday green anchors.") }
                    return pick(lines)
                default:
                    var lines = [
                        "\(acres) acres of designed landscape, one of the city's green anchors.",
                        "A \(acres)-acre park, big enough to be its own destination.",
                        "\(acres) acres, one of the city's larger deliberate greens."
                    ]
                    if let bo { lines.append("\(acres) acres, \(bo)'s flagship green space.") }
                    return pick(lines)
                }
            }
            var lines = [
                "A designed landscape, one of the city's green anchors.",
                "Planned green space, not leftover land.",
                "A deliberate park, worth the walk-through."
            ]
            if let bo { lines.append("A designed green space, part of \(bo)'s everyday texture.") }
            return pick(lines)
        case .cemetery:
            var lines = [
                "A necropolis in the living city, read it as a museum you can walk through.",
                "A cemetery worth walking slowly, the stones carry the history.",
                "Consecrated ground, older than most of what surrounds it.",
                "A quiet archive of the dead, still legible if you look closely."
            ]
            if let bo { lines.append("One of \(bo)'s cemeteries, a quiet counterpoint to the block around it.") }
            if let a = place.acres, a > 20 {
                lines.append("A sprawling \(Int(a.rounded()))-acre cemetery, more landscape than graveyard.")
            }
            return pick(lines)
        case .landmark:
            var lines = [
                "A standalone landmark, not a park or a cemetery, worth a detour on its own.",
                "One structure, on its own terms, easy to walk past and worth stopping for.",
                "A fixed point in the block, older than most of what surrounds it."
            ]
            if let bo { lines.append("A landmark tucked into \(bo)'s everyday street grid.") }
            return pick(lines)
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
            sourceURL: primarySourceURL?.absoluteString,
            imageURL: heroURL?.absoluteString
        )
    }

    @State private var rawNarrative: String? = nil
    @State private var narrativeLoading = true
    @State private var heroURL: URL? = nil

    private var parts: NarrativeParser.Parts? {
        rawNarrative.map { NarrativeParser.split($0) }
    }

    /// Prose to show: the generated narrative once loaded, else the deterministic
    /// one-liner as a graceful placeholder / fallback.
    private var proseText: String { parts?.prose ?? kitRead }

    /// Links / sources at the end of the writeup — driven by the web-search
    /// citations Grok actually surfaced (NYC Parks, Find-a-Grave, historical
    /// societies, …), encyclopedia hosts ranked last by `sourcesBlock`.
    /// Wikipedia is only present if it was genuinely cited — no longer forced.
    private var displaySources: [(label: String, url: URL)] {
        parts?.sources ?? []
    }

    /// The leading real source, used for the SOURCE action + share; falls back
    /// to the place's Wikipedia article only when nothing else was cited.
    private var primarySourceURL: URL? {
        displaySources.first?.url ?? place.wikipediaURL
    }

    /// Source badge label — the leading source's second-level domain once the
    /// narrative loads, else the place kind. Derived from the host, not a list.
    private var sourceBadgeLabel: String {
        guard let host = displaySources.first?.label else { return place.kind.label }
        var h = host.lowercased()
        for p in ["www.", "en.", "m."] where h.hasPrefix(p) { h = String(h.dropFirst(p.count)) }
        if let dot = h.firstIndex(of: ".") { h = String(h[..<dot]) }
        return h.isEmpty ? place.kind.label : h.uppercased()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // ── Hero image (resolved from the place's Wikipedia article) ──
                if let heroURL {
                    CachedAsyncImage(url: heroURL, contentMode: .fill)
                        .frame(height: 200)
                        .containerRelativeFrame(.horizontal) { w, _ in w - 40 }
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .padding(.top, 20)
                        .padding(.horizontal, 20)
                }

                VStack(alignment: .leading, spacing: 14) {
                    // ── Source badge ─────────────────────────────────
                    HStack(spacing: 6) {
                        Text(place.kind.glyph)
                            .font(.system(size: 12))
                        Text(sourceBadgeLabel)
                            .font(.appMonospacedCaption(size: 11, weight: .bold))
                            .foregroundStyle(.secondary)
                    }

                    // ── Title ────────────────────────────────────────
                    Text(place.name)
                        .font(.appTitle2)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    // ── Meta row (borough · acres) ───────────────────
                    HStack(spacing: 8) {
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

                    // ── Writeup ──────────────────────────────────────
                    // Kit's web-grounded narrative, rendered as flowing editorial
                    // paragraphs like the building/lore sheets. Falls back to the
                    // deterministic one-liner while loading or if generation is
                    // empty, so it's never blank.
                    if parts == nil {
                        HStack(alignment: .top, spacing: 8) {
                            if narrativeLoading { ProgressView().scaleEffect(0.7) }
                            Text(narrativeAttributed(kitRead))
                                .font(.appBody)
                                .foregroundStyle(.primary.opacity(0.7))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(narrativeParagraphs(proseText).enumerated()), id: \.offset) { _, para in
                                Text(narrativeAttributed(para))
                                    .font(.appBody)
                                    .foregroundStyle(.primary.opacity(0.85))
                                    .lineSpacing(6)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    // ── Sources ──────────────────────────────────────
                    if !displaySources.isEmpty {
                        SourcesDisclosure(
                            sources: displaySources,
                            subject: place.name,
                            accent: place.kind.pinColor
                        )
                    }

                    // ── On public lists ──────────────────────────────
                    VenueOnListsSection(venueId: "place:\(place.id)")

                    // ── Action strip: SAVE / WANT / SHARE ────────────
                    DossierActionStrip(
                        lore: storedLore,
                        kind: .place,
                        accent: place.kind.pinColor,
                        sourceURL: primarySourceURL,
                        shareSubtitle: place.kind.label,
                        shareImageURL: heroURL
                    )
                    .padding(.top, 4)

                    Spacer(minLength: 32)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .task(id: place.id) {
            narrativeLoading = true
            if let slug = place.wikipedia, !slug.isEmpty {
                heroURL = await BuildingImageProvider.placeHeroImageURL(wikipediaTitle: slug)
            }
            if case .narrative(let s) = await PlaceNarrativeService.fetchOutcome(for: place) {
                rawNarrative = s
            }
            narrativeLoading = false
        }
    }
}

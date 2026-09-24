import SwiftUI

// Shared "dossier" UI vocabulary used by the building detail views. These were
// originally defined inside BuildingDetailSheet (the map popup); when the map
// flow moved onto BuildingInfoView and BuildingDetailSheet was retired, the
// pieces both views rely on were lifted here so the one remaining detail view
// (BuildingInfoView) keeps its register intact.

// MARK: - Ledger Row (monospaced dotted-leader key/value)

struct LedgerRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(label)
                .font(.appMonospacedCaption(size: 11, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)

            // Dotted leader fills the gap to the value. Drawn, not typed: a
            // literal run of "·" characters is one unbreakable word whose
            // intrinsic width (80 glyphs) can push the row — and with it the
            // whole scroll view — wider than the viewport. A stroked dashed
            // line has no intrinsic width and simply takes what is left over.
            LeaderLine()
                .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [1, 4]))
                .foregroundStyle(.secondary.opacity(0.45))
                .frame(height: 2)
                .frame(minWidth: 12, maxWidth: .infinity)
                .padding(.horizontal, 6)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] }

            Text(value)
                .font(.appMonospacedCaption(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                // Long values (a two-firm architect credit) WRAP onto further
                // lines instead of being squeezed into one clipped line.
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Horizontal rule used as the ledger's dotted leader. Zero intrinsic width —
/// it only ever occupies the slack between label and value.
private struct LeaderLine: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.midY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        return p
    }
}

// MARK: - Bespoke Dossier Glyphs

// Replacements for SF Symbols. Monoline shapes drawn in the path; "active"
// states fill instead of stroke. Kept deliberately simple and geometric to
// match the dossier/terminal register.

enum DossierGlyphs {
    /// "Want to see" mark — a lozenge. Outlined → filled when wishlisted.
    struct Diamond: View {
        let filled: Bool
        var body: some View {
            ZStack {
                if filled {
                    DiamondShape().fill()
                } else {
                    DiamondShape().stroke(style: StrokeStyle(lineWidth: 1.6, lineJoin: .miter))
                }
            }
        }
    }

    struct DiamondShape: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.midY))
            p.closeSubpath()
            return p
        }
    }

    /// "Save to list" mark — a postmark: framed square with a cancellation
    /// tick when stamped. Echoes VintageStampCard's claim motif, simplified.
    struct Postmark: View {
        let stamped: Bool
        var body: some View {
            GeometryReader { geo in
                let r = CGRect(origin: .zero, size: geo.size).insetBy(dx: 1, dy: 1)
                Path { p in
                    p.addRect(r)
                    if stamped {
                        // cancellation bars
                        p.move(to: CGPoint(x: r.minX, y: r.midY - 2))
                        p.addLine(to: CGPoint(x: r.maxX, y: r.midY - 2))
                        p.move(to: CGPoint(x: r.minX, y: r.midY + 2))
                        p.addLine(to: CGPoint(x: r.maxX, y: r.midY + 2))
                    }
                }
                .stroke(style: StrokeStyle(lineWidth: 1.4, lineJoin: .miter))
            }
        }
    }

    /// "Route" / directions — a turn arrow.
    struct Route: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.midY))
            p.addLine(to: CGPoint(x: r.maxX - r.width * 0.18, y: r.midY))
            // arrowhead
            p.move(to: CGPoint(x: r.maxX - r.width * 0.42, y: r.midY - r.height * 0.22))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.maxX - r.width * 0.42, y: r.midY + r.height * 0.22))
            return p
        }
    }

    /// "Verify" — a crosshair, echoing the AR scan reticle.
    struct Crosshair: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            let cx = r.midX, cy = r.midY
            let radius = min(r.width, r.height) / 2
            p.addEllipse(in: CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2))
            let tick = radius * 0.45
            p.move(to: CGPoint(x: cx, y: r.minY))
            p.addLine(to: CGPoint(x: cx, y: r.minY + tick))
            p.move(to: CGPoint(x: cx, y: r.maxY - tick))
            p.addLine(to: CGPoint(x: cx, y: r.maxY))
            p.move(to: CGPoint(x: r.minX, y: cy))
            p.addLine(to: CGPoint(x: r.minX + tick, y: cy))
            p.move(to: CGPoint(x: r.maxX - tick, y: cy))
            p.addLine(to: CGPoint(x: r.maxX, y: cy))
            return p
        }
    }

    /// Ask Kit spark — a four-point star, filled.
    struct Spark: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            let cx = r.midX, cy = r.midY
            let o = min(r.width, r.height) / 2      // outer
            let i = o * 0.28                         // inner
            for k in 0..<8 {
                let ang = (Double(k) * .pi / 4) - .pi / 2
                let rad = (k % 2 == 0) ? o : i
                let pt = CGPoint(x: cx + CGFloat(cos(ang)) * rad, y: cy + CGFloat(sin(ang)) * rad)
                if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            p.closeSubpath()
            return p
        }
    }

    /// Small upvote caret for the Reddit rows.
    struct Caret: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            return p
        }
    }
}

// MARK: - Title casing for structured fields

extension String {
    private static let boroughCodeMap: [String: String] = [
        "MN": "Manhattan",
        "BK": "Brooklyn",
        "BX": "Bronx",
        "QN": "Queens",
        "SI": "Staten Island"
    ]
    private static let titleCaseExceptions: Set<String> = [
        "NYC", "USA", "NRHP", "LPC_LANDMARK", "NYC_LPC"
    ]

    func titleCasedFact() -> String {
        let trimmed = self.trimmingCharacters(in: .whitespaces)
        let upper = trimmed.uppercased()

        if let expanded = Self.boroughCodeMap[upper] { return expanded }
        if Self.titleCaseExceptions.contains(upper) { return trimmed }
        if trimmed.contains("_") && trimmed == upper { return trimmed }

        return trimmed
            .split(whereSeparator: { $0.isWhitespace })
            .map { word -> String in
                word.split(separator: "-", omittingEmptySubsequences: false)
                    .map { seg -> String in
                        let lower = seg.lowercased()
                        guard let f = lower.first else { return String(lower) }
                        return String(f).uppercased() + lower.dropFirst()
                    }
                    .joined(separator: "-")
            }
            .joined(separator: " ")
    }

    /// Human-readable label for a style/archetype code. Unlike `titleCasedFact`,
    /// this deliberately *breaks* underscore codes apart — `DECO_MODERN` arrives
    /// from the buildings DB as an all-caps token and must read "Deco Modern" in
    /// the badge and ledger, not pass through as a machine code.
    func styleDisplayLabel() -> String {
        let trimmed = self.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return trimmed }
        // Keep known acronyms intact.
        if Self.titleCaseExceptions.contains(trimmed.uppercased()) { return trimmed }
        return trimmed
            .replacingOccurrences(of: "_", with: " ")
            .titleCasedFact()
    }

    /// Human label for the buildings-DB `landmark` value. The column is a mix
    /// (verified against the real data): the bulk is the flag `LPC_LANDMARK`,
    /// plus NYC LPC designation codes (I, II, IS, S, P) and some already
    /// spelled-out values ("INDIVIDUAL LANDMARK" etc.). Returns "" for values we
    /// can't confidently interpret (a few dirty rows like "f"/"t") so the
    /// caller's empty-string guard hides the row rather than showing a guess.
    func landmarkStatusLabel() -> String {
        let trimmed = self.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "" }
        let key = trimmed.uppercased()
        let map: [String: String] = [
            "LPC_LANDMARK":                      "NYC Landmark",
            "I":                                 "Individual Landmark",
            "INDIVIDUAL LANDMARK":               "Individual Landmark",
            "II":                                "Interior Landmark",
            "INTERIOR LANDMARK":                 "Interior Landmark",
            "IS":                                "Individual & Interior Landmark",
            "INDIVIDUAL AND INTERIOR LANDMARK":  "Individual & Interior Landmark",
            "S":                                 "Scenic Landmark",
            "P":                                 "Designation Pending",
            "NHL":                               "National Historic Landmark"
        ]
        if let label = map[key] { return label }
        // Multi-word values without an exact mapping are already human-readable
        // → title-case them. Short junk codes ("f", "t", "nd"…) we can't trust
        // → return "" so the row is hidden.
        if trimmed.contains(" ") { return trimmed.titleCasedFact() }
        return ""
    }
}

// MARK: - Prior Fragment Card (squared archival annotation)

/// Shared "YOUR PASSAGE" memory card — the distinct, additive layer that lets
/// Kit reference a prior saved conversation about a building WITHOUT baking that
/// memory into the stable, cached lore prose. Used by the building detail view
/// (`BuildingInfoView`).
struct PriorFragmentCard: View {
    let conversation: SavedConversation
    let accent: Color
    let onTap: () -> Void

    private var quote: String {
        if let q = conversation.pullQuote,
           !q.trimmingCharacters(in: .whitespaces).isEmpty {
            return q
        }
        let lastAssistant = conversation.messages
            .reversed()
            .first(where: { $0["role"] == "assistant" })?["content"] ?? ""
        return PullQuoteService.heuristic(from: lastAssistant) ?? "—"
    }

    private var dateLine: String {
        conversation.createdAt.formatted(.dateTime.month(.abbreviated).day().year())
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Rectangle().fill(accent).frame(width: 6, height: 6)
                    Text("YOUR PASSAGE")
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .tracking(2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(dateLine.uppercased())
                        .font(.appMonospacedCaption(size: 10))
                        .foregroundStyle(.tertiary)
                }

                Text("\u{275D}\(quote)\u{275E}")
                    .font(.appBody.italic())
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Shared dossier row

/// Building row in the dossier register: façade thumb, name, address call-sign,
/// archetype dot + mono metadata, and an optional grounded "why" line. Shared
/// by SimilarBuildingsView, FilteredBuildingsView, and unified search results.
struct DossierBuildingRow: View {
    let building: Building
    var whyLine: String? = nil
    /// Straight-line metres from the user; rendered on the metadata line.
    var distanceM: Double? = nil
    /// Right-aligned mono badge: the score that put this row on the list —
    /// kinship % on the similar sheet, archetype-fit % on archetype lists,
    /// match % on search results.
    var badgePct: Int? = nil
    var badgeLabel: String = "KIN"
    /// The user's own scanned/saved photo for this BIN, when one exists —
    /// takes priority over the Look Around fallback thumb.
    var userPhotoUrl: String? = nil
    /// Search results use larger type than the dossier lists.
    var prominent: Bool = false
    /// Shows a directions button beside the title when set.
    var onDirections: (() -> Void)? = nil

    private var thumbSize: CGFloat { prominent ? 72 : 64 }
    private var metaSize: CGFloat { prominent ? 10 : 9 }

    private var metaLine: String? {
        var parts: [String] = []
        if let year = building.yearBuilt, !year.isEmpty, year != "0" {
            parts.append(year)
        }
        if let style = building.style, !style.isEmpty, style != "0" {
            parts.append(style.uppercased())
        } else if let archetype = building.primaryAesthetic, !archetype.isEmpty {
            parts.append(archetype.styleDisplayLabel().uppercased())
        }
        if let d = distanceM {
            parts.append(d < 1000 ? String(format: "%.0fM AWAY", d)
                                  : String(format: "%.1fKM AWAY", d / 1000))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            let userUrl = userPhotoUrl.flatMap { URL(string: $0) }
            Group {
                if let userUrl {
                    CachedFirstAvailableImage(urls: [userUrl], contentMode: .fill) {
                        LookAroundThumb(
                            bin: building.bin, name: building.name, address: building.address,
                            borough: building.borough, lat: building.latitude, lng: building.longitude,
                            architect: building.architect
                        )
                    }
                } else {
                    LookAroundThumb(
                        bin: building.bin, name: building.name, address: building.address,
                        borough: building.borough, lat: building.latitude, lng: building.longitude,
                        architect: building.architect
                    )
                }
            }
            .frame(width: thumbSize, height: thumbSize)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: prominent ? 5 : 4) {
                HStack(alignment: .top, spacing: 8) {
                    Text(building.displayName)
                        .font(prominent ? .appBodyBold : .appFootnoteBold)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let onDirections {
                        Spacer(minLength: 0)
                        RowDirectionsButton(action: onDirections)
                    }
                }
                if let addr = building.address, !addr.isEmpty, addr != building.displayName {
                    Text(addr.uppercased())
                        .font(.appMonospacedCaption(size: metaSize, weight: .regular))
                        .tracking(0.5)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 5) {
                    Circle()
                        .fill(AppColors.archetypeColor(for: building.primaryAesthetic ?? building.style ?? ""))
                        .frame(width: 6, height: 6)
                    if let metaLine {
                        Text(metaLine)
                            .font(.appMonospacedCaption(size: metaSize, weight: .bold))
                            .tracking(0.5)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let whyLine, !whyLine.isEmpty {
                    Text(whyLine)
                        .font(prominent ? .appFootnote : .appCaption2)
                        .foregroundStyle(.primary.opacity(0.72))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)

            // With a directions button the badge would crowd the title, so
            // the match % moves out and the button stands alone.
            if onDirections == nil {
            VStack(alignment: .trailing, spacing: 6) {
                if let pct = badgePct {
                    Text("\(pct)%")
                        .font(.appMonospacedCaption(size: 12, weight: .bold))
                        .foregroundStyle(AppColors.accent)
                    Text(badgeLabel)
                        .font(.appMonospacedCaption(size: 7, weight: .bold))
                        .tracking(1.5)
                        .foregroundStyle(.tertiary)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.top, badgePct == nil ? 24 : 14)
            }
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onAppear {
            if let lat = building.latitude, let lng = building.longitude {
                BuildingImageProvider.shared.prime(
                    bin: building.bin, name: building.name, address: building.address,
                    borough: building.borough, lat: lat, lng: lng, architect: building.architect
                )
            }
        }
    }
}

/// Skeleton stand-in for a DossierBuildingRow while the record is being read.
struct DossierSkeletonRow: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.systemGray5))
                .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 7) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(.systemGray5))
                    .frame(width: 150, height: 11)
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(.systemGray6))
                    .frame(width: 90, height: 8)
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(.systemGray6))
                    .frame(width: 180, height: 8)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
    }
}

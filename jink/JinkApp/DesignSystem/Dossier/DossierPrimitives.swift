import SwiftUI

// MARK: - Dossier Primitives
//
// Shared building-dossier primitives, extracted verbatim from
// BuildingDetailSheet.swift (Phase B3.0) so all three building surfaces —
// the map sheet, the scan page, and the daily featured landmark — draw from
// one place instead of forking. No behaviour change in this extraction.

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
                .layoutPriority(1)
            // Dotted leader fills the gap to the value.
            Text(String(repeating: "·", count: 80))
                .font(.appMonospacedCaption(size: 11, weight: .regular))
                .foregroundStyle(.secondary.opacity(0.4))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
            Text(value)
                .font(.appMonospacedCaption(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .layoutPriority(1)
        }
    }
}

// MARK: - Bespoke Dossier Glyphs (scoped to this sheet)
//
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

// MARK: - Kit Loading View (blinking terminal cursor)

struct KitLoadingView: View {
    let accentColor: Color
    @State private var on = true

    var body: some View {
        HStack(spacing: 1) {
            Text("Kit is reading")
                .font(.appMonospacedCaption(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("\u{2588}")
                .font(.appMonospacedCaption(size: 12, weight: .semibold))
                .foregroundStyle(accentColor)
                .opacity(on ? 1 : 0)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                on = false
            }
        }
    }
}

// MARK: - Meta Row (kept for potential future use)

struct MetaRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label).font(.appMonospacedCaption(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
            Text(value.titleCasedFact()).font(.appFootnoteMedium).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(.horizontal, 14).padding(.vertical, 10)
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
            "P":                                 "Designation Pending"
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
/// memory into the stable, cached lore prose. Used by both the map popup
/// (`BuildingDetailSheet`) and the post-scan view (`BuildingInfoView`).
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

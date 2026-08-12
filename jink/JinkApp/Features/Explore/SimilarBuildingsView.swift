import SwiftUI
import Supabase

// MARK: - Similar entry (building + provable "why")

/// One similar-structure hit: the building plus the deterministic boost flags
/// the `similar_buildings_v2` RPC matched on. The "why" line is composed from
/// these flags — no LLM, provable from data the user can see on the card.
struct SimilarEntry: Identifiable {
    let building: Building
    /// Coarse band, not the raw cosine. The RPC used to hand back its own
    /// continuous ranking components (`aesthetic_sim`, `scale_sim`) next to the
    /// score they produce, which is enough to solve the weighting out. The card
    /// only ever threshold-tested them, so bands cost nothing here.
    enum Band: String, Equatable {
        case low, mid, high
        init(_ raw: String?) {
            switch raw?.lowercased() {
            case "high": self = .high
            case "low":  self = .low
            default:     self = .mid
            }
        }
    }
    let aestheticBand: Band?
    /// Combined RPC score — a 100-point component budget: scale (log-height)
    /// ×0.22 + same style 0.20 + same hand 0.15 + same type 0.15 + era ×0.09 +
    /// profile alignment ×0.07 + same material 0.06 + merit ×0.06. Max 1.0.
    ///
    /// Profile alignment used to own 0.52 of that budget, which read as
    /// rigorous and behaved as noise: `aesthetic_vector` is derived from
    /// `style`, so 35k buildings share ~3.2k distinct vectors and the term sat
    /// near-constant. Scale and program carry the ranking now.
    let combined: Double?
    /// `.high` = near-identical height, `.mid` = comparable, `.low` = not.
    let scaleBand: Band?
    /// The single term that contributed most to this row's score, named by the
    /// server. Replaces the four `same_*` booleans plus height and year gap,
    /// which together handed a caller 6 of the 8 regressors and made the
    /// weight vector solvable by least squares.
    let kinshipReason: String?

    var id: String { building.bin }

    /// Kinship percentage straight off the component budget — 100% would
    /// require identical height AND same style AND same hand AND same program
    /// AND same material AND same year, so the scale stays honest and the
    /// numbers spread.
    var kinshipPct: Int? {
        guard let combined else { return nil }
        return min(99, max(0, Int((combined * 100).rounded())))
    }

    /// Short, grounded reason this building was picked as kin of `source`.
    /// Composed from up to two facts the card does NOT already show (style and
    /// year sit on the metadata line), ordered by specificity — so lines vary
    /// row to row instead of restating the shared style ten times.
    func whyLine(source: Building) -> String? {
        var clauses: [String] = []

        // These comparisons are recomputed here rather than read off the RPC.
        // Style, architect, use, materials and year are already on the card as
        // visible facts, so comparing them client-side discloses nothing the
        // user is not looking at — while the RPC returning them as booleans
        // handed over exact ranking regressors. Height is the one term that was
        // never displayed, and it is now gone entirely; scale survives as a band.
        let sameArchitect = Self.matches(building.architect, source.architect)
        let sameStyle     = Self.matches(building.style, source.style)
        let sameType      = Self.matches(building.use, source.use)
        let sameMaterial  = Self.matches(building.materials, source.materials)
        let yearGap: Int? = {
            guard let a = building.yearBuilt.flatMap({ Int($0.prefix(4)) }),
                  let b = source.yearBuilt.flatMap({ Int($0.prefix(4)) }) else { return nil }
            return abs(a - b)
        }()

        if sameArchitect, let hand = Self.cleanValue(building.architect) {
            clauses.append("same hand — \(Self.titleCased(hand))")
        }

        if clauses.count < 2, !sameStyle,
           Self.cleanValue(building.style) != nil, Self.cleanValue(source.style) != nil {
            clauses.append("different schooling, same instincts")
        }

        // Scale is the heaviest continuous term in the ranking, so it earns a
        // clause before the categorical ones. It can no longer name the height
        // in feet — that number was the last non-public regressor and its
        // removal is the point of this change.
        if clauses.count < 2, let scale = scaleBand, scale != .low {
            clauses.append(scale == .high ? "matched almost exactly in scale" : "much the same scale")
        }

        if clauses.count < 2, sameType, let use = Self.cleanValue(building.use) {
            let plural = use.lowercased().hasSuffix("s") ? use.lowercased() : use.lowercased() + "s"
            clauses.append("both built as \(plural)")
        }

        if clauses.count < 2, sameMaterial, let mat = Self.cleanValue(building.materials) {
            clauses.append("both cut in \(mat.lowercased())")
        }

        if clauses.count < 2, let gap = yearGap {
            if gap == 0 {
                clauses.append("raised the same year")
            } else if gap <= 8 {
                clauses.append("raised \(gap) years apart")
            } else if gap <= 30 {
                clauses.append("same generation")
            } else if gap >= 40,
                      let y = building.yearBuilt.flatMap({ Int($0.prefix(4)) }),
                      let sy = source.yearBuilt.flatMap({ Int($0.prefix(4)) }) {
                clauses.append(y < sy ? "its elder by \(gap) years" : "its junior by \(gap) years")
            }
        }

        if clauses.count < 2,
           let b = Self.boroughName(building.borough),
           let sb = Self.boroughName(source.borough),
           b != sb {
            clauses.append("its \(b) cousin")
        }

        // Last resort: the server's own verdict on why this row placed.
        if clauses.isEmpty, let reason = kinshipReason, reason != "kindred profile" {
            clauses.append(reason)
        }

        if clauses.isEmpty, let band = aestheticBand, band != .low {
            clauses.append(band == .high ? "profiles closely aligned" : "profiles broadly aligned")
        }

        guard !clauses.isEmpty else { return nil }
        let line = clauses.prefix(2).joined(separator: ", ")
        return line.prefix(1).uppercased() + line.dropFirst() + "."
    }

    /// True when both sides carry a real, equal value. Junk ("", "0",
    /// "unknown") never counts as a match.
    private static func matches(_ a: String?, _ b: String?) -> Bool {
        guard let x = cleanValue(a)?.lowercased(), let y = cleanValue(b)?.lowercased() else { return false }
        return x == y
    }

    /// Non-junk trimmed value, or nil.
    private static func cleanValue(_ raw: String?) -> String? {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        let lower = t.lowercased()
        if ["0", "unknown", "nd", "not determined", "n/a", "none"].contains(lower) { return nil }
        return t
    }

    private static func titleCased(_ s: String) -> String {
        s.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    private static func boroughName(_ raw: String?) -> String? {
        guard let b = cleanValue(raw)?.uppercased() else { return nil }
        switch b {
        case "MN", "MANHATTAN": return "Manhattan"
        case "BK", "BROOKLYN": return "Brooklyn"
        case "BX", "BRONX": return "Bronx"
        case "QN", "QUEENS": return "Queens"
        case "SI", "STATEN ISLAND": return "Staten Island"
        default: return raw
        }
    }
}

// MARK: - ViewModel

@Observable
final class SimilarBuildingsViewModel {
    var entries: [SimilarEntry] = []
    var isLoading = false

    /// Session cache — the ranking is deterministic per bin (DB changes are
    /// rare), so a reopened sheet renders instantly with zero network.
    @MainActor private static var cache: [String: [SimilarEntry]] = [:]

    /// Fire-and-forget prefetch, called when a dossier opens so the sheet has
    /// rows in hand before the user taps SIMILAR STRUCTURES.
    @MainActor
    static func prewarm(for building: Building) {
        guard cache[building.bin] == nil else { return }
        Task {
            let entries = await fetchEntries(for: building)
            if !entries.isEmpty { cache[building.bin] = entries }
        }
    }

    @MainActor
    func load(for building: Building) async {
        if let hit = Self.cache[building.bin] {
            entries = hit
            return
        }
        isLoading = true
        defer { isLoading = false }
        let result = await Self.fetchEntries(for: building)
        entries = result
        if !result.isEmpty { Self.cache[building.bin] = result }

        // Similar-buildings IS a ranked list, so which entry gets opened (and
        // which nine did not) is a direct label on the ranking that produced it.
        // Logged only on a real fetch — a cache hit is the same list re-shown,
        // not a new impression.
        //
        // Routed through ChoiceEventService so the PostHog event and the
        // Postgres row are written together — the same single dual-write path
        // the map and search surfaces use.
        if !result.isEmpty {
            ChoiceEventService.shared.recordImpression(
                surface: .similar,
                candidates: result.enumerated().map {
                    .init(id: $1.building.bin.replacingOccurrences(of: ".0", with: ""), rank: $0)
                },
                sourceId: building.bin.replacingOccurrences(of: ".0", with: "")
            )
        }
    }

    /// Metadata columns of `similar_buildings_v2` that ride alongside the
    /// Building fields in the same row.
    private struct MetaRow: Decodable {
        let similarity: Double?
        let aestheticBand: String?
        let scaleBand: String?
        let kinshipReason: String?
        enum CodingKeys: String, CodingKey {
            case similarity
            case aestheticBand = "aesthetic_band"
            case scaleBand = "scale_band"
            case kinshipReason = "kinship_reason"
        }
    }

    private static func fetchEntries(for building: Building) async -> [SimilarEntry] {
        // Primary: server-side ranking — log-height scale + style/architect/
        // type/material/era boosts. Scale and program do the separating; the
        // aesthetic-vector cosine is only a tiebreaker (it tracks `style` too
        // closely to rank on its own).
        do {
            let params: [String: AnyJSON] = [
                "source_bin": .string(building.bin),
                "match_count": .integer(10)
            ]
            let data = try await SupabaseService.shared.buildingsClient
                .rpc("similar_buildings_v2", params: params)
                .execute()
                .data
            let decoder = JSONDecoder()
            let buildings = try decoder.decode([Building].self, from: data)
            let metas = try decoder.decode([MetaRow].self, from: data)
            let joined = zip(buildings, metas).map { b, m in
                SimilarEntry(
                    building: b,
                    aestheticBand: .init(m.aestheticBand),
                    combined: m.similarity,
                    scaleBand: .init(m.scaleBand),
                    kinshipReason: m.kinshipReason
                )
            }
            if !joined.isEmpty { return joined }
        } catch {
            print("[SimilarBuildingsViewModel] v2 RPC failed: \(error)")
        }

        // No client-side fallback. It used to fire whenever the RPC returned
        // nothing, which was ~89% of buildings -- `similar_candidates` gated on
        // building_name and covered 3,913 of 35,382 rows, so the "fallback" was
        // in fact the primary ranking path, serving a 0.27-capped badge that
        // could only check the cosine and an archetype match.
        //
        // The matview now covers 35,219 of 35,382 (99.5%), verified by HTTP as
        // anon across 12 random real BINs: 10 rows each, ~0.25s. An empty
        // result is now a genuine absence, not missing coverage, and a second
        // ranker in the client is exactly what "ship rankings, not features"
        // exists to prevent.
        return []
    }

}

// MARK: - Loading register (skeleton rows, no spinner)
//
// DossierBuildingRow + DossierSkeletonRow moved to BuildingDossierShared.swift
// (3+ consumers now: SimilarBuildingsView, FilteredBuildingsView, search results).

/// Dossier-register loading state: pulsing mono status line over fading
/// skeleton rows — replaces the bare spinner.
struct DossierLoadingRegister: View {
    let caption: String
    @State private var pulse = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(caption)
                    .font(.appMonospacedCaption(size: 9, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 10)
                    .opacity(pulse ? 0.3 : 1)
                    .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
                ForEach(0..<6, id: \.self) { i in
                    DossierSkeletonRow()
                        .opacity(1.0 - Double(i) * 0.14)
                    Divider()
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollDisabled(true)
        .onAppear { pulse = true }
    }
}

/// Rows fade-and-rise in sequence when results land, so the list reads as
/// streaming in rather than snapping from spinner to wall-of-content.
struct StaggeredReveal: ViewModifier {
    let index: Int
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .onAppear {
                withAnimation(.easeOut(duration: 0.3).delay(Double(min(index, 8)) * 0.06)) {
                    shown = true
                }
            }
    }
}

extension View {
    func staggeredReveal(index: Int) -> some View {
        modifier(StaggeredReveal(index: index))
    }
}

// MARK: - View

struct SimilarBuildingsView: View {
    let building: Building
    @State private var vm = SimilarBuildingsViewModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TerminalHeader(
                    title: "SIMILAR STRUCTURES",
                    count: vm.entries.isEmpty ? nil : vm.entries.count,
                    backAction: { dismiss() },
                    context: .sheet
                )

                // Source call-sign — what everything below is kin of.
                HStack(spacing: 6) {
                    Text("KIN OF")
                        .font(.appMonospacedCaption(size: 9, weight: .bold))
                        .tracking(1.5)
                        .foregroundStyle(.tertiary)
                    Text(building.displayName.uppercased())
                        .font(.appMonospacedCaption(size: 9, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)

                content
            }
            .background(Color(.systemBackground))
            .toolbar(.hidden, for: .navigationBar)
        }
        .task { await vm.load(for: building) }
    }

    @ViewBuilder
    private var content: some View {
        if vm.isLoading {
            DossierLoadingRegister(caption: "READING THE RECORD — 35K STRUCTURES")
        } else if vm.entries.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(vm.entries.enumerated()), id: \.element.id) { index, entry in
                        Group {
                            NavigationLink {
                                BuildingInfoView(
                                    bin: entry.building.bin,
                                    name: entry.building.displayName,
                                    address: entry.building.address ?? "",
                                    latitude: entry.building.latitude,
                                    longitude: entry.building.longitude
                                )
                            } label: {
                                DossierBuildingRow(
                                    building: entry.building,
                                    whyLine: entry.whyLine(source: building),
                                    badgePct: entry.kinshipPct
                                )
                            }
                            .buttonStyle(.plain)
                            // The other half of the label. Closes the loop the
                            // impression opened: of the N kin we ranked, this is
                            // the one worth walking to — a direct correction
                            // signal on the similarity model.
                            .simultaneousGesture(TapGesture().onEnded {
                                ChoiceEventService.shared.recordChoice(
                                    surface: .similar,
                                    chosenId: entry.building.bin
                                        .replacingOccurrences(of: ".0", with: "")
                                )
                            })

                            Divider()
                        }
                        .staggeredReveal(index: index)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text("NO KIN ON FILE")
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(.secondary)
            Text("This one doesn't read close enough to anything in the record.")
                .font(.appCaption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

import SwiftUI
import Supabase

// MARK: - Similar entry (building + provable "why")

/// One similar-structure hit: the building plus the deterministic boost flags
/// the `similar_buildings_v2` RPC matched on. The "why" line is composed from
/// these flags — no LLM, provable from data the user can see on the card.
struct SimilarEntry: Identifiable {
    let building: Building
    let aestheticSim: Double?
    /// Combined RPC score — a 100-point component budget: profile alignment
    /// ×0.55 + same style 0.20 + same hand 0.15 + same era 0.10. Max 1.0.
    let combined: Double?
    let sameStyle: Bool
    let sameArchitect: Bool
    let yearGap: Int?

    var id: String { building.bin }

    /// Kinship percentage straight off the component budget — 100% would
    /// require an identical profile AND same style AND same hand AND same
    /// era, so the scale stays honest and the numbers spread.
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

        if sameArchitect, let hand = Self.cleanValue(building.architect) {
            clauses.append("same hand — \(Self.titleCased(hand))")
        }

        if clauses.count < 2, !sameStyle,
           Self.cleanValue(building.style) != nil, Self.cleanValue(source.style) != nil {
            clauses.append("different schooling, same instincts")
        }

        if clauses.count < 2,
           let mat = Self.cleanValue(building.materials),
           let srcMat = Self.cleanValue(source.materials),
           mat.caseInsensitiveCompare(srcMat) == .orderedSame {
            clauses.append("both cut in \(mat.lowercased())")
        }

        if clauses.count < 2,
           let use = Self.cleanValue(building.use),
           let srcUse = Self.cleanValue(source.use),
           use.caseInsensitiveCompare(srcUse) == .orderedSame {
            let plural = use.lowercased().hasSuffix("s") ? use.lowercased() : use.lowercased() + "s"
            clauses.append("both built as \(plural)")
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

        if clauses.isEmpty, let sim = aestheticSim {
            let pct = Int((min(max(sim, 0), 1)) * 100)
            clauses.append("profiles \(pct)% aligned")
        }

        guard !clauses.isEmpty else { return nil }
        let line = clauses.prefix(2).joined(separator: ", ")
        return line.prefix(1).uppercased() + line.dropFirst() + "."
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
    }

    /// Metadata columns of `similar_buildings_v2` that ride alongside the
    /// Building fields in the same row.
    private struct MetaRow: Decodable {
        let similarity: Double?
        let aestheticSim: Double?
        let sameStyle: Bool?
        let sameArchitect: Bool?
        let yearGap: Int?
        enum CodingKeys: String, CodingKey {
            case similarity
            case aestheticSim = "aesthetic_sim"
            case sameStyle = "same_style"
            case sameArchitect = "same_architect"
            case yearGap = "year_gap"
        }
    }

    private static func fetchEntries(for building: Building) async -> [SimilarEntry] {
        // Primary: server-side ranking — aesthetic-vector cosine + deterministic
        // style/architect/era boosts, so ties among sparse profiles break on
        // real shared traits.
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
                    aestheticSim: m.aestheticSim,
                    combined: m.similarity,
                    sameStyle: m.sameStyle ?? false,
                    sameArchitect: m.sameArchitect ?? false,
                    yearGap: m.yearGap
                )
            }
            if !joined.isEmpty { return joined }
        } catch {
            print("[SimilarBuildingsViewModel] v2 RPC failed, falling back: \(error)")
        }

        // Fallback: category match + client-side cosine sort (source row may
        // lack an aesthetic_vector, or the RPC may be unreachable).
        guard let aesthetic = building.primaryAesthetic else { return [] }
        do {
            let data = try await SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select("bin, building_name, address, architect, style, year_built, primary_aesthetic, borough, geocoded_lat, geocoded_lng, normalized_profile")
                .eq("primary_aesthetic", value: aesthetic)
                .neq("bin", value: building.bin)
                .limit(50)
                .execute()
            var candidates = try JSONDecoder().decode([Building].self, from: data.data)
                .filter { $0.hasRealName && $0.bin != building.bin }
            if let sourceVec = building.aestheticProfile?.all.map(\.score) {
                candidates.sort {
                    cosineSimilarity(sourceVec, $0.aestheticProfile?.all.map(\.score) ?? []) >
                    cosineSimilarity(sourceVec, $1.aestheticProfile?.all.map(\.score) ?? [])
                }
            }
            return candidates.prefix(10).map { b in
                let sim = building.aestheticProfile.map {
                    cosineSimilarity($0.all.map(\.score), b.aestheticProfile?.all.map(\.score) ?? [])
                }
                return SimilarEntry(building: b, aestheticSim: sim, combined: sim.map { $0 * 0.55 }, sameStyle: false, sameArchitect: false, yearGap: nil)
            }
        } catch {
            print("[SimilarBuildingsViewModel] Error: \(error)")
            return []
        }
    }

    private static func cosineSimilarity(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        let dot = zip(a, b).reduce(0.0) { $0 + $1.0 * $1.1 }
        let magA = sqrt(a.reduce(0.0) { $0 + $1 * $1 })
        let magB = sqrt(b.reduce(0.0) { $0 + $1 * $1 })
        guard magA > 0, magB > 0 else { return 0 }
        return dot / (magA * magB)
    }
}

// MARK: - Shared dossier row

/// Building row in the dossier register: façade thumb, name, address call-sign,
/// archetype dot + mono metadata, and an optional grounded "why" line.
/// Shared by SimilarBuildingsView and FilteredBuildingsView.
struct DossierBuildingRow: View {
    let building: Building
    var whyLine: String? = nil
    /// Straight-line metres from the user; rendered on the metadata line.
    var distanceM: Double? = nil
    /// Right-aligned mono badge: the score that put this row on the list —
    /// kinship % on the similar sheet, archetype-fit % on archetype lists.
    var badgePct: Int? = nil
    var badgeLabel: String = "KIN"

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
            LookAroundThumb(
                bin: building.bin,
                name: building.name,
                address: building.address,
                borough: building.borough,
                lat: building.latitude,
                lng: building.longitude,
                architect: building.architect
            )
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 4) {
                Text(building.displayName)
                    .font(.appFootnoteBold)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let addr = building.address, !addr.isEmpty, addr != building.displayName {
                    Text(addr.uppercased())
                        .font(.appMonospacedCaption(size: 9, weight: .regular))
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
                            .font(.appMonospacedCaption(size: 9, weight: .bold))
                            .tracking(0.5)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let whyLine, !whyLine.isEmpty {
                    Text(whyLine)
                        .font(.appCaption2)
                        .foregroundStyle(.primary.opacity(0.72))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)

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

// MARK: - Loading register (skeleton rows, no spinner)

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

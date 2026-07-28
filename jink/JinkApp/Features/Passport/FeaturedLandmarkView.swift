import SwiftUI
import MapKit
import Supabase

struct FeaturedLandmarkView: View {
    let building: Building
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @Environment(LocationService.self) private var locationService
    @State private var archivalImages: [ArchiveImage] = []
    @State private var loadingArchival = true
    @State private var showScanVerify = false
    @State private var verified = false
    @State private var grokNarrative: String? = nil
    @State private var loadingNarrative = false

    private var accentColor: Color {
        AppColors.archetypeColor(for: building.primaryAesthetic ?? building.style ?? "")
    }

    /// Disambiguated subject for /resolve-source: address + borough over the
    /// parcel-label displayName. See BuildingInfoView.repairSubject.
    static func repairSubject(for building: Building) -> String {
        let addr = (building.address ?? "").trimmingCharacters(in: .whitespaces)
        let boro = (building.borough ?? "").trimmingCharacters(in: .whitespaces)
        let composed = [addr, boro].filter { !$0.isEmpty }.joined(separator: " ")
        return composed.isEmpty ? building.displayName : composed
    }

    private func facadeHint(fallbackArchitect: String? = nil) -> (architect: String, subject: String)? {
        var architect = (building.architect ?? "").trimmingCharacters(in: .whitespaces)
        let lower = architect.lowercased()
        if architect.isEmpty || lower == "unknown" || architect == "0" {
            architect = (fallbackArchitect ?? "").trimmingCharacters(in: .whitespaces)
        }
        guard !architect.isEmpty, architect.lowercased() != "unknown", architect != "0" else { return nil }
        let subject = building.name.flatMap { n -> String? in
            let t = n.trimmingCharacters(in: .whitespaces)
            return (t.isEmpty || t == "0") ? nil : t
        } ?? building.address ?? ""
        guard !subject.isEmpty else { return nil }
        return (architect, subject)
    }

    private var badgeLabel: String {
        let label = (building.primaryAesthetic ?? building.style ?? "").styleDisplayLabel()
        return label.isEmpty ? "Building" : label
    }

    private var sectionRule: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.85))
            .frame(height: 1)
            .padding(.vertical, 2)
    }

    private func eyebrow(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.appMonospacedCaption(size: 10, weight: .bold))
            .tracking(2)
            .foregroundStyle(.secondary)
    }

    /// Specs as dossier ledger pairs (subsumes the old grey specs box).
    private var ledgerFacts: [(String, String)] {
        [
            ("STYLE", building.style),
            ("ARCHITECT", building.architect),
            ("BUILT", building.yearBuilt?.replacingOccurrences(of: ".0", with: "")),
            ("MATERIALS", building.materials),
            ("LANDMARK", building.landmark?.landmarkStatusLabel()),
        ].compactMap { label, val -> (String, String)? in
            guard let v = val else { return nil }
            let t = v.trimmingCharacters(in: .whitespaces)
            let l = t.lowercased()
            guard !t.isEmpty, l != "0", l != "unknown", l != "nd",
                  l != "not determined", l != "n/a", l != "none" else { return nil }
            return (label, t.titleCasedFact())
        }
    }

    /// Synthesises a readable architectural context paragraph from structured fields.
    private var architecturalContext: String {
        var parts: [String] = []

        let name = building.displayName
        let year = building.yearBuilt?.replacingOccurrences(of: ".0", with: "")
        let style = building.style
        let arch = building.architect
        let mat = building.materials.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }
        let borough = building.borough.flatMap { $0.isEmpty ? nil : $0 }
        let landmarkStatus = building.landmark.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }
        let district = building.historicDistrict.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }
        let bldgType = building.use.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }

        // Sentence 1: who built what, when, where
        var s1Parts: [String] = []
        if let a = arch, a != "0" { s1Parts.append("\(a.capitalized) designed") }
        else { s1Parts.append("Built") }
        if let y = year { s1Parts.append("in \(y)") }
        if let b = borough { s1Parts.append("in \(b.capitalized)") }
        if s1Parts.count > 1 { parts.append(s1Parts.joined(separator: " ") + ", \(name) stands as a landmark of \(style?.lowercased() ?? "period") architecture.") }

        // Sentence 2: material + typology
        if let m = mat, let t = bldgType {
            parts.append("The \(m.lowercased()) facade defines its character as a \(t.lowercased()).")
        } else if let m = mat {
            parts.append("Its \(m.lowercased()) construction reflects the material sensibilities of its era.")
        } else if let t = bldgType {
            parts.append("Originally constructed as a \(t.lowercased()), the building has anchored its block for over a century.")
        }

        // Sentence 3: landmark / historic district recognition
        if let l = landmarkStatus, let d = district {
            parts.append("Recognised as a \(l.replacingOccurrences(of: "_", with: " ").lowercased()) and part of the \(d) historic district, its preservation is assured.")
        } else if let l = landmarkStatus {
            parts.append("It holds \(l.replacingOccurrences(of: "_", with: " ").lowercased()) designation, protecting its architectural integrity.")
        } else if let d = district {
            parts.append("Its location within the \(d) historic district places it among the city's most protected architectural heritage.")
        }

        return parts.joined(separator: " ")
    }
    
    private let edgeSwipeBackThreshold: CGFloat = 60
    private let edgeSwipeBackZone: CGFloat = 32

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "Today",
                backAction: { dismiss() },
                context: .sheet
            )

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {

                    // Hero plate — the TerminalHeader already labels this "Today",
                    // so no redundant hero badge.
                    DefaultHero(building: building)
                        .frame(height: 220)
                        .clipped()
                    Rectangle().fill(Color.primary).frame(height: 2)  // hard plate rule

                    VStack(alignment: .leading, spacing: 14) {

                        // ── Archetype mark ───────────────────────────────
                        HStack(alignment: .center, spacing: 8) {
                            Rectangle()
                                .fill(accentColor)
                                .frame(width: 10, height: 10)
                            Text(badgeLabel.uppercased())
                                .font(.appMonospacedCaption(size: 11, weight: .bold))
                                .tracking(1.5)
                                .foregroundStyle(accentColor)
                            Spacer()
                        }
                        .padding(.top, 4)

                        // ── Title block ──────────────────────────────────
                        VStack(alignment: .leading, spacing: 3) {
                            Text(building.displayName)
                                .font(.appTitle2)
                                .tracking(-0.5)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let addr = building.address, addr != building.displayName {
                                Text(addr.uppercased())
                                    .font(.appMonospacedCaption(size: 11, weight: .regular))
                                    .tracking(0.5)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // ── Metadata ledger ──────────────────────────────
                        let facts = ledgerFacts
                        if !facts.isEmpty {
                            sectionRule
                            VStack(alignment: .leading, spacing: 7) {
                                ForEach(facts, id: \.0) { label, value in
                                    LedgerRow(label: label, value: value)
                                }
                            }
                        }

                        // ── Synthesised context ──────────────────────────
                        let context = architecturalContext
                        if !context.isEmpty {
                            sectionRule
                            VStack(alignment: .leading, spacing: 10) {
                                eyebrow("Context")
                                Text(context)
                                    .font(.appBody)
                                    .lineSpacing(4)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        // ── Lore ─────────────────────────────────────────
                        sectionRule
                        VStack(alignment: .leading, spacing: 10) {
                            eyebrow("Lore")
                            if loadingNarrative {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(0..<3, id: \.self) { _ in
                                        RoundedRectangle(cornerRadius: 3)
                                            .fill(Color.primary.opacity(0.1))
                                            .frame(height: 14)
                                            .frame(maxWidth: .infinity)
                                    }
                                }
                                .redacted(reason: .placeholder)
                            } else if let narrative = grokNarrative {
                                let parts = NarrativeParser.split(narrative)
                                VStack(alignment: .leading, spacing: 14) {
                                    ForEach(Array(narrativeParagraphs(parts.prose).enumerated()), id: \.offset) { _, para in
                                        Text(narrativeAttributed(para))
                                            .font(.appBody)
                                            .lineSpacing(4)
                                            .foregroundStyle(.primary.opacity(0.88))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                SourcesDisclosure(
                                    sources: parts.sources,
                                    // DB architect only (never hallucinated Grok FACTS).
                                    facadeHint: facadeHint(),
                                    // Repair against address+borough, not parcel-label name.
                                    subject: Self.repairSubject(for: building),
                                    accent: accentColor
                                )
                            }
                        }

                        // ── Actions ──────────────────────────────────────
                        sectionRule
                        VStack(spacing: 14) {
                            if let lat = building.latitude, let lng = building.longitude {
                                // ROUTE — utility strip cell
                                Button {
                                    let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                                    let placemark = MKPlacemark(coordinate: coordinate)
                                    let mapItem = MKMapItem(placemark: placemark)
                                    mapItem.name = building.displayName
                                    mapItem.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
                                } label: {
                                    HStack(spacing: 8) {
                                        DossierGlyphs.Route()
                                            .stroke(Color.primary, lineWidth: 1.6)
                                            .frame(width: 16, height: 16)
                                        Text("ROUTE")
                                            .font(.appMonospacedCaption(size: 13, weight: .semibold))
                                            .tracking(1.5)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .foregroundStyle(.primary)
                                }
                                .buttonStyle(.plain)
                                .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
                            }

                            // VERIFY — inked block
                            Button {
                                showScanVerify = true
                            } label: {
                                HStack(spacing: 8) {
                                    DossierGlyphs.Spark()
                                        .fill(verified ? AppColors.accent : Color.white)
                                        .frame(width: 15, height: 15)
                                    Text(verified ? "VERIFIED" : "VERIFY")
                                        .font(.appMonospacedCaption(size: 15, weight: .bold))
                                        .tracking(2)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                                .foregroundStyle(verified ? AppColors.accent : .white)
                                .background(verified ? Color.clear : AppColors.accent)
                                .overlay(
                                    verified
                                        ? Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1)
                                        : nil
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(verified)
                        }

                        Spacer(minLength: 40)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 16)
                }
            }
            .terminalHeaderScreenChrome()
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    guard value.startLocation.x <= edgeSwipeBackZone,
                          value.translation.width >= edgeSwipeBackThreshold,
                          abs(value.translation.height) < value.translation.width else { return }
                    dismiss()
                }
        )
        .task {
            await loadArchivalData()
        }
        .task(id: building.bin) {
            loadingNarrative = true
            grokNarrative = await BuildingNarrativeService.fetch(
                for: building,
                aesthetic: appState.aestheticProfile
            )
            loadingNarrative = false
        }
        .sheet(isPresented: $showScanVerify) {
            ARScanOverlayView(showDismissButton: true, allowContribute: false)
                .environment(appState)
                .environment(locationService)
                .onDisappear {
                    // Check if the featured building was scanned today
                    Task {
                        guard let userId = appState.currentUser?.id.uuidString else { return }
                        let today = ISO8601DateFormatter().string(from: Calendar.current.startOfDay(for: Date()))
                        let check: [AnyJSON]? = try? await SupabaseService.shared.buildingsClient
                            .from("scans")
                            .select("id")
                            .eq("user_id", value: userId)
                            .eq("confirmed_bin", value: building.bin)
                            .gte("created_at", value: today)
                            .execute()
                            .value
                        if check?.isEmpty == false {
                            verified = true
                        }
                    }
                }
        }
    }
    
    /// Short-timeout session so a dead proxy fails in ~8s instead of hanging 60s.
    private static let archivalSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest  = 8
        cfg.timeoutIntervalForResource = 10
        return URLSession(configuration: cfg)
    }()

    private func loadArchivalData() async {
        guard let bbl = building.bbl?.replacingOccurrences(of: ".0", with: ""),
              bbl.count >= 10 else { loadingArchival = false; return }

        let proxy    = "https://nyc-archive-proxy.archivalimages.workers.dev"
        let lim      = 16
        let strictUrl = URL(string: "\(proxy)/list?bbl=\(bbl)&extent=lot&strict=1&limit=\(lim)")
        let wideUrl   = URL(string: "\(proxy)/list?bbl=\(bbl)&extent=lot&limit=\(lim)")
        guard let strictUrl, let wideUrl else { loadingArchival = false; return }

        // Try strict query first; fall back to wide — both with 8s timeout
        do {
            let (data0, resp0) = try await Self.archivalSession.data(from: strictUrl)
            if let http0 = resp0 as? HTTPURLResponse, http0.statusCode == 200,
               let parsed = try? JSONDecoder().decode(ArchiveListResponse.self, from: data0),
               let imgs = parsed.images, !imgs.isEmpty {
                archivalImages = Self.mapArchiveItems(imgs)
                loadingArchival = false
                return
            }
            // Fall back
            let (data1, resp1) = try await Self.archivalSession.data(from: wideUrl)
            if let http1 = resp1 as? HTTPURLResponse, http1.statusCode == 200,
               let parsed = try? JSONDecoder().decode(ArchiveListResponse.self, from: data1),
               let imgs = parsed.images, !imgs.isEmpty {
                archivalImages = Self.mapArchiveItems(imgs)
            }
        } catch {
            // Proxy timeout or unreachable — archival section stays hidden, not an error
            #if DEBUG
            print("[FeaturedLandmark] Archival fetch skipped: \(error.localizedDescription)")
            #endif
        }
        loadingArchival = false
    }

    private static func mapArchiveItems(_ items: [ArchiveListResponse.Item]) -> [ArchiveImage] {
        items.compactMap { item -> ArchiveImage? in
            guard let url = URL(string: item.url) else { return nil }
            return ArchiveImage(id: item.io_id, url: url)
        }
    }
}

private struct DefaultHero: View {
    let building: Building
    var body: some View {
        GyroParallaxHeroView(building: building)
            .clipped()
    }
}

// Duplicate models needed for the internal task logic
private struct ArchiveImage: Identifiable {
    let id: String
    let url: URL
}
private struct ArchiveListResponse: Decodable {
    struct Item: Decodable {
        let io_id: String
        let url: String
    }
    let images: [Item]?
    let extent: String?
}

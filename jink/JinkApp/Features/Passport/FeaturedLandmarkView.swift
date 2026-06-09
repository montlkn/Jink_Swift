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
    @State private var xpAwarded = false
    @State private var grokNarrative: String? = nil
    @State private var loadingNarrative = false
    
    private var accentColor: Color {
        AppColors.archetypeColor(for: building.primaryAesthetic ?? building.style ?? "")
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
    
    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "Today",
                backAction: { dismiss() },
                context: .sheet
            )

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {

                    // Hero image
                    ZStack(alignment: .bottomLeading) {
                        DefaultHero(building: building)
                            .frame(height: 240)
                            .clipped()
                            .overlay(
                                LinearGradient(
                                    stops: [
                                        .init(color: .clear, location: 0.3),
                                        .init(color: Color(uiColor: .systemBackground).opacity(0.6), location: 0.75),
                                        .init(color: Color(uiColor: .systemBackground), location: 1.0)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                        HStack(spacing: 8) {
                            Image(systemName: "star.fill")
                                .font(.appCaption2)
                                .foregroundStyle(AppColors.accent)
                            Text("TODAY")
                                .font(.appMonospacedCaption(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(20)
                    }

                    VStack(alignment: .leading, spacing: 20) {
                        // Building name
                        Text(building.displayName)
                            .font(.appTitle)
                            .foregroundStyle(.primary)

                        // Address + BIN
                        HStack(spacing: 12) {
                            if let addr = building.address {
                                Label(addr, systemImage: "mappin")
                                    .font(.appSubheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // Category chips
                        let chips: [String] = [
                            building.style,
                            building.primaryAesthetic,
                            building.use
                        ].compactMap { $0?.isEmpty == false ? $0 : nil }
                        if !chips.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(chips, id: \.self) { chip in
                                        let color = AppColors.archetypeColor(for: chip)
                                        Text(chip.uppercased())
                                            .font(.appMicroBold)
                                            .foregroundStyle(color)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(color.opacity(0.1), in: Capsule())
                                    }
                                }
                            }
                        }

                        // CTA row: Navigate + Verify
                        HStack(spacing: 10) {
                            if let lat = building.latitude, let lng = building.longitude {
                                Button {
                                    let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                                    let placemark = MKPlacemark(coordinate: coordinate)
                                    let mapItem = MKMapItem(placemark: placemark)
                                    mapItem.name = building.displayName
                                    mapItem.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "arrow.triangle.turn.up.right.circle.fill")
                                            .font(.appTitle3)
                                        Text("Navigate")
                                            .font(.appCalloutBold)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(AppColors.accent, in: RoundedRectangle(cornerRadius: 12))
                                    .foregroundStyle(.white)
                                }
                            }

                            Button {
                                showScanVerify = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: xpAwarded ? "checkmark.circle.fill" : "bolt.fill")
                                        .font(.appCalloutBold)
                                    Text(xpAwarded ? "Verified" : "Verify +75 XP")
                                        .font(.appCalloutBold)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(
                                    xpAwarded
                                        ? Color(.systemGray5)
                                        : AppColors.accent.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 12)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(xpAwarded ? Color.clear : AppColors.accent.opacity(0.4), lineWidth: 1)
                                )
                                .foregroundStyle(xpAwarded ? .secondary : AppColors.accent)
                            }
                            .disabled(xpAwarded)
                        }

                        // Lore (Grok narrative — single source of truth)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("LORE")
                                .font(.appMonospacedCaption(size: 11, weight: .bold))
                                .foregroundStyle(AppColors.accent)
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
                                            .font(.appCallout)
                                            .lineSpacing(6)
                                            .foregroundStyle(.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                if !parts.sources.isEmpty {
                                    SourcesDisclosure(sources: parts.sources)
                                }
                            }
                        }

                        // Synthesised context
                        let context = architecturalContext
                        if !context.isEmpty {
                            Text(context)
                                .font(.appSubheadline)
                                .lineSpacing(4)
                                .foregroundStyle(.secondary)
                        }

                        // Specs
                        VStack(spacing: 0) {
                            FeaturedDetailRow(label: "Style", value: building.style ?? "N/A")
                            Divider()
                            FeaturedDetailRow(label: "Architect", value: building.architect ?? "N/A")
                            Divider()
                            FeaturedDetailRow(label: "Year Built", value: building.yearBuilt?.replacingOccurrences(of: ".0", with: "") ?? "N/A")

                            if let landmark = building.landmark, !landmark.isEmpty, landmark != "0" {
                                Divider()
                                FeaturedDetailRow(label: "Landmark", value: landmark)
                            }

                            if let mats = building.materials, !mats.isEmpty, mats != "0" {
                                Divider()
                                FeaturedDetailRow(label: "Materials", value: mats)
                            }
                        }
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))

                        Spacer(minLength: 40)
                    }
                    .padding(.horizontal, 20)
                }
            }
            .terminalHeaderScreenChrome()
        }
        .task {
            await loadArchivalData()
        }
        .task(id: building.bin) {
            loadingNarrative = true
            grokNarrative = await BuildingNarrativeService.fetch(
                for: building,
                userId: appState.currentUser?.id.uuidString
            )
            loadingNarrative = false
        }
        .sheet(isPresented: $showScanVerify) {
            ScanView(showDismissButton: true)
                .environment(appState)
                .environment(locationService)
                .onDisappear {
                    // Check if the featured building was scanned and bonus awarded today
                    Task {
                        guard let userId = appState.currentUser?.id.uuidString else { return }
                        let today = ISO8601DateFormatter().string(from: Calendar.current.startOfDay(for: Date()))
                        let check: [AnyJSON]? = try? await SupabaseService.shared.client
                            .from("xp_transactions")
                            .select("id")
                            .eq("user_id", value: userId)
                            .eq("reason", value: "daily_featured_bonus")
                            .gte("created_at", value: today)
                            .execute()
                            .value
                        if check?.isEmpty == false {
                            xpAwarded = true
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

private struct FeaturedDetailRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label.uppercased())
                .font(.appMicroBold)
                .foregroundStyle(.secondary)
                .frame(width: 100, alignment: .leading)

            Text(cleanValue(value))
                .font(.appFootnoteBold)
                .foregroundStyle(.primary)

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func cleanValue(_ v: String) -> String {
        v.replacingOccurrences(of: "_", with: " ")
         .replacingOccurrences(of: ".0", with: "")
         .capitalized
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

import SwiftUI
import MapKit

struct FeaturedLandmarkView: View {
    let building: Building
    @Environment(\.dismiss) private var dismiss
    @State private var archivalImages: [ArchiveImage] = []
    @State private var loadingArchival = true
    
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
        let bldgType = building.type.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }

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
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {

                    // Hero image
                    ZStack(alignment: .bottomLeading) {
                        DefaultHero(bin: building.bin)
                            .frame(height: 300)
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
                                .font(.caption2)
                                .foregroundStyle(AppColors.accent)
                            Text("DAILY FEATURED")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(20)

                        // Dismiss button — top-right overlay
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.primary)
                                .frame(width: 36, height: 36)
                                .background(.regularMaterial, in: Circle())
                                .shadow(color: .black.opacity(0.15), radius: 4, x: 0, y: 2)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(16)
                    }

                    VStack(alignment: .leading, spacing: 20) {
                        // Building name
                        Text(building.displayName)
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(.primary)

                        // Address + BIN
                        HStack(spacing: 12) {
                            if let addr = building.address {
                                Label(addr, systemImage: "mappin")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // Category chips
                        let chips: [String] = [
                            building.style,
                            building.primaryAesthetic,
                            building.type
                        ].compactMap { $0?.isEmpty == false ? $0 : nil }
                        if !chips.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(chips, id: \.self) { chip in
                                        let color = AppColors.archetypeColor(for: chip)
                                        Text(chip.uppercased())
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(color)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(color.opacity(0.1), in: Capsule())
                                    }
                                }
                            }
                        }

                        // Navigate CTA
                        if let lat = building.latitude, let lng = building.longitude {
                            Button {
                                let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                                let placemark = MKPlacemark(coordinate: coordinate)
                                let mapItem = MKMapItem(placemark: placemark)
                                mapItem.name = building.displayName
                                mapItem.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
                            } label: {
                                HStack {
                                    Text("Navigate Here")
                                        .font(.system(size: 16, weight: .bold))
                                    Spacer()
                                    Image(systemName: "arrow.triangle.turn.up.right.circle.fill")
                                        .font(.title3)
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 14)
                                .background(AppColors.accent, in: RoundedRectangle(cornerRadius: 12))
                                .foregroundStyle(.white)
                            }
                        }

                        // Story
                        if let story = building.description, !story.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("ABOUT")
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                Text(story)
                                    .font(.system(size: 16))
                                    .lineSpacing(6)
                                    .foregroundStyle(.primary)
                            }
                        }

                        // Synthesised context
                        let context = architecturalContext
                        if !context.isEmpty {
                            Text(context)
                                .font(.subheadline)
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
            .navigationTitle("Featured")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task {
            await loadArchivalData()
        }
    }
    
    private func loadArchivalData() async {
        guard let bbl = building.bbl?.replacingOccurrences(of: ".0", with: ""), bbl.count >= 10 else {
            loadingArchival = false; return
        }
        let proxy = "https://nyc-archive-proxy.archivalimages.workers.dev"
        let lim = 16
        let strictUrl = URL(string: "\(proxy)/list?bbl=\(bbl)&extent=lot&strict=1&limit=\(lim)")
        let wideUrl = URL(string: "\(proxy)/list?bbl=\(bbl)&extent=lot&limit=\(lim)")
        guard let strictUrl, let wideUrl else { loadingArchival = false; return }

        do {
            let (data0, resp0) = try await URLSession.shared.data(from: strictUrl)
            if let http0 = resp0 as? HTTPURLResponse, http0.statusCode == 200,
               let parsed = try? JSONDecoder().decode(ArchiveListResponse.self, from: data0),
               let imgs = parsed.images, !imgs.isEmpty {
                archivalImages = Self.mapArchiveItems(imgs)
            } else {
                let (data1, resp1) = try await URLSession.shared.data(from: wideUrl)
                guard let http1 = resp1 as? HTTPURLResponse, http1.statusCode == 200,
                      let parsed = try? JSONDecoder().decode(ArchiveListResponse.self, from: data1),
                      let imgs = parsed.images, !imgs.isEmpty else {
                    loadingArchival = false
                    return
                }
                archivalImages = Self.mapArchiveItems(imgs)
            }
        } catch {
            print("Failed to load hero archival: \(error)")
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
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 100, alignment: .leading)

            Text(cleanValue(value))
                .font(.system(size: 14, weight: .semibold))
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
    let bin: String
    var body: some View {
        let cleanBin = bin.replacingOccurrences(of: ".0", with: "")
        AsyncImage(url: URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(cleanBin)/0deg_40pitch.jpg")) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill().clipped()
            } else if phase.error != nil {
                AsyncImage(url: URL(string: "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(cleanBin)/0deg_0pitch.jpg")) { phase2 in
                    if let image2 = phase2.image {
                        image2.resizable().scaledToFill().clipped()
                    } else {
                        Color(.systemGray6)
                            .overlay(Image(systemName: "building.columns").font(.largeTitle).foregroundStyle(.tertiary))
                    }
                }
            } else {
                Color(.systemGray6)
                    .overlay(ProgressView().scaleEffect(0.8))
            }
        }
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

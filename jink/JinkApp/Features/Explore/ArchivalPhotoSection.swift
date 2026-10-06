import SwiftUI

// MARK: - Models

private struct ArchiveImage: Identifiable {
    let id: String   // IO ID
    let url: URL      // thumbnail for strip
    let fullURL: URL  // full-res for viewer
}

private struct ArchiveListResponse: Decodable {
    struct Item: Decodable {
        let io_id: String
        let url: String
        let full_url: String?
    }
    let count: Int?
    let images: [Item]?
    /// `"block"` when the proxy widened beyond exact BBL lot (1940 labels differ).
    let extent: String?
    /// Total survey frames matched before the server down-sampled for the UI.
    let total_found: Int?
    let capped: Bool?
}

// MARK: - Archival Photo Section

struct ArchivalPhotoSection: View {
    let building: Building

    @State private var images: [ArchiveImage] = []
    @State private var isLoading = true
    @State private var hasError = false
    @State private var selectedImage: ArchiveImage? = nil
    @State private var includesOtherLotsOnBlock = false
    @State private var moreFramesAvailable: Int? = nil
    /// How images were found — "search", "lot", or "block"
    @State private var resolvedExtent: String = "lot"

    /// Down-sample on the server (evenly spaced along browse order) so blocks with many angles stay usable.
    private static let listLimit = 16

    private var archivesWebURL: URL? {
        let base = "https://nycrecords.access.preservica.com"
        if resolvedExtent == "search" {
            let name = building.name.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 } ?? building.displayName
            guard let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
            return URL(string: "\(base)/?s=\(encoded)")
        } else {
            let bbl = (building.bbl ?? "").replacingOccurrences(of: ".0", with: "").trimmingCharacters(in: .whitespaces)
            guard bbl.count >= 1, let boroughId = Int(String(bbl.prefix(1))) else { return nil }
            let collections = [1: "SO_975f712b-36ad-47b7-9cbe-cc3903b25a28",
                               2: "SO_9e4eb57a-ad8d-4a1d-aab2-ad185f3bc776",
                               3: "SO_08e7300c-3bed-42a9-b36b-67a82c6de64d",
                               4: "SO_b14bdf88-6623-45ab-b049-59cbfee063af",
                               5: "SO_34a3ebbc-4c5e-4bb5-abd9-1e1df85bcfdf"]
            guard let col = collections[boroughId] else { return nil }
            return URL(string: "\(base)/uncategorized/\(col)/")
        }
    }

    /// Production by default, including in the simulator — pointing the simulator
    /// at a local `wrangler dev` unconditionally meant the section silently showed
    /// "no archival photos" whenever that server wasn't running. Opt into the local
    /// worker with the `-ArchiveProxyLocal` launch argument instead.
    private var proxyBase: String {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ArchiveProxyLocal") {
            return "http://127.0.0.1:8788"
        }
        #endif
        return "https://nyc-archive-proxy.archivalimages.workers.dev"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("THEN · 1940s TAX PHOTOS")
                .font(.appMonospacedCaption(size: 10, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(AppColors.ink.tertiary)

            if isLoading {
                HStack {
                    ProgressView()
                    Text("Fetching from NYC Archives...")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)

            } else if hasError || images.isEmpty {
                Text("No archival photos found for this building.")
                    .font(.appCaption.monospaced())
                    .foregroundStyle(.secondary)

            } else {
                if includesOtherLotsOnBlock {
                    Text("No frame filed under this exact lot. Showing the surrounding tax block — some images may be neighbouring buildings.")
                        .font(.appCaption.monospaced())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if resolvedExtent == "search" {
                    Text("Matched by name, not by tax lot — these records may not all show this building.")
                        .font(.appCaption.monospaced())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(images) { img in
                            Button {
                                selectedImage = img
                            } label: {
                                CachedAsyncImage(url: img.url, contentMode: .fill)
                                    .frame(width: 160, height: 160)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppColors.ink.hairline, lineWidth: 1))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(resolvedExtent == "search" ? "Source: NYC Municipal Archives (name search)" : "Source: NYC Municipal Archives, 1939–1941")
                        .font(.appMonoCaption)
                        .foregroundStyle(.tertiary)
                        .textCase(.uppercase)

                    if let url = archivesWebURL {
                        Link("View all →", destination: url)
                            .font(.appMonoCaption)
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                    }
                }

                if let extra = moreFramesAvailable, extra > 0 {
                    Text("Showing a sample of \(images.count) frames; \(extra) more exist for this lot in the archives.")
                        .font(.appMicro)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task { await loadImages() }
        .fullScreenCover(item: $selectedImage) { img in
            ArchivalPhotoViewer(url: img.fullURL)
        }
    }

    /// Ordered by how strongly the result is tied to THIS building:
    ///   1. exact tax lot   — the 1940 surveyor's own Block/Lot board. Ground truth.
    ///   2. tax block       — the 1940 lot number differs from today's PLUTO lot
    ///                        (always true for condo unit lots, ≥1000). Right
    ///                        streetscape, possibly a neighbouring frame.
    ///   3. name full-text  — a guess. Preservica's `?s=` searches every collection,
    ///                        so "Empire State Building" returns unrelated interiors.
    ///                        Last resort only, and labelled as such in the UI.
    private func loadImages() async {
        let lim = Self.listLimit
        defer { isLoading = false }

        let bbl = building.bbl ?? ""
        let cleanBbl = bbl.replacingOccurrences(of: ".0", with: "").trimmingCharacters(in: .whitespaces)

        if cleanBbl.count >= 10 {
            // 1. Exact lot.
            if let url = URL(string: "\(proxyBase)/list?bbl=\(cleanBbl)&extent=lot&strict=1&limit=\(lim)"),
               let parsed = await Self.fetchList(url), let imgs = parsed.images, !imgs.isEmpty {
                images = Self.mapArchiveItems(imgs)
                resolvedExtent = "lot"
                moreFramesAvailable = Self.extraFrameCount(parsed: parsed, shown: imgs.count)
                return
            }

            // 2. Whole tax block. Keep these — a same-block 1940 frame is far
            //    closer to the building than a name-matched record from another
            //    collection, so we show it with a caveat instead of discarding it.
            if let url = URL(string: "\(proxyBase)/list?bbl=\(cleanBbl)&extent=block&limit=\(lim)"),
               let parsed = await Self.fetchList(url), let imgs = parsed.images, !imgs.isEmpty {
                images = Self.mapArchiveItems(imgs)
                resolvedExtent = parsed.extent ?? "block"
                includesOtherLotsOnBlock = resolvedExtent == "block"
                moreFramesAvailable = Self.extraFrameCount(parsed: parsed, shown: imgs.count)
                return
            }
        }

        // 3. Name full-text. Skip when the "name" is really just the address —
        //    an address search returns arbitrary records.
        let rawName = building.name.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }
        let searchName: String? = rawName ?? {
            let dn = building.displayName
            let addr = building.address ?? ""
            return (dn == addr || dn == "Unknown Address") ? nil : dn
        }()
        if let name = searchName,
           let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: "\(proxyBase)/search?term=\(encoded)&limit=\(lim)"),
           let parsed = await Self.fetchList(url), let imgs = parsed.images, !imgs.isEmpty {
            images = Self.mapArchiveItems(imgs)
            resolvedExtent = "search"
            moreFramesAvailable = Self.extraFrameCount(parsed: parsed, shown: imgs.count)
            return
        }

        hasError = true
    }

    /// GET + decode one proxy list/search response. `nil` on any transport,
    /// status, or decode failure so the caller can fall through to the next tier.
    private static func fetchList(_ url: URL) async -> ArchiveListResponse? {
        guard let (data, resp) = try? await URLSession.shared.data(from: url),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(ArchiveListResponse.self, from: data)
    }

    private static func mapArchiveItems(_ items: [ArchiveListResponse.Item]) -> [ArchiveImage] {
        items.compactMap { item -> ArchiveImage? in
            guard let url = URL(string: item.url) else { return nil }
            let fullURL = item.full_url.flatMap(URL.init) ?? url
            return ArchiveImage(id: item.io_id, url: url, fullURL: fullURL)
        }
    }

    private static func extraFrameCount(parsed: ArchiveListResponse, shown: Int) -> Int? {
        guard parsed.capped == true, let total = parsed.total_found else { return nil }
        let extra = total - shown
        return extra > 0 ? extra : nil
    }
}

// MARK: - Full Screen Viewer

struct ArchivalPhotoViewer: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1.0
    @State private var offset: CGSize = .zero

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .scaleEffect(scale)
                            .offset(offset)
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { val in scale = max(1.0, val.magnitude) }
                            )
                            .simultaneousGesture(
                                DragGesture()
                                    .onChanged { val in if scale > 1.0 { offset = val.translation } }
                                    .onEnded { _ in }
                            )
                    } else if phase.error != nil {
                        Text("Failed to load image.")
                            .foregroundStyle(.white)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                        .foregroundStyle(.white)
                        .font(.appHeadline)
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
    }
}

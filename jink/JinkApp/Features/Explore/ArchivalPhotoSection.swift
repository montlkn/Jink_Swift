import SwiftUI

// MARK: - Models

private struct ArchiveImage: Identifiable {
    let id: String   // IO ID
    let url: URL
}

private struct ArchiveListResponse: Decodable {
    struct Item: Decodable {
        let io_id: String
        let url: String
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

    private var proxyBase: String {
        #if targetEnvironment(simulator)
        return "http://127.0.0.1:8788"
        #else
        return "https://nyc-archive-proxy.archivalimages.workers.dev"
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("1940s TAX PHOTOS")
                .font(.appMonospacedCaption(size: 12, weight: .bold))
                .foregroundStyle(.secondary)

            if isLoading {
                HStack {
                    ProgressView()
                    Text("Fetching from NYC Archives...")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)

            } else if hasError || images.isEmpty || includesOtherLotsOnBlock {
                if includesOtherLotsOnBlock {
                    Text("No archival photos found for this exact lot.\n1940 survey images for the surrounding block exist but may show different buildings.")
                        .font(.appCaption.monospaced())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("No archival photos found for this building.")
                        .font(.appCaption.monospaced())
                        .foregroundStyle(.secondary)
                }

            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(images) { img in
                            Button {
                                selectedImage = img
                            } label: {
                                CachedAsyncImage(url: img.url, contentMode: .fill)
                                    .frame(width: 160, height: 160)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Text(resolvedExtent == "search" ? "Source: NYC Municipal Archives (name search)" : "Source: NYC Municipal Archives, 1939–1941")
                    .font(.appMonoCaption)
                    .foregroundStyle(.tertiary)
                    .textCase(.uppercase)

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
            ArchivalPhotoViewer(url: img.url)
        }
    }

    private func loadImages() async {
        let lim = Self.listLimit

        // Step 1: Try name-based search if building has a usable name
        let searchName = building.name.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }
        if let name = searchName,
           let borough = building.bbl.flatMap({ $0.isEmpty ? nil : String($0.prefix(1)) }),
           let searchUrl = URL(string: "\(proxyBase)/search?term=\(name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name)&borough=\(borough)&limit=\(lim)") {
            if let (data, resp) = try? await URLSession.shared.data(from: searchUrl),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let parsed = try? JSONDecoder().decode(ArchiveListResponse.self, from: data),
               let imgs = parsed.images, !imgs.isEmpty {
                images = Self.mapArchiveItems(imgs)
                resolvedExtent = "search"
                moreFramesAvailable = Self.extraFrameCount(parsed: parsed, shown: imgs.count)
                isLoading = false
                return
            }
        }

        // Step 2: BBL exact-lot fallback
        let bbl = building.bbl ?? ""
        let cleanBbl = bbl.replacingOccurrences(of: ".0", with: "").trimmingCharacters(in: .whitespaces)
        guard cleanBbl.count >= 10 else {
            hasError = images.isEmpty
            isLoading = false
            return
        }

        guard let strictUrl = URL(string: "\(proxyBase)/list?bbl=\(cleanBbl)&extent=lot&strict=1&limit=\(lim)"),
              let wideUrl = URL(string: "\(proxyBase)/list?bbl=\(cleanBbl)&extent=lot&limit=\(lim)") else {
            hasError = true; isLoading = false; return
        }

        do {
            let (data0, resp0) = try await URLSession.shared.data(from: strictUrl)
            if let http0 = resp0 as? HTTPURLResponse, http0.statusCode == 200,
               let parsed = try? JSONDecoder().decode(ArchiveListResponse.self, from: data0),
               let imgs = parsed.images, !imgs.isEmpty {
                images = Self.mapArchiveItems(imgs)
                resolvedExtent = "lot"
                moreFramesAvailable = Self.extraFrameCount(parsed: parsed, shown: imgs.count)
            } else {
                let (data1, resp1) = try await URLSession.shared.data(from: wideUrl)
                guard let http1 = resp1 as? HTTPURLResponse, http1.statusCode == 200,
                      let parsed = try? JSONDecoder().decode(ArchiveListResponse.self, from: data1),
                      let imgs = parsed.images, !imgs.isEmpty else {
                    hasError = images.isEmpty; isLoading = false; return
                }
                includesOtherLotsOnBlock = parsed.extent == "block"
                resolvedExtent = parsed.extent ?? "lot"
                if !includesOtherLotsOnBlock {
                    images = Self.mapArchiveItems(imgs)
                    moreFramesAvailable = Self.extraFrameCount(parsed: parsed, shown: imgs.count)
                }
            }
        } catch {
            if images.isEmpty { hasError = true }
        }
        isLoading = false
    }

    private static func mapArchiveItems(_ items: [ArchiveListResponse.Item]) -> [ArchiveImage] {
        items.compactMap { item -> ArchiveImage? in
            guard let url = URL(string: item.url) else { return nil }
            return ArchiveImage(id: item.io_id, url: url)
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

import SwiftUI
import UIKit

// MARK: - Image viewer
//
// Tap a photo anywhere (building carousel, story and lore sheets) and it opens
// full screen: swipe between photos, pinch or double-tap to zoom, drag to look
// around once zoomed, drag down to close. Black ground, hard corners.

/// One picture the viewer can show: one already in memory, or a URL.
enum ViewerImage {
    case image(UIImage)
    case url(URL)
}

/// What a sheet hands the viewer: the pictures and which one was tapped.
struct ViewerGallery: Identifiable {
    let id = UUID()
    let images: [ViewerImage]
    var start: Int = 0
}

extension View {
    /// Presents the full-screen viewer while `gallery` is set.
    func imageViewer(_ gallery: Binding<ViewerGallery?>) -> some View {
        fullScreenCover(item: gallery) { g in
            ImageViewer(gallery: g)
        }
    }
}

struct ImageViewer: View {
    let gallery: ViewerGallery
    @Environment(\.dismiss) private var dismiss
    @State private var page: Int
    /// True while the current photo is zoomed: paging and drag-to-close wait.
    @State private var zoomed = false
    @State private var dragDown: CGFloat = 0

    init(gallery: ViewerGallery) {
        self.gallery = gallery
        _page = State(initialValue: min(max(gallery.start, 0), max(gallery.images.count - 1, 0)))
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
                .opacity(1 - min(dragDown / 400, 0.6))
                .ignoresSafeArea()

            TabView(selection: $page) {
                ForEach(gallery.images.indices, id: \.self) { i in
                    ZoomablePhoto(image: gallery.images[i], zoomed: i == page ? $zoomed : .constant(false))
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: gallery.images.count > 1 ? .automatic : .never))
            .offset(y: dragDown)
            .simultaneousGesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { v in
                        guard !zoomed, v.translation.height > 0,
                              abs(v.translation.height) > abs(v.translation.width) else { return }
                        dragDown = v.translation.height
                    }
                    .onEnded { v in
                        if !zoomed, v.translation.height > 140 { dismiss() }
                        else { withAnimation(.spring(response: 0.3)) { dragDown = 0 } }
                    }
            )

            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .overlay(Rectangle().stroke(.white.opacity(0.5), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16)
            .padding(.top, 8)
            .accessibilityLabel("Close")
        }
        .statusBarHidden()
        .onChange(of: page) { _, _ in zoomed = false }
    }
}

/// One photo that pinches, double-taps and pans.
private struct ZoomablePhoto: View {
    let image: ViewerImage
    @Binding var zoomed: Bool

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private let maxScale: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            picture
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(scale)
                .offset(offset)
                .gesture(
                    MagnifyGesture()
                        .onChanged { v in
                            scale = min(max(lastScale * v.magnification, 1), maxScale)
                        }
                        .onEnded { _ in
                            lastScale = scale
                            if scale <= 1.01 { reset() } else { zoomed = true }
                        }
                )
                // Pans only while zoomed, so paging works at 1x.
                .simultaneousGesture(
                    DragGesture()
                        .onChanged { v in
                            guard scale > 1 else { return }
                            offset = clamped(CGSize(width: lastOffset.width + v.translation.width,
                                                    height: lastOffset.height + v.translation.height),
                                             in: geo.size)
                        }
                        .onEnded { _ in lastOffset = offset },
                    including: scale > 1 ? .all : .subviews
                )
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.3)) {
                        if scale > 1 { reset() } else { scale = 2.5; lastScale = 2.5; zoomed = true }
                    }
                }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var picture: some View {
        switch image {
        case .image(let ui):
            Image(uiImage: ui).resizable().scaledToFit()
        case .url(let url):
            CachedAsyncImage(url: url, contentMode: .fit)
        }
    }

    private func reset() {
        scale = 1; lastScale = 1
        offset = .zero; lastOffset = .zero
        zoomed = false
    }

    /// Keeps the zoomed photo covering the screen: no panning past its edge.
    private func clamped(_ o: CGSize, in size: CGSize) -> CGSize {
        let maxX = (size.width * (scale - 1)) / 2
        let maxY = (size.height * (scale - 1)) / 2
        return CGSize(width: min(max(o.width, -maxX), maxX),
                      height: min(max(o.height, -maxY), maxY))
    }
}

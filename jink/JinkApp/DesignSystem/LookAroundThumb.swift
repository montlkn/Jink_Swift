import SwiftUI
import MapKit
import UIKit

// Thin view that reads from BuildingImageProvider and renders:
// - Look Around scene → MKLookAroundSnapshotter PNG
// - .bytes → UIImage directly
// - .unavailable → building-glyph placeholder
//
// One call site, one cache. Callers stop building URL chains.
struct LookAroundThumb<Placeholder: View>: View {
    let bin: String
    let lat: Double?
    let lng: Double?
    var contentMode: ContentMode = .fill
    var snapshotSize: CGSize = CGSize(width: 800, height: 600)
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?
    @State private var resolved = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if !resolved {
                Color(.systemGray6)
                    .overlay { ProgressView().scaleEffect(0.7) }
            } else {
                placeholder()
            }
        }
        .task(id: "\(bin)|\(lat ?? 0)|\(lng ?? 0)") {
            let result = await BuildingImageProvider.shared.image(for: bin, lat: lat, lng: lng)
            switch result {
            case .lookAround(let scene):
                let opts = MKLookAroundSnapshotter.Options()
                opts.size = snapshotSize
                // Tilt upward to capture facade rather than street level
                opts.pointOfView.pitch = 20
                let snapshotter = MKLookAroundSnapshotter(scene: scene, options: opts)
                if let snap = try? await snapshotter.snapshot {
                    image = snap.image
                }
            case .bytes(let img):
                image = img
            case .unavailable:
                break
            }
            resolved = true
        }
    }
}

extension LookAroundThumb where Placeholder == AnyView {
    init(bin: String, lat: Double?, lng: Double?, contentMode: ContentMode = .fill, snapshotSize: CGSize = CGSize(width: 800, height: 600)) {
        self.bin = bin
        self.lat = lat
        self.lng = lng
        self.contentMode = contentMode
        self.snapshotSize = snapshotSize
        self.placeholder = {
            AnyView(
                Color(.systemGray5).overlay {
                    Image(systemName: "building.columns")
                        .font(.system(size: 22, weight: .ultraLight))
                        .foregroundStyle(.tertiary)
                }
            )
        }
    }
}

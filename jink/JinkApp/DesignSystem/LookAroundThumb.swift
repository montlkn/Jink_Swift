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
    var name: String? = nil
    let address: String?
    let borough: String?
    let lat: Double?
    let lng: Double?
    /// When known, lets the provider try the architect's own project page for a
    /// correctly-framed façade before falling back to Look Around.
    var architect: String? = nil
    /// The row's `hero_image_url`. When set it wins outright (see the provider).
    var heroURL: String? = nil
    var contentMode: ContentMode = .fill
    var snapshotSize: CGSize = CGSize(width: 800, height: 600)
    /// Handed the still once it resolves. Lets a host hold on to the picture the
    /// user is actually looking at — a share card can then print instantly
    /// instead of re-running the provider (and a Look Around snapshot) itself.
    var onImage: ((UIImage) -> Void)? = nil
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
        // A lookup that never answers (Look Around has nothing there, a
        // network stall) left the row spinning forever. After 6s show the
        // placeholder; a late picture still replaces it.
        .task(id: "\(bin)|\(lat ?? 0)|\(lng ?? 0)") {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled, image == nil { resolved = true }
        }
        .task(id: "\(bin)|\(name ?? "")|\(lat ?? 0)|\(lng ?? 0)|\(architect ?? "")|\(heroURL ?? "")") {
            let result = await BuildingImageProvider.shared.image(for: bin, name: name, address: address, borough: borough, lat: lat, lng: lng, architect: architect, heroURL: heroURL)
            switch result {
            case .lookAround(let scene):
                let opts = MKLookAroundSnapshotter.Options()
                opts.size = snapshotSize
                let snapshotter = MKLookAroundSnapshotter(scene: scene, options: opts)
                if let snap = try? await snapshotter.snapshot {
                    image = snap.image
                    onImage?(snap.image)
                }
            case .bytes(let img):
                image = img
                onImage?(img)
            case .unavailable:
                break
            }
            resolved = true
        }
    }
}

extension LookAroundThumb where Placeholder == AnyView {
    init(bin: String, name: String? = nil, address: String? = nil, borough: String? = nil, lat: Double?, lng: Double?, architect: String? = nil, heroURL: String? = nil, contentMode: ContentMode = .fill, snapshotSize: CGSize = CGSize(width: 800, height: 600)) {
        self.bin = bin
        self.name = name
        self.address = address
        self.borough = borough
        self.lat = lat
        self.lng = lng
        self.architect = architect
        self.heroURL = heroURL
        self.contentMode = contentMode
        self.snapshotSize = snapshotSize
        self.onImage = nil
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

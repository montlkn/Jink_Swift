import SwiftUI
import CoreMotion
import Combine

// MARK: - GyroParallaxHeroView

/// Hero image view with gyroscope-driven parallax.
/// Load priority: R2 aerial photo → Google Street View Static → empty state.
/// Synchronously pre-checks URLCache in init so re-navigation never flashes shimmer.
struct GyroParallaxHeroView: View {

    let building: Building

    // 14% oversize leaves headroom for the full ±16pt pan range without clipping
    private let oversizeFactor:   CGFloat = 1.14
    private let parallaxStrength: CGFloat = 16

    @State private var heroImage: UIImage?
    @State private var isLoading: Bool
    @State private var appeared:  Bool
    @StateObject private var motion = MotionManager()

    // MARK: Init — pre-populate from URLCache to eliminate re-navigation flash

    init(building: Building) {
        self.building = building
        let bin  = building.bin.replacingOccurrences(of: ".0", with: "")
        let urls = Self.r2URLs(for: bin)
        let hit  = urls.lazy.compactMap { RemoteImageCache.cachedUIImage(for: $0) }.first
        _heroImage = State(initialValue: hit)
        _isLoading = State(initialValue: hit == nil)
        _appeared  = State(initialValue: hit != nil)
    }

    // MARK: Helpers

    private var cleanBin: String {
        building.bin.replacingOccurrences(of: ".0", with: "")
    }

    /// R2 URLs computed synchronously (no key/coords needed).
    private static func r2URLs(for cleanBin: String) -> [URL] {
        let base = "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(cleanBin)"
        return ["\(base)/0deg_40pitch.jpg", "\(base)/0deg_0pitch.jpg"]
            .compactMap { URL(string: $0) }
    }

    /// Full candidate list: R2 → GSV Static (needs coords + key).
    private var candidateURLs: [URL] {
        var urls = Self.r2URLs(for: cleanBin)
        if let lat = building.latitude,
           let lng = building.longitude,
           let key = Bundle.main.infoDictionary?["MAPS_API_KEY"] as? String,
           !key.isEmpty {
            let gsv = "https://maps.googleapis.com/maps/api/streetview" +
                      "?size=800x600&location=\(lat),\(lng)" +
                      "&heading=45&pitch=15&fov=80&source=outdoor&key=\(key)"
            if let u = URL(string: gsv) { urls.append(u) }
        }
        return urls
    }

    // MARK: Body

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let img = heroImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(
                            width:  geo.size.width  * oversizeFactor,
                            height: geo.size.height * oversizeFactor
                        )
                        // Gyro parallax
                        .offset(x: motion.roll * parallaxStrength,
                                y: motion.pitch * parallaxStrength)
                        .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.82),
                                   value: motion.roll)
                        .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.82),
                                   value: motion.pitch)
                        // First-load entrance only (not on cache hits)
                        .offset(y: appeared ? 0 : 10)
                        .opacity(appeared ? 1 : 0)

                } else if isLoading {
                    ShimmerView()

                } else {
                    // Empty fallback
                    Color(hex: "#0A0A0C")
                        .overlay(
                            Image(systemName: "building.columns")
                                .font(.system(size: 40, weight: .ultraLight))
                                .foregroundStyle(.white.opacity(0.12))
                        )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .task(id: cleanBin) {
            // Already populated from cache in init — skip network fetch
            if heroImage != nil { return }

            // Check full URL list (incl. GSV) against cache before going to network
            for url in candidateURLs {
                if let cached = RemoteImageCache.cachedUIImage(for: url) {
                    heroImage = cached
                    isLoading = false
                    appeared  = true
                    return
                }
            }

            // Fetch from network
            isLoading = true
            for url in candidateURLs {
                if let img = await RemoteImageCache.loadImage(from: url) {
                    heroImage = img
                    isLoading = false
                    withAnimation(.easeOut(duration: 0.4)) { appeared = true }
                    return
                }
            }
            isLoading = false
        }
    }
}

// MARK: - MotionManager

private final class MotionManager: ObservableObject {

    @Published var roll:  CGFloat = 0
    @Published var pitch: CGFloat = 0

    private let manager = CMMotionManager()
    private let queue   = OperationQueue()

    private let alpha:       CGFloat = 0.07
    private var smoothRoll:  CGFloat = 0
    private var smoothPitch: CGFloat = 0

    // Baseline from first reading so the image starts centred regardless of device angle
    private var baseRoll:  CGFloat? = nil
    private var basePitch: CGFloat? = nil

    init() { start() }
    deinit { stop() }

    private func start() {
        guard manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 60.0
        manager.startDeviceMotionUpdates(to: queue) { [weak self] data, _ in
            guard let self, let data else { return }

            let raw_r = CGFloat(data.attitude.roll)
            let raw_p = CGFloat(data.attitude.pitch)

            if self.baseRoll == nil {
                self.baseRoll  = raw_r
                self.basePitch = raw_p
            }

            let delta_r = raw_r - (self.baseRoll  ?? raw_r)
            let delta_p = raw_p - (self.basePitch ?? raw_p)

            self.smoothRoll  += self.alpha * (delta_r - self.smoothRoll)
            self.smoothPitch += self.alpha * (delta_p - self.smoothPitch)

            let r = max(-1, min(1, self.smoothRoll))
            let p = max(-1, min(1, self.smoothPitch))

            DispatchQueue.main.async {
                self.roll  = r
                self.pitch = p
            }
        }
    }

    private func stop() {
        manager.stopDeviceMotionUpdates()
    }
}

import SwiftUI
import CoreMotion
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - GyroParallaxHeroView

/// Hero image view with gyroscope-driven parallax.
/// Pulls bytes through BuildingImageProvider (Apple Look Around → R2). The
/// CIImage B&W + grain pipeline needs a UIImage, so we use the provider's
/// `.bytes` path only — Look Around scenes (interactive 3D) aren't compatible
/// with the static parallax effect. Synchronously pre-checks URLCache in
/// init so re-navigation never flashes shimmer.
struct GyroParallaxHeroView: View {

    let building: Building

    // 14% oversize leaves headroom for the full ±16pt pan range without clipping
    private let oversizeFactor:   CGFloat = 1.14
    private let parallaxStrength: CGFloat = 16

    @State private var heroImage: UIImage?
    @State private var isLoading: Bool
    @State private var appeared:  Bool
    @StateObject private var motion = MotionManager()

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    // MARK: Init — pre-populate from URLCache to eliminate re-navigation flash

    init(building: Building) {
        self.building = building
        let bin  = building.bin.replacingOccurrences(of: ".0", with: "")
        let urls = Self.r2URLs(for: bin)
        if let hit = urls.lazy.compactMap({ RemoteImageCache.cachedUIImage(for: $0) }).first {
            _heroImage = State(initialValue: Self.processImage(hit))
            _isLoading = State(initialValue: false)
            _appeared  = State(initialValue: true)
        } else {
            _heroImage = State(initialValue: nil)
            _isLoading = State(initialValue: true)
            _appeared  = State(initialValue: false)
        }
    }

    // MARK: Helpers

    private var cleanBin: String {
        building.bin.replacingOccurrences(of: ".0", with: "")
    }

    /// Synchronous URLCache lookup keys. Matches the R2 paths
    /// BuildingImageProvider falls through to, so a cache hit here means
    /// the provider would also hit cache — no network either way.
    private static func r2URLs(for cleanBin: String) -> [URL] {
        let base = "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/\(cleanBin)"
        return ["\(base)/0deg_40pitch.jpg", "\(base)/0deg_0pitch.jpg"]
            .compactMap { URL(string: $0) }
    }

    // MARK: - B&W + Grain processing (Core Image, GPU-backed)

    private static func processImage(_ input: UIImage) -> UIImage {
        guard let ciInput = CIImage(image: input) else { return input }

        // 1. Desaturate to pure luminance
        let mono = CIFilter.photoEffectMono()
        mono.inputImage = ciInput
        guard let monoOut = mono.outputImage else { return input }

        // 2. Boost contrast slightly for gritty print look
        let contrast = CIFilter.colorControls()
        contrast.inputImage = monoOut
        contrast.contrast = 1.15
        contrast.brightness = -0.04
        contrast.saturation = 0
        guard let contrastOut = contrast.outputImage else { return input }

        // 3. Film grain via random noise blended in
        let noise = CIFilter.randomGenerator()
        guard let noiseOut = noise.outputImage else { return input }

        // Crop noise to image bounds, desaturate it, scale intensity
        let grainIntensity: CGFloat = 0.06
        let croppedNoise = noiseOut.cropped(to: ciInput.extent)
        let grainMono = CIFilter.colorMatrix()
        grainMono.inputImage = croppedNoise
        // Map noise RGB → luminance offset; rVector/gVector/bVector stay default, aVector to 0
        grainMono.rVector = CIVector(x: grainIntensity, y: 0, z: 0, w: 0)
        grainMono.gVector = CIVector(x: 0, y: grainIntensity, z: 0, w: 0)
        grainMono.bVector = CIVector(x: 0, y: 0, z: grainIntensity, w: 0)
        grainMono.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        grainMono.biasVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        guard let grainOut = grainMono.outputImage else { return input }

        // Blend grain over B&W image using screen blend
        let blend = CIFilter.screenBlendMode()
        blend.inputImage = grainOut
        blend.backgroundImage = contrastOut
        guard let blended = blend.outputImage else { return input }

        // 4. Render to UIImage at screen scale, matching original size
        let scale = input.scale
        let extent = ciInput.extent
        guard let cgImg = ciContext.createCGImage(blended, from: extent) else { return input }
        return UIImage(cgImage: cgImg, scale: scale, orientation: input.imageOrientation)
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

            isLoading = true
            // Route through the provider so this hero shares the cache with
            // every other building thumbnail in the app. Provider chain:
            // Wikimedia → NYC Archives → Look Around → R2 aerial → .unavailable.
            // Only the bytes case applies here (CIImage pipeline needs UIImage).
            let result = await BuildingImageProvider.shared.image(
                for: cleanBin,
                name: building.name,
                address: building.address,
                borough: building.borough,
                lat: building.latitude,
                lng: building.longitude,
                architect: building.architect,
                heroURL: building.heroImageUrl
            )
            if case .bytes(let img) = result {
                let processed = await Task.detached(priority: .userInitiated) {
                    Self.processImage(img)
                }.value
                heroImage = processed
                isLoading = false
                withAnimation(.easeOut(duration: 0.4)) { appeared = true }
                return
            }
            // Look Around scenes can't be rendered as static images — fall through
            // to R2 aerial so the hero isn't dark when Look Around won the cache.
            for str in Self.r2URLs(for: cleanBin).map(\.absoluteString) {
                guard let url = URL(string: str) else { continue }
                if let img = await RemoteImageCache.loadImage(from: url) {
                    let processed = await Task.detached(priority: .userInitiated) {
                        Self.processImage(img)
                    }.value
                    heroImage = processed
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

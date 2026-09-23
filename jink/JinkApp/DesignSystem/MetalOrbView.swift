import SwiftUI
import UIKit
import Metal
import MetalKit
import CoreMotion

// MARK: - Shared device-motion source
// Every orb used to run its own CMMotionManager at 60Hz. That's one sensor
// loop per visible orb. Route them all through a single 30Hz manager instead,
// ref-counted so it stops the moment the last live orb pauses.
final class SharedOrbMotion {
    static let shared = SharedOrbMotion()
    private let manager = CMMotionManager()
    private var refCount = 0
    /// Latest gravity unit-vector. Read directly by each renderer's draw loop.
    private(set) var gravity = SIMD3<Float>(0, 0, 0)

    private init() {}

    func start() {
        refCount += 1
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let m = m else { return }
            self?.gravity = SIMD3<Float>(Float(m.gravity.x), Float(m.gravity.y), Float(m.gravity.z))
        }
    }

    func stop() {
        refCount = max(0, refCount - 1)
        if refCount == 0 { manager.stopDeviceMotionUpdates() }
    }
}

// MARK: - Metal Orb View (SwiftUI wrapper)

struct MetalOrbView: UIViewRepresentable {
    let colors: [Color]
    let weights: [Float]
    let dominantColor: Color
    let size: CGFloat
    var rotation: SIMD2<Float> = .zero
    var isDragging: Bool = false
    /// When true the view stops drawing entirely (backgrounded / off-screen).
    /// This is the single biggest energy lever — an unseen orb must burn zero
    /// GPU, not 60fps of volumetric raymarching.
    var paused: Bool = false

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.framebufferOnly = false
        // The smoke is slow and organic — 30fps is indistinguishable from 60
        // and halves the draw cost. Tiny corner/sheet badges get even less.
        view.preferredFramesPerSecond = size <= 120 ? 24 : 30
        view.enableSetNeedsDisplay = false
        view.layer.isOpaque = false
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        // Let SwiftUI handle touches (fixes squish tap animation)
        view.isUserInteractionEnabled = false

        if let device = view.device {
            context.coordinator.setup(device: device, view: view, colors: colors, weights: weights)
        }
        view.delegate = context.coordinator
        view.isPaused = paused
        context.coordinator.setActive(!paused)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.updateColors(colors, weights: weights)
        context.coordinator.setRotation(rotation, dragging: isDragging)
        uiView.isPaused = paused
        context.coordinator.setActive(!paused)
    }

    static func dismantleUIView(_ uiView: MTKView, coordinator: OrbRenderer) {
        uiView.isPaused = true
        coordinator.setActive(false)
    }

    func makeCoordinator() -> OrbRenderer {
        OrbRenderer(size: size)
    }
}

// MARK: - Renderer

final class OrbRenderer: NSObject, MTKViewDelegate {
    private var device: MTLDevice!
    private var commandQueue: MTLCommandQueue!
    private var volumePipeline: MTLRenderPipelineState?
    private var compositePipeline: MTLRenderPipelineState?
    /// Reduced-resolution offscreen target for the volumetric pass.
    private var volumeTexture: MTLTexture?
    private var volumeSampler: MTLSamplerState?
    private var drawableSize: CGSize = .zero
    /// Frames since anything the user could perceive as motion happened. The
    /// smoke itself evolves at ~0.03 units/sec, so a still orb can be redrawn
    /// far less often than the display refreshes.
    private var idleFrames: Int = 0
    private var lastTilt = SIMD2<Float>(0, 0)
    // Shared across ALL orb instances so smoke state is identical on every screen
    private static let sharedStartTime: Date = Date()
    private var orbColors: [SIMD4<Float>] = []
    private var orbWeights: [Float] = [0.6, 0.3, 0.1]
    /// Three VALUE stops of a single hue — deep / mid / hot. This is the only
    /// colour the shader ever sees. See `makeOrbRamp`.
    private var orbRamp: [SIMD4<Float>] = [
        SIMD4<Float>(0.22, 0.17, 0.19, 1),
        SIMD4<Float>(0.62, 0.42, 0.44, 1),
        SIMD4<Float>(0.99, 0.96, 0.95, 1)
    ]
    /// Divisor for the offscreen volume target. Hero orbs get a bigger texture;
    /// badges stay cheap. Set once in `buildPipeline`.
    private var volDivisor: Int = 3
    private var setupTime: Double = 0
    private var motionActive = false
    private var tilt = SIMD2<Float>(0, 0)
    private var rawTilt = SIMD2<Float>(0, 0)   // gyro-integrated accumulator
    private var tiltVel = SIMD2<Float>(0, 0)   // second-order smoothing velocity
    private var lastDrawTime: Double = 0
    // Touch-driven sphere rotation (yaw, pitch) with inertia + idle settle
    private var rotCurrent = SIMD2<Float>(0, 0)
    private var rotTarget = SIMD2<Float>(0, 0)
    private var rotVel = SIMD2<Float>(0, 0)
    private var isDraggingOrb = false
    private var idleTime: Float = 0
    let size: CGFloat

    init(size: CGFloat) {
        self.size = size
        super.init()
    }

    deinit { setActive(false) }

    /// Start/stop the shared motion feed as the view pauses/resumes. Idempotent
    /// so repeated `updateUIView` calls don't leak ref-counts.
    func setActive(_ active: Bool) {
        guard active != motionActive else { return }
        motionActive = active
        if active { SharedOrbMotion.shared.start() }
        else { SharedOrbMotion.shared.stop() }
    }

    func setup(device: MTLDevice, view: MTKView, colors: [Color], weights: [Float]) {
        self.device = device
        self.commandQueue = device.makeCommandQueue()
        applyColors(colors, weights: weights)
        self.setupTime = Date().timeIntervalSince(OrbRenderer.sharedStartTime)
        buildPipeline(view: view)
    }

    func setRotation(_ target: SIMD2<Float>, dragging: Bool) {
        rotTarget = target
        isDraggingOrb = dragging
    }

    func updateColors(_ colors: [Color], weights: [Float]) {
        applyColors(colors, weights: weights)
    }

    private func applyColors(_ colors: [Color], weights: [Float]) {
        orbColors = colors.prefix(3).map { $0.toSIMD() }
        while orbColors.count < 3 { orbColors.append(SIMD4<Float>(1, 1, 1, 1)) }
        orbWeights = Array(weights.prefix(3))
        while orbWeights.count < 3 { orbWeights.append(0) }
        orbRamp = makeOrbRamp(colors: orbColors, weights: orbWeights)
    }

    private func buildPipeline(view: MTKView) {
        guard let device = device else { return }

        // Size-adaptive cost. The volumetric march is the per-pixel expense and
        // it scales with the orb's pixel count, so the 260pt hero orb marches
        // the volume properly while the 88-120pt badges — too small to resolve
        // fine wisps anyway — get a much cheaper one. The badge tier must still
        // look like the SAME orb: that is what the amplitude-normalised `fbm3`
        // below guarantees, so don't "simplify" that normalisation away.
        let steps  = size >= 160 ? 30 : 18
        let volOct = size >= 160 ? 4  : 3
        volDivisor = size >= 160 ? 2  : 3

        let src = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertOut { float4 pos [[position]]; float2 uv; };

        vertex VertOut vert(uint vid [[vertex_id]]) {
            float2 pos[4] = {float2(-1,-1),float2(1,-1),float2(-1,1),float2(1,1)};
            VertOut o; o.pos = float4(pos[vid],0,1); o.uv = pos[vid]; return o;
        }

        float hash(float2 p){ p=fract(p*float2(127.1,311.7)); p+=dot(p,p+19.19); return fract(p.x*p.y); }
        float noise(float2 p){
            float2 i=floor(p),f=fract(p),u=f*f*(3.0-2.0*f);
            return mix(mix(hash(i),hash(i+float2(1,0)),u.x),
                       mix(hash(i+float2(0,1)),hash(i+float2(1,1)),u.x),u.y);
        }

        // --- 3D value noise. Density must vary ALONG the view ray, which a 2D
        // field cannot express no matter how many copies of it you stack.
        float hash3(float3 p){
            p = fract(p * 0.3183099 + float3(0.71, 0.113, 0.419));
            p *= 17.0;
            return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
        }
        float noise3(float3 x){
            float3 i = floor(x), f = fract(x);
            f = f * f * (3.0 - 2.0 * f);
            return mix(mix(mix(hash3(i+float3(0,0,0)), hash3(i+float3(1,0,0)), f.x),
                           mix(hash3(i+float3(0,1,0)), hash3(i+float3(1,1,0)), f.x), f.y),
                       mix(mix(hash3(i+float3(0,0,1)), hash3(i+float3(1,0,1)), f.x),
                           mix(hash3(i+float3(0,1,1)), hash3(i+float3(1,1,1)), f.x), f.y), f.z);
        }
        // Normalised by the amplitude sum so the output range is independent of
        // the octave count. Without this, the size-adaptive octave setting shifts
        // the field's distribution, and a fixed density threshold then lands in a
        // different part of it — so a small orb renders as a visibly DIFFERENT
        // orb (blotchier, darker), not merely a lower-detail one.
        float fbm3(float3 p, int oct){
            float v = 0.0, a = 0.5, norm = 0.0;
            for(int i=0;i<oct;i++){
                v += a * noise3(p); norm += a;
                p = p*2.03 + float3(1.7, 9.2, 3.3); a *= 0.5;
            }
            return v / norm;
        }

        struct Uniforms { float time; float2 tilt; float colorReveal; float2 rot; };

        float3 rotateP(float3 n, float2 rot) {
            float cy = cos(rot.x), sy = sin(rot.x);
            float cx = cos(rot.y), sx = sin(rot.y);
            n = float3(cy*n.x - sy*n.z, n.y, sy*n.x + cy*n.z);
            return float3(n.x, cx*n.y - sx*n.z, sx*n.y + cx*n.z);
        }

        // PASS 1 — volume only, rendered at reduced resolution.
        // The raymarch is ~90% of the fragment cost and is also the blurriest
        // thing on screen, so it is the one layer that can lose resolution
        // without anyone noticing. The crisp features (rim, iridescence, window
        // reflection) stay in the full-res pass below.
        //
        // `ramp` is THREE VALUE STOPS OF ONE HUE — deep, mid, hot — blended on
        // the CPU in OKLab. The shader no longer knows about archetypes at all.
        // The previous version painted three separate hue REGIONS from the top
        // three archetype colours; at reduced resolution those regions blur into
        // each other and any two distinct hues meeting in linear RGB average to
        // brown. One hue with a value ramp is what the reference actually is.
        fragment float4 fragVolume(VertOut in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]],
                             constant float4  *ramp[[buffer(1)]]) {
            float2 uv = in.uv;
            float  r  = length(uv);
            if(r > 1.0) return float4(0);

            float  z = sqrt(max(0.0, 1.0 - r*r));

            // Ink-in-water reveal: the ramp fades up out of pale.
            float3 pale  = float3(0.96, 0.97, 0.99);
            float  inkT  = smoothstep(0.0, 1.0, u.colorReveal);
            float3 deepC = mix(pale, ramp[0].rgb, inkT);
            float3 midC  = mix(pale, ramp[1].rgb, inkT);
            float3 hotC  = mix(pale, ramp[2].rgb, inkT);

            // === INTERNAL LIGHT ===
            // Sits inside the volume, upper-left, slightly toward the viewer. It
            // lights the smoke from within, which is what produces the bright
            // core and the dark pockets behind it.
            float3 lightP = float3(-0.20 + u.tilt.x*0.25, 0.18 + u.tilt.y*0.25, 0.22);

            // === VOLUMETRIC RAYMARCH (front -> back) ===
            float3 acc   = float3(0.0);
            float  trans = 1.0;
            float  litAtLight = 1.0;       // transmittance in front of the light

            float zEnter = z;
            float dt = (2.0 * zEnter) / float(\(steps));
            float jitter = noise(uv * 253.1) * dt * 0.75;  // stratified dither vs slice aliasing

            for (int i = 0; i < \(steps); i++) {
                float3 pos = float3(uv, zEnter - (float(i) * dt + jitter));
                float pl = length(pos);
                if (pl > 1.0) continue;

                float3 q = rotateP(pos, u.rot);
                // Slow internal churn. Advecting on z as well as time keeps the
                // motion from looking like a flat scrolling texture. Features
                // are ~1/3.1 units across, so this drifts one feature width
                // every ~3s: alive when watched, never busy.
                float3 flow = float3(0.0, u.time * 0.115, u.time * 0.070);

                // Real VECTOR domain warp. Adding a scalar to the sample point
                // offsets all three axes identically — a diagonal slide of the
                // field, not a warp — which is what reads as mottling.
                float3 wp = q * 1.65 + flow * 0.55;
                float3 warp = float3(noise3(wp),
                                     noise3(wp + float3(19.3,  7.1,  3.7)),
                                     noise3(wp + float3( 5.2, 23.9, 11.4))) - 0.5;
                float3 qw = q + warp * 0.95;

                // Anisotropic sampling: compressing one axis stretches features
                // into sheets and tendrils instead of round lumps.
                float3 aniso = float3(2.70, 1.45, 2.70);

                // CONTRAST-STRETCH BEFORE RIDGING. `fbm3` is amplitude-
                // normalised, so its output clusters tightly around 0.5. Feed
                // that straight into a ridge transform (`1 - |2x-1|`) and it
                // returns ~0.86 for nearly every sample — which is how the
                // sphere ends up filled with flat paint instead of smoke.
                // Stretching the field to span [0,1] first is what makes the
                // ridge carve thin crests with genuinely empty space between.
                float f1 = saturate((fbm3(qw * aniso + flow, \(volOct)) - 0.5) * 3.4 + 0.5);
                float f2 = saturate((fbm3(qw * aniso * 2.1 - flow * 1.2, \(volOct)) - 0.5) * 3.4 + 0.5);
                float ridge = 1.0 - abs(f2 * 2.0 - 1.0);
                float d = f1 * (0.25 + 0.95 * ridge);
                d = smoothstep(0.40, 0.92, d);

                // Stop the smoke a little short of the shell so there is clear
                // glass between the two. Feathering it out over a WIDE band is
                // what used to leave bare base tint inside the rim and read as
                // a white halo, so the margin stays narrow.
                d *= smoothstep(0.90, 0.80, pl);

                // THE COLOURED BODY IS SMOKE, NOT GLASS. The orb's hue used to
                // come from an opaque tinted ground painted in the composite
                // pass, which coloured the glass itself: shell, rim and all.
                // The glass is now clear, so the colour lives here as a thin
                // haze of the same medium the wisps are made of. It thins out
                // before the shell, leaving a band of clear glass at the rim,
                // and it is what keeps sparse smoke reading as the orb's hue
                // instead of letting the cream page wash it out.
                // Modulated by the same low-frequency field as the wisps so it
                // reads as a body of smoke with thicker and thinner parts, not
                // as a uniformly tinted fluid.
                float haze = 0.50 * smoothstep(0.86, 0.52, pl) * (0.25 + 0.75 * f1);
                float wispD = d;
                d = wispD + haze;
                if (d <= 0.001) continue;

                float3 toL   = lightP - pos;
                float  dist2 = dot(toL, toL);
                float  lum   = 1.0 / (1.0 + dist2 * 3.5);

                // One hue, three values: deep pockets -> body -> hot lit wisps.
                // Two zones, as in the reference: a pale lit region around the
                // light and a deep body falling away from it. A single falloff
                // gives one flat mid-tone everywhere instead.
                float3 wispCol = mix(deepC, midC, smoothstep(0.04, 0.20, lum));
                wispCol = mix(wispCol, hotC, smoothstep(0.24, 0.62, lum));
                wispCol += hotC * exp(-dist2 * 13.0) * 0.45;
                // The haze stays in the deep-to-body range: it is the coloured
                // medium, and letting it reach the hot stop near the light
                // blows the whole middle of the orb out to white.
                float3 hazeCol = mix(deepC, midC, smoothstep(0.10, 0.55, lum));
                float3 sampleCol = mix(hazeCol, wispCol, wispD / d);

                // Front-to-back compositing in its self-limiting form. The
                // naive `acc += trans*col*dens*dt` is unbounded, so raising
                // density just overexposes the whole volume to milk instead of
                // making it denser. Here the step opacity is derived from the
                // density and the same value drives both accumulation and the
                // transmittance, so `acc` can never exceed the brightest sample.
                // Path-length compensation: this projection is orthographic, so
                // the ray through the silhouette is nearly zero-length and
                // accumulates nothing — leaving a pale ring where the background
                // shows through. A real sphere refracts those grazing rays into
                // long paths through the medium, which is why reference photos
                // have dark, dense rims. Scaling density with radius stands in
                // for that compression.
                float dens = d * (1.0 + 0.45 * pow(r, 3.0));
                float a = 1.0 - exp(-dens * 4.2 * dt);
                acc   += trans * sampleCol * a;
                trans *= (1.0 - a);

                if (pos.z > lightP.z) litAtLight = trans;
                if (trans < 0.012) break;
            }

            float volAlpha = clamp(1.0 - trans, 0.0, 1.0);
            float3 volCol  = acc;   // premultiplied

            // === STAR: the light seen directly, occluded by the smoke in front
            // of it. Screen-space because it is a bloom around a point, not a
            // volume element. Tight and warm — a wide one blows the middle of
            // the orb out to white and eats the smoke.
            float2 lp = uv - lightP.xy;
            float  lr = length(lp);
            float  ang = atan2(lp.y, lp.x);
            float  spikes = pow(abs(cos(ang * 4.0)), 14.0)
                          + 0.55 * pow(abs(cos(ang * 8.0 + 0.4)), 26.0);
            float  rays = spikes * exp(-lr * 9.0) * 0.55;
            float  glow = exp(-lr * lr * 26.0);
            float  core = exp(-lr * lr * 1500.0);
            float  occl = 0.40 + 0.60 * litAtLight;
            // The rays are the light itself, so they are white. The soft glow
            // around them is that light scattering in the smoke, so it takes
            // the smoke's colour.
            float3 glowTint = mix(midC, hotC, 0.5);
            float3 starCol = (glowTint * glow * 0.50 + float3(1.0, 0.99, 0.97) * rays
                           + float3(1.0, 0.99, 0.97) * core * 1.10) * occl;

            // Volume with the star composited over it, premultiplied. The star
            // lives here rather than in the composite pass because it is
            // occluded by the smoke in front of it, and `litAtLight` only
            // exists inside the march.
            float3 vOut = volCol + starCol;
            float  vA   = clamp(volAlpha + (core * 1.10 + glow * 0.34) * occl, 0.0, 1.0);
            return float4(vOut, vA);
        }

        // PASS 2 — full resolution. Samples the reduced-res volume and lays the
        // sharp glass features over it.
        fragment float4 fragComposite(VertOut in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]],
                             constant float4  *ramp[[buffer(1)]],
                             texture2d<float> volTex [[texture(0)]],
                             sampler volSamp [[sampler(0)]]) {
            float2 uv = in.uv;
            float  r  = length(uv);
            if(r > 1.0) return float4(0);

            float3 L = normalize(float3(-0.45 + u.tilt.x*3.0, 0.55 + u.tilt.y*2.5, 0.62));

            // Nothing in this pass reads the ramp. Everything drawn here is
            // GLASS, and the glass is clear: neutral contours, white
            // highlights. The orb's colour arrives only through the volume
            // texture, i.e. the smoke.

            // === REFRACTED INTERIOR ===
            // A thick sphere is a ball lens: it compresses everything behind it
            // toward the silhouette. Pushing the sample point outward with a
            // high power of r does exactly that for two ALU ops, and it is most
            // of what makes the glass read THICK rather than painted on.
            float  rr  = min(1.0, r + 0.10 * pow(r, 6.0));
            float2 ruv = uv * (rr / max(r, 1e-4));
            // Four taps, half a texel out in each diagonal — a 3x3 tent once
            // the hardware's own bilinear is counted. The march's stratified
            // jitter leaves a fine speckle in the volume, and three extra
            // full-res taps cost far less than the extra march steps it would
            // take to integrate that speckle away.
            float2 texel = 0.75 / float2(volTex.get_width(), volTex.get_height());
            float2 suv = ruv * 0.5 + 0.5;
            float4 vol = (volTex.sample(volSamp, suv + texel * float2(-1.0, -1.0))
                        + volTex.sample(volSamp, suv + texel * float2( 1.0, -1.0))
                        + volTex.sample(volSamp, suv + texel * float2(-1.0,  1.0))
                        + volTex.sample(volSamp, suv + texel * float2( 1.0,  1.0))) * 0.25;
            float3 volCol   = vol.rgb;
            float  volAlpha = vol.a;

            // === GLASS SHELL ===
            float ebb = 0.5 + 0.5 * sin(u.time * 1.0);
            float2 rimDir = normalize(uv + float2(0.001, 0.001));
            float litSide = clamp(dot(rimDir, normalize(L.xy)), -1.0, 1.0);

            // Fresnel. On a cream page this is how glass reads thick without
            // going dark: the grazing third of the sphere whitens.
            float zc = sqrt(max(0.0, 1.0 - r*r));
            float Fw = pow(1.0 - zc, 3.4) * 0.22;
            float Fs = pow(1.0 - zc, 2.0);

            // Thin dark refractive contour at the silhouette. Narrow — a wide
            // gradient here is what read as a taupe bevel ring sitting on top of
            // the orb instead of an edge belonging to it.
            float3 band = float3(smoothstep(0.950, 0.999, r),
                                 smoothstep(0.956, 1.000, r),
                                 smoothstep(0.962, 1.000, r));
            band = pow(band, float3(1.5));
            // Neutral. Clear glass at a grazing angle is grey, not the colour
            // of whatever is inside it; tinting the rim with the orb colour is
            // what made the shell read as coloured glass.
            float3 rimPigment = float3(0.22, 0.23, 0.25);
            rimPigment += noise(uv * 60.0 + u.time * 0.15) * 0.028;
            float3 rimA = clamp(band * (0.80 - 0.20 * litSide) * (0.95 + 0.05*ebb), 0.0, 0.92);
            float avgRim = (rimA.r + rimA.g + rimA.b) / 3.0;

            // INNER SHELL CONTOUR — the shell's inner surface seen through the
            // glass. The double edge (this line plus the silhouette contour) is
            // the single most legible thickness cue and the thing a one-gradient
            // rim has no equivalent of. Kept on the LIT side so it doesn't fight
            // the total-internal-reflection arc opposite the key light.
            float inner = pow(clamp(1.0 - abs(r - 0.835) / 0.034, 0.0, 1.0), 1.6);
            inner *= 0.25 + 0.75 * clamp(litSide, 0.0, 1.0);
            float3 innerCol = float3(0.12, 0.13, 0.15);
            float  innerA   = inner * 0.38;

            // Thin-film iridescence. One spectral sweep only — more than about
            // one cycle stacks into concentric CD-style rings. Angular terms are
            // periodic so there is no hue seam at atan2's +/-pi wrap.
            float rimT = clamp((r - 0.780) / 0.170, 0.0, 1.0);
            float2 dir = normalize(uv + float2(0.0001, 0.0001));
            float filmPhase = rimT * 1.45
                            + 0.10 * noise(dir * 2.2 + float2(u.time * 0.04, 0.0))
                            + 0.10 * sin(atan2(dir.y, dir.x))
                            + 0.24;
            float3 irid = 0.5 + 0.5 * cos(6.28318 * (filmPhase + float3(0.0, 0.33, 0.67)));
            irid = mix(irid, float3(1.0), 0.45);
            // Broken into 2-3 ARCS. A continuous band of even saturation all the
            // way round reads as chromatic aberration — a renderer bug — because
            // that is precisely where a renderer's own fringing appears. Real
            // film iridescence shows up in patches where the film thins, so the
            // angular mask has NO floor: most angles get exactly zero.
            float arcNoise = noise(dir * 1.7 + float2(u.time * 0.018, 0.0));
            float arcMask = smoothstep(0.46, 0.72, arcNoise);
            float fringeMask = pow(rimT, 2.2)
                             * (1.0 - smoothstep(0.930, 0.988, r))
                             * arcMask
                             * (0.45 + 0.55 * Fs)
                             * (0.35 + 0.65 * (1.0 - abs(litSide)));
            float3 iridCol = irid * fringeMask * 1.30;

            // Window reflection: a bent pane plus a smaller one stacked below
            // it. The bend follows the sphere's curvature — a straight blob
            // reads as a sticker, the curve is most of what sells the roundness.
            float sca = cos(-0.95), ssa = sin(-0.95);
            float2 sheetC = uv - float2(-0.33, 0.40) - u.tilt * 0.22;
            float2 sheetR = float2(sca*sheetC.x - ssa*sheetC.y, ssa*sheetC.x + sca*sheetC.y);
            sheetR.y += sheetR.x * sheetR.x * 0.45;
            sheetR /= float2(0.36, 0.092);
            float sheet = smoothstep(0.26, 0.74, exp(-dot(sheetR, sheetR)));

            float2 s2C = uv - float2(-0.29, 0.155) - u.tilt * 0.20;
            float2 s2R = float2(sca*s2C.x - ssa*s2C.y, ssa*s2C.x + sca*s2C.y);
            s2R.y += s2R.x * s2R.x * 0.45;
            s2R /= float2(0.20, 0.060);
            float sheet2 = smoothstep(0.28, 0.76, exp(-dot(s2R, s2R))) * 0.50;

            float sheetAmt = clamp(sheet + sheet2, 0.0, 1.0) * (1.0 - smoothstep(0.86, 0.99, r));

            // Total internal reflection arc, strongest opposite the key light.
            // Narrow and weak. A wide bright ring here is what turns the whole
            // sphere into a bowl: dark band, bright lip, flat middle.
            float arc = pow(clamp(1.0 - abs(r - 0.952) / 0.030, 0.0, 1.0), 1.9);
            arc *= pow(clamp(-litSide, 0.0, 1.0), 1.8);
            float3 arcCol = float3(1.0, 0.985, 0.955) * arc * 0.24;

            // Bright specular line right at the silhouette on the lit side —
            // the outer surface catching the key. One or two pixels wide.
            float edgeSpec = pow(clamp(1.0 - abs(r - 0.988) / 0.018, 0.0, 1.0), 1.4)
                           * pow(clamp(litSide, 0.0, 1.0), 1.5);
            float3 edgeSpecCol = float3(1.0, 0.99, 0.97) * edgeSpec * 0.70;

            // CAUSTIC. A thick shell focuses the key light onto its own far
            // wall: a soft bright crescent inside the glass, opposite the
            // light. Thin glass has none, so it is the other big thickness cue
            // next to the double contour.
            float caustic = pow(clamp(1.0 - abs(r - 0.895) / 0.070, 0.0, 1.0), 2.0)
                          * pow(clamp(-litSide, 0.0, 1.0), 2.2);
            float3 causticCol = float3(1.0, 0.99, 0.97) * caustic * 0.55;

            // === COMPOSITE ===
            float shellBody = smoothstep(0.80, 0.86, r);
            // CLEAR GLASS BODY. This used to be an opaque ground in the ramp's
            // deep stop, which is what tinted the glass: the shell, the band
            // inside the rim and every thin patch of smoke all showed the orb
            // colour as if it were in the glass. It is now a faint neutral
            // film, so the page shows through the clear band at the rim and
            // the colour comes only from the smoke (whose haze term keeps
            // sparse regions from washing out to cream).
            // Thickens toward the silhouette, where the path through the glass
            // is longest: a neutral grey that darkens the page slightly, which
            // is how clear glass reads as glass rather than as a hole.
            float3 baseTint = mix(float3(0.80, 0.81, 0.83), float3(0.62, 0.64, 0.67), shellBody);
            float baseAlpha = (0.04 + 0.18 * Fs + 0.08 * shellBody + 0.01 * ebb) * (1.0 - avgRim * 0.30);

            float3 outCol = baseTint * baseAlpha;
            float  outA   = baseAlpha;

            outCol = outCol * (1.0 - volAlpha) + volCol;
            outA   = clamp(outA + volAlpha, 0.0, 1.0);

            // Inner surface of the shell sits INSIDE the glass, over the volume.
            outCol = outCol * (1.0 - innerA) + innerCol * innerA;

            // Grazing-angle whitening of the shell body.
            outCol = outCol * (1.0 - Fw) + float3(1.0, 0.995, 0.990) * Fw;
            outA   = outA * (1.0 - Fw) + Fw;

            // NOTE: no broad Lambert term here. Glass has no matte dark side —
            // the light/dark structure comes from the volume and the shell.
            outCol = outCol * (1.0 - rimA) + rimPigment * rimA;
            outA   = clamp(outA + avgRim * 0.92, 0.0, 1.0);

            outCol += iridCol;
            outA    = clamp(outA + fringeMask * 0.25, 0.0, 1.0);

            outCol += edgeSpecCol;
            outA    = clamp(outA + edgeSpec * 0.60, 0.0, 1.0);

            outCol += causticCol;
            outA    = clamp(outA + caustic * 0.40, 0.0, 1.0);

            outCol += arcCol;
            outA    = clamp(outA + arc * 0.24, 0.0, 1.0);

            // Premultiplied "over": the colour and alpha terms must match, or a
            // white highlight on a clear body reads as a grey sticker.
            float sA = sheetAmt * 0.74;
            outCol = outCol * (1.0 - sA) + float3(1.0, 0.995, 0.985) * sA;
            outA   = outA * (1.0 - sA) + sA;

            float edgeAlpha = smoothstep(1.0, 0.985, r);
            return float4(outCol * edgeAlpha, outA * edgeAlpha);
        }
        """

        guard let lib = try? device.makeLibrary(source: src, options: nil),
              let vertFn = lib.makeFunction(name: "vert"),
              lib.makeFunction(name: "fragVolume") != nil else {
            print("[MetalOrb] Shader compile failed")
            return
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertFn
        desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        desc.fragmentFunction = lib.makeFunction(name: "fragVolume")
        desc.colorAttachments[0].pixelFormat = .rgba16Float
        // The volume pass writes an already-composited premultiplied result, so
        // it must overwrite its target rather than blend into it.
        desc.colorAttachments[0].isBlendingEnabled = false
        volumePipeline = try? device.makeRenderPipelineState(descriptor: desc)

        desc.fragmentFunction = lib.makeFunction(name: "fragComposite")
        desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        compositePipeline = try? device.makeRenderPipelineState(descriptor: desc)

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        volumeSampler = device.makeSamplerState(descriptor: sd)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        drawableSize = size
        volumeTexture = nil     // rebuilt lazily at the new reduced resolution
    }

    /// Reduced-resolution offscreen target, rebuilt only when the drawable
    /// actually changes size. The hero orb runs at half resolution: a third was
    /// ~87px of smoke stretched across 780px, and that upsample was itself a
    /// large part of why the volume read as soup. Badges stay at a third, where
    /// there is no detail to lose. Sharp glass features are drawn at full res
    /// over the top either way.
    private func volumeTarget(for size: CGSize) -> MTLTexture? {
        let w = max(1, Int(size.width)  / volDivisor)
        let h = max(1, Int(size.height) / volDivisor)
        if let t = volumeTexture, t.width == w, t.height == h { return t }
        let td = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .private
        volumeTexture = device.makeTexture(descriptor: td)
        return volumeTexture
    }

    func draw(in view: MTKView) {
        // Real dt so the integration is frame-rate independent
        let now = Date().timeIntervalSince(OrbRenderer.sharedStartTime)
        let dt = Float(lastDrawTime > 0 ? min(now - lastDrawTime, 0.05) : 1.0 / 60.0)
        lastDrawTime = now

        // --- Touch rotation: follow finger while dragging, inertia after,
        //     then settle back to front-facing after idle ---
        if isDraggingOrb {
            let prev = rotCurrent
            rotCurrent += (rotTarget - rotCurrent) * min(1.0, dt * 18.0)
            rotVel = (rotCurrent - prev) / max(dt, 1e-4)
            idleTime = 0
        } else {
            rotCurrent += rotVel * dt
            rotVel *= exp(-2.4 * dt)
            if simd_length(rotVel) < 0.06 {
                idleTime += dt
                if idleTime > 3.0 {
                    // Settle yaw to nearest full turn (no long spin-back), pitch to 0
                    let twoPi = Float.pi * 2
                    let home = SIMD2<Float>((rotCurrent.x / twoPi).rounded() * twoPi, 0)
                    rotCurrent += (home - rotCurrent) * min(1.0, dt * 1.4)
                }
            }
        }

        do {
            // Use gravity vector for absolute device attitude — no drift or
            // accumulation. Scale and clamp to a tiny range so the highlight
            // barely moves; it only shifts noticeably with deliberate tilts.
            let g = SharedOrbMotion.shared.gravity
            let target = SIMD2<Float>(
                min(0.35, max(-0.35, g.x * 0.45)),
                min(0.35, max(-0.35, -g.y * 0.40))
            )

            // Single-pole low-pass: alpha controls lag. Lower = snappier —
            // the highlight eases toward the new angle over a few hundred ms.
            let alpha: Float = 0.85
            tilt = tilt * alpha + target * (1.0 - alpha)
        }

        // --- Adaptive refresh -------------------------------------------------
        // A settled orb is nearly a still image: the smoke advects slowly.
        // Redrawing that 30x a second is almost pure waste, and this view is on
        // screen for as long as Passport is open, so the cost is sustained
        // rather than momentary. Drop the refresh rate while nothing is moving
        // and restore it the instant the user touches or tilts.
        let moving = isDraggingOrb
            || simd_length(rotVel) > 0.05
            || simd_length(tilt - lastTilt) > 0.0025
        lastTilt = tilt
        idleFrames = moving ? 0 : min(idleFrames + 1, 1000)
        let activeFPS = size <= 120 ? 24 : 30
        view.preferredFramesPerSecond = idleFrames > 45 ? (size <= 120 ? 14 : 20) : activeFPS

        if drawableSize == .zero { drawableSize = view.drawableSize }

        guard let volPipe = volumePipeline,
              let compPipe = compositePipeline,
              let sampler = volumeSampler,
              let volTex = volumeTarget(for: drawableSize),
              let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let buffer = commandQueue.makeCommandBuffer() else { return }

        struct Uniforms { var time: Float; var _pad: Float = 0; var tilt: SIMD2<Float>; var colorReveal: Float; var _pad2: Float = 0; var rot: SIMD2<Float> }
        let elapsed = Float(now - setupTime)
        let revealDuration: Float = 2.0
        var uniforms = Uniforms(
            time: Float(now),
            tilt: tilt,
            colorReveal: min(elapsed / revealDuration, 1.0),
            rot: rotCurrent
        )

        // --- Pass 1: volume at reduced resolution -----------------------------
        let volPass = MTLRenderPassDescriptor()
        volPass.colorAttachments[0].texture = volTex
        volPass.colorAttachments[0].loadAction = .clear
        volPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        volPass.colorAttachments[0].storeAction = .store

        if let ve = buffer.makeRenderCommandEncoder(descriptor: volPass) {
            ve.setRenderPipelineState(volPipe)
            ve.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 0)
            ve.setFragmentBytes(&orbRamp, length: MemoryLayout<SIMD4<Float>>.size * 3, index: 1)
            ve.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            ve.endEncoding()
        }

        // --- Pass 2: full-res glass over the sampled volume -------------------
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.setRenderPipelineState(compPipe)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 0)
        encoder.setFragmentBytes(&orbRamp, length: MemoryLayout<SIMD4<Float>>.size * 3, index: 1)
        encoder.setFragmentTexture(volTex, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        buffer.present(drawable)
        buffer.commit()
    }
}

// MARK: - OKLab palette
//
// The orb's colour is decided HERE, on the CPU, once per colour change — not
// per pixel. Averaging the top-3 archetype colours in linear RGB collapses
// toward brown (Crimson + Olive + Bronze averages to rust, and a dark multiple
// of rust is near-black mud). The palette is hue-spread by design, which is
// exactly why it averages badly in RGB. OKLab is perceptually uniform, so the
// same weighted average lands on a real hue, and scaling L there gives a dark
// VERSION of that hue instead of a brown.

private func srgbToLinear(_ c: Float) -> Float {
    c <= 0.04045 ? c / 12.92 : powf(max((c + 0.055) / 1.055, 0), 2.4)
}

private func linearToSrgb(_ c: Float) -> Float {
    c <= 0.0031308 ? c * 12.92 : 1.055 * powf(max(c, 0), 1.0 / 2.4) - 0.055
}

private func linearToOklab(_ c: SIMD3<Float>) -> SIMD3<Float> {
    let l = 0.4122214708 * c.x + 0.5363325363 * c.y + 0.0514459929 * c.z
    let m = 0.2119034982 * c.x + 0.6806995451 * c.y + 0.1073969566 * c.z
    let s = 0.0883024619 * c.x + 0.2817188376 * c.y + 0.6299787005 * c.z
    let lc = cbrtf(l), mc = cbrtf(m), sc = cbrtf(s)
    return SIMD3<Float>(
        0.2104542553 * lc + 0.7936177850 * mc - 0.0040720468 * sc,
        1.9779984951 * lc - 2.4285922050 * mc + 0.4505937099 * sc,
        0.0259040371 * lc + 0.7827717662 * mc - 0.8086757660 * sc
    )
}

private func oklabToLinear(_ lab: SIMD3<Float>) -> SIMD3<Float> {
    let lc = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z
    let mc = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z
    let sc = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z
    let l = lc * lc * lc, m = mc * mc * mc, s = sc * sc * sc
    return SIMD3<Float>(
         4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
    )
}

/// Weighted blend of the archetype colours in OKLCh — lightness, chroma and
/// hue averaged SEPARATELY.
///
/// Two things here are load-bearing. First, hue is averaged circularly and
/// chroma is averaged on its own, then recombined. Averaging `a`/`b` as a
/// vector (which is what a plain OKLab mean does) shrinks the radius whenever
/// the inputs disagree on hue, so the more distinct someone's archetypes are
/// the greyer their orb gets — desaturation dressed up as a blend, and the
/// direct cause of mud. Second, the weights are raised to a power before
/// normalising, so a 52/30/18 profile reads mostly as its dominant hue instead
/// of landing halfway between all three.
private func blendOklab(_ colors: [SIMD4<Float>], _ weights: [Float]) -> SIMD3<Float> {
    var lAcc: Float = 0, cAcc: Float = 0
    var hx: Float = 0, hy: Float = 0
    var wsum: Float = 0
    for (i, c) in colors.enumerated() {
        let raw = i < weights.count ? max(0, weights[i]) : 0
        guard raw > 0 else { continue }
        let w = powf(raw, 1.8)
        let lab = linearToOklab(SIMD3<Float>(srgbToLinear(c.x), srgbToLinear(c.y), srgbToLinear(c.z)))
        let chroma = sqrt(lab.y * lab.y + lab.z * lab.z)
        lAcc += lab.x * w
        cAcc += chroma * w
        // Circular mean, weighted by chroma too: a near-grey archetype should
        // not drag the hue, it has no hue worth speaking of.
        hx += lab.y * w
        hy += lab.z * w
        wsum += w
    }
    guard wsum > 0 else { return linearToOklab(SIMD3<Float>(0.32, 0.15, 0.17)) }
    let l = lAcc / wsum
    let c = cAcc / wsum
    let hLen = sqrt(hx * hx + hy * hy)
    guard hLen > 1e-5 else { return SIMD3<Float>(l, 0, 0) }
    return SIMD3<Float>(l, hx / hLen * c, hy / hLen * c)
}

/// Pull chroma in until the colour fits sRGB, keeping L and hue.
///
/// Clamping the three channels independently — the obvious thing, and what the
/// old code did — twists the hue instead of dulling it: a dark saturated red
/// lands on pure (x, 0, 0), which is why the deep stop kept coming out as
/// blood rather than as a dusky version of the orb's colour.
private func gamutClip(_ lab: SIMD3<Float>) -> SIMD3<Float> {
    func inGamut(_ t: Float) -> Bool {
        let lin = oklabToLinear(SIMD3<Float>(lab.x, lab.y * t, lab.z * t))
        return lin.min() >= -0.0015 && lin.max() <= 1.0015
    }
    if inGamut(1) { return lab }
    var lo: Float = 0, hi: Float = 1
    for _ in 0..<14 {
        let mid = (lo + hi) * 0.5
        if inGamut(mid) { lo = mid } else { hi = mid }
    }
    return SIMD3<Float>(lab.x, lab.y * lo, lab.z * lo)
}

/// Three value stops of ONE hue: deep pockets, body, hot lit wisps. Chroma is
/// scaled but never zeroed, so the dark stop stays a dark version of the colour.
private func makeOrbRamp(colors: [SIMD4<Float>], weights: [Float]) -> [SIMD4<Float>] {
    let lab = blendOklab(colors, weights)
    // Clamp the body lightness so a very dark or very pale archetype mix still
    // leaves room for a deep stop below it and a hot stop above it. The floor
    // is high because this orb lives on a cream page, not on black.
    let base = min(0.86, max(0.62, lab.x))
    let ab = SIMD2<Float>(lab.y, lab.z)

    func stop(_ l: Float, _ chroma: Float) -> SIMD4<Float> {
        let mapped = gamutClip(SIMD3<Float>(l, ab.x * chroma, ab.y * chroma))
        let lin = oklabToLinear(mapped)
        let s = SIMD3<Float>(linearToSrgb(lin.x), linearToSrgb(lin.y), linearToSrgb(lin.z))
        return SIMD4<Float>(min(1, max(0, s.x)), min(1, max(0, s.y)), min(1, max(0, s.z)), 1)
    }

    return [
        stop(base * 0.74, 0.52),   // deep — the pockets between wisps
        stop(base,        1.00),   // mid  — the body
        stop(0.97,        0.45)    // hot  — lit wisps, still tinted
    ]
}

// MARK: - Color helper

private extension Color {
    func toSIMD() -> SIMD4<Float> {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if ui.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return SIMD4<Float>(Float(r), Float(g), Float(b), Float(a))
        } else if let components = ui.cgColor.components, ui.cgColor.numberOfComponents >= 3 {
            return SIMD4<Float>(
                Float(components[0]),
                Float(components[1]),
                Float(components[2]),
                Float(components.count >= 4 ? components[3] : 1.0)
            )
        }
        return SIMD4<Float>(1.0, 1.0, 1.0, 1.0) // Fallback — white until real color loads
    }
}

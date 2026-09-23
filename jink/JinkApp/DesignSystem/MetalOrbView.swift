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

            float ang = u.time * 0.07;
            float2x2 swirl = float2x2(cos(ang),-sin(ang),sin(ang),cos(ang));
            // Contents run almost to the silhouette. A glass sphere's interior
            // is visible right up to the rim — fading it early is what made the
            // orb read as a soft cloud instead of something enclosed.
            float edgeFade = 1.0 - smoothstep(0.88, 0.995, r);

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

            // === LAYER 2: GLASS SHELL — REFRACTIVE RIM ===
            // The app background is near-white (#FAF7F1). A *bright* Fresnel rim
            // is therefore invisible against it and the silhouette dissolves,
            // which is what made the orb read as an airbrushed blob. Real glass
            // on a light ground reads the opposite way: the rim bends light away
            // from the eye and goes DARK, with the R/G/B bands separating at
            // slightly different radii to give the iridescent fringe.
            float ebb = 0.5 + 0.5 * sin(u.time * 1.0);

            float2 rimDir = normalize(uv + float2(0.001, 0.001));
            float litSide = clamp(dot(rimDir, normalize(L.xy)), -1.0, 1.0);

            // Per-channel rim bands, staggered so red turns down before blue.
            // Alpha is deliberately low and the ramp exponent high: a strong,
            // early-starting band stops being a refractive shell and becomes an
            // opaque bevel with a visible inner boundary against the smoke.
            float3 band = float3(smoothstep(0.900, 0.999, r),
                                 smoothstep(0.915, 1.000, r),
                                 smoothstep(0.930, 1.000, r));
            band = pow(band, float3(2.1));

            // Rim pigment stays IN the archetype family. The old version mixed
            // in a neutral grey, which is what read as a taupe ring sitting on
            // top of the orb rather than as the orb's own edge.
            float3 rimPigment = archCol * 0.42 + float3(0.020, 0.018, 0.030);
            float microNoise = noise(uv * 60.0 + u.time * 0.15) * 0.030;
            rimPigment += microNoise;

            float3 rimA = band * (0.62 - 0.16 * litSide) * (0.95 + 0.05 * ebb);
            rimA = clamp(rimA, 0.0, 0.80);
            float avgRim = (rimA.r + rimA.g + rimA.b) / 3.0;

            // === THIN-FILM IRIDESCENCE ===
            // Real dispersion, not just an R/G/B radius stagger — that stagger is
            // far too subtle to ever read as colour. This is the soap-film model:
            // path length through the shell grows toward the silhouette, so the
            // wavelength that constructively interferes sweeps through the
            // spectrum, giving the rainbow fringe.
            float rimT = clamp((r - 0.820) / 0.180, 0.0, 1.0);
            // Angular terms must be PERIODIC. Feeding atan2's theta in directly
            // puts a hue discontinuity at the +/-pi wrap, which showed up as a
            // hard seam at 9 o'clock. Sampling the noise on the unit circle and
            // using sin(theta) for the drift keeps the band continuous.
            float2 dir = normalize(uv + float2(0.0001, 0.0001));
            float filmPhase = rimT * 1.55
                            + 0.10 * noise(dir * 2.2 + float2(u.time * 0.04, 0.0))
                            + 0.10 * sin(atan2(dir.y, dir.x))
                            + 0.24;
            float3 irid = 0.5 + 0.5 * cos(6.28318 * (filmPhase + float3(0.0, 0.33, 0.67)));
            // Fringe lives in the outer band only, and fades at the very edge so
            // it doesn't fight the silhouette.
            float fringeMask = pow(rimT, 2.6) * (1.0 - smoothstep(0.985, 1.0, r));
            float3 iridCol = irid * fringeMask * (0.20 + 0.18 * clamp(litSide, 0.0, 1.0));

            // === LAYER 3: REFLECTION SHEET ===
            // The single strongest "this is glass" cue: a broad, hard-edged
            // window reflection sitting ON the surface, upper-left. Gaussians
            // alone look like a glow — the smoothstep gives it a defined border,
            // which is what separates a reflection from a light source.
            // Bent into a crescent that follows the curvature: the reflection of
            // a flat window on a sphere is never a straight blob, and that bend
            // is most of what sells the roundness.
            float2 sheetC = uv - float2(-0.33, 0.40) - u.tilt * 0.22;
            float sca = cos(-0.95), ssa = sin(-0.95);
            float2 sheetR = float2(sca * sheetC.x - ssa * sheetC.y,
                                   ssa * sheetC.x + sca * sheetC.y);
            sheetR.y += sheetR.x * sheetR.x * 0.45;      // curvature bend
            sheetR /= float2(0.40, 0.150);
            float sheet = smoothstep(0.22, 0.72, exp(-dot(sheetR, sheetR)));

            // Small companion catch-light, kept well clear of the main sheet —
            // when they touch they merge into a tadpole instead of reading as
            // two separate panes of a window.
            float2 sheet2C = (uv - float2(-0.63, -0.08) - u.tilt * 0.18) / float2(0.085, 0.130);
            float sheet2 = smoothstep(0.28, 0.82, exp(-dot(sheet2C, sheet2C))) * 0.45;

            float sheetAmt = clamp(sheet + sheet2, 0.0, 1.0) * (1.0 - smoothstep(0.86, 0.99, r));
            float3 sheetCol = float3(1.0, 0.995, 0.985);

            // === LAYER 4: TOTAL INTERNAL REFLECTION ARC ===
            // Thin bright arc just inside the rim, strongest opposite the key
            // light — light that entered the front face, hit the far wall and
            // came back. This is what makes the shell feel like it has a far side.
            float arc = pow(clamp(1.0 - abs(r - 0.900) / 0.075, 0.0, 1.0), 1.9);
            float away = clamp(-litSide, 0.0, 1.0);
            arc *= 0.34 + 0.66 * away;
            float3 arcCol = float3(1.0, 0.985, 0.955) * arc * 0.52;

            // Grazing highlight ON the rim itself, lit side. Glass catches the
            // key light at the silhouette too; without this the shell is dark
            // the whole way round and reads as a painted bevel.
            float rimSpec = pow(clamp(1.0 - abs(r - 0.955) / 0.045, 0.0, 1.0), 1.5)
                          * pow(clamp(litSide, 0.0, 1.0), 1.6);
            float3 rimSpecCol = float3(1.0, 0.99, 0.97) * rimSpec * 0.60;

            // === LAYER 5: CAUSTIC POOL ===
            // Light focused through the sphere and pooling on the inside of the
            // lower-right wall, opposite the highlight.
            float2 causC = (uv - float2(0.26, -0.52) - u.tilt * 0.14) / float2(0.40, 0.20);
            float caustic = exp(-dot(causC, causC) * 1.3) * (1.0 - smoothstep(0.80, 0.98, r));
            float3 causticCol = mix(float3(1.0), archCol, 0.45) * caustic * 0.34;

            // === GLASS BASE TINT ===
            // Raised from the old near-zero alpha: against a cream background the
            // body needs actual density or the sphere has no interior at all.
            float3 baseTint = mix(float3(0.90, 0.91, 0.94), archCol, 0.18);
            float baseAlpha = (0.11 + 0.03 * ebb) * (1.0 - avgRim * 0.5);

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

            // === BODY SHADE — applied to the interior only, BEFORE the surface
            // reflections go on. A transparent sphere has no matte dark side, so
            // this is a gentle depth gradient, not the old 0.34 terminator that
            // was crushing the bottom half into an opaque crescent.
            float lam = dot(norm, L);
            float shade = 0.80 + 0.26 * smoothstep(-0.35, 0.85, lam);
            // Radial falloff on top of the directional term. Without it the
            // interior is a flat wash of one colour and the sphere reads as a
            // disc no matter how good the rim is.
            shade *= 1.10 - 0.26 * smoothstep(0.15, 0.98, r);
            outCol *= shade;

            // Refractive rim — per-channel so the fringe survives compositing.
            outCol = outCol * (1.0 - rimA) + rimPigment * rimA;
            outA   = clamp(outA + avgRim * 0.92, 0.0, 1.0);

            outCol += iridCol;
            outA    = clamp(outA + fringeMask * 0.30, 0.0, 1.0);

            outCol += rimSpecCol;
            outA    = clamp(outA + rimSpec * 0.55, 0.0, 1.0);

            // Caustic pool (inside the glass, under the surface)
            outCol += causticCol;
            outA    = clamp(outA + caustic * 0.20, 0.0, 1.0);

            // Total internal reflection arc
            outCol += arcCol;
            outA    = clamp(outA + arc * 0.45, 0.0, 1.0);

            // Reflection sheet — ON the surface, so it overwrites rather than
            // adds. Additive would let the smoke show through the reflection and
            // it would stop reading as a solid surface.
            outCol = outCol * (1.0 - sheetAmt * 0.92) + sheetCol * (sheetAmt * 0.92);
            outA   = clamp(outA + sheetAmt * 0.85, 0.0, 1.0);

            // === SPECULAR HOTSPOT: tight, near-white, the brightest thing in
            // the render — added last so nothing dims it.
            float3 H = normalize(L + float3(0.0, 0.0, 1.0));
            float spec = pow(max(0.0, dot(norm, H)), 240.0);
            outCol += float3(1.0, 0.99, 0.96) * spec * 0.55;
            outA = clamp(outA + spec * 0.40, 0.0, 1.0);

            // Razor-sharp outer edge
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

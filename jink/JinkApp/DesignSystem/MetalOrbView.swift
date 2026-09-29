import SwiftUI
import UIKit
import Metal
import MetalKit
import CoreMotion

// MARK: - Shared device-motion source
// One CMMotionManager for every orb on screen, ref-counted so it stops the
// moment the last live orb pauses. 60Hz: the renderer smooths the signal, and
// a 30Hz feed under a 30fps draw loop aliased into visible steps on tilt.
final class SharedOrbMotion {
    static let shared = SharedOrbMotion()
    private let manager = CMMotionManager()
    /// Live orbs per requested rate. The feed runs at the highest rate any
    /// live orb asked for, so a lone small orb no longer pays for 60Hz.
    private var rates: [Int: Int] = [:]
    /// Latest gravity unit-vector. Read directly by each renderer's draw loop.
    private(set) var gravity = SIMD3<Float>(0, 0, 0)

    private init() {}

    func start(hz: Int = 60) {
        rates[hz, default: 0] += 1
        applyRate()
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let m = m else { return }
            self?.gravity = SIMD3<Float>(Float(m.gravity.x), Float(m.gravity.y), Float(m.gravity.z))
        }
    }

    func stop(hz: Int = 60) {
        if let n = rates[hz] { rates[hz] = n > 1 ? n - 1 : nil }
        if rates.isEmpty { manager.stopDeviceMotionUpdates() } else { applyRate() }
    }

    private func applyRate() {
        let hz = rates.keys.max() ?? 60
        manager.deviceMotionUpdateInterval = 1.0 / Double(hz)
    }
}

// MARK: - Snapshot handle
// ImageRenderer can't see Metal content, so a share card asks the live orb
// for its next frame instead. The screen owns one of these and hands it to
// the orb; the renderer copies the drawable on its next draw.
@MainActor
final class OrbSnapshotter {
    fileprivate weak var renderer: OrbRenderer?

    /// The orb's next frame, or nil if it isn't drawing (paused, off screen)
    /// within the timeout.
    func capture(timeout: TimeInterval = 1.0) async -> UIImage? {
        guard let renderer else { return nil }
        let wait = SnapshotWait()
        return await withCheckedContinuation { (cont: CheckedContinuation<UIImage?, Never>) in
            wait.cont = cont
            renderer.requestSnapshot { image in wait.finish(image) }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                wait.finish(nil)
            }
        }
    }
}

/// Resumes once: whichever of frame or timeout lands first.
@MainActor
private final class SnapshotWait {
    var cont: CheckedContinuation<UIImage?, Never>?
    func finish(_ image: UIImage?) {
        cont?.resume(returning: image)
        cont = nil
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
    /// Optional handle a screen uses to grab this orb's current frame.
    var snapshotter: OrbSnapshotter? = nil

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.framebufferOnly = false
        // Draw at 2x, not the phone's native 3x. The glass pass is full-res
        // and was ~9ms of GPU per frame on the 200pt orb; 2x cuts that by
        // about 45% for slightly softer edges. Every orb (map, Passport,
        // profiles, sheets) goes through this view, so this covers them all.
        view.autoResizeDrawable = false
        // The smoke is slow and organic — 30fps is indistinguishable from 60
        // and halves the draw cost. Tiny corner/sheet badges get even less.
        view.preferredFramesPerSecond = size <= 80 ? 10 : (size <= 120 ? 24 : 30)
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
        snapshotter?.renderer = context.coordinator
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.updateColors(colors, weights: weights)
        context.coordinator.setRotation(rotation, dragging: isDragging)
        uiView.isPaused = paused
        context.coordinator.setActive(!paused)
        snapshotter?.renderer = context.coordinator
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
    /// The pose the phone is being held in. Tilt is measured against this,
    /// not against "flat on a table", and it re-centres slowly.
    private var gravityRest = SIMD3<Float>(0, 0, 0)
    private var hasGravityRest = false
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
    private var lastDrawTime: Double = 0
    // Touch-driven sphere rotation (yaw, pitch) with inertia + idle settle
    private var rotCurrent = SIMD2<Float>(0, 0)
    private var rotTarget = SIMD2<Float>(0, 0)
    private var rotVel = SIMD2<Float>(0, 0)
    private var isDraggingOrb = false
    private var idleTime: Float = 0
    /// Waiting for the next frame as an image. Only touched on the main
    /// thread: MTKView draws on main, and completions hop back to it.
    private var snapshotRequests: [(UIImage?) -> Void] = []
    let size: CGFloat
    /// Badge-sized orbs draw at a few fps, so a 60Hz motion feed is wasted.
    private var isSmall: Bool { size <= 80 }
    private var motionHz: Int { isSmall ? 20 : 60 }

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
        if active { SharedOrbMotion.shared.start(hz: motionHz) }
        else { SharedOrbMotion.shared.stop(hz: motionHz) }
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
        // different part of it, so a small orb renders as a visibly DIFFERENT orb.
        float fbm3(float3 p, int oct){
            float v = 0.0, a = 0.5, norm = 0.0;
            for(int i=0;i<oct;i++){
                v += a * noise3(p); norm += a;
                p = p*2.03 + float3(1.7, 9.2, 3.3); a *= 0.5;
            }
            return v / norm;
        }
        // `fbm3` clusters tightly around 0.5. Stretch it to span [0,1] before
        // any threshold or ridge, or every sample lands on the same value and
        // the smoke renders as flat paint.
        float stretch(float v){ return saturate((v - 0.5) * 3.4 + 0.5); }

        // `tilt` is the smoothed device tilt, roughly [-1, 1] per axis, relative
        // to the pose the phone is being held in. It drives the key light, the
        // view ray (refraction + parallax) and the smoke's orientation.
        struct Uniforms { float time; float2 tilt; float colorReveal; float2 rot; };

        float3 rotateP(float3 n, float2 rot) {
            float cy = cos(rot.x), sy = sin(rot.x);
            float cx = cos(rot.y), sx = sin(rot.y);
            n = float3(cy*n.x - sy*n.z, n.y, sy*n.x + cy*n.z);
            return float3(n.x, cx*n.y - sx*n.z, sx*n.y + cx*n.z);
        }

        // Key light. Upper-left and in front, swung by tilt so the highlight
        // visibly travels across the ball as the phone moves.
        float3 keyLight(float2 tilt) {
            return normalize(float3(-0.42 + tilt.x * 0.70, 0.50 + tilt.y * 0.70, 0.78));
        }

        // The view ray. Tilting the phone tilts the ray, which moves both the
        // refraction and the parallax between near and far smoke.
        float3 viewDir(float2 tilt) {
            return normalize(float3(-tilt * 0.34, -1.0));
        }

        // PASS 1: the refracted volume, rendered at reduced resolution.
        //
        // Each pixel enters the ball at its surface point, BENDS by Snell's law
        // (glass, n = 1.45) and marches the chord to the far wall. That bend is
        // what a crystal ball does: the centre is magnified, and rays near the
        // limb swing inward and cross a long path of smoke, so the smoke is
        // compressed toward the edge instead of thinning out to a bare ring.
        //
        // `ramp` is THREE VALUE STOPS OF ONE HUE (deep, mid, hot), blended on the
        // CPU in OKLCh. The shader never sees archetypes.
        fragment float4 fragVolume(VertOut in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]],
                             constant float4  *ramp[[buffer(1)]]) {
            float2 uv = in.uv;
            float  r  = length(uv);
            // Keep evaluating just past the silhouette at the rim value. The
            // composite pass samples this texture bilinearly, and a hard zero
            // outside the disk would bleed a dark/empty ring into the edge.
            if (r > 0.995) { uv *= 0.995 / r; r = 0.995; }

            float3 N = float3(uv, sqrt(max(0.0, 1.0 - r*r)));

            float3 pale  = float3(0.96, 0.97, 0.99);
            float  inkT  = smoothstep(0.0, 1.0, u.colorReveal);
            float3 deepC = mix(pale, ramp[0].rgb, inkT);
            float3 midC  = mix(pale, ramp[1].rgb, inkT);
            float3 hotC  = mix(pale, ramp[2].rgb, inkT);

            float3 V  = viewDir(u.tilt);
            float3 R  = refract(V, N, 1.0 / 1.45);
            // Unit sphere, ray starting ON it: exit distance is -2 N.R.
            float  chord = max(0.08, -2.0 * dot(N, R));
            float  dt = chord / float(\(steps));
            float  jitter = noise(in.uv * 253.1) * dt;

            float3 L = keyLight(u.tilt);
            // Internal glow: a soft light source inside the smoke, offset
            // toward the key light. It gives the core its lit-from-within read.
            float3 glowP = float3(L.xy * 0.26, 0.10);

            // The smoke stays put in the world while the glass turns: tilt
            // counter-rotates the field. This is the parallax the eye reads.
            float2 fieldRot = u.rot + float2(-u.tilt.x * 0.55, u.tilt.y * 0.45);

            // Slow rigid swirl plus a breathing shear, so the interior churns
            // rather than scrolling as one flat texture.
            float swirl = u.time * 0.16;
            float3 flow = float3(0.0, u.time * 0.21, u.time * 0.13);

            float3 acc   = float3(0.0);
            float  trans = 1.0;

            for (int i = 0; i < \(steps); i++) {
                float t = float(i) * dt + jitter;
                if (t > chord) break;
                float3 pos = N + R * t;
                float  pl  = min(length(pos), 1.0);

                float3 q = rotateP(pos, fieldRot);
                float  sh = swirl + 0.55 * sin(u.time * 0.23 + pl * 3.1);
                float  cs = cos(sh), sn = sin(sh);
                q = float3(cs*q.x - sn*q.z, q.y, sn*q.x + cs*q.z);

                // Vector domain warp. A scalar offset only slides the field
                // diagonally, which reads as mottling rather than smoke.
                float3 wp = q * 1.55 + flow * 0.55;
                float3 warp = float3(noise3(wp),
                                     noise3(wp + float3(19.3,  7.1,  3.7)),
                                     noise3(wp + float3( 5.2, 23.9, 11.4))) - 0.5;
                float3 qw = q + warp * 1.05;

                // Anisotropic sampling stretches features into sheets and
                // tendrils instead of round lumps.
                float3 aniso = float3(3.0, 1.6, 3.0);
                float f1 = stretch(fbm3(qw * aniso + flow, \(volOct)));
                float f2 = stretch(fbm3(qw * aniso * 2.1 - flow * 1.3, \(volOct)));
                // Squared ridge: thin bright crests with real gaps between them.
                float ridge = 1.0 - abs(f2 * 2.0 - 1.0);
                ridge *= ridge;
                float wisp = smoothstep(0.26, 0.80, f1 * (0.25 + 1.00 * ridge));

                // Dense core, wispy all the way out. The only fade is right at
                // the wall, so the whole ball reads as full of smoke. The haze
                // is the coloured medium the wisps float in: it fills the gaps
                // so no part of the ball reads as empty page.
                float core = 1.0 - pl * pl;
                float haze = (0.20 + 0.80 * f1) * (0.10 + 0.50 * core);
                float wD   = wisp * (0.85 + 1.10 * core);
                float d = (wD + haze) * smoothstep(1.0, 0.955, pl);
                if (d <= 0.002) continue;

                // Lighting. `sunT` is the analytic path length from this sample
                // to the wall along the key light: samples deep behind the core
                // are shadowed, samples near the lit face glow.
                float bL   = dot(pos, L);
                float sunT = -bL + sqrt(max(0.0, bL*bL - dot(pos,pos) + 1.0));
                float lit  = exp(-sunT * 1.9);
                float3 toG = glowP - pos;
                float  g2  = dot(toG, toG);
                float  glow = 1.0 / (1.0 + g2 * 7.0);
                float  lum = lit * 0.90 + glow * 0.80;

                // Haze stays in the deep-to-body range, wisps run body-to-hot.
                // That split is the contrast that reads as smoke with depth
                // rather than a uniformly tinted fluid.
                float3 hazeCol = mix(deepC * 0.80, midC, smoothstep(0.20, 0.95, lum));
                float3 wispCol = mix(midC, hotC, smoothstep(0.25, 1.00, lum));
                wispCol = mix(deepC, wispCol, 0.55 + 0.45 * lit);
                float3 col = mix(hazeCol, wispCol, wD / (wD + haze + 1e-4));

                // Self-limiting front-to-back compositing: the same step opacity
                // drives accumulation and transmittance, so raising density makes
                // the smoke thicker, never overexposed.
                float a = 1.0 - exp(-d * 2.8 * dt);
                acc   += trans * col * a;
                trans *= (1.0 - a);
                if (trans < 0.015) break;
            }

            float volAlpha = saturate(1.0 - trans);
            return float4(acc, volAlpha);
        }

        // PASS 2: full resolution. The refracted smoke from pass 1, under a
        // clear glass surface: Fresnel reflection, specular, a secondary
        // reflection and a thin iridescent edge. Nothing in here darkens: clear
        // glass on a light page has no dark outline.
        fragment float4 fragComposite(VertOut in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]],
                             constant float4  *ramp[[buffer(1)]],
                             texture2d<float> volTex [[texture(0)]],
                             sampler volSamp [[sampler(0)]]) {
            float2 uv = in.uv;
            float  r  = length(uv);
            float  aa = max(fwidth(r), 1e-4);
            float  edgeAlpha = saturate((1.0 - r) / aa);
            if (edgeAlpha <= 0.0) return float4(0);

            float  rc = min(r, 0.9999);
            float3 N  = float3(uv * (rc / max(r, 1e-4)), sqrt(max(0.0, 1.0 - rc*rc)));
            float3 V  = viewDir(u.tilt);
            float3 L  = keyLight(u.tilt);
            float  NdV = saturate(-dot(N, V));

            // Four taps, half a texel out on each diagonal: a tent filter that
            // hides the march's per-pixel jitter.
            float2 texel = 0.75 / float2(volTex.get_width(), volTex.get_height());
            float2 suv = float2(uv.x, -uv.y) * 0.5 + 0.5;
            float4 vol = (volTex.sample(volSamp, suv + texel * float2(-1.0, -1.0))
                        + volTex.sample(volSamp, suv + texel * float2( 1.0, -1.0))
                        + volTex.sample(volSamp, suv + texel * float2(-1.0,  1.0))
                        + volTex.sample(volSamp, suv + texel * float2( 1.0,  1.0))) * 0.25;

            // A faint clear-glass floor so any thin patch still reads as glass,
            // not as a hole. White, not grey: grey is what made a dark ring.
            float3 col = vol.rgb + float3(0.97, 0.98, 1.0) * 0.06 * (1.0 - vol.a);
            float  a   = vol.a + 0.06 * (1.0 - vol.a);

            // --- Fresnel reflection of a soft studio environment -------------
            // Schlick, n = 1.45. The environment is brighter above than below,
            // so the rim is a bright lip that fades toward the bottom rather
            // than a uniform halo.
            float  F   = 0.035 + 0.965 * pow(1.0 - NdV, 5.0);
            float3 Rf  = reflect(V, N);
            float  sky = smoothstep(-0.6, 0.9, Rf.y + u.tilt.y * 0.35);
            float3 env = mix(float3(0.80, 0.82, 0.86), float3(1.0, 1.0, 1.0), sky);
            float  Fr  = saturate(F * 1.25);
            col = col * (1.0 - Fr) + env * Fr;
            a   = a * (1.0 - Fr) + Fr;

            // --- Iridescent fringe ------------------------------------------
            // Thin-film colour where the glass is grazing, broken into arcs by
            // angle and nudged by tilt so it shimmers as the phone moves. Kept
            // light: it tints the bright rim, it is not a coloured ring.
            float2 dir = uv / max(r, 1e-4);
            float rimT = smoothstep(0.80, 0.985, r) * (1.0 - smoothstep(0.985, 1.0, r));
            float phase = rimT * 1.2 + 0.18 * sin(atan2(dir.y, dir.x) * 2.0 + u.time * 0.25)
                        + dot(dir, u.tilt) * 0.30 + 0.15;
            float3 irid = 0.5 + 0.5 * cos(6.28318 * (phase + float3(0.0, 0.33, 0.67)));
            float arcs = 0.35 + 0.65 * smoothstep(0.35, 0.75, noise(dir * 1.8 + float2(u.time * 0.03, 0.0)));
            float3 fringe = (irid - 0.5) * rimT * arcs * 0.20;
            col += fringe * a;

            // Chromatic edge: the rim splits very slightly, blue inside and
            // warm outside, like the dispersion at the edge of a real lens.
            float edgeR = exp(-pow((r - 0.990) / 0.010, 2.0));
            float edgeB = exp(-pow((r - 0.972) / 0.012, 2.0));
            float litSide = saturate(dot(dir, normalize(L.xy + float2(1e-4))) * 0.5 + 0.5);
            float3 edge = float3(1.0, 0.97, 0.94) * edgeR * (0.35 + 0.55 * litSide)
                        + float3(0.80, 0.90, 1.0) * edgeB * 0.22;
            col = col + edge * (1.0 - col * 0.5);
            a   = saturate(a + (edgeR * 0.5 + edgeB * 0.15));

            // --- Specular -----------------------------------------------------
            // A tight hot spot plus a broader sheen, both following the key.
            float3 H   = normalize(L - V);
            float  NdH = saturate(dot(N, H));
            float  spec = smoothstep(0.9972, 0.9994, NdH) * 0.95 + pow(NdH, 500.0) * 0.45 + pow(NdH, 48.0) * 0.16;

            // Window reflection: a curved pane near the key light. The curve
            // follows the sphere, which sells the roundness more than a blob.
            float2 lc  = L.xy * 0.62 + float2(0.05, -0.10);
            float  ca = cos(-0.95), sa = sin(-0.95);
            float2 sc  = uv - lc;
            float2 sr  = float2(ca*sc.x - sa*sc.y, sa*sc.x + ca*sc.y);
            sr.y += sr.x * sr.x * 0.55;
            sr /= float2(0.26, 0.045);
            float pane = smoothstep(0.25, 0.85, exp(-dot(sr, sr))) * 0.42
                       * (1.0 - smoothstep(0.88, 0.99, r));

            // Secondary reflection: light that crossed the ball and focused on
            // the far wall, opposite the key. Tinted by the smoke it passed
            // through, which is what makes it read as a marble, not a bubble.
            float3 Ls  = normalize(float3(-L.x, -L.y, 0.30));
            float  sec = pow(saturate(dot(N, Ls)), 9.0) * smoothstep(0.45, 0.93, r)
                       * (1.0 - smoothstep(0.95, 1.0, r));
            float3 hotC = mix(float3(0.96, 0.97, 0.99), ramp[2].rgb, smoothstep(0.0, 1.0, u.colorReveal));
            col += mix(hotC, float3(1.0), 0.35) * sec * 0.42;

            float hl = saturate(spec + pane);
            col = col * (1.0 - hl) + float3(1.0, 0.995, 0.985) * hl;
            a   = saturate(a * (1.0 - hl) + hl);

            col = min(col, float3(a));   // keep it valid premultiplied
            return float4(col * edgeAlpha, a * edgeAlpha);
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

    /// Cap on drawable pixels per point. See `makeUIView`.
    private static let maxDrawScale: CGFloat = 2

    func draw(in view: MTKView) {
        let scale = min(OrbRenderer.maxDrawScale, view.window?.screen.scale ?? OrbRenderer.maxDrawScale)
        let wanted = CGSize(width: (view.bounds.width * scale).rounded(),
                            height: (view.bounds.height * scale).rounded())
        if wanted.width > 0, wanted.height > 0, view.drawableSize != wanted {
            view.drawableSize = wanted
            drawableSize = wanted
        }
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
            // Tilt RELATIVE to the pose the phone is held in.
            //
            // This used to read absolute gravity, scaled and clamped to +/-0.35.
            // Held at a normal reading angle g.y is about -0.75, so the pitch
            // axis already sat at 0.30 of its 0.35 clamp: tilting one way hit
            // the wall, tilting the other barely moved. Downstream the shader
            // then multiplied tilt by 0.22-0.25, so the whole response was under
            // a tenth of the orb's radius. Now: deviation from a slowly
            // re-centring rest pose, a real gain, and a soft (tanh) limit.
            let g = SharedOrbMotion.shared.gravity
            if simd_length(g) > 0.5 {
                if !hasGravityRest { gravityRest = g; hasGravityRest = true }
                // ~3s re-centre: a held tilt reads fully, then eases home, so
                // the orb stays centred whatever angle the phone lives at.
                gravityRest += (g - gravityRest) * (1 - exp(-dt / 3.0))
            }
            let dg = hasGravityRest ? g - gravityRest : SIMD3<Float>(0, 0, 0)
            let gain: Float = 2.4
            let target = SIMD2<Float>(tanhf(dg.x * gain), tanhf(-dg.y * gain))

            // Frame-rate-independent critically-smoothed follow (~90ms), so
            // the response is the same at 20fps idle and 60fps drag.
            tilt += (target - tilt) * (1 - exp(-dt / 0.09))
        }

        // --- Adaptive refresh -------------------------------------------------
        // A settled orb is nearly a still image: the smoke advects slowly.
        // Redrawing that 30x a second is almost pure waste, and this view is on
        // screen for as long as Passport is open, so the cost is sustained
        // rather than momentary. Drop the refresh rate while nothing is moving
        // and restore it the instant the user touches or tilts.
        let moving = isDraggingOrb
            || simd_length(rotVel) > 0.05
            || simd_length(tilt - lastTilt) > 0.003
        lastTilt = tilt
        idleFrames = moving ? 0 : min(idleFrames + 1, 1000)
        // Tilt and drag now move the highlight, the refraction and the smoke
        // itself, so they get a smooth rate while they happen. The smoke alone
        // drifts slowly and keeps the cheaper rates.
        // Badge-sized orbs (map, sheets) are a few dozen points wide: 10fps
        // reads the same and idle drops to 5.
        if isSmall {
            view.preferredFramesPerSecond = moving ? 15 : (idleFrames > 30 ? 5 : 10)
        } else {
            let activeFPS = moving ? (size <= 120 ? 30 : 60) : (size <= 120 ? 24 : 30)
            // The 200pt hero orb costs ~9ms of fragment time per frame, so a
            // settled one drops to 12fps after a few seconds instead of 20.
            view.preferredFramesPerSecond = idleFrames > 45 ? (size <= 120 ? 14 : 12) : activeFPS
        }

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

        if !snapshotRequests.isEmpty {
            copyForSnapshot(drawable.texture, in: buffer)
        }

        buffer.present(drawable)
        buffer.commit()
    }

    // MARK: Snapshot

    func requestSnapshot(_ completion: @escaping (UIImage?) -> Void) {
        snapshotRequests.append(completion)
    }

    /// Blits this frame into a CPU-readable texture and turns it into an
    /// image once the GPU is done. The composite pass writes premultiplied
    /// BGRA (blend source factor .one), which is what the bitmap expects.
    private func copyForSnapshot(_ source: MTLTexture, in buffer: MTLCommandBuffer) {
        let requests = snapshotRequests
        snapshotRequests = []

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: source.pixelFormat, width: source.width, height: source.height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard source.pixelFormat == .bgra8Unorm || source.pixelFormat == .bgra8Unorm_srgb,
              let copy = device.makeTexture(descriptor: desc),
              let blit = buffer.makeBlitCommandEncoder() else {
            requests.forEach { $0(nil) }
            return
        }
        blit.copy(from: source, to: copy)
        blit.endEncoding()

        buffer.addCompletedHandler { @Sendable _ in
            let image = Self.image(from: copy)
            DispatchQueue.main.async { requests.forEach { $0(image) } }
        }
    }

    nonisolated private static func image(from texture: MTLTexture) -> UIImage? {
        let width = texture.width, height = texture.height
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        texture.getBytes(&bytes, bytesPerRow: bytesPerRow,
                         from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                               decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return UIImage(cgImage: cg)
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

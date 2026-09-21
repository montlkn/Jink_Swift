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
    private var pipelineState: MTLRenderPipelineState?
    // Shared across ALL orb instances so smoke state is identical on every screen
    private static let sharedStartTime: Date = Date()
    private var orbColors: [SIMD4<Float>] = []
    private var orbWeights: [Float] = [0.6, 0.3, 0.1]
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
        self.orbColors = colors.prefix(3).map { $0.toSIMD() }
        while self.orbColors.count < 3 {
            self.orbColors.append(SIMD4<Float>(1, 1, 1, 1))
        }
        self.orbWeights = Array(weights.prefix(3))
        while self.orbWeights.count < 3 { self.orbWeights.append(0) }
        self.setupTime = Date().timeIntervalSince(OrbRenderer.sharedStartTime)
        buildPipeline(view: view)
    }

    func setRotation(_ target: SIMD2<Float>, dragging: Bool) {
        rotTarget = target
        isDraggingOrb = dragging
    }

    func updateColors(_ colors: [Color], weights: [Float]) {
        orbColors = colors.prefix(3).map { $0.toSIMD() }
        while orbColors.count < 3 { orbColors.append(SIMD4<Float>(1, 1, 1, 1)) }
        orbWeights = Array(weights.prefix(3))
        while orbWeights.count < 3 { orbWeights.append(0) }
    }

    private func buildPipeline(view: MTKView) {
        guard let device = device else { return }

        // Size-adaptive noise detail. The volumetric smoke is the per-pixel
        // cost; a 56pt corner badge can't show the top fbm octaves the 260pt
        // hero orb needs, so we compile fewer octaves into the small ones.
        let baseOct = size >= 160 ? 3 : 2       // shell base octaves
        let frontOct = size >= 160 ? 5 : 4      // front-tendril octaves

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
        float fbm(float2 p, int oct){
            float v=0.,a=0.5;
            for(int i=0;i<oct;i++){v+=a*noise(p);p*=2.1;a*=0.5;}
            return v;
        }

        struct Uniforms { float time; float2 tilt; float colorReveal; float2 rot; };

        // Rotate a sphere normal by touch yaw/pitch (scaled per depth shell
        // for parallax). Yaw around Y, pitch around X.
        float3 rotateN(float3 n, float2 rot, float par) {
            float cy = cos(rot.x * par), sy = sin(rot.x * par);
            float cx = cos(rot.y * par), sx = sin(rot.y * par);
            n = float3(cy*n.x - sy*n.z, n.y, sy*n.x + cy*n.z);
            return float3(n.x, cx*n.y - sx*n.z, sx*n.y + cx*n.z);
        }

        fragment float4 frag(VertOut in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]],
                             constant float4  *col[[buffer(1)]],
                             constant float   *w  [[buffer(2)]]) {
            float2 uv = in.uv;
            float  r  = length(uv);
            if(r > 1.0) return float4(0);

            float  z    = sqrt(max(0.0, 1.0 - r*r));
            float3 norm = normalize(float3(uv, z));

            // Off-axis light, upper-left — gives a real lit side / dark side.
            // Tilt is clamped to ±0.08 upstream, so it needs a big multiplier
            // here for the highlight/terminator to visibly track the gyro.
            float3 L = normalize(float3(-0.45 + u.tilt.x*3.0, 0.55 + u.tilt.y*2.5, 0.62));

            float ang = u.time * 0.07;
            float2x2 swirl = float2x2(cos(ang),-sin(ang),sin(ang),cos(ang));
            // Contents run almost to the silhouette. A glass sphere's interior
            // is visible right up to the rim — fading it early is what made the
            // orb read as a soft cloud instead of something enclosed.
            float edgeFade = 1.0 - smoothstep(0.88, 0.995, r);

            // Archetype base color with ink-in-water reveal
            float3 archCol = col[0].rgb*w[0] + col[1].rgb*w[1] + col[2].rgb*w[2];
            float inkT = smoothstep(0.0, 1.0, u.colorReveal);
            archCol = mix(float3(0.96, 0.97, 0.99), archCol, inkT);
            float archLuma = dot(archCol, float3(0.299, 0.587, 0.114));

            // === VOLUMETRIC SMOKE: three depth shells, composited back → front.
            // Depth cues per shell: deeper = more refraction warp, fewer FBM
            // octaves + softer threshold (blur), darker + desaturated, and a
            // smaller rotation multiplier so touch-drag produces parallax.
            float3 smokePre = float3(0);   // premultiplied
            float  smokeAlpha = 0.0;
            for (int i = 0; i < 3; i++) {
                float fi      = float(i);
                float refrAmt = (i==0) ? 0.58 : ((i==1) ? 0.42 : 0.26);
                float par     = (i==0) ? 0.70 : ((i==1) ? 1.00 : 1.30);

                float2 ruv = uv * (1.0 - refrAmt * (1.0 - z));
                float3 n = normalize(float3(ruv, sqrt(max(0.001, 1.0 - dot(ruv, ruv)))));
                n = rotateN(n, u.rot, par);

                float2 sp = swirl * (n.xy * 0.75 + float2(n.z * 0.20));
                sp += u.tilt * (0.20 + 0.20 * par) + float2(3.7, 1.3) * fi;

                int oct = \(baseOct) + i;   // back = blurry, front = crisp
                float2 q = float2(fbm(sp*2.0 + float2(0.0, u.time*0.11), oct),
                                  fbm(sp*2.0 + float2(5.2, u.time*0.09), oct));
                float raw = fbm(sp*1.4 + 3.0*q + u.time*(0.03 + 0.015*fi), oct + 1);

                // Threshold width doubles as blur: wide for back, tight for front
                float hi = (i==0) ? 0.78 : ((i==1) ? 0.60 : 0.47);
                float d  = smoothstep(0.30, hi, raw);

                // Depth lighting: light attenuates into the volume
                float bright = (i==0) ? 0.42 : ((i==1) ? 0.80 : 1.10);
                float sat    = (i==0) ? 0.55 : ((i==1) ? 0.95 : 1.30);
                float3 lc = saturate(mix(float3(archLuma), archCol, sat)) * bright;

                float a = d * edgeFade * ((i==2) ? 0.70 : 0.55);
                smokePre   = smokePre * (1.0 - a) + lc * a;
                smokeAlpha = smokeAlpha * (1.0 - a) + a;
            }

            // === FRONT-MOST TENDRILS: sharpest layer, fastest parallax,
            // rides right under the glass surface (least refraction).
            // Tinted with the archetype blend (brightened) instead of pure
            // white so the orb never reads as smoke-colored-white.
            float2 wruv = uv * (1.0 - 0.18 * (1.0 - z));
            float3 wn = normalize(float3(wruv, sqrt(max(0.001, 1.0 - dot(wruv, wruv)))));
            wn = rotateN(wn, u.rot, 1.45);
            float2 wsp = swirl * (wn.xy * 1.1 + float2(wn.z * 0.2));
            wsp += u.tilt * 0.16 + float2(7.7, 3.1);
            float2 wq = float2(fbm(wsp*2.5 + float2(0.0, u.time*0.07), \(baseOct)),
                               fbm(wsp*2.5 + float2(4.1, u.time*0.06), \(baseOct)));
            float whiteRaw = fbm(wsp*1.8 + 3.5*wq + u.time*0.045, \(frontOct));
            float whiteDensity = pow(clamp((whiteRaw - 0.34) / 0.28, 0.0, 1.0), 1.2);
            float wa = whiteDensity * edgeFade * 0.42;
            float3 frontTint = saturate(mix(float3(archLuma), archCol, 1.35)) * 1.25;
            smokePre   = smokePre * (1.0 - wa) + frontTint * wa;
            smokeAlpha = smokeAlpha * (1.0 - wa) + wa;
            smokeAlpha = clamp(smokeAlpha, 0.0, 0.92);
            float3 smokeCol = smokePre; // premultiplied by smokeAlpha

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
            float3 outCol = baseTint * baseAlpha;
            float  outA   = baseAlpha;

            // Smoke wisps (smokeCol is premultiplied by smokeAlpha)
            outCol = outCol * (1.0 - smokeAlpha) + smokeCol;
            outA   = clamp(outA + smokeAlpha * 0.95, 0.0, 1.0);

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
              let fragFn = lib.makeFunction(name: "frag") else {
            print("[MetalOrb] Shader compile failed")
            return
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertFn
        desc.fragmentFunction = fragFn
        desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        pipelineState = try? device.makeRenderPipelineState(descriptor: desc)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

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

        guard let pipeline = pipelineState,
              let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let buffer = commandQueue.makeCommandBuffer() else { return }

        // Transparent clear — must be set on descriptor directly
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }

        struct Uniforms { var time: Float; var _pad: Float = 0; var tilt: SIMD2<Float>; var colorReveal: Float; var _pad2: Float = 0; var rot: SIMD2<Float> }
        let elapsed = Float(now - setupTime)
        let revealDuration: Float = 2.0
        var uniforms = Uniforms(
            time: Float(now),
            tilt: tilt,
            colorReveal: min(elapsed / revealDuration, 1.0),
            rot: rotCurrent
        )

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 0)
        encoder.setFragmentBytes(&orbColors, length: MemoryLayout<SIMD4<Float>>.size * 3, index: 1)
        encoder.setFragmentBytes(&orbWeights, length: MemoryLayout<Float>.size * 3, index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        buffer.present(drawable)
        buffer.commit()
    }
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

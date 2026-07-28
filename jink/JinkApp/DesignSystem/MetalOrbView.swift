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
            float edgeFade = 1.0 - smoothstep(0.65, 0.95, r);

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

            // === LAYER 2: CLEAR GLASS SHELL with CHROMATIC ABERRATION ===
            float ebb = 0.5 + 0.5 * sin(u.time * 1.0);

            // Lower exponents = the Fresnel band reaches further inward from the
            // silhouette, so the shell reads as thick glass rather than a thin
            // film. Keep the R<G<B spread — that's what gives the chromatic edge.
            float fresnelR = pow(1.0 - z, 1.2);
            float fresnelG = pow(1.0 - z, 1.5);
            float fresnelB = pow(1.0 - z, 1.9);
            float3 chromFresnel = float3(fresnelR, fresnelG, fresnelB);

            float3 glassCol = float3(0.97, 0.98, 1.0) * (1.0 + chromFresnel * 0.4);
            float microNoise = noise(uv * 60.0 + u.time * 0.15) * 0.025;
            glassCol += microNoise * max(fresnelR, fresnelB);

            float avgFresnel = (fresnelR + fresnelG + fresnelB) / 3.0;
            // Multiplier trimmed as the exponents dropped: a wider Fresnel band
            // raises avgFresnel everywhere, so without this the shell thickens
            // but also hazes over the clear centre.
            float glassAlpha = avgFresnel * (0.42 + 0.10 * ebb);
            // Fresnel rim brightens on the lit side, dims opposite — lighting,
            // not a symmetric vignette
            float2 rimDir = normalize(uv + float2(0.001, 0.001));
            float litSide = clamp(dot(rimDir, normalize(L.xy)), -1.0, 1.0);
            glassAlpha *= 0.55 + 0.45 * litSide;
            glassAlpha = clamp(glassAlpha, 0.0, 0.70);

            // === LAYER 3: GYRO-REACTIVE ENVIRONMENT REFLECTION ===
            float2 reflectUV = norm.xy * 0.5 + u.tilt * 0.55;
            float envHighlight = exp(-dot(reflectUV - float2(0.15, 0.25), reflectUV - float2(0.15, 0.25)) * 1.8);
            float2 reflUV2 = norm.xy * 0.5 + u.tilt * 0.35 + float2(0.3, -0.2);
            float envHighlight2 = exp(-dot(reflUV2, reflUV2) * 3.0) * 0.4;
            float3 envCol = float3(1.0, 0.99, 0.96) * (envHighlight + envHighlight2) * 0.18;

            // === LAYER 4: WHITE RIM BACKLIGHT (directly follows gyro) ===
            float2 rimLightPos = normalize(float2(u.tilt.x, u.tilt.y) + float2(0.001, 0.001));
            float2 pixelRimDir = normalize(uv + float2(0.001, 0.001));
            float rimAlign = dot(pixelRimDir, rimLightPos);
            float rimBright = pow(max(0.0, rimAlign), 4.0);
            float rimEdge = smoothstep(0.65, 0.95, r);
            float rimLight = rimBright * rimEdge * 0.14;
            float3 rimCol = float3(1.0, 0.99, 0.97) * rimLight;

            // === LAYER 5: SPECULAR CAUSTIC (moves with tilt) ===
            float2 specPos = float2(-0.25 + u.tilt.x * 0.35, 0.30 + u.tilt.y * 0.35);
            float specDist = length(uv - specPos);
            float specular = exp(-specDist * specDist * 5.0) * 0.07;
            float3 specColor = float3(1.0, 0.98, 0.94) * specular;

            // === GLASS BASE TINT ===
            float3 baseTint = float3(0.93, 0.94, 0.96);
            float baseAlpha = (0.06 + 0.03 * ebb) * (1.0 - avgFresnel * 0.5);

            // === COMPOSITE ===
            float3 outCol = baseTint * baseAlpha;
            float  outA   = baseAlpha;

            // Smoke wisps (smokeCol is premultiplied by smokeAlpha)
            outCol = outCol * (1.0 - smokeAlpha) + smokeCol;
            outA   = clamp(outA + smokeAlpha * 0.95, 0.0, 1.0);

            // Chromatic glass Fresnel rim
            outCol = outCol * (1.0 - glassAlpha) + glassCol * glassAlpha;
            outA   = clamp(outA + glassAlpha, 0.0, 1.0);

            // Environment reflections
            outCol += envCol * smoothstep(0.95, 0.3, r);

            // White rim backlight
            outCol += rimCol;
            outA = clamp(outA + rimLight * 0.5, 0.0, 1.0);

            // Specular caustic
            outCol += specColor * smoothstep(0.9, 0.4, r);

            // === DIRECTIONAL SHADE: real terminator + dark crescent opposite
            // the light. Applied to the whole composite so glass, smoke and
            // rim all share one light — this is what makes it read as a sphere.
            float lam = dot(norm, L);
            float shade = 0.34 + 0.66 * smoothstep(-0.15, 0.80, lam);
            outCol *= shade;

            // === SPECULAR HOTSPOT: tight, near-white, the brightest thing in
            // the render — added after the shade so nothing dims it.
            float3 H = normalize(L + float3(0.0, 0.0, 1.0));
            float spec = pow(max(0.0, dot(norm, H)), 240.0);
            outCol += float3(1.0, 0.99, 0.96) * spec * 0.5;
            outA = clamp(outA + spec * 0.35, 0.0, 1.0);

            // Razor-sharp outer edge
            float edgeAlpha = smoothstep(1.0, 0.99, r);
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

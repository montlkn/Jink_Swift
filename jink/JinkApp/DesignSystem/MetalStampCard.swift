import SwiftUI
import UIKit
import Metal
import MetalKit
import CoreMotion

// MARK: - Metal Stamp Card (SwiftUI wrapper)

struct MetalStampCard: UIViewRepresentable {
    let rarity: Int   // 0=common, 1=rare, 2=epic, 3=legendary
    let crestType: Int // 0-7
    let size: CGSize
    let isBack: Bool

    init(rarity: Int, crestType: Int, size: CGSize, isBack: Bool = false) {
        self.rarity = rarity
        self.crestType = crestType
        self.size = size
        self.isBack = isBack
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.layer.isOpaque = false
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.isUserInteractionEnabled = false

        if let device = view.device {
            context.coordinator.setup(device: device, view: view)
        }
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.rarity = rarity
        context.coordinator.crestType = crestType
        context.coordinator.isBack = isBack
    }

    func makeCoordinator() -> StampCardRenderer {
        StampCardRenderer(rarity: rarity, crestType: crestType, isBack: isBack)
    }
}

// MARK: - Renderer

final class StampCardRenderer: NSObject, MTKViewDelegate {
    private var device: MTLDevice!
    private var commandQueue: MTLCommandQueue!
    private var pipelineState: MTLRenderPipelineState?
    private static let sharedStartTime: Date = Date()
    private let motionManager = CMMotionManager()
    private var tilt = SIMD2<Float>(0, 0)
    var rarity: Int
    var crestType: Int
    var isBack: Bool

    init(rarity: Int, crestType: Int, isBack: Bool = false) {
        self.rarity = rarity
        self.crestType = crestType
        self.isBack = isBack
        super.init()
        startMotion()
    }

    deinit { motionManager.stopDeviceMotionUpdates() }

    private func startMotion() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionManager.startDeviceMotionUpdates()
    }

    func setup(device: MTLDevice, view: MTKView) {
        self.device = device
        self.commandQueue = device.makeCommandQueue()
        buildPipeline(view: view)
    }

    private func buildPipeline(view: MTKView) {
        guard let device = device else { return }

        let src = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertOut { float4 pos [[position]]; float2 uv; };

        vertex VertOut vert(uint vid [[vertex_id]]) {
            float2 pos[4] = {float2(-1,-1),float2(1,-1),float2(-1,1),float2(1,1)};
            VertOut o; o.pos = float4(pos[vid],0,1); 
            o.uv = pos[vid]; 
            return o;
        }

        float hash2(float2 p){ p=fract(p*float2(127.1,311.7)); p+=dot(p,p+19.19); return fract(p.x*p.y); }
        float noise2(float2 p){
            float2 i=floor(p),f=fract(p),u=f*f*(3.0-2.0*f);
            return mix(mix(hash2(i),hash2(i+float2(1,0)),u.x),
                       mix(hash2(i+float2(0,1)),hash2(i+float2(1,1)),u.x),u.y);
        }
        float fbm2(float2 p, int oct) {
            float v=0.,a=0.5;
            for(int i=0;i<oct;i++){v+=a*noise2(p);p*=2.1;a*=0.5;}
            return v;
        }

        struct alignas(16) CardUniforms { 
            float time;
            float pad0;
            float2 tilt;
            int rarity;
            int crestType;
            int isBack;
            int pad1;
        };

        float2x2 rotX(float a) { float c=cos(a),s=sin(a); return float2x2(c,-s,s,c); }
        float2x2 rotY(float a) { float c=cos(a),s=sin(a); return float2x2(c,-s,s,c); }

        float sdBox(float2 p, float2 b) { float2 d=abs(p)-b; return length(max(d,0.0))+min(max(d.x,d.y),0.0); }
        float sdCircle(float2 p, float r) { return length(p)-r; }
        float sdTriangle(float2 p, float2 a, float2 b, float2 c) {
            float2 e0=b-a, e1=c-b, e2=a-c;
            float2 v0=p-a, v1=p-b, v2=p-c;
            float2 pq0=v0-e0*clamp(dot(v0,e0)/dot(e0,e0),0.0,1.0);
            float2 pq1=v1-e1*clamp(dot(v1,e1)/dot(e1,e1),0.0,1.0);
            float2 pq2=v2-e2*clamp(dot(v2,e2)/dot(e2,e2),0.0,1.0);
            float s=sign(e0.x*e2.y-e0.y*e2.x);
            float2 d=min(min(float2(dot(pq0,pq0),s*(v0.x*e0.y-v0.y*e0.x)),
                             float2(dot(pq1,pq1),s*(v1.x*e1.y-v1.y*e1.x))),
                             float2(dot(pq2,pq2),s*(v2.x*e2.y-v2.y*e2.x)));
            return -sqrt(d.x)*sign(d.y);
        }
        float sdSegment(float2 p, float2 a, float2 b) {
            float2 pa=p-a, ba=b-a;
            float h=clamp(dot(pa,ba)/dot(ba,ba),0.0,1.0);
            return length(pa-ba*h);
        }

        float sdShield(float2 p) {
            float2 q = float2(abs(p.x), p.y);
            if (q.y > 0.0) {
                float d = sdBox(q - float2(0.0, 0.25), float2(0.38, 0.25));
                return d - 0.06;
            }
            float t = clamp(-q.y / 0.55, 0.0, 1.0);
            float w = 0.44 * (1.0 - t*t);
            float dx = q.x - w;
            float dy = q.y + 0.55;
            if (dx > 0.0) return length(float2(dx, min(dy, 0.0)));
            if (dy < 0.0) return max(dx, -dy * 0.5);
            return min(dx, 0.0);
        }

        void getFieldColors(int cType, thread float3 &bg, thread float3 &trim) {
            if (cType == 0) { bg = float3(0.06, 0.09, 0.22); trim = float3(0.90, 0.75, 0.28); }
            else if (cType == 1) { bg = float3(0.04, 0.14, 0.06); trim = float3(0.80, 0.83, 0.87); }
            else if (cType == 2) { bg = float3(0.25, 0.03, 0.05); trim = float3(0.90, 0.75, 0.28); }
            else if (cType == 3) { bg = float3(0.28, 0.20, 0.04); trim = float3(0.78, 0.55, 0.22); }
            else if (cType == 4) { bg = float3(0.15, 0.04, 0.25); trim = float3(0.80, 0.83, 0.87); }
            else if (cType == 5) { bg = float3(0.04, 0.04, 0.07); trim = float3(0.90, 0.75, 0.28); }
            else if (cType == 6) { bg = float3(0.03, 0.15, 0.19); trim = float3(0.78, 0.55, 0.32); }
            else { bg = float3(0.28, 0.16, 0.05); trim = float3(0.90, 0.78, 0.40); }
        }

        float crestSDF(float2 p, int cType, float time) {
            p = p * float2(2.0, 1.5625);
            p.y += 0.1;
            if (cType == 0) {
                float body = sdBox(p - float2(0.0, -0.08), float2(0.14, 0.28));
                float roof = sdTriangle(p, float2(-0.20, 0.20), float2(0.20, 0.20), float2(0.0, 0.48));
                float door = sdCircle(p - float2(0.0, -0.28), 0.055);
                return max(min(body, roof), -door);
            }
            if (cType == 1) {
                float lc = sdBox(p - float2(-0.12, 0.0), float2(0.04, 0.28));
                float rc = sdBox(p - float2(0.12, 0.0), float2(0.04, 0.28));
                float beam = sdBox(p - float2(0.0, 0.32), float2(0.20, 0.025));
                return min(min(lc, rc), beam);
            }
            if (cType == 2) {
                float star = sdCircle(p, 0.12);
                float ring = abs(sdCircle(p, 0.25)) - 0.01;
                return min(star, ring);
            }
            if (cType == 3) {
                float core = sdCircle(p, 0.15);
                float cup = sdBox(p - float2(0.0, -0.25), float2(0.15, 0.05));
                return min(core, cup);
            }
            if (cType == 4) {
                float eye = sdCircle(p, 0.15);
                float ring = abs(sdCircle(p, 0.25)) - 0.01;
                return min(eye, ring);
            }
            if (cType == 5) {
                float base = sdBox(p - float2(0.0, -0.10), float2(0.25, 0.05));
                float tri = sdTriangle(p, float2(-0.15, -0.05), float2(0.15, -0.05), float2(0.0, 0.3));
                return min(base, tri);
            }
            if (cType == 6) {
                float path = sdSegment(p, float2(0.0, -0.3), float2(0.0, 0.3)) - 0.02;
                return path;
            }
            float sun = sdCircle(p, 0.15);
            float ray = sdBox(p, float2(0.3, 0.01));
            return min(sun, ray);
        }

        float map(float3 p, int cType, float time, int isBack, thread int &matID) {
            float dShield2D = sdShield(p.xy);
            float zOffset = (isBack == 1) ? 0.04 : 0.0;
            float shieldThick = (isBack == 1) ? 0.02 : 0.04;
            float2 wShield = float2(dShield2D, abs(p.z + zOffset) - shieldThick);
            float dShield = min(max(wShield.x, wShield.y), 0.0) + length(max(wShield, 0.0)) - 0.015;
            
            if (isBack == 1) {
                float bowl = sdShield(p.xy / 0.9) * 0.9;
                float2 wBowl = float2(bowl, abs(p.z - 0.03) - 0.04);
                float dBowl = min(max(wBowl.x, wBowl.y), 0.0) + length(max(wBowl, 0.0)) - 0.01;
                dShield = max(dShield, -dBowl);
            }

            float d = dShield;
            matID = 0; 
            
            float dB1_2D = abs(dShield2D + 0.015) - 0.012;
            float borderZ = (isBack == 1) ? 0.01 : -0.01;
            float2 wB1 = float2(dB1_2D, abs(p.z + borderZ) - 0.045); 
            float dB1 = min(max(wB1.x, wB1.y), 0.0) + length(max(wB1, 0.0)) - 0.005;
            
            float dCrest2D = crestSDF(p.xy, cType, time);
            float crestZ = (isBack == 1) ? 0.03 : -0.01;
            float crestThick = (isBack == 1) ? 0.015 : 0.05;
            float2 wCrest = float2(dCrest2D, abs(p.z + crestZ) - crestThick);
            float dCrest = min(max(wCrest.x, wCrest.y), 0.0) + length(max(wCrest, 0.0)) - 0.006;
            
            if (dB1 < d) { d = dB1; matID = 1; }
            if (dCrest < d) { d = dCrest; matID = 2; }
            
            return d;
        }

        float3 calcNormal(float3 p, int cType, float time, int isBack) {
            int dummy;
            float2 e = float2(0.002, 0.0);
            return normalize(float3(
                map(p + e.xyy, cType, time, isBack, dummy) - map(p - e.xyy, cType, time, isBack, dummy),
                map(p + e.yxy, cType, time, isBack, dummy) - map(p - e.yxy, cType, time, isBack, dummy),
                map(p + e.yyx, cType, time, isBack, dummy) - map(p - e.yyx, cType, time, isBack, dummy)
            ));
        }

        fragment float4 cardFrag(VertOut in [[stage_in]],
                                 constant CardUniforms &u [[buffer(0)]]) {
            float2 uv = in.uv;
            uv.y *= 1.28; 

            float3 ro = float3(0.0, 0.0, -1.1);
            float3 rd = normalize(float3(uv, 2.0)); 

            float t = 0.0;
            int matID = -1;
            float d = 0.0;
            float minD = 100.0;

            float2x2 rx = rotX(-u.tilt.y * 0.8);
            float2x2 ry = rotY(u.tilt.x * 0.8);

            for(int i = 0; i < 64; i++) {
                float3 p = ro + rd * t;
                float3 p_rot = p;
                p_rot.yz = rx * p_rot.yz;
                p_rot.xz = ry * p_rot.xz;
                d = map(p_rot, u.crestType, u.time, u.isBack, matID);
                minD = min(minD, d);
                if(d < 0.001 || t > 4.0) break;
                t += d * 0.8; 
            }

            if (d >= 0.001) {
                float alpha = smoothstep(0.02, 0.0, minD);
                if (alpha <= 0.0) return float4(0);
                float3 bg, trim;
                getFieldColors(u.crestType, bg, trim);
                return float4(trim * 0.1, alpha); 
            }

            float3 p = ro + rd * t;
            float3 p_rot = p;
            p_rot.yz = rx * p_rot.yz;
            p_rot.xz = ry * p_rot.xz;

            float3 n = calcNormal(p_rot, u.crestType, u.time, u.isBack);
            float2x2 invRy = float2x2(ry[0][0], ry[1][0], ry[0][1], ry[1][1]);
            float2x2 invRx = float2x2(rx[0][0], rx[1][0], rx[0][1], rx[1][1]);
            n.xz = invRy * n.xz;
            n.yz = invRx * n.yz;

            float3 sunDir = normalize(float3(0.8, 0.3, -1.0));
            float3 sunCol = float3(1.0, 0.85, 0.65);
            float3 skyCol = mix(float3(0.4, 0.6, 1.0), float3(0.85, 0.9, 1.0), n.y * 0.5 + 0.5);
            float3 groundCol = float3(0.15, 0.12, 0.1);

            float3 viewDir = -rd;
            float3 refl = reflect(-viewDir, n);

            float3 bg, trim;
            getFieldColors(u.crestType, bg, trim);

            float diff = max(0.0, dot(n, sunDir));
            float3 ambient = mix(groundCol, skyCol, n.y * 0.5 + 0.5) * 0.4;
            float3 finalColor = 0;

            if (matID == 0) {
                float damask = fbm2(p_rot.xy * 12.0 + float2(u.time * 0.01), 3);
                finalColor = bg * (ambient + diff * sunCol * (0.8 + damask * 0.2));
                float fresnel = pow(max(0.0, 1.0 - dot(n, viewDir)), 4.0);
                finalColor += sunCol * fresnel * 0.4;
            } else {
                float3 metalCol = (u.rarity == 0) ? float3(0.8, 0.82, 0.85) : 
                                  (u.rarity == 1) ? float3(0.85, 0.6, 0.3) :
                                  (u.rarity == 2) ? float3(0.9, 0.92, 0.98) :
                                                    float3(1.0, 0.85, 0.3);
                float3 env = mix(skyCol, sunCol, pow(max(0.0, dot(refl, sunDir)), 8.0));
                env = mix(env, groundCol, smoothstep(0.1, -0.1, refl.y));
                finalColor = metalCol * env;
                float spec = pow(max(0.0, dot(refl, sunDir)), 64.0);
                finalColor += sunCol * spec * 1.5;
            }

            finalColor *= (1.0 - clamp((t - 0.8) * 4.0, 0.0, 0.3));
            return float4(finalColor, 1.0);
        }
        """

        guard let lib = try? device.makeLibrary(source: src, options: nil),
              let vertFn = lib.makeFunction(name: "vert"),
              let fragFn = lib.makeFunction(name: "cardFrag") else {
            print("[MetalStampCard] Shader compile failed")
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
        if let m = motionManager.deviceMotion {
            let rawTilt = SIMD2<Float>(Float(m.gravity.x) * 0.35, Float(m.gravity.y + 0.6) * 0.35)
            let lerp: Float = 0.08
            tilt = tilt + (rawTilt - tilt) * lerp
        }

        guard let pipeline = pipelineState,
              let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let buffer = commandQueue.makeCommandBuffer() else { return }

        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }

        struct CardUniforms { 
            var time: Float; var pad0: Float; var tilt: SIMD2<Float>;
            var rarity: Int32; var crestType: Int32; var isBack: Int32; var pad1: Int32
        }
        var uniforms = CardUniforms(
            time: Float(Date().timeIntervalSince(StampCardRenderer.sharedStartTime)),
            pad0: 0,
            tilt: tilt,
            rarity: Int32(rarity),
            crestType: Int32(crestType),
            isBack: isBack ? 1 : 0,
            pad1: 0
        )

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CardUniforms>.size, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        buffer.present(drawable)
        buffer.commit()
    }
}

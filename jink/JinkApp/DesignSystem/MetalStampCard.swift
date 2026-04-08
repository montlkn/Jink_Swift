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
        view.frame = CGRect(origin: .zero, size: size)
        let scale = UIScreen.main.scale
        view.drawableSize = CGSize(width: size.width * scale, height: size.height * scale)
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
    static let sharedStartTime: Date = Date()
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
        view.colorPixelFormat = .bgra8Unorm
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

        struct alignas(16) CardUniforms {
            float time;
            float pad0;
            float2 tilt;
            int rarity;
            int crestType;
            int isBack;
            int pad1;
        };

        // ── Noise ────────────────────────────────────────────────────────────────
        float hash2(float2 p){ return fract(sin(dot(p, float2(12.9898,78.233)))*43758.5453123); }
        float noise2(float2 p){
            float2 i=floor(p),f=fract(p),u=f*f*(3.0-2.0*f);
            return mix(mix(hash2(i),hash2(i+float2(1,0)),u.x),
                       mix(hash2(i+float2(0,1)),hash2(i+float2(1,1)),u.x),u.y);
        }
        float fbm2(float2 p, int oct){
            float v=0.,a=0.5;
            for(int i=0;i<oct;i++){v+=a*noise2(p);p*=2.2;a*=0.5;}
            return v;
        }
        float anodize(float2 p, float angle){
            float2 d=float2(cos(angle),sin(angle));
            float along=dot(p,d)*80.0, perp=dot(p,float2(-d.y,d.x))*2.0;
            return noise2(float2(along,perp))*0.5
                 + noise2(float2(along*2.1,perp))*0.25
                 + noise2(float2(along*4.3,perp))*0.125;
        }

        // ── Rotation ─────────────────────────────────────────────────────────────
        float2x2 rot2(float a){ float c=cos(a),s=sin(a); return float2x2(c,-s,s,c); }

        // ── Primitive SDFs ───────────────────────────────────────────────────────
        float sdBox(float2 p, float2 b){ float2 d=abs(p)-b; return length(max(d,0.))+min(max(d.x,d.y),0.); }
        float sdCircle(float2 p, float r){ return length(p)-r; }
        float sdTriangle(float2 p, float2 a, float2 b, float2 c){
            float2 e0=b-a,e1=c-b,e2=a-c;
            float2 v0=p-a,v1=p-b,v2=p-c;
            float2 pq0=v0-e0*clamp(dot(v0,e0)/dot(e0,e0),0.,1.);
            float2 pq1=v1-e1*clamp(dot(v1,e1)/dot(e1,e1),0.,1.);
            float2 pq2=v2-e2*clamp(dot(v2,e2)/dot(e2,e2),0.,1.);
            float s=sign(e0.x*e2.y-e0.y*e2.x);
            float2 dd=min(min(float2(dot(pq0,pq0),s*(v0.x*e0.y-v0.y*e0.x)),
                              float2(dot(pq1,pq1),s*(v1.x*e1.y-v1.y*e1.x))),
                              float2(dot(pq2,pq2),s*(v2.x*e2.y-v2.y*e2.x)));
            return -sqrt(dd.x)*sign(dd.y);
        }
        float sdSegment(float2 p, float2 a, float2 b){
            float2 pa=p-a,ba=b-a; float h=clamp(dot(pa,ba)/dot(ba,ba),0.,1.);
            return length(pa-ba*h);
        }
        float sdStar5(float2 p, float r, float rf){
            float an=3.14159265/5., en=3.14159265/3.;
            float2 acs=float2(cos(an),sin(an)), ecs=float2(cos(en),sin(en));
            float bn=fmod(atan2(p.x,p.y),(2.*an))-an;
            p=length(p)*float2(cos(bn),abs(sin(bn)));
            p-=r*acs; p+=ecs*clamp(-dot(p,ecs),0.,r*acs.y/ecs.y);
            return length(p)*sign(p.x);
        }

        // ── Shield outline SDF ────────────────────────────────────────────────────
        // Returns <0 inside, >0 outside. Spans x∈[−0.5,0.5], y∈[−0.55,0.5]
        float sdShield(float2 p){
            float2 q=float2(abs(p.x),p.y);
            if(q.y>0.){ return sdBox(q-float2(0.,.25),float2(.38,.25))-.06; }
            float t=clamp(-q.y/.55,0.,1.);
            float w=.44*(1.-t*t);
            float dx=q.x-w, dy=q.y+.55;
            if(dx>0.) return length(float2(dx,min(dy,0.)));
            if(dy<0.) return max(dx,-dy*.5);
            return min(dx,0.);
        }

        // ── Field colours ─────────────────────────────────────────────────────────
        void getFieldColors(int cType, thread float3 &bg){
            if(cType==0)      bg=float3(0.04,0.10,0.55); // royal blue — richer
            else if(cType==1) bg=float3(0.04,0.36,0.08); // forest green
            else if(cType==2) bg=float3(0.55,0.03,0.05); // deep crimson
            else if(cType==3) bg=float3(0.48,0.28,0.03); // warm amber
            else if(cType==4) bg=float3(0.32,0.04,0.52); // deep violet — richer
            else if(cType==5) bg=float3(0.04,0.04,0.10); // near black
            else if(cType==6) bg=float3(0.02,0.28,0.40); // teal
            else              bg=float3(0.48,0.20,0.03); // sienna
        }

        // Metal colour per rarity
        float3 getMetalColor(int rarity){
            if(rarity==0) return float3(0.75,0.77,0.83); // silver
            if(rarity==1) return float3(0.92,0.68,0.22); // bronze
            if(rarity==2) return float3(0.85,0.90,1.00); // platinum
            return              float3(1.00,0.84,0.12);  // gold
        }

        // ── Crest SDFs ────────────────────────────────────────────────────────────
        float crestSDF(float2 p, int cType){
            p=p*float2(2.0,1.5625);
            p.y+=0.05;
            if(cType==0){
                float body=sdBox(p-float2(0.,.00),float2(.16,.22));
                float roof=sdBox(p-float2(0.,.25),float2(.22,.04));
                float cr1=sdBox(p-float2(-.14,.30),float2(.04,.06));
                float cr2=sdBox(p-float2(0.,.30),float2(.04,.06));
                float cr3=sdBox(p-float2(.14,.30),float2(.04,.06));
                float door=sdCircle(p-float2(0.,-.14),.05);
                float base=min(body,roof);
                base=max(base,-min(min(cr1,cr2),cr3));
                return max(base,-door);
            }
            if(cType==1){
                float lc=sdBox(p-float2(-.13,.06),float2(.035,.24));
                float rc=sdBox(p-float2(.13,.06),float2(.035,.24));
                float beam=sdBox(p-float2(0.,.32),float2(.22,.04));
                float plinth=sdBox(p-float2(0.,-.20),float2(.22,.03));
                return min(min(min(lc,rc),beam),plinth);
            }
            if(cType==2){ return sdStar5(p,.26,.45); }
            if(cType==3){
                float bowl=sdBox(p-float2(0.,.14),float2(.17,.13));
                float stem=sdBox(p-float2(0.,-.04),float2(.03,.14));
                float foot=sdBox(p-float2(0.,-.20),float2(.16,.03));
                return min(min(bowl,stem),foot);
            }
            if(cType==4){
                float centre=sdCircle(p,.07);
                float ring=abs(sdCircle(p,.16))-.018;
                float n2=sdBox(p-float2(0.,.28),float2(.05,.10));
                float s2=sdBox(p-float2(0.,-.28),float2(.05,.10));
                float e2=sdBox(p-float2(.28,0.),float2(.10,.05));
                float w2=sdBox(p-float2(-.28,0.),float2(.10,.05));
                return min(min(min(centre,ring),min(n2,s2)),min(e2,w2));
            }
            if(cType==5){
                float band=sdBox(p-float2(0.,-.10),float2(.26,.06));
                float p1=sdTriangle(p,float2(-.22,-.04),float2(-.10,-.04),float2(-.16,.26));
                float p2=sdTriangle(p,float2(-.06,-.04),float2(.06,-.04),float2(0.,.32));
                float p3=sdTriangle(p,float2(.10,-.04),float2(.22,-.04),float2(.16,.26));
                return min(min(band,p1),min(p2,p3));
            }
            if(cType==6){
                float shaft=sdSegment(p,float2(0.,-.32),float2(0.,.18))-.025;
                float hook=abs(sdCircle(p-float2(.10,.18),.10))-.025;
                float hookClip=max(hook,-(p.y-.10));
                return min(shaft,hookClip);
            }
            float disc=sdCircle(p,.12);
            float rays=1e9;
            for(int r=0;r<8;r++){
                float a=float(r)*3.14159265/4.;
                float2 rp=rot2(a)*p;
                rays=min(rays,sdBox(rp,float2(.025,.30)));
            }
            float outerRays=max(rays,sdCircle(p,.16));
            return min(disc,outerRays);
        }

        // ── Scene SDF ─────────────────────────────────────────────────────────────
        // matID: 0=enamel field, 1=metal border/back, 2=metal crest
        float map(float3 p, int cType, float time, int isBack, thread int &matID){
            float d2=sdShield(p.xy);

            if(isBack==0){
                // ── FRONT: convex dome face ───────────────────────────────────────
                // Dome: sphere cap gives gentle convex curvature
                // Sphere center at z=+0.78, radius=0.85
                // → front surface at z = 0.78−0.85 = −0.07 at shield center
                float domeR=0.85;
                float dSphere=length(float3(p.xy, p.z-0.78))-domeR;
                // Back plane: inside when p.z < +0.02, so SDF = p.z − 0.02 (negative inside)
                float dBackPlane=p.z-0.02;
                // Intersection of sphere ∩ shield-outline ∩ front-of-back-plane
                float dShield=max(max(dSphere, d2-0.012), dBackPlane);

                float d=dShield; matID=0;

                // Border rim — thick rounded bevel
                float dB2d=abs(d2+0.03)-0.012;
                float2 wB=float2(dB2d, abs(p.z+0.13)-0.035);
                float dB=min(max(wB.x,wB.y),0.)+length(max(wB,0.))-.030;
                if(dB<d){ d=dB; matID=1; }

                // Crest — taller raised relief
                float dC2d=crestSDF(p.xy,cType);
                float2 wC=float2(dC2d, abs(p.z+0.16)-0.025);
                float dC=min(max(wC.x,wC.y),0.)+length(max(wC,0.))-.020;
                if(dC<d){ d=dC; matID=2; }

                return d;
            } else {
                // ── BACK: flat polished metal plate ──────────────────────────────
                float2 w=float2(d2, abs(p.z-0.04)-0.06);
                float dShield=min(max(w.x,w.y),0.)+length(max(w,0.))-.012;
                float d=dShield; matID=1;

                float dB2d=abs(d2+0.02)-0.005;
                float2 wB=float2(dB2d, abs(p.z-0.01)-0.02);
                float dB=min(max(wB.x,wB.y),0.)+length(max(wB,0.))-.025;
                if(dB<d){ d=dB; matID=1; }
                return d;
            }
        }

        float3 calcNormal(float3 p, int cType, float time, int isBack){
            int dummy;
            float2 e=float2(0.001,0.);
            return normalize(float3(
                map(p+e.xyy,cType,time,isBack,dummy)-map(p-e.xyy,cType,time,isBack,dummy),
                map(p+e.yxy,cType,time,isBack,dummy)-map(p-e.yxy,cType,time,isBack,dummy),
                map(p+e.yyx,cType,time,isBack,dummy)-map(p-e.yyx,cType,time,isBack,dummy)
            ));
        }

        fragment float4 cardFrag(VertOut in [[stage_in]],
                                 constant CardUniforms &u [[buffer(0)]]) {
            float2 uv=in.uv;
            // Aspect correction + inset — 0.86 fits the full shield without cropping
            uv.y *= 1.20;
            uv *= 0.86;

            float3 ro=float3(0.,0.,-1.2);
            float3 rd=normalize(float3(uv,2.0));

            float t=0.; int matID=-1; float d=0.;
            float2x2 rx=rot2(-u.tilt.y*0.8);
            float2x2 ry=rot2( u.tilt.x*0.8);

            // 128 march iterations for smooth surfaces
            for(int i=0;i<128;i++){
                float3 p=ro+rd*t;
                float3 pr=p; pr.yz=rx*pr.yz; pr.xz=ry*pr.xz;
                d=map(pr,u.crestType,u.time,u.isBack,matID);
                if(d<0.0003||t>5.) break;
                t+=d*0.70;
            }

            if(d>=0.0003) return float4(0.);

            float3 p=ro+rd*t;
            float3 pr=p; pr.yz=rx*pr.yz; pr.xz=ry*pr.xz;

            float3 n=calcNormal(pr,u.crestType,u.time,u.isBack);
            float2x2 iRy=float2x2(ry[0][0],ry[1][0],ry[0][1],ry[1][1]);
            float2x2 iRx=float2x2(rx[0][0],rx[1][0],rx[0][1],rx[1][1]);
            n.xz=iRy*n.xz; n.yz=iRx*n.yz;

            float3 viewDir=-rd;
            float3 refl=reflect(-viewDir,n);

            // ── Lights ───────────────────────────────────────────────────────────
            float3 sunDir=normalize(float3(0.5,0.8,-1.0));
            float3 sunCol=float3(1.00,0.94,0.80);
            float3 fillDir=normalize(float3(-0.7,-0.1,-0.6));
            float3 fillCol=float3(0.22,0.32,0.52);
            float3 skyHigh=float3(0.38,0.52,0.88);
            float3 skyLow =float3(0.10,0.08,0.06);

            float diff    =max(0.,dot(n,sunDir));
            float diffFill=max(0.,dot(n,fillDir))*0.4;
            float3 sky    =mix(skyLow,skyHigh,n.y*0.5+0.5);
            float3 ambient=sky*0.32;

            float NdotV=max(0.,dot(n,viewDir));
            float fresnel=pow(1.-NdotV,4.);
            float rim    =pow(1.-NdotV,2.5)*0.7;

            float3 finalColor=0.;

            if(matID==0){
                // ── ENAMEL FIELD ──────────────────────────────────────────────────
                float3 bg; getFieldColors(u.crestType,bg);

                // Subtle satin micro-texture (enamel isn't perfectly smooth)
                float satin=noise2(pr.xy*60.0)*0.04+0.97;
                bg*=satin;

                // PBR-ish lighting
                float3 lighting=ambient*0.9 + diff*sunCol*1.0 + diffFill*fillCol*0.4;
                finalColor=bg*lighting*1.5;

                // Clear-coat: broad soft highlight + pin-sharp glaze
                float broadSpec=pow(max(0.,dot(refl,sunDir)),28.)*0.35;
                float glaze    =pow(max(0.,dot(refl,sunDir)),220.)*2.8;
                finalColor+=float3(1.)*( broadSpec+glaze );

                // Edge AO from shield border proximity
                float edgeAO=smoothstep(0.,-0.07,sdShield(pr.xy));
                finalColor*=mix(0.72,1.0,edgeAO);

                // Fresnel clear-coat
                finalColor+=bg*fresnel*0.7;

            } else {
                // ── POLISHED METAL (border + crest + back) ────────────────────────
                float3 mc=getMetalColor(u.rarity);

                // Very fine brush texture — mostly polished
                float brush=anodize(pr.xy,0.8)*0.06+0.94;
                mc*=brush;

                // Metal is reflection-dominated
                float3 env=mix(skyLow,skyHigh,refl.y*0.5+0.5);
                env=mix(env,sunCol,pow(max(0.,dot(refl,sunDir)),5.)*1.8);

                float3 lighting=ambient + diff*sunCol*0.55 + diffFill*fillCol*0.3;
                finalColor=mc*(lighting*0.35 + env*1.6);

                // Triple specular lobes
                float spec1=pow(max(0.,dot(refl,sunDir)),300.)*6.0; // pin-point sparkle
                float spec2=pow(max(0.,dot(refl,sunDir)),70.)*1.8;  // medium highlight
                float spec3=pow(max(0.,dot(refl,sunDir)),14.)*0.5;  // broad sheen
                finalColor+=sunCol*(spec1+spec2+spec3);

                // Fill specular
                float specFill=pow(max(0.,dot(reflect(-viewDir,n),fillDir)),44.)*0.45;
                finalColor+=fillCol*specFill*mc;

                // Rim + Fresnel
                finalColor+=mc*rim*1.1+sunCol*rim*0.6;
                finalColor+=float3(1.)*fresnel*0.45;
            }

            // ── PATINA / AO ───────────────────────────────────────────────────────
            float patina=fbm2(pr.xy*8.0,4);
            float crestAO=1.0;
            if(u.isBack==0){
                float dC2d=crestSDF(pr.xy,u.crestType);
                crestAO=smoothstep(0.0,0.06,abs(dC2d));
            }
            float dBorder=abs(sdShield(pr.xy)+0.016);
            float borderAO=smoothstep(0.0,0.04,dBorder);
            float ao=crestAO*borderAO*0.7+0.3;

            float3 tarnishCol=float3(0.08,0.06,0.03);
            float tarnishStrength=(1.0-ao)*0.55+(1.0-patina)*0.12;

            if(matID!=0){
                tarnishStrength*=0.5;  // light tarnish on metal crevices only
            } else {
                tarnishStrength*=0.15; // almost none on enamel
            }

            tarnishStrength=clamp(tarnishStrength,0.0,0.32);
            if(u.isBack==1) tarnishStrength=clamp(tarnishStrength,0.0,0.12);
            finalColor=mix(finalColor,tarnishCol*ambient*2.0,tarnishStrength);

            return float4(finalColor,1.);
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
        if pipelineState != nil { print("[MetalStampCard] Pipeline built successfully") }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        if let m = motionManager.deviceMotion {
            let rawTilt = SIMD2<Float>(Float(m.gravity.x) * 0.35, Float(m.gravity.y + 0.6) * 0.35)
            tilt = tilt + (rawTilt - tilt) * 0.08
        }

        guard let pipeline = pipelineState,
              let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let buffer = commandQueue.makeCommandBuffer() else { return }

        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }

        struct CardUniforms {
            var time: Float; var pad0: Float
            var tiltX: Float; var tiltY: Float
            var rarity: Int32; var crestType: Int32
            var isBack: Int32; var pad1: Int32
        }
        var u = CardUniforms(
            time: Float(Date().timeIntervalSince(StampCardRenderer.sharedStartTime)),
            pad0: 0, tiltX: tilt.x, tiltY: tilt.y,
            rarity: Int32(rarity), crestType: Int32(crestType),
            isBack: isBack ? 1 : 0, pad1: 0
        )

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<CardUniforms>.size, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}

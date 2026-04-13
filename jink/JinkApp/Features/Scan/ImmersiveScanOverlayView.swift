import SwiftUI
import CoreLocation

struct ImmersiveScanOverlayView: View {
    let state: ImmersiveScanState
    let capturedImage: UIImage?
    
    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
            
            Color.black.opacity(0.8)
                .ignoresSafeArea()
            
            switch state {
            case .idle:
                EmptyView()
            case .coneOfVision(_, _, let bearing):
                ConeOfVisionView(bearing: bearing)
            case .processingImage:
                ProcessingImageView(image: capturedImage)
            case .databaseSearch:
                DatabaseSearchView()
            case .matchFound(let match):
                MatchFoundView(match: match)
            case .error:
                ErrorStateView()
            }
        }
        .animation(.easeInOut(duration: 0.5), value: state)
    }
}

struct ConeOfVisionView: View {
    let bearing: Double
    @State private var phase = 0.0
    
    var body: some View {
        VStack {
            Spacer()
            ZStack {
                // Radar cone
                Path { path in
                    let size: CGFloat = 300
                    let center = CGPoint(x: size / 2, y: size / 2)
                    let radius = size / 2
                    path.move(to: center)
                    path.addArc(center: center, radius: radius, startAngle: .degrees(-105), endAngle: .degrees(-75), clockwise: false)
                    path.addLine(to: center)
                }
                .fill(
                    RadialGradient(gradient: Gradient(colors: [AppColors.accent.opacity(0.8), .clear]), center: .center, startRadius: 0, endRadius: 150)
                )
                .frame(width: 300, height: 300)
                .rotationEffect(.degrees(phase * 10)) // Slight sweeping effect
                
                // Pulsing dots
                Circle()
                    .fill(.white)
                    .frame(width: 8, height: 8)
                    .offset(x: -40, y: -80)
                    .opacity(phase.truncatingRemainder(dividingBy: 1.0) > 0.5 ? 1 : 0.3)
                
                Circle()
                    .fill(.white)
                    .frame(width: 6, height: 6)
                    .offset(x: 30, y: -110)
                    .opacity(phase.truncatingRemainder(dividingBy: 1.0) > 0.2 ? 1 : 0.3)
            }
            .onAppear {
                withAnimation(.linear(duration: 2.0).repeatForever(autoreverses: true)) {
                    phase = 1.0
                }
            }
            
            Text("Parsing spatial geometry...")
                .font(.appHeadline.monospaced())
                .foregroundStyle(.white)
                .padding(.top, 40)
            Spacer()
        }
    }
}

struct ProcessingImageView: View {
    let image: UIImage?
    @State private var offset: CGFloat = -150
    
    var body: some View {
        VStack {
            Spacer()
            ZStack {
                if let image = image {
                    HStack(spacing: 10) {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 100, height: 150)
                            .clipped()
                            .blur(radius: 2)
                            .overlay(Rectangle().stroke(AppColors.accent.opacity(0.5), lineWidth: 2))
                        
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 100, height: 150)
                            .clipped()
                            .overlay(Rectangle().stroke(AppColors.accent, lineWidth: 2))
                        
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 100, height: 150)
                            .clipped()
                            .blur(radius: 2)
                            .overlay(Rectangle().stroke(AppColors.accent.opacity(0.5), lineWidth: 2))
                    }
                } else {
                    HStack(spacing: 10) {
                        ForEach(0..<3) { _ in
                            Rectangle()
                                .fill(.gray.opacity(0.3))
                                .frame(width: 100, height: 150)
                                .overlay(Rectangle().stroke(AppColors.accent.opacity(0.5), lineWidth: 2))
                        }
                    }
                }
                
                // Scanning Laser
                Rectangle()
                    .fill(LinearGradient(colors: [.clear, AppColors.accent, .clear], startPoint: .top, endPoint: .bottom))
                    .frame(width: 320, height: 4)
                    .shadow(color: AppColors.accent, radius: 4, x: 0, y: 0)
                    .offset(y: offset)
                    .onAppear {
                        withAnimation(.linear(duration: 1.0).repeatForever(autoreverses: true)) {
                            offset = 150
                        }
                    }
            }
            
            Text("Isolating architectural taxonomy...")
                .font(.appHeadline.monospaced())
                .foregroundStyle(AppColors.accent)
                .padding(.top, 40)
            Spacer()
        }
    }
}

struct DatabaseSearchView: View {
    @State private var phase = 0.0
    let lines = (0..<50).map { _ in DatabaseSearchView.generateTelemetry() }
    
    var body: some View {
        VStack {
            Text("Syncing local lore layer...")
                .font(.appHeadline.monospaced())
                .foregroundStyle(.white)
                .padding(.top, 80)
            
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(0..<lines.count, id: \.self) { i in
                        Text(lines[i])
                            .font(.appMonospacedCaption(size: 14))
                            .foregroundStyle(.green.opacity(0.6))
                    }
                }
                .offset(y: -phase * 1000)
            }
            .frame(height: 300)
            .mask(
                LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .top, endPoint: .bottom)
            )
            .onAppear {
                withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                    phase = 1.0
                }
            }
            Spacer()
        }
    }
    
    static func generateTelemetry() -> String {
        let lat = Double.random(in: 40.70...40.85)
        let lng = Double.random(in: -74.05...(-73.90))
        let conf = Double.random(in: 85.0...99.9)
        let dens = Double.random(in: 0.1...0.9)
        
        let metrics = [
            String(format: "AESTHETIC_NODE: [%.4f, %.4f]", lat, lng),
            String(format: "MATCH_CONFIDENCE: %.1f%%", conf),
            "PARSING_MATERIAL: \(["Masonry", "Steel", "Glass", "Concrete", "Limestone", "Terracotta"].randomElement()!)",
            "ARCHETYPE_PROB: \(["Industrialist", "Modernist", "Classicist", "Romantic", "Stylist", "Visionary"].randomElement()!)",
            "SIGNAL_STRENGTH: \(Int.random(in: 70...99))dBm",
            "LOCATING_RECORD: NYC_ARCHIVE_\(Int.random(in: 1000...9999))",
            String(format: "STRUCTURAL_DENSITY: %.2f", dens)
        ]
        return metrics.randomElement()!
    }
}

struct MatchFoundView: View {
    let match: ScanMatch
    @State private var scale: CGFloat = 0.9
    @State private var opacity: Double = 0.0
    
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "checkmark.circle.fill")
                .font(.appNumericXL)
                .foregroundStyle(.green)
            
            VStack(spacing: 8) {
                Text(match.name ?? "Structure Locked")
                    .font(.appTitle2.bold())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                
                if let address = match.address {
                    Text(address)
                        .font(.appSubheadline)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(AppColors.accent, lineWidth: 2)
            )
        }
        .scaleEffect(scale)
        .opacity(opacity)
        .onAppear {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.6)) {
                scale = 1.0
                opacity = 1.0
            }
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        }
    }
}

struct ErrorStateView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.appNumericMD)
                .foregroundStyle(.red)
            
            Text("Scan Failed")
                .font(.appHeadline)
                .foregroundStyle(.white)
        }
    }
}

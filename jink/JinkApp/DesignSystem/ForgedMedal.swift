import SwiftUI

enum ForgedMedalMaterial {
    case bronze, silver, gold, iridescent

    var baseGradient: LinearGradient {
        switch self {
        case .gold:
            return LinearGradient(
                colors: [Color(hex: "#E3C270"), Color(hex: "#B08A3A"), Color(hex: "#6B4512")],
                startPoint: .top, endPoint: .bottom
            )
        case .silver:
            return LinearGradient(
                colors: [Color(hex: "#E2E5EA"), Color(hex: "#9FA4AC"), Color(hex: "#5E636B")],
                startPoint: .top, endPoint: .bottom
            )
        case .bronze:
            return LinearGradient(
                colors: [Color(hex: "#B57A44"), Color(hex: "#804E22"), Color(hex: "#3F250E")],
                startPoint: .top, endPoint: .bottom
            )
        case .iridescent:
            return LinearGradient(
                colors: [Color(hex: "#DCE4ED"), Color(hex: "#BCA8C9"), Color(hex: "#7B8794")],
                startPoint: .top, endPoint: .bottom
            )
        }
    }

    var recessedField: Color {
        switch self {
        case .gold:       return Color(hex: "#1F1608")
        case .silver:     return Color(hex: "#1A1C20")
        case .bronze:     return Color(hex: "#180B04")
        case .iridescent: return Color(hex: "#171B24")
        }
    }

    var highlightColor: Color {
        switch self {
        case .gold:       return Color(hex: "#F3D88A")
        case .silver:     return Color(hex: "#F0F2F6")
        case .bronze:     return Color(hex: "#D49566")
        case .iridescent: return Color(hex: "#E7EEF6")
        }
    }

    var midTone: Color {
        switch self {
        case .gold:       return Color(hex: "#9C7420")
        case .silver:     return Color(hex: "#878C94")
        case .bronze:     return Color(hex: "#7C4A20")
        case .iridescent: return Color(hex: "#AAB4C0")
        }
    }

    var deepShadow: Color {
        switch self {
        case .gold:       return Color(hex: "#2A1A04")
        case .silver:     return Color(hex: "#22252A")
        case .bronze:     return Color(hex: "#1E0F05")
        case .iridescent: return Color(hex: "#252B36")
        }
    }
}

enum ForgedMedalFace { case front, back }

struct ForgedMedal<Engraving: View>: View {
    typealias Material = ForgedMedalMaterial
    typealias Face = ForgedMedalFace

    let material: Material
    let face: Face
    let crestSymbol: String?
    let size: CGSize
    let engraving: () -> Engraving

    init(material: Material,
         face: Face,
         crestSymbol: String? = nil,
         size: CGSize,
         @ViewBuilder engraving: @escaping () -> Engraving = { EmptyView() }) {
        self.material = material
        self.face = face
        self.crestSymbol = crestSymbol
        self.size = size
        self.engraving = engraving
    }

    var body: some View {
        ZStack {
            outerRim
            innerField
            content
        }
        .frame(width: size.width, height: size.height)
        .compositingGroup()
    }

    private var outerRim: some View {
        ZStack {
            ShieldShape()
                .fill(material.baseGradient)

            ShieldShape()
                .stroke(
                    LinearGradient(
                        colors: [material.highlightColor, material.midTone, material.deepShadow, material.midTone, material.highlightColor],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ),
                    lineWidth: size.width * 0.045
                )
                .blendMode(.overlay)

            ShieldShape()
                .stroke(Color.black.opacity(0.7), lineWidth: 1)

            ShieldShape()
                .stroke(material.highlightColor.opacity(0.45), lineWidth: 0.5)
                .padding(1)
        }
    }

    private var innerField: some View {
        let inset = size.width * 0.085
        return ZStack {
            ShieldShape()
                .fill(material.recessedField)

            stippleTexture
                .clipShape(ShieldShape())
                .opacity(0.55)

            ShieldShape()
                .stroke(
                    LinearGradient(
                        colors: [Color.black.opacity(0.9), Color.black.opacity(0.2), material.highlightColor.opacity(0.4)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 2
                )
                .blur(radius: 1)

            ShieldShape()
                .stroke(Color.black.opacity(0.6), lineWidth: 0.75)
        }
        .padding(inset)
    }

    private var stippleTexture: some View {
        Canvas { ctx, canvasSize in
            var rng = SeededRNG(seed: 0xBEEF)
            let dotCount = Int(canvasSize.width * canvasSize.height / 14)
            for _ in 0..<dotCount {
                let x = CGFloat(rng.next()) * canvasSize.width
                let y = CGFloat(rng.next()) * canvasSize.height
                let r = 0.4 + CGFloat(rng.next()) * 0.8
                let bright = rng.next() > 0.5
                let color: Color = bright ? .white.opacity(0.10) : .black.opacity(0.35)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                    with: .color(color)
                )
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch face {
        case .front:
            if let crestSymbol {
                raisedCrest(crestSymbol)
                    .padding(size.width * 0.18)
            }
        case .back:
            raisedEngraving
                .padding(.horizontal, size.width * 0.14)
                .padding(.vertical, size.height * 0.11)
        }
    }

    private func raisedCrest(_ symbol: String) -> some View {
        let crestSize = size.width * 0.42
        return ZStack {
            Image(systemName: symbol)
                .font(.system(size: crestSize, weight: .black))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color.black.opacity(0.85))
                .offset(x: 1.5, y: 2.5)
                .blur(radius: 1.2)

            Image(systemName: symbol)
                .font(.system(size: crestSize, weight: .black))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(material.deepShadow)
                .offset(x: 0.5, y: 1)

            Image(systemName: symbol)
                .font(.system(size: crestSize, weight: .black))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(
                    LinearGradient(
                        colors: [material.highlightColor, material.midTone, material.deepShadow],
                        startPoint: .top, endPoint: .bottom
                    )
                )

            Image(systemName: symbol)
                .font(.system(size: crestSize, weight: .black))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(material.highlightColor.opacity(0.65))
                .offset(x: -0.4, y: -0.8)
                .blendMode(.screen)
                .mask(
                    Image(systemName: symbol)
                        .font(.system(size: crestSize, weight: .black))
                )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var raisedEngraving: some View {
        engraving()
            .foregroundStyle(
                LinearGradient(
                    colors: [material.highlightColor, material.midTone, material.deepShadow],
                    startPoint: .top, endPoint: .bottom
                )
            )
            .shadow(color: .black.opacity(0.8), radius: 0, x: 0.5, y: 1.2)
            .shadow(color: material.highlightColor.opacity(0.4), radius: 0, x: -0.4, y: -0.6)
            .shadow(color: .black.opacity(0.5), radius: 2, x: 0, y: 1.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SeededRNG {
    var state: UInt32
    init(seed: UInt32) { self.state = seed == 0 ? 1 : seed }
    mutating func next() -> Double {
        state ^= state << 13
        state ^= state >> 17
        state ^= state << 5
        return Double(state) / Double(UInt32.max)
    }
}

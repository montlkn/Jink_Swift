import SwiftUI

enum AppColors {
    // MARK: - Brand
    static let accent = Color(hex: "#FF6600")
    static let daily = Color(hex: "#FF4400")
    static let success = Color(hex: "#76B900")
    static let warning = Color(hex: "#FF4400")
    static let error = Color(hex: "#FF0000")
    static let info = Color(hex: "#00AEEF")

    // MARK: - Text
    static let text = Color.primary
    static let textSecondary = Color.secondary

    // MARK: - Field Dossier surfaces (JNK-DS-001 · A1)
    // Warm "paper" ramp + ink text ramp. Surfaces are printed, not glassy:
    // cards sit flat on paper, separated by a 1px hairline and a very soft shadow.
    enum paper {
        static let background = Color(hex: "#FAF7F1") // app background
        static let card       = Color(hex: "#FFFFFF") // base card
        static let inset      = Color(hex: "#F0EBE2") // inset wells
    }
    enum ink {
        static let primary   = Color(hex: "#171512")
        static let secondary = Color(hex: "#5F5A51")
        static let tertiary  = Color(hex: "#8C8578")
        static let hairline  = Color(hex: "#B8B2A8")
    }
    static let accentWash = accent.opacity(0.09)

    // MARK: - Passport
    enum passport {
        static let streak = Color(hex: "#F50057")
        static let stamp = Color(hex: "#DC143C")
        static let list = Color(hex: "#FFC107")
        static let achievement = Color(hex: "#00C853")
        static let walk = Color(hex: "#E65100")
        static let bearer = Color(hex: "#607D8B")
    }

    // MARK: - Archetypes (Designer Republic / Graphic Palette)
    enum archetypes {
        static let classicist     = Color(hex: "#808000") // Olive
        static let romantic       = Color(hex: "#DC143C") // Crimson
        static let stylist        = Color(hex: "#B8860B") // Bronze
        static let modernist      = Color(hex: "#0066FF") // Blue
        static let industrialist  = Color(hex: "#FF8C00") // Orange
        static let visionary      = Color(hex: "#008080") // Teal
        static let popCulturalist = Color(hex: "#FF1493") // Pink
        static let vernacularist  = Color(hex: "#32CD32") // Green
        static let austerist      = Color(hex: "#455A64") // Charcoal
    }

    static func archetypeColor(for name: String) -> Color {
        // The buildings DB stores snake_case codes (`pop_culturalist`) while
        // the UI passes display names ("Pop Culturalist"). Fold underscores to
        // spaces so one palette serves both; without it every pop_culturalist
        // building silently fell through to the neutral accent.
        switch name.lowercased().replacingOccurrences(of: "_", with: " ") {
        case "classicist":     return archetypes.classicist
        case "romantic":       return archetypes.romantic
        case "stylist":        return archetypes.stylist
        case "modernist":      return archetypes.modernist
        case "industrialist":  return archetypes.industrialist
        case "visionary":      return archetypes.visionary
        case "pop culturalist", "popculturelist": return archetypes.popCulturalist
        case "vernacularist":  return archetypes.vernacularist
        case "austerist":      return archetypes.austerist
        default:               return accent
        }
    }

    /// Stable colour for a contribution field key, derived from the key itself
    /// so a filter chip and every card carrying that field always agree. Two
    /// NOTE cards can never read as different types.
    static func fieldColor(for key: String) -> Color {
        let palette: [Color] = [
            archetypes.modernist, archetypes.industrialist, archetypes.visionary,
            archetypes.romantic, archetypes.stylist, archetypes.vernacularist,
            archetypes.popCulturalist, archetypes.classicist, archetypes.austerist
        ]
        let hash = key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFFFF }
        return palette[hash % palette.count]
    }
}

// MARK: - Color Hex Init
extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r, g, b: UInt64
        switch hex.count {
        case 6:
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (r, g, b) = (1, 1, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255
        )
    }
}

// MARK: - Dossier Section Label

/// Mono-caps section label with a trailing hairline rule — the dossier "file divider".
struct DossierSectionLabel: View {
    let text: String
    var tint: Color = AppColors.ink.tertiary

    var body: some View {
        HStack(spacing: 10) {
            Text(text)
                .font(.appMonospacedCaption(size: 10, weight: .bold))
                .foregroundStyle(tint)
                .tracking(1.5)
                .fixedSize()
            Rectangle()
                .fill(AppColors.ink.hairline.opacity(0.45))
                .frame(height: 1)
        }
    }
}

// MARK: - View Extensions

extension View {
    /// Field Dossier card: flat paper surface + 1px hairline + soft print shadow.
    func dossierCard(radius: CGFloat = 14, surface: Color = AppColors.paper.card) -> some View {
        self
            .background(surface, in: RoundedRectangle(cornerRadius: radius))
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1)
            )
            .shadow(color: AppColors.ink.primary.opacity(0.06), radius: 3, x: 0, y: 1)
    }

    func tacticalBorder(width: CGFloat, edges: [Edge], color: Color) -> some View {
        overlay(EdgeBorder(width: width, edges: edges).foregroundColor(color))
    }
}

struct EdgeBorder: Shape {
    var width: CGFloat
    var edges: [Edge]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for edge in edges {
            var x: CGFloat {
                switch edge {
                case .top, .bottom, .leading: return rect.minX
                case .trailing: return rect.maxX - width
                }
            }

            var y: CGFloat {
                switch edge {
                case .top, .leading, .trailing: return rect.minY
                case .bottom: return rect.maxY - width
                }
            }

            var w: CGFloat {
                switch edge {
                case .top, .bottom: return rect.width
                case .leading, .trailing: return width
                }
            }

            var h: CGFloat {
                switch edge {
                case .top, .bottom: return width
                case .leading, .trailing: return rect.height
                }
            }
            path.addRect(CGRect(x: x, y: y, width: w, height: h))
        }
        return path
    }
}

// MARK: - Dossier sheet parts
//
// The building sheet's look, pulled out so every bottom sheet (posts, lore,
// Wikipedia, plaques) reads as the same object: a full-bleed photo plate,
// a hairline, a kind row (square swatch + mono caps), a Syne title with a
// mono caps line under it, and 16pt margins. Hard corners throughout.

enum DossierSheet {
    /// Side margin for sheet content. Same as the building sheet.
    static let margin: CGFloat = 16
    /// Gap between blocks in the body.
    static let spacing: CGFloat = 16
    static let heroHeight: CGFloat = 260
}

/// Full-bleed photo at the top of a sheet, with the plate hairline under it.
/// Runs under the sheet's top edge like the building sheet's carousel.
struct DossierHero: View {
    let url: URL?
    var height: CGFloat = DossierSheet.heroHeight
    var onTap: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            CachedAsyncImage(url: url, contentMode: .fill)
                .frame(height: height)
                .frame(maxWidth: .infinity)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture { onTap?() }
            Rectangle().fill(AppColors.ink.hairline).frame(height: 1)
        }
    }
}

/// What this is: a square swatch and a mono caps label in its colour, with
/// optional meta (a year, a date) on the right.
struct DossierKindRow: View {
    let label: String
    let color: Color
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Rectangle().fill(color).frame(width: 10, height: 10)
            Text(label.uppercased())
                .font(.appMonospacedCaption(size: 11, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(color)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing.uppercased())
                    .font(.appMonospacedCaption(size: 11, weight: .semibold))
                    .tracking(1)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

/// Syne title with an optional mono caps line under it (address, place).
struct DossierTitleBlock: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.appTitle2)
                .tracking(-0.5)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle.uppercased())
                    .font(.appMonospacedCaption(size: 11, weight: .regular))
                    .tracking(0.5)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Mono caps section label.
struct DossierEyebrow: View {
    let text: String
    var color: Color = AppColors.ink.tertiary

    var body: some View {
        Text(text.uppercased())
            .font(.appMonospacedCaption(size: 10, weight: .bold))
            .tracking(1.5)
            .foregroundStyle(color)
    }
}

/// 1px warm hairline between sections.
struct DossierRule: View {
    var body: some View {
        Rectangle().fill(AppColors.ink.hairline).frame(height: 1).padding(.vertical, 4)
    }
}

extension View {
    /// The building sheet's story card: card surface, hairline, hard corners.
    func dossierPlate() -> some View {
        self
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppColors.paper.card, in: Rectangle())
            .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))
    }

    /// Sheet body margins, under the hero.
    func dossierSheetBody() -> some View {
        self
            .padding(.horizontal, DossierSheet.margin)
            .padding(.top, DossierSheet.spacing)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Paper background behind the whole sheet, edge to edge.
    func dossierSheetBackground() -> some View {
        self.background(AppColors.paper.background.ignoresSafeArea())
    }
}

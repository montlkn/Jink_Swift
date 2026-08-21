import SwiftUI
import CoreLocation

// MARK: - Bubble Nub
// Small downward-pointing triangle tail so the ink card still reads as the
// orb "speaking" — the editorial replacement for the old 3-circle cartoon nub.
// Anchored toward the bottom-trailing corner (above the orb).

/// Shared geometry so the bubble, the brief card and the orb agree on where
/// the tail lands. The orb's visible circle centre sits 60pt in from the screen
/// trailing edge (KitOrbPanel: 16pt panel inset, 64pt orb inside a 120pt glow
/// frame that overhangs the inset by 16pt). The cards inset 24pt, so the nub's
/// centre must be 36pt from their trailing edge to point straight down at it.
enum KitBubbleMetrics {
    static let cardWidth: CGFloat = 300
    static let nubWidth: CGFloat = 18
    static let nubHeight: CGFloat = 10
    /// Trailing inset of the nub inside the card, so nub centre == orb centre.
    static let nubTrailingInset: CGFloat = 36 - nubWidth / 2
}

private struct BubbleNub: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Kit Bubble
// Editorial ink card for Kit's commentary. Mirrors "Kit's read" in
// BuildingDetailSheet: a `KIT —` monospaced label, a hairline rule, then the
// line itself in a non-italic editorial body. A small downward nub points at
// the orb so it still reads as Kit speaking. Replaces the old cartoon cloud.

struct KitBubble: View {
    let text: String
    var tappable: Bool = false
    /// CTA treatment for the discovery-route offer — accent ring + glow so
    /// the bubble reads as "tap me", not passing commentary.
    var emphasized: Bool = false

    // Wide and short, not tall and narrow. At 196pt a single sentence became a
    // five-line column that read as a paragraph parked on the map; a bubble is
    // a caption. The full text, when there is more of it, lives in
    // `KitBriefCard`.
    //
    // 300 + the panel's 24pt trailing inset = 324, which still clears the
    // narrowest supported iPhone width, so the card can never overflow the
    // leading edge. The nub's trailing inset is measured from the card's
    // trailing edge, so widening the card does not move the tail off the orb.
    private let cardW: CGFloat = KitBubbleMetrics.cardWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                // KIT — masthead, monospaced like the Terminal Header
                Text("KIT —")
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .foregroundStyle(AppColors.accent)

                Divider().background(Color.primary.opacity(0.15))

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(text)
                        .font(.appSubheadline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineSpacing(2)
                        .lineLimit(4)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if tappable {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(width: cardW, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(
                        emphasized ? AppColors.accent.opacity(0.55) : Color.primary.opacity(tappable ? 0.16 : 0.10),
                        lineWidth: emphasized ? 1.5 : 1
                    )
            )
            .shadow(color: emphasized ? AppColors.accent.opacity(0.30) : .clear, radius: 10)

            // Nub points down at the orb's centre (see KitBubbleMetrics).
            BubbleNub()
                .fill(.regularMaterial)
                .frame(width: KitBubbleMetrics.nubWidth, height: KitBubbleMetrics.nubHeight)
                .overlay(
                    BubbleNub().stroke(Color.primary.opacity(0.10), lineWidth: 1)
                )
                .padding(.trailing, KitBubbleMetrics.nubTrailingInset)
                .frame(width: cardW, alignment: .trailing)
                .offset(y: -1)   // tuck under the card edge so the seam reads clean
        }
        .shadow(color: .black.opacity(0.15), radius: 12, x: 0, y: 5)
    }
}

// MARK: - Kit Brief Card
// Expanded form of Kit's area writeup — the bubble's hook grows into this
// card on tap. Same ink language as KitBubble (KIT — masthead, hairline,
// nub), just wider and with the body + optional tappable LOOK FOR line.

struct KitBriefCard: View {
    let brief: KitAreaBrief
    /// Set when `brief.anchorBin` resolves to a real pick — tapping the
    /// LOOK FOR line walks the user into it.
    var onLookFor: (() -> Void)? = nil
    let onClose: () -> Void

    private let cardW: CGFloat = KitBubbleMetrics.cardWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("KIT —")
                        .font(.appMonospacedCaption(size: 11, weight: .bold))
                        .foregroundStyle(AppColors.accent)
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                Divider().background(Color.primary.opacity(0.15))

                Text(brief.body)
                    .font(.appCallout)
                    .foregroundStyle(.primary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)

                if let look = brief.lookFor {
                    lookForLine(look)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(width: cardW, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.12), lineWidth: 1))

            BubbleNub()
                .fill(.regularMaterial)
                .frame(width: KitBubbleMetrics.nubWidth, height: KitBubbleMetrics.nubHeight)
                .overlay(BubbleNub().stroke(Color.primary.opacity(0.10), lineWidth: 1))
                .padding(.trailing, KitBubbleMetrics.nubTrailingInset)
                .frame(width: cardW, alignment: .trailing)
                .offset(y: -1)
        }
        .shadow(color: .black.opacity(0.15), radius: 12, x: 0, y: 5)
    }

    @ViewBuilder
    private func lookForLine(_ look: String) -> some View {
        let line = HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("LOOK FOR")
                .font(.appMonospacedCaption(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
            Text(look)
                .font(.appFootnote)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if onLookFor != nil {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppColors.accent)
            }
        }
        .padding(.top, 2)
        if let onLookFor {
            Button(action: onLookFor) { line }.buttonStyle(.plain)
        } else {
            line
        }
    }
}

// MARK: - Jink Mood

/// What the user wants to do right now.
///
/// These replace the old moods (curious / restless / contemplative). Mood was
/// the same nerdiness problem in miniature: nobody picks a Thursday evening by
/// selecting "contemplative". A detent has to name an activity a stranger
/// already has a word for, and let the archaeology be the reward for turning up.
enum JinkIntent: String, CaseIterable, Identifiable {
    case drink
    case food
    case buildings
    case lore

    var id: String { rawValue }

    /// Detent label on the wheel. Lowercase, plain, no jargon.
    var label: String {
        switch self {
        case .drink:     return "a drink"
        case .food:      return "something to eat"
        case .buildings: return "buildings"
        case .lore:      return "a story"
        }
    }

    /// One line under the label, in Kit's register.
    var hint: String {
        switch self {
        case .drink:     return "somewhere worth standing in"
        case .food:      return "close, and not a chain"
        case .buildings: return "the ones people walk past"
        case .lore:      return "something happened here"
        }
    }

    var symbol: String {
        switch self {
        case .drink:     return "wineglass"
        case .food:      return "fork.knife"
        case .buildings: return "building.columns"
        case .lore:      return "text.book.closed"
        }
    }
}

// MARK: - IntentInterpreter
// Single source of truth for translating a JinkIntent into algorithmic signal.
// Both the LLM call path (Grok prompt prefix) and the local ranking
// path (deterministic weights) read from here so the meaning of each mood
// is defined exactly once. Iterate on weights/copy here, not at call sites.

struct IntentBias {
    /// Sentence injected as a system-prompt prefix when calling Grok.
    /// Phrased as Kit's internal reasoning, not user-facing copy.
    let narrativePrompt: String

    /// Static attribute weights applied by the local ranking function.
    /// Keys are loose building-attribute tags; values bias selection.
    /// Positive weights promote, negative weights suppress.
    /// Keep keys aligned with attribute strings used in the buildings DB.
    let attributeWeights: [String: Double]

    /// Short comma-joined keyword string. Useful when a downstream caller
    /// needs a one-line bias hint (e.g. semantic search query augmentation)
    /// without the full narrative prompt.
    let keywordHint: String

    /// 9-dim vector over the archetype basis. ORDER MUST MATCH
    /// `AestheticProfile.normalizedVector`:
    ///   [classicist, romantic, stylist, modernist, industrialist,
    ///    visionary, popCulturalist, vernacularist, austerist]
    /// Blended with the user's aesthetic vector in `IntentInterpreter.blend`
    /// before being sent to the kit_canon_near RPC. Values roughly [0, 1] —
    /// the blend output is L2-normalized.
    let aestheticVector: [Double]
}

enum IntentInterpreter {
    static func bias(for intent: JinkIntent) -> IntentBias {
        switch intent {
        case .drink:
            return IntentBias(
                narrativePrompt: "The user wants a drink. Bias toward ground-floor commercial life and rooms worth standing in. Do not rank bars on their own merits — rank the building the bar is in, and say what the room used to be.",
                attributeWeights: [
                    "commercial": 1.0,
                    "dense_block": 0.6,
                    "scale_large": 0.2,
                    "sacred": -0.8
                ],
                keywordHint: "bar, room, ground floor",
                // Pop Culturalist + Modernist, with enough Romantic to prefer a
                // banking hall over a glass box.
                aestheticVector: [0.20, 0.40, 0.50, 0.70, 0.80, 0.40, 0.60, 0.30, 0.20]
            )
        case .food:
            return IntentBias(
                narrativePrompt: "The user wants somewhere to eat, close by. Bias toward local fabric over spectacle — the block's own places, not destinations. Mention what the building was before it fed anyone.",
                attributeWeights: [
                    "commercial": 1.0,
                    "residential_quiet": 0.4,
                    "scale_small": 0.4,
                    "sacred": -0.8
                ],
                keywordHint: "local, small, on the block",
                // Vernacularist-led — the ordinary fabric people actually eat in.
                aestheticVector: [0.30, 0.60, 0.30, 0.40, 0.50, 0.40, 0.50, 0.80, 0.40]
            )
        case .buildings:
            return IntentBias(
                narrativePrompt: "The user wants to look at buildings. Bias toward architectural merit and things most people walk past without noticing. Suppress canonical landmarks — they already have their story told.",
                attributeWeights: [
                    "obscure": 1.0,
                    "unusual": 1.0,
                    "landmark_canonical": -0.5
                ],
                keywordHint: "overlooked, unusual, worth stopping for",
                // Visionary + Modernist — the surprising and the well-made.
                aestheticVector: [0.30, 0.60, 0.50, 0.70, 0.60, 0.80, 0.40, 0.50, 0.30]
            )
        case .lore:
            return IntentBias(
                narrativePrompt: "The user wants a story. Bias toward places where something happened — scandal, disaster, a life lived. Lead with the event, not the architecture. Suppress buildings famous for being famous.",
                attributeWeights: [
                    "lore_density": 1.4,
                    "obscure": 0.8,
                    "landmark_canonical": -0.6
                ],
                keywordHint: "happened here, story, scandal",
                // Romantic + Vernacularist — the haunted and the everyday.
                aestheticVector: [0.20, 0.80, 0.40, 0.30, 0.40, 0.70, 0.50, 0.70, 0.30]
            )
        }
    }

    /// α controls how strongly intent pulls the canon away from the user's
    /// archetype. 0.4 is the starting point — too low and mood is invisible,
    /// too high and the user's archetype disappears. Tune by feel.
    static let intentBlendAlpha: Double = 0.4

    /// Blend a user aesthetic vector with a mood vector. Result is L2-normalized
    /// so cosine-distance ranking stays comparable to the unblended path.
    /// Returns nil only when both inputs are nil (no signal to send the RPC).
    static func blend(
        userVector: [Double]?,
        intent: JinkIntent?,
        alpha: Double = intentBlendAlpha
    ) -> [Double]? {
        let moodVec = intent.map { bias(for: $0).aestheticVector }
        switch (userVector, moodVec) {
        case (nil, nil):
            return nil
        case (let u?, nil):
            return u
        case (nil, let mv?):
            return l2normalize(mv)
        case (let u?, let mv?):
            // Mismatched lengths would be a programming error; fall back to user
            // vector rather than producing a silently wrong blend.
            guard u.count == mv.count else { return u }
            let blended = zip(u, mv).map { $0 * (1.0 - alpha) + $1 * alpha }
            return l2normalize(blended)
        }
    }

    private static func l2normalize(_ v: [Double]) -> [Double] {
        let norm = v.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0 else { return v }
        return v.map { $0 / norm }
    }
}

// MARK: - Neighborhood Snark
// Hand-authored, provable commentary keyed to coarse NYC neighborhood
// bounding boxes. Bubbles only fire when the user is *inside* one of these
// boxes — Kit isn't allowed to riff about a neighborhood she can't confirm
// you're in. Tap should open the best Kit pick visible in that area so the
// snark always lands on a real building. Coordinates are rough axis-aligned
// rectangles in (minLat, maxLat, minLng, maxLng). Good enough for a snark
// trigger; we don't need polygon-perfect boundaries.

struct KitNeighborhood {
    let name: String
    let minLat: Double
    let maxLat: Double
    let minLng: Double
    let maxLng: Double
    let lines: [String]

    func contains(_ coord: CLLocationCoordinate2D) -> Bool {
        coord.latitude >= minLat && coord.latitude <= maxLat
            && coord.longitude >= minLng && coord.longitude <= maxLng
    }
}

enum KitNeighborhoodSnark {
    /// Lookup the neighborhood the user is currently in, if any. Returns the
    /// first match — boxes shouldn't overlap meaningfully.
    static func neighborhood(at coord: CLLocationCoordinate2D) -> KitNeighborhood? {
        all.first(where: { $0.contains(coord) })
    }

    static let all: [KitNeighborhood] = [
        KitNeighborhood(
            name: "Times Square",
            minLat: 40.754, maxLat: 40.762,
            minLng: -73.992, maxLng: -73.982,
            lines: [
                "Tourist trap. Want me to get you out of here?",
                "I know a place away from all this mayhem.",
                "The good stuff is two avenues in either direction."
            ]
        ),
        KitNeighborhood(
            name: "Bushwick",
            minLat: 40.690, maxLat: 40.715,
            minLng: -73.935, maxLng: -73.895,
            lines: [
                "Bushwick. Half the walls are better than the buildings.",
                "Lofts, taquerias, and one really good cornice.",
                "Everyone's wearing the same coat. The architecture isn't."
            ]
        ),
        KitNeighborhood(
            name: "SoHo",
            minLat: 40.720, maxLat: 40.728,
            minLng: -74.005, maxLng: -73.995,
            lines: [
                "SoHo. Cast iron everywhere — look above the storefronts.",
                "The buildings are older than the boutiques. Look up."
            ]
        ),
        KitNeighborhood(
            name: "Financial District",
            minLat: 40.700, maxLat: 40.715,
            minLng: -74.018, maxLng: -74.000,
            lines: [
                "FiDi. Half temples to capital, half parking garages.",
                "The street grid lies. The buildings don't."
            ]
        ),
        KitNeighborhood(
            name: "Williamsburg",
            minLat: 40.706, maxLat: 40.722,
            minLng: -73.970, maxLng: -73.948,
            lines: [
                "Williamsburg. The waterfront's new, the brickwork isn't.",
                "Skip the condos. The factories are the story."
            ]
        ),
        KitNeighborhood(
            name: "Midtown",
            minLat: 40.748, maxLat: 40.765,
            minLng: -73.985, maxLng: -73.970,
            lines: [
                "Midtown's a canyon. The light's the point, not the lobbies.",
                "Office towers stacked like dominos. Pick the odd one out."
            ]
        ),
        KitNeighborhood(
            name: "Lower East Side",
            minLat: 40.713, maxLat: 40.725,
            minLng: -73.995, maxLng: -73.978,
            lines: [
                "LES. Tenement bones under the bars.",
                "Six-story walk-ups all the way down. That's the texture."
            ]
        ),
        KitNeighborhood(
            name: "Upper East Side",
            minLat: 40.764, maxLat: 40.790,
            minLng: -73.970, maxLng: -73.948,
            lines: [
                "UES. Limestone, doormen, very little to argue with.",
                "The museums do the heavy lifting here."
            ]
        ),
        KitNeighborhood(
            name: "Harlem",
            minLat: 40.800, maxLat: 40.825,
            minLng: -73.960, maxLng: -73.930,
            lines: [
                "Harlem. The brownstones are the canon.",
                "Look at the church facades. They're doing more than the avenues."
            ]
        ),
        KitNeighborhood(
            name: "DUMBO",
            minLat: 40.700, maxLat: 40.708,
            minLng: -73.995, maxLng: -73.980,
            lines: [
                "DUMBO. The bridges are the architecture.",
                "Cobblestones and warehouses. Don't overthink it."
            ]
        )
    ]
}

// MARK: - Kit Pre-Personalization Nudge Sheet
// Shown when the user taps the orb before completing the quiz / accumulating
// any aesthetic signal. Kit gently suggests the lens quiz but lets the user
// continue to pick a mood anyway — drift is available immediately per the
// reframe spec (the algorithm just gets better as the profile sharpens).

struct KitNudgeSheet: View {
    let aesthetic: AestheticProfile
    let onTakeQuiz: () -> Void
    let onContinue: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                ArchetypeOrb(aesthetic: aesthetic, size: 96)
                    .frame(width: 96, height: 96)

                VStack(spacing: 8) {
                    Text("I don't know you yet.")
                        .font(.appTitle3)
                        .multilineTextAlignment(.center)
                    Text("The quiz tunes my lens to yours. Two minutes — or pick a mood and I learn as we go.")
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
            .padding(.top, 32)
            .padding(.bottom, 24)

            VStack(spacing: 12) {
                Button {
                    onTakeQuiz()
                    dismiss()
                } label: {
                    Text("Take the quiz")
                        .font(.appHeadline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(AppColors.accent, in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)

                Button {
                    onContinue()
                    dismiss()
                } label: {
                    Text("Just pick a mood")
                        .font(.appSubheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)

            Spacer(minLength: 24)
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Mood Arc
//
// The mood picker. Replaces the old bottom sheet: a tap on the orb fans three
// compact pills out on an arc around it, sweeping up-and-left away from the
// screen corner so nothing is clipped. Labels only — the longer "hint" copy
// belonged to a sheet with room for it and reads as clutter at this size.
//
// Positioned as a centre-aligned overlay on the orb's frame, so (0,0) is the
// orb's centre. Pills climb up-and-left: their trailing edges ride an 88pt
// circle around the orb, stepped 38pt vertically so they never collide with
// each other or with the orb, and never reach far enough left to clip.

struct MoodArcPills: View {
    let isOpen: Bool
    let onPick: (JinkIntent) -> Void

    /// Radius of the arc the pills' TRAILING edges ride on, measured from the
    /// orb's centre. The orb's visible circle is 32pt in radius, so 88 keeps
    /// every pill's near edge well clear of it.
    private let radius: CGFloat = 88

    /// Vertical distance between adjacent pills. Pills are ~33pt tall, so 38
    /// leaves a small gap — the arc is stepped by EQUAL VERTICAL SPACING
    /// rather than equal angle, because equal angles on a circle bunch the
    /// pills near the horizontal where their width makes them collide.
    private let rowStep: CGFloat = 38

    /// Uniform pill width. Fixed (rather than hug-the-text) so the trailing
    /// edges can be placed on the arc from a known half-width, and so the
    /// three read as one cluster instead of three ragged chips.
    private let pillWidth: CGFloat = 128

    /// Centre offset for pill `idx`, relative to the orb's centre. The pill's
    /// trailing edge sits on the circle; y walks down the arc one `rowStep` at
    /// a time from the top. Count-derived: more moods simply continue the
    /// sweep down-and-left, still evenly spaced and still clear of the orb.
    private func offset(_ idx: Int) -> CGSize {
        let y = min(radius, max(-radius, -radius + CGFloat(idx) * rowStep))
        let edgeX = -(radius * radius - y * y).squareRoot()
        return CGSize(width: edgeX - pillWidth / 2, height: y)
    }

    var body: some View {
        ZStack {
            ForEach(Array(JinkIntent.allCases.enumerated()), id: \.element.id) { idx, mood in
                let target = offset(idx)
                Button { onPick(mood) } label: {
                    Text(mood.label)
                        .font(.appFootnote)
                        .foregroundStyle(AppColors.accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: pillWidth, height: 33)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().stroke(AppColors.accent.opacity(0.45), lineWidth: 1))
                        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .offset(
                    x: isOpen ? target.width : 0,
                    y: isOpen ? target.height : 0
                )
                .scaleEffect(isOpen ? 1 : 0.5, anchor: .bottomTrailing)
                .opacity(isOpen ? 1 : 0)
                // Staggered spring — outward in order on open, inward in
                // reverse on close, so the fan collapses back into the orb.
                .animation(
                    .spring(response: 0.36, dampingFraction: 0.72)
                        .delay(Double(isOpen ? idx : (JinkIntent.allCases.count - 1 - idx)) * 0.045),
                    value: isOpen
                )
                .allowsHitTesting(isOpen)
                .accessibilityLabel("Mood: \(mood.label)")
            }
        }
        .allowsHitTesting(isOpen)
    }
}

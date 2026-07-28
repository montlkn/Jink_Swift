import SwiftUI
import CoreLocation

// MARK: - Kit Orb Badge
// Small archetype-colored orb that lives in the bottom-right of the map.
// Tapping it opens the Jink mood prompt.

struct KitOrbBadge: View {
    let aesthetic: AestheticProfile
    let action: () -> Void
    /// Optional bubble text that floats above the orb. Nil = no bubble.
    /// Caller controls when the bubble appears and clears.
    var bubbleText: String? = nil
    /// Optional action invoked when the user taps the bubble. When non-nil
    /// the bubble renders as a button (with a small affordance) so the user
    /// can act on Kit's suggestion. Nil = decorative bubble only.
    var onBubbleTap: (() -> Void)? = nil
    /// Invoked when the user taps a non-actionable bubble (dismiss early).
    var onBubbleDismiss: (() -> Void)? = nil
    /// Currently active mood, if any. Renders a small pill to the left of
    /// the orb showing the label with an × to clear. Nil = no pill.
    var activeMood: JinkMood? = nil
    /// Invoked when the user taps the × on the active-mood pill.
    var onClearMood: (() -> Void)? = nil
    /// When true, shifts the bubble upward to avoid overlapping the layer panel.
    var layerPanelOpen: Bool = false

    // ArchetypeOrb has an internal frame of (size + 80) for its outer glow
    // layers. When anchored to a corner, that buffer pushes the visible orb
    // center too far from the edge. Constrain the badge to a tighter frame
    // (size + 24) so the orb sits closer to the corner while still letting
    // some glow bleed.
    private let orbSize: CGFloat = 56

    @State private var revealedText: String = ""
    @State private var revealTask: Task<Void, Never>? = nil

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            // Bubble floats above + to the left of the orb. Shifts higher
            // when the layer panel is open to avoid overlapping the toggles.
            if let _ = bubbleText, !revealedText.isEmpty {
                Group {
                    if let tap = onBubbleTap {
                        Button(action: tap) {
                            KitBubble(text: revealedText, tappable: true)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button(action: { onBubbleDismiss?() }) {
                            KitBubble(text: revealedText, tappable: false)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .offset(x: -16, y: -(orbSize + 18))
                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottomTrailing)))
            }

            ArchetypeOrb(aesthetic: aesthetic, size: orbSize, tapAction: action, animatedGlow: false)
                .frame(width: orbSize + 24, height: orbSize + 24)
                .accessibilityLabel("Kit — start a jink")

            // Active-mood pill — sits left of the orb so the user always has
            // a way to clear a sticky mood. Without this, picking "curious"
            // once and never starting a jink leaves the canon tinted forever.
            if let mood = activeMood {
                MoodPill(label: mood.label, onClear: onClearMood ?? {})
                    .offset(x: -(orbSize + 12), y: -(orbSize / 2 - 14))
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .animation(.easeOut(duration: 0.35), value: bubbleText)
        .animation(.easeOut(duration: 0.25), value: activeMood)
        .onChange(of: bubbleText) { _, newVal in
            revealTask?.cancel()
            revealedText = ""
            guard let full = newVal, !full.isEmpty else { return }
            // Stream characters at ~28ms each, but cap total duration at ~1.5s
            // so long lines don't drag. Minimum delay 18ms, max 28ms.
            let charCount = full.count
            let delayNs = charCount > 54
                ? UInt64(max(18, 1500 / charCount) * 1_000_000)
                : 28_000_000
            revealTask = Task {
                for char in full {
                    guard !Task.isCancelled else { return }
                    revealedText.append(char)
                    try? await Task.sleep(nanoseconds: delayNs)
                }
            }
        }
    }
}

// MARK: - Mood Pill
// Small dismissable indicator that surfaces the active mood and lets the
// user clear it. Lives next to the Kit orb in the map overlay.

private struct MoodPill: View {
    let label: String
    let onClear: () -> Void

    var body: some View {
        // Whole pill is the clear target — not just a tiny ×. Tapping anywhere
        // on it removes the mood, so a stuck mood is always one obvious tap away.
        Button(action: onClear) {
            HStack(spacing: 6) {
                Text("MOOD")
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                Text(label.lowercased())
                    .font(.appFootnote)
                    .foregroundStyle(.primary)
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary, Color.primary.opacity(0.12))
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear \(label) mood")
        .accessibilityHint("Removes the active mood filter")
    }
}

// MARK: - Bubble Nub
// Small downward-pointing triangle tail so the ink card still reads as the
// orb "speaking" — the editorial replacement for the old 3-circle cartoon nub.
// Anchored toward the bottom-trailing corner (above the orb).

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
    private let cardW: CGFloat = 260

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
                        .font(.appFootnote)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineSpacing(1)
                        .lineLimit(3)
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

            // Nub points down toward the orb, offset to the trailing side.
            BubbleNub()
                .fill(.regularMaterial)
                .frame(width: 18, height: 10)
                .overlay(
                    BubbleNub().stroke(Color.primary.opacity(0.10), lineWidth: 1)
                )
                .padding(.trailing, 28)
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

    private let cardW: CGFloat = 280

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
                .frame(width: 18, height: 10)
                .overlay(BubbleNub().stroke(Color.primary.opacity(0.10), lineWidth: 1))
                .padding(.trailing, 28)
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

enum JinkMood: String, CaseIterable, Identifiable {
    case curious
    case restless
    case contemplative

    var id: String { rawValue }

    var label: String {
        switch self {
        case .curious:       return "curious"
        case .restless:      return "restless"
        case .contemplative: return "contemplative"
        }
    }

    var hint: String {
        switch self {
        case .curious:       return "show me something I haven't seen"
        case .restless:      return "I want to cover ground"
        case .contemplative: return "somewhere to slow down"
        }
    }

}

// MARK: - MoodInterpreter
// Single source of truth for translating a JinkMood into algorithmic signal.
// Both the LLM call path (Grok prompt prefix) and the local ranking
// path (deterministic weights) read from here so the meaning of each mood
// is defined exactly once. Iterate on weights/copy here, not at call sites.

struct MoodBias {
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
    /// Blended with the user's aesthetic vector in `MoodInterpreter.blend`
    /// before being sent to the kit_canon_near RPC. Values roughly [0, 1] —
    /// the blend output is L2-normalized.
    let aestheticVector: [Double]
}

enum MoodInterpreter {
    static func bias(for mood: JinkMood) -> MoodBias {
        switch mood {
        case .curious:
            return MoodBias(
                narrativePrompt: "The user is curious — bias toward buildings that are lesser-known, unusual, or have a story most people walk past without noticing. Favor surprise over canonical landmarks.",
                attributeWeights: [
                    "obscure": 1.2,
                    "unusual": 1.0,
                    "lore_density": 0.8,
                    "landmark_canonical": -0.4
                ],
                keywordHint: "unusual, lesser-known, surprising",
                // Visionary + Vernacularist + Romantic — surprise, weirdness,
                // the buildings people walk past without noticing.
                aestheticVector: [0.10, 0.70, 0.40, 0.30, 0.50, 0.90, 0.40, 0.60, 0.20]
            )
        case .restless:
            return MoodBias(
                narrativePrompt: "The user is restless — bias toward kinetic, dense, commercial, and lively urban scenes. Favor buildings near foot traffic and ground-floor activity. Suggest motion.",
                attributeWeights: [
                    "commercial": 1.0,
                    "dense_block": 0.8,
                    "scale_large": 0.6,
                    "intimate": -0.6,
                    "residential_quiet": -0.4
                ],
                keywordHint: "kinetic, lively, dense",
                // Modernist + Industrialist + Pop Culturalist — kinetic, dense,
                // commercial, scaled-up.
                aestheticVector: [0.20, 0.30, 0.50, 0.80, 0.90, 0.40, 0.70, 0.30, 0.10]
            )
        case .contemplative:
            return MoodBias(
                narrativePrompt: "The user is contemplative — bias toward quiet, intimate, small-scale buildings. Favor courtyards, residential side streets, sacred or memorial spaces. Suggest pause.",
                attributeWeights: [
                    "intimate": 1.2,
                    "residential_quiet": 1.0,
                    "sacred": 0.8,
                    "scale_small": 0.6,
                    "commercial": -0.4,
                    "scale_large": -0.4
                ],
                keywordHint: "quiet, intimate, small-scale",
                // Classicist + Austerist + Vernacularist — refined, restrained,
                // rooted in the local.
                aestheticVector: [0.80, 0.50, 0.30, 0.20, 0.10, 0.20, 0.10, 0.70, 0.90]
            )
        }
    }

    /// α controls how strongly mood pulls the canon away from the user's
    /// archetype. 0.4 is the starting point — too low and mood is invisible,
    /// too high and the user's archetype disappears. Tune by feel.
    static let moodBlendAlpha: Double = 0.4

    /// Blend a user aesthetic vector with a mood vector. Result is L2-normalized
    /// so cosine-distance ranking stays comparable to the unblended path.
    /// Returns nil only when both inputs are nil (no signal to send the RPC).
    static func blend(
        userVector: [Double]?,
        mood: JinkMood?,
        alpha: Double = moodBlendAlpha
    ) -> [Double]? {
        let moodVec = mood.map { bias(for: $0).aestheticVector }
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

// MARK: - Jink Mood Sheet

struct JinkMoodSheet: View {
    let aesthetic: AestheticProfile
    let onPick: (JinkMood) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            // Monospaced masthead — matches the Terminal Header register.
            HStack(spacing: 12) {
                Text("IN THE MOOD FOR")
                    .font(.appMonospacedCaption(size: 14, weight: .bold))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            Divider().background(Color.primary).padding(.horizontal, 20).padding(.top, 6)

            VStack(spacing: 16) {
                ArchetypeOrb(aesthetic: aesthetic, size: 96)
                    .frame(width: 96, height: 96)
            }
            .padding(.top, 24)
            .padding(.bottom, 24)

            // Mood chips — AskMore affordance (accent hairline + tint).
            VStack(spacing: 12) {
                ForEach(JinkMood.allCases) { mood in
                    Button {
                        onPick(mood)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(mood.label)
                                .font(.appHeadline)
                                .foregroundStyle(AppColors.accent)
                            Text(mood.hint)
                                .font(.appSubheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 16)
                        .padding(.horizontal, 20)
                        .background(AppColors.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13)
                                .stroke(AppColors.accent.opacity(0.22), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)

            Spacer(minLength: 24)
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

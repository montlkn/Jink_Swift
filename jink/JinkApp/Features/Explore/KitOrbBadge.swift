import SwiftUI

// MARK: - Kit Orb Badge
// Small archetype-colored orb that lives in the bottom-right of the map.
// Tapping it opens the Jink mood prompt.

struct KitOrbBadge: View {
    let aesthetic: AestheticProfile
    let action: () -> Void
    /// Optional bubble text that floats above the orb. Nil = no bubble.
    /// Caller controls when the bubble appears and clears.
    var bubbleText: String? = nil

    // ArchetypeOrb has an internal frame of (size + 80) for its outer glow
    // layers. When anchored to a corner, that buffer pushes the visible orb
    // center too far from the edge. Constrain the badge to a tighter frame
    // (size + 24) so the orb sits closer to the corner while still letting
    // some glow bleed.
    private let orbSize: CGFloat = 56

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            // Bubble floats above + to the left of the orb. Anchored so the
            // bubble grows up-and-left without shifting the orb position.
            if let text = bubbleText, !text.isEmpty {
                KitBubble(text: text)
                    .offset(x: -16, y: -(orbSize + 18))
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottomTrailing)))
            }

            ArchetypeOrb(aesthetic: aesthetic, size: orbSize, tapAction: action)
                .frame(width: orbSize + 24, height: orbSize + 24)
                .accessibilityLabel("Kit — start a jink")
        }
        .animation(.easeOut(duration: 0.35), value: bubbleText)
    }
}

// MARK: - Kit Bubble
// Speech-bubble surface for Kit's editorial commentary. Appears ephemerally
// above the orb. Hand-set kerning + serif italic gives a quieter, more
// editorial register than a system tooltip.

private struct KitBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.appCallout.italic())
            .foregroundStyle(.primary)
            .multilineTextAlignment(.trailing)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 220, alignment: .trailing)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
    }
}

// MARK: - Jink Mood

enum JinkMood: String, CaseIterable, Identifiable {
    case curious
    case restless
    case contemplative

    var id: String { rawValue }

    // Placeholder copy. Final voice pass in Phase 5.
    var label: String {
        switch self {
        case .curious:       return "Curious"
        case .restless:      return "Restless"
        case .contemplative: return "Contemplative"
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
// Both the LLM call path (Grok/Gemini prompt prefix) and the local ranking
// path (deterministic weights) read from here so the meaning of each mood
// is defined exactly once. Iterate on weights/copy here, not at call sites.

struct MoodBias {
    /// Sentence injected as a system-prompt prefix when calling Grok/Gemini.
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
                keywordHint: "unusual, lesser-known, surprising"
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
                keywordHint: "kinetic, lively, dense"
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
                keywordHint: "quiet, intimate, small-scale"
            )
        }
    }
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

                // Placeholder copy. Final voice pass in Phase 5.
                VStack(spacing: 8) {
                    Text("I don't know you yet.")
                        .font(.appTitle3)
                        .multilineTextAlignment(.center)
                    Text("The quiz tunes my lens to yours. Two minutes. Or pick a mood anyway — I'll learn as we go.")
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
                    Text("Pick a mood anyway")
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
            // Header — Kit's voice. Placeholder copy.
            VStack(spacing: 12) {
                ArchetypeOrb(aesthetic: aesthetic, size: 96)
                    .frame(width: 96, height: 96)

                Text("What are you in the mood for?")
                    .font(.appTitle3)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            .padding(.top, 32)
            .padding(.bottom, 24)

            // Mood chips
            VStack(spacing: 12) {
                ForEach(JinkMood.allCases) { mood in
                    Button {
                        onPick(mood)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(mood.label)
                                .font(.appHeadline)
                                .foregroundStyle(.primary)
                            Text(mood.hint)
                                .font(.appSubheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 16)
                        .padding(.horizontal, 20)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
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

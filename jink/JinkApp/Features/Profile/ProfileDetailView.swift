import SwiftUI

// MARK: - Profile Detail View

struct ProfileDetailView: View {
    let profile: Profile
    let aestheticProfile: AestheticProfile
    @Environment(\.dismiss) var dismiss
    @Environment(AppState.self) private var appState
    @State private var selectedArchetype: ArchetypeInfo? = nil
    @State private var showQuiz = false
    @State private var showSignOutConfirm = false
    @State private var showTuneKit = false

    var sortedArchetypes: [(name: String, score: Double, color: Color, bio: String)] {
        aestheticProfile.all.sorted { $0.score > $1.score }
    }

    private var summaryText: String {
        guard let dom = sortedArchetypes.first else {
            return "Your architectural sensibility is taking shape — scan buildings and take the quiz to refine it."
        }
        return dom.bio
    }

    var body: some View {
        VStack(spacing: 0) {
            AppHeader(
                title: "Your lens",
                backAction: { dismiss() },
                context: .screen
            )

            ScrollView {
                VStack(spacing: 0) {

                    // ── ORB ──────────────────────────────────────
                    ArchetypeOrb(aesthetic: aestheticProfile)
                        .padding(.vertical, Spacing.xxl)       // intentional: orb breathes more than text sections
                        .padding(.horizontal, Inset.screenH)
                    Divider()

                    // ── SUMMARY ──────────────────────────────────
                    VStack(alignment: .leading, spacing: Spacing.s + 2) {
                        Text("ESSENCE")
                            .font(.appCaptionBold)
                            .kerning(2)
                            .foregroundStyle(.secondary)
                        Text(summaryText)
                            .font(.appBody)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Inset.screenH)
                    .padding(.vertical, Inset.screenV + 4)
                    Divider()

                    // ── TOP 3 ─────────────────────────────────────
                    VStack(spacing: 0) {
                        sectionLabel("LEAD ARCHETYPES")

                        ForEach(sortedArchetypes.prefix(3).indices, id: \.self) { idx in
                            let arch = sortedArchetypes[idx]
                            let info = ArchetypeInfo.all[arch.name]
                            Button {
                                if let info = info {
                                    selectedArchetype = ArchetypeInfo(
                                        name: arch.name, color: arch.color, score: arch.score,
                                        tagline: info.tagline, vibes: info.vibes,
                                        coreConcept: info.coreConcept, coreQualities: info.coreQualities,
                                        movements: info.movements, urbanExpression: info.urbanExpression
                                    )
                                }
                            } label: {
                                PrimaryArchetypeRow(
                                    rank: idx + 1,
                                    name: arch.name,
                                    tagline: info?.tagline ?? "",
                                    score: arch.score,
                                    color: arch.color,
                                    bio: arch.bio
                                )
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                    Divider()

                    // ── FULL LIST ─────────────────────────────────
                    VStack(spacing: 0) {
                        sectionLabel("FULL READING", trailing: "\(sortedArchetypes.count)")

                        ForEach(sortedArchetypes.indices, id: \.self) { idx in
                            let arch = sortedArchetypes[idx]
                            Button {
                                if let info = ArchetypeInfo.all[arch.name] {
                                    selectedArchetype = ArchetypeInfo(
                                        name: arch.name, color: arch.color, score: arch.score,
                                        tagline: info.tagline, vibes: info.vibes,
                                        coreConcept: info.coreConcept, coreQualities: info.coreQualities,
                                        movements: info.movements, urbanExpression: info.urbanExpression
                                    )
                                }
                            } label: {
                                HStack(spacing: Spacing.m) {
                                    Text(String(format: "%02d", idx + 1))
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 24, alignment: .leading)
                                    Text(arch.name)
                                        .font(.appSubheadlineBold)
                                    Spacer()
                                    // inline score bar
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Rectangle()
                                                .fill(Color(.systemFill))
                                                .frame(height: 2)
                                            Rectangle()
                                                .fill(arch.color)
                                                .frame(width: geo.size.width * arch.score, height: 2)
                                        }
                                        .frame(maxHeight: .infinity)
                                    }
                                    .frame(width: 60, height: 16)
                                    Text(String(format: "%.0f%%", arch.score * 100))
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 34, alignment: .trailing)
                                }
                                .padding(.horizontal, Inset.screenH)
                                .padding(.vertical, Inset.rowV)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if idx < sortedArchetypes.count - 1 {
                                Divider().padding(.leading, Inset.screenH)
                            }
                        }
                    }
                    Divider()

                    // ── EXPLORE ───────────────────────────────────
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        Text("ASK KIT")
                            .font(.appCaptionBold)
                            .kerning(2)
                            .foregroundStyle(.secondary)
                        AskMoreButton(context: .aestheticProfile(profile: aestheticProfile))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Inset.screenH)
                    .padding(.vertical, Inset.screenV + 4)
                    Divider()

                    // ── TUNE KIT ──────────────────────────────────
                    Button {
                        showTuneKit = true
                    } label: {
                        HStack(spacing: Spacing.m) {
                            VStack(alignment: .leading, spacing: Spacing.xs) {
                                Text("Tune Kit")
                                    .font(.appSubheadlineBold)
                                tuneKitSubtitle
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "slider.horizontal.3")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, Inset.screenH)
                        .padding(.vertical, Inset.screenV)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider()

                    // ── ACTIONS ───────────────────────────────────
                    VStack(spacing: 0) {
                        Button {
                            showQuiz = true
                        } label: {
                            HStack {
                                Text("Take the quiz")
                                    .font(.appSubheadlineBold)
                                Spacer()
                                Image(systemName: "plus.bubble")
                            }
                            .padding(.horizontal, Inset.screenH)
                            .padding(.vertical, Inset.screenV)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()

                        Button(role: .destructive) {
                            showSignOutConfirm = true
                        } label: {
                            HStack {
                                Text("Sign out")
                                    .font(.appSubheadlineBold)
                                    .foregroundStyle(.red)
                                Spacer()
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .foregroundStyle(.red)
                            }
                            .padding(.horizontal, Inset.screenH)
                            .padding(.vertical, Inset.screenV)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .confirmationDialog("Sign Out?", isPresented: $showSignOutConfirm, titleVisibility: .visible) {
                            Button("Sign Out", role: .destructive) { Task { try? await appState.signOut() } }
                            Button("Cancel", role: .cancel) { }
                        }
                    }

                    Spacer().frame(height: Spacing.xxxl + Spacing.s)
                }
            }
        }
        .background(Color.clear)
        .appHeaderScreenChrome()
        .sheet(item: $selectedArchetype) { info in
            ArchetypeDetailSheet(info: info)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showQuiz) {
            OnboardingQuizView(isPresented: $showQuiz)
        }
        .sheet(isPresented: $showTuneKit) {
            TuneKitSheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var tuneKitSubtitle: Text {
        let picks = appState.loreTaste?.picks ?? []
        if picks.isEmpty {
            return Text("Tell Kit what kind of lore you want first")
        }
        return Text(picks.map { "\($0.icon) \($0.label)" }.joined(separator: " · "))
    }

    /// Consistent section eyebrow — replaces the repeated `.top,20`/`.bottom,4`
    /// orphan padding pattern. Optional trailing count, right-aligned.
    @ViewBuilder
    private func sectionLabel(_ title: String, trailing: String? = nil) -> some View {
        HStack {
            Text(title)
                .font(.appCaptionBold)
                .kerning(2)
                .foregroundStyle(.secondary)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, Inset.screenH)
        .padding(.top, Inset.screenV + 4)
        .padding(.bottom, Spacing.s)
    }
}

// MARK: - Primary Archetype Row (top 3)

private struct PrimaryArchetypeRow: View {
    let rank: Int
    let name: String
    let tagline: String
    let score: Double
    let color: Color
    let bio: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s + 2) {
                Text(String(format: "%02d", rank))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.tertiary)
                VStack(alignment: .leading, spacing: Spacing.xs - 1) {
                    Text(name.uppercased())
                        .font(.appSubheadlineBold)
                        .kerning(0.5)
                    Text(tagline)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(String(format: "%.0f%%", score * 100))
                    .font(.system(size: 22, weight: .black, design: .monospaced))
                    .foregroundStyle(color)
            }
            .padding(.horizontal, Inset.screenH)
            .padding(.top, Inset.screenV)

            if !bio.isEmpty {
                Text(bio)
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Inset.screenH)
                    .padding(.top, Spacing.s)
            }

            // score bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color(.systemFill))
                    Rectangle().fill(color).frame(width: geo.size.width * score)
                }
            }
            .frame(height: 2)
            .padding(.top, Spacing.m + 2)
        }
        .padding(.bottom, Inset.screenV)
        .contentShape(Rectangle())
    }
}

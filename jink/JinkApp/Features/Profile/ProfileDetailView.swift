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

    var sortedArchetypes: [(name: String, score: Double, color: Color, bio: String)] {
        let all = aestheticProfile.all
        let sorted = all.sorted { $0.score > $1.score }
        return sorted
    }

    private var summaryText: String {
        guard let dom = sortedArchetypes.first else { return "Your architectural sensibility is taking shape — scan buildings and take the quiz to refine it." }
        return dom.bio
    }

    var body: some View {
        VStack(spacing: 0) {
            TerminalHeader(
                title: "AESTHETIC_PROFILE",
                status: "CALIBRATED",
                backAction: { dismiss() },
                context: .screen
            )

            ScrollView {
                VStack(spacing: 24) {
                    // Orb
                    ArchetypeOrb(aesthetic: aestheticProfile)
                        .padding(.top, 8)

                    // AI Summary (top 3)
                    VStack(alignment: .leading, spacing: 12) {
                        Text("AESTHETIC ESSENCE")
                            .font(.appCaptionBold)
                            .foregroundStyle(.secondary)
                            .kerning(1.5)

                        Text(summaryText)
                            .font(.appBodySM)
                            .lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 24)

                    // Top 3 archetype cards
                    ForEach(sortedArchetypes.prefix(3).indices, id: \.self) { idx in
                        let arch = sortedArchetypes[idx]
                        let info = ArchetypeInfo.all[arch.name]
                        ArchetypeCardView(
                            name: arch.name,
                            tagline: info?.tagline ?? "",
                            vibes: info?.vibes ?? [],
                            color: arch.color,
                            score: arch.score,
                            bio: arch.bio
                        )
                        .onTapGesture {
                            if let info = info {
                                selectedArchetype = ArchetypeInfo(
                                    name: arch.name, color: arch.color, score: arch.score,
                                    tagline: info.tagline, vibes: info.vibes,
                                    coreConcept: info.coreConcept, coreQualities: info.coreQualities,
                                    movements: info.movements, urbanExpression: info.urbanExpression
                                )
                            }
                        }
                    }

                    // Full list
                    VStack(spacing: 12) {
                        Text("All Archetypes")
                            .font(.appHeadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal)

                        VStack(spacing: 8) {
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
                                    ArchetypeRowView(name: arch.name, score: arch.score, color: arch.color)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }

                    Divider().padding(.horizontal)

                    // Ask More — aesthetic profile chat
                    VStack(alignment: .leading, spacing: 12) {
                        Text("EXPLORE YOUR TASTE")
                            .font(.appCaptionBold)
                            .foregroundStyle(.secondary)
                            .kerning(1.5)
                            .padding(.horizontal, 24)

                        AskMoreButton(context: .aestheticProfile(profile: aestheticProfile))
                            .padding(.horizontal, 24)
                    }

                    Divider().padding(.horizontal)

                    // Retake quiz
                    Button {
                        showQuiz = true
                    } label: {
                        Label("Ask more questions", systemImage: "plus.bubble")
                            .font(.appSubheadlineBold)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal)

                    Divider().padding(.horizontal)

                    Button(role: .destructive) {
                        showSignOutConfirm = true
                    } label: {
                        Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                            .font(.appSubheadlineBold)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal)
                    .padding(.bottom, 32)
                    .confirmationDialog("Sign Out?", isPresented: $showSignOutConfirm, titleVisibility: .visible) {
                        Button("Sign Out", role: .destructive) { Task { try? await appState.signOut() } }
                        Button("Cancel", role: .cancel) { }
                    }
                }
                .padding(.vertical, 16)
            }
        }
        .background(Color.clear)
        .terminalHeaderScreenChrome()
        .sheet(item: $selectedArchetype) { info in
            ArchetypeDetailSheet(info: info)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showQuiz) {
            OnboardingQuizView(isPresented: $showQuiz)
        }
    }}


import SwiftUI

// MARK: - Archetype Detail Sheet

struct ArchetypeDetailSheet: View {
    let info: ArchetypeInfo

    @State private var personalBio: String? = nil
    @State private var loadingBio = false

    var body: some View {
        VStack(spacing: 12) {
            Divider()

            ScrollView {
                VStack(spacing: 0) {
                    VStack(spacing: 24) {
                        // Hero summary card
                        VStack(alignment: .leading, spacing: 8) {
                            Text(info.tagline.uppercased())
                                .font(.appCaptionBold)
                                .foregroundStyle(info.color.opacity(0.8))
                                .tracking(1.5)
                            Text(info.name)
                                .font(.appLargeTitle.bold())
                            Text(String(format: "%.0f%% affinity", info.score * 100))
                                .font(.appSubheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(info.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(info.color.opacity(0.25), lineWidth: 1)
                        )
                        .padding(.horizontal)
                        .padding(.top, 16)

                        // Vibe tags
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(info.vibes, id: \.self) { vibe in
                                    Text(vibe)
                                        .font(.appCaptionBold)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(info.color.opacity(0.15), in: Capsule())
                                        .foregroundStyle(info.color)
                                }
                            }
                            .padding(.horizontal)
                        }
                        .padding(.top, 20)

                        // Core concept
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Core Concept")
                                .font(.appHeadline)
                            Text(info.coreConcept)
                                .font(.appBody)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)

                        // Personal bio (Gemini-generated)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Your Profile")
                                .font(.appHeadline)
                            if let bio = personalBio {
                                Text(bio)
                                    .font(.appBody)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if loadingBio {
                                HStack(spacing: 8) {
                                    ProgressView().scaleEffect(0.75)
                                    Text("Generating your profile…")
                                        .font(.appSubheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)

                        // Score bar
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Your Affinity")
                                .font(.appCaptionBold)
                                .foregroundStyle(.secondary)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(info.color.opacity(0.2))
                                    Capsule().fill(info.color)
                                        .frame(width: geo.size.width * info.score)
                                }
                                .frame(height: 8)
                            }
                            .frame(height: 8)
                        }
                        .padding(.horizontal)

                        // Core qualities
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Core Qualities")
                                .font(.appHeadline)
                                .padding(.horizontal)
                            ForEach(info.coreQualities.indices, id: \.self) { i in
                                let q = info.coreQualities[i]
                                HStack(alignment: .top, spacing: 12) {
                                    Circle()
                                        .fill(info.color)
                                        .frame(width: 6, height: 6)
                                        .padding(.top, 5)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(q.title).font(.appSubheadlineBold)
                                        Text(q.description).font(.appCaption).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }

                        // Related movements
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Related Movements")
                                .font(.appHeadline)
                                .padding(.horizontal)
                            FlowLayout(spacing: 8) {
                                ForEach(info.movements, id: \.self) { m in
                                    Text(m)
                                        .font(.appCaption)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color(.secondarySystemBackground), in: Capsule())
                                        .foregroundStyle(.primary)
                                }
                            }
                            .padding(.horizontal)
                        }

                        // Urban expression
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Urban Expression")
                                .font(.appHeadline)
                            Text(info.urbanExpression)
                                .font(.appBody)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.bottom, 32)
                    }
                }
            }
        }
        .terminalHeaderScreenChrome()
        .task(id: info.name) {
            guard info.score > 0 else { return }
            loadingBio = true
            let prompt = """
            Write 2 sentences (max 40 words total) describing what it means that someone has \(Int(info.score * 100))% affinity \
            for \(info.name) architecture. Be personal and specific — mention the \(info.vibes.prefix(3).joined(separator: ", ")) qualities \
            they're drawn to. Speak directly to them ("You are drawn to…").
            """
            personalBio = await GeminiService.generate(prompt: prompt, maxTokens: 100, temperature: 0.75)
            loadingBio = false
        }
    }
}


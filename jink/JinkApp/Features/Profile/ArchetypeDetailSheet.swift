import SwiftUI

// MARK: - Archetype Detail Sheet

struct ArchetypeDetailSheet: View {
    let info: ArchetypeInfo

    @State private var personalBio: String? = nil
    @State private var loadingBio = false

    var body: some View {
        VStack(spacing: 0) {

            // ── HEADER ──────────────────────────────────────────
            VStack(spacing: 0) {
                Divider()
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(info.tagline.uppercased())
                            .font(.appCaptionBold)
                            .foregroundStyle(.secondary)
                            .kerning(2)
                        Text(info.name.uppercased())
                            .font(.system(size: 30, weight: .black))
                            .tracking(-0.5)
                    }
                    Spacer()
                    Text(String(format: "%.0f%%", info.score * 100))
                        .font(.system(size: 42, weight: .black, design: .monospaced))
                        .foregroundStyle(info.color)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                Divider()
            }

            ScrollView {
                VStack(spacing: 0) {

                    // ── VIBE TAGS ────────────────────────────────
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(info.vibes, id: \.self) { vibe in
                                Text(vibe.uppercased())
                                    .font(.appCaptionBold)
                                    .kerning(1.2)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .overlay(
                                        Rectangle()
                                            .stroke(info.color, lineWidth: 1)
                                    )
                                    .foregroundStyle(info.color)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                    }
                    Divider()

                    // ── AFFINITY BAR ─────────────────────────────
                    VStack(spacing: 0) {
                        HStack {
                            Text("AFFINITY")
                                .font(.appCaptionBold)
                                .kerning(2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.0f / 100", info.score * 100))
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle()
                                    .fill(Color(.systemFill))
                                    .frame(height: 3)
                                Rectangle()
                                    .fill(info.color)
                                    .frame(width: geo.size.width * info.score, height: 3)
                            }
                        }
                        .frame(height: 3)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 16)
                    }
                    Divider()

                    // ── CORE CONCEPT ─────────────────────────────
                    RawSection(label: "01 — CORE CONCEPT") {
                        Text(info.coreConcept)
                            .font(.appBody)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()

                    // ── YOUR PROFILE ─────────────────────────────
                    RawSection(label: "02 — YOUR PROFILE") {
                        if let bio = personalBio {
                            Text(bio)
                                .font(.appBody)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if loadingBio {
                            Text("—")
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.quaternary)
                        }
                    }
                    Divider()

                    // ── CORE QUALITIES ───────────────────────────
                    VStack(spacing: 0) {
                        HStack {
                            Text("03 — CORE QUALITIES")
                                .font(.appCaptionBold)
                                .kerning(2)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 20)
                        .padding(.bottom, 14)

                        VStack(spacing: 0) {
                            ForEach(info.coreQualities.indices, id: \.self) { i in
                                let q = info.coreQualities[i]
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(String(format: "%02d", i + 1))
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                        Text(q.title.uppercased())
                                            .font(.appCaptionBold)
                                            .kerning(1)
                                    }
                                    Text(q.description)
                                        .font(.appCaption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.leading, 26)
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                if i < info.coreQualities.count - 1 {
                                    Divider().padding(.leading, 20)
                                }
                            }
                        }
                        .padding(.bottom, 16)
                    }
                    Divider()

                    // ── MOVEMENTS ────────────────────────────────
                    RawSection(label: "04 — MOVEMENTS") {
                        FlowLayout(spacing: 6) {
                            ForEach(info.movements, id: \.self) { m in
                                Text(m)
                                    .font(.appCaption)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color(.secondarySystemBackground))
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                    Divider()

                    // ── URBAN EXPRESSION ─────────────────────────
                    RawSection(label: "05 — URBAN EXPRESSION") {
                        Text(info.urbanExpression)
                            .font(.appBody)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer().frame(height: 48)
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

// MARK: - Raw Section Container

private struct RawSection<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(label)
                .font(.appCaptionBold)
                .kerning(2)
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 20)
    }
}

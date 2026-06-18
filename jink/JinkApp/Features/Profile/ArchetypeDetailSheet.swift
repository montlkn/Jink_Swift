import SwiftUI

// MARK: - Archetype Detail Sheet

struct ArchetypeDetailSheet: View {
    let info: ArchetypeInfo

    @State private var personalBio: String? = nil
    @State private var loadingBio = false

    var body: some View {
        VStack(spacing: 0) {

            AppHeader(
                title: info.name.uppercased(),
                dateline: info.tagline.uppercased(),
                context: .sheet
            )

            ScrollView {
                VStack(spacing: 0) {

                    // ── VIBE TAGS ────────────────────────────────
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Spacing.xs + 2) {
                            ForEach(info.vibes, id: \.self) { vibe in
                                Text(vibe.uppercased())
                                    .font(.appCaptionBold)
                                    .kerning(1.2)
                                    .padding(.horizontal, Spacing.s + 2)
                                    .padding(.vertical, Spacing.xs + 1)
                                    .overlay(
                                        Rectangle()
                                            .stroke(info.color, lineWidth: 1)
                                    )
                                    .foregroundStyle(info.color)
                            }
                        }
                        .padding(.horizontal, Inset.screenH)
                        .padding(.vertical, Inset.screenV)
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
                        .padding(.horizontal, Inset.screenH)
                        .padding(.vertical, Inset.rowV)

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
                        .padding(.horizontal, Inset.screenH)
                        .padding(.bottom, Inset.screenV)
                    }
                    Divider()

                    // ── CORE CONCEPT ─────────────────────────────
                    AppSection(label: "01 — CORE CONCEPT") {
                        Text(info.coreConcept)
                            .font(.appBody)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()

                    // ── YOUR PROFILE ─────────────────────────────
                    AppSection(label: "02 — YOUR PROFILE") {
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
                        .padding(.horizontal, Inset.screenH)
                        .padding(.top, Inset.screenV + 4)
                        .padding(.bottom, Spacing.m)

                        VStack(spacing: 0) {
                            ForEach(info.coreQualities.indices, id: \.self) { i in
                                let q = info.coreQualities[i]
                                VStack(alignment: .leading, spacing: Spacing.xs) {
                                    HStack(spacing: Spacing.s) {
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
                                        .padding(.leading, Spacing.xxl - 2)
                                }
                                .padding(.horizontal, Inset.screenH)
                                .padding(.vertical, Inset.rowV)
                                if i < info.coreQualities.count - 1 {
                                    Divider().padding(.leading, Inset.screenH)
                                }
                            }
                        }
                        .padding(.bottom, Inset.screenV)
                    }
                    Divider()

                    // ── MOVEMENTS ────────────────────────────────
                    AppSection(label: "04 — MOVEMENTS") {
                        FlowLayout(spacing: Spacing.xs + 2) {
                            ForEach(info.movements, id: \.self) { m in
                                Text(m)
                                    .font(.appCaption)
                                    .padding(.horizontal, Spacing.s)
                                    .padding(.vertical, Spacing.xs)
                                    .background(Color(.secondarySystemBackground))
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                    Divider()

                    // ── URBAN EXPRESSION ─────────────────────────
                    AppSection(label: "05 — URBAN EXPRESSION") {
                        Text(info.urbanExpression)
                            .font(.appBody)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer().frame(height: Spacing.xxxl + Spacing.s)
                }
            }
        }
        .appHeaderScreenChrome()
        .task(id: info.name) {
            guard info.score > 0 else { return }
            loadingBio = true
            let prompt = """
            Write 2 sentences (max 40 words total) describing what it means that someone has \(Int(info.score * 100))% affinity \
            for \(info.name) architecture. Be personal and specific — mention the \(info.vibes.prefix(3).joined(separator: ", ")) qualities \
            they're drawn to. Speak directly to them ("You are drawn to…").
            """
            personalBio = await GrokService.generate(prompt: prompt, maxTokens: 100, temperature: 0.75)
            loadingBio = false
        }
    }
}

// RawSection lifted to the shared `AppSection` in DesignSystem/AppSection.swift.

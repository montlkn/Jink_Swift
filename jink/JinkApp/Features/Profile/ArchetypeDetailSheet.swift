import SwiftUI

// MARK: - Archetype Detail Sheet

struct ArchetypeDetailSheet: View {
    let info: ArchetypeInfo

    @State private var personalBio: String? = nil
    @State private var loadingBio = false

    /// Accent is always derived from the archetype name so every surface
    /// (map pins, AR labels, this sheet) agrees on the same hue.
    private var accent: Color { AppColors.archetypeColor(for: info.name) }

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
                        .foregroundStyle(accent)
                }
                .padding(.horizontal, AppMetrics.hPad)
                .padding(.top, AppMetrics.sectionVPad)
                .padding(.bottom, 14)

                // Affinity bar sits directly under the score it belongs to,
                // so it no longer needs a section of its own.
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color(.systemFill))
                            .frame(height: 3)
                        Rectangle()
                            .fill(accent)
                            .frame(width: geo.size.width * info.score, height: 3)
                    }
                }
                .frame(height: 3)
                .padding(.horizontal, AppMetrics.hPad)
                .padding(.bottom, AppMetrics.sectionVPad)

                Divider()
            }

            ScrollView {
                VStack(spacing: 0) {

                    // ── OVERVIEW (always visible) ────────────────
                    // The description opens the sheet so it never reads empty.
                    VStack(alignment: .leading, spacing: AppMetrics.labelGap) {
                        Text(info.coreConcept.withoutEmDashes)
                            .font(.appBody)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        // Vibe tags wrap under the description instead of
                        // occupying a collapsible of their own.
                        FlowLayout(spacing: 6) {
                            ForEach(info.vibes, id: \.self) { vibe in
                                Text(vibe.uppercased())
                                    .font(.appCaptionBold)
                                    .kerning(1.2)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .overlay(Rectangle().stroke(accent, lineWidth: 1))
                                    .foregroundStyle(accent)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppMetrics.hPad)
                    .padding(.vertical, AppMetrics.sectionVPad)
                    Divider()

                    // ── YOUR READING (always visible) ────────────
                    if info.score > 0 {
                        VStack(alignment: .leading, spacing: AppMetrics.labelGap) {
                            Text("YOUR READING")
                                .font(.appCaptionBold)
                                .kerning(2)
                                .foregroundStyle(.secondary)
                            if let bio = personalBio {
                                Text(bio.withoutEmDashes)
                                    .font(.appBody)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if loadingBio {
                                Text("...")
                                    .font(.system(.body, design: .monospaced))
                                    .foregroundStyle(.quaternary)
                            } else {
                                Text("Nothing here yet.")
                                    .font(.appCaption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, AppMetrics.hPad)
                        .padding(.vertical, AppMetrics.sectionVPad)
                        Divider()
                    }

                    // ── CORE QUALITIES (open by default) ─────────
                    CollapsibleSection(
                        label: "CORE QUALITIES",
                        trailing: "\(info.coreQualities.count)",
                        initiallyExpanded: true
                    ) {
                        VStack(alignment: .leading, spacing: AppMetrics.rowGap) {
                            ForEach(info.coreQualities.indices, id: \.self) { i in
                                let q = info.coreQualities[i]
                                // Fixed-width gutter keeps index, title and
                                // description on one alignment edge.
                                HStack(alignment: .top, spacing: 0) {
                                    Text(String(format: "%02d", i + 1))
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .frame(width: AppMetrics.bulletGutter, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(q.title.uppercased())
                                            .font(.appCaptionBold)
                                            .kerning(1)
                                        Text(q.description.withoutEmDashes)
                                            .font(.appCaption)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                    Divider()

                    // ── IN THE CITY ──────────────────────────────
                    // Movements pills and urban expression were two thin
                    // sections; merged into one denser block.
                    CollapsibleSection(
                        label: "IN THE CITY",
                        trailing: "\(info.movements.count)",
                        initiallyExpanded: true
                    ) {
                        VStack(alignment: .leading, spacing: AppMetrics.rowGap) {
                            Text(info.urbanExpression.withoutEmDashes)
                                .font(.appBody)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)

                            VStack(alignment: .leading, spacing: 8) {
                                Text("MOVEMENTS")
                                    .font(.appCaptionBold)
                                    .kerning(2)
                                    .foregroundStyle(.tertiary)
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
                        }
                    }

                    Spacer().frame(height: AppMetrics.scrollBottomInset)
                }
            }
        }
        .terminalHeaderScreenChrome()
        .task(id: info.name) {
            guard info.score > 0 else { return }
            loadingBio = true
            let prompt = """
            Write 2 sentences (max 40 words total) describing what it means that someone has \(Int(info.score * 100))% affinity \
            for \(info.name) architecture. Be personal and specific. Mention the \(info.vibes.prefix(3).joined(separator: ", ")) qualities \
            they're drawn to. Speak directly to them ("You are drawn to..."). Never use em dashes or en dashes; use commas or periods instead.
            """
            personalBio = await GrokService.generate(prompt: prompt, maxTokens: 100, temperature: 0.75)
            loadingBio = false
        }
    }
}

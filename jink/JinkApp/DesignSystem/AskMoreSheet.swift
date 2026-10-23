import SwiftUI
import CoreLocation
import Supabase

// MARK: - Context

enum AskMoreContext {
    case building(name: String, address: String, year: String?, architect: String?,
                  style: String?, description: String?)
    /// Full-fidelity building context — used from scan and map detail paths where a Building
    /// model is available. Carries borough, coordinates, and optional CLIP perception so
    /// Grok cannot hallucinate the wrong borough or neighborhood.
    case fullBuilding(building: Building, perception: KitAIContext.PerceptionAttributes?)
    case lore(title: String, summary: String, source: String?,
              coordinate: CLLocationCoordinate2D?)
    case loreEvent(title: String, summary: String, year: String?, address: String?)
    case raEvent(title: String, venue: String, date: String, lineup: String)
    case plaque(title: String, inscription: String?, subject: String?, year: String?)
    /// `anchorBuilding` is the nearest building resolved at pin-drop time (via the
    /// `nearby_buildings` RPC). It carries the bin/bbl so a dropped-pin chat can be
    /// building-anchored — both for orb-memory recall and for the "add to map"
    /// contribution flow. nil when no building is near enough.
    case mapPin(coordinate: CLLocationCoordinate2D, nearbyBuildings: [String], resolvedAddress: String?, anchorBuilding: Building?)
    case aestheticProfile(profile: AestheticProfile)

    var contextType: String {
        switch self {
        case .building: return "building"
        case .fullBuilding: return "building"
        case .lore: return "lore"
        case .loreEvent: return "lore_event"
        case .raEvent: return "ra_event"
        case .plaque: return "plaque"
        case .mapPin: return "map_pin"
        case .aestheticProfile: return "aesthetic_profile"
        }
    }

    /// The coordinate this chat is anchored at, when known. Drives the
    /// reverse-geocoded neighborhood label on saved conversations, so ANY
    /// located chat (building, lore, dropped pin) groups by neighborhood in
    /// Passages instead of falling into "Other".
    var coordinate: CLLocationCoordinate2D? {
        switch self {
        case .fullBuilding(let b, _):
            if let lat = b.latitude, let lng = b.longitude {
                return CLLocationCoordinate2D(latitude: lat, longitude: lng)
            }
            return nil
        case .lore(_, _, _, let coord): return coord
        case .mapPin(let coord, _, _, _): return coord
        default: return nil
        }
    }

    /// BIN of the building this chat is about, when we have one. Used by
    /// Phase 4.3 orb memory: the save path writes this so a future open of
    /// the same building can recall prior chats; the system-prompt builder
    /// reads it to attach a memory block.
    /// Only .fullBuilding carries a BIN — the shallow .building case never
    /// has one (the legacy path didn't thread it through).
    var bin: String? {
        if case .fullBuilding(let building, _) = self { return building.bin }
        if case .mapPin(_, _, _, let anchor) = self { return anchor?.bin }
        return nil
    }

    var title: String {
        switch self {
        case .building(let name, _, _, _, _, _): return name
        case .fullBuilding(let building, _): return building.displayName
        case .lore(let title, _, _, _): return title
        case .loreEvent(let title, _, _, _): return title
        case .raEvent(let title, _, _, _): return title
        case .plaque(let title, _, _, _): return title
        case .mapPin(let coord, _, let resolvedAddress, _):
            if let addr = resolvedAddress { return addr }
            return String(format: "Pin at %.4f, %.4f", coord.latitude, coord.longitude)
        case .aestheticProfile:
            return "Your Aesthetic Profile"
        }
    }

    var subtitle: String {
        switch self {
        case .building(_, let address, _, _, _, _): return address.uppercased()
        case .fullBuilding(let building, _): return (building.address ?? "").uppercased()
        case .lore(_, _, let source, _): return (source ?? "LOCATION LORE").uppercased()
        case .loreEvent(_, _, let year, let address):
            let parts = [year, address].compactMap { $0 }
            return parts.joined(separator: " · ").uppercased()
        case .raEvent(_, let venue, let date, _):
            return "\(venue) · \(date)".uppercased()
        case .plaque(_, _, let subject, let year):
            let parts = [subject, year].compactMap { $0 }
            return parts.isEmpty ? "NYC PLAQUE" : parts.joined(separator: " · ").uppercased()
        case .mapPin: return "DROPPED PIN"
        case .aestheticProfile(let ap):
            let names = topThreeArchetypes(ap).prefix(3).map { $0.name.uppercased() }
            return names.joined(separator: " · ")
        }
    }

    /// Async version — resolves neighborhood via reverse-geocode for .fullBuilding.
    /// All other cases return synchronously.
    func resolvedSystemContext() async -> String {
        if case .fullBuilding(let building, let perception) = self {
            let neighborhood = await KitAIContext.reverseGeocodeNeighborhood(
                lat: building.latitude ?? 0, lng: building.longitude ?? 0
            )
            return KitAIContext.buildingContext(building, perception: perception, neighborhood: neighborhood)
        }
        return systemContext
    }

    var systemContext: String {
        switch self {
        case .fullBuilding(let building, let perception):
            return KitAIContext.buildingContext(building, perception: perception)
        case .building(let name, let address, let year, let architect, let style, let desc):
            // Note: borough/coords are not in this enum case because AskMoreContext.building
            // is called from non-scan paths (map, passport) that only have the shallow fields.
            // For scan-path building opens, KitAIContext.buildingContext(_ building:) is used directly.
            var parts = ["Building: \(name), \(address)."]
            if let y = year { parts.append("Built \(y).") }
            if let a = architect { parts.append("Architect: \(a).") }
            if let s = style { parts.append("Style: \(s).") }
            if let d = desc, !d.isEmpty {
                parts.append(String(d.prefix(300)))
            }
            return parts.joined(separator: " ")
        case .lore(let title, let summary, let source, _):
            let src = source.map { " Source: \($0)." } ?? ""
            return "Location lore: \(title). \(String(summary.prefix(300)))\(src)"
        case .loreEvent(let title, let summary, let year, let address):
            var parts = ["Historical event: \(title)."]
            if let y = year { parts.append(y) }
            if let a = address { parts.append(a) }
            parts.append(String(summary.prefix(300)))
            return parts.joined(separator: " ")
        case .raEvent(let title, let venue, let date, let lineup):
            return "Resident Advisor Event: \(title) at \(venue) on \(date). Lineup: \(lineup). The user is interested in nightlife, electronic music, and the venue's architecture/vibe."
        case .plaque(let title, let inscription, let subject, _):
            var s = "NYC plaque — \(title)."
            if let ins = inscription { s += " Inscription: \(String(ins.prefix(200)))." }
            if let sub = subject { s += " Subject: \(sub)." }
            return s
        case .mapPin(let coord, let nearby, let resolvedAddress, let anchor):
            var s: String
            if let addr = resolvedAddress {
                s = "The user has dropped a pin at \(addr) (coordinates \(coord.latitude), \(coord.longitude)). The coordinates are authoritative — answer about this exact location, do not substitute a different place."
            } else {
                s = String(format: "The user has dropped a pin at coordinates %.5f, %.5f in New York City. The coordinates are authoritative — answer about this exact location, do not substitute a different place.", coord.latitude, coord.longitude)
            }
            // Anchor the chat to the nearest resolved building so Grok answers
            // about the right structure rather than the block in general.
            if let b = anchor {
                let addr = (b.address ?? "").isEmpty ? "" : " at \(b.address ?? "")"
                s += " The nearest building to this pin is \(b.displayName)\(addr) (BIN \(b.bin))."
            }
            s += " Answer questions about this specific location and anything within roughly 1,300 feet (a few city blocks)."
            if !nearby.isEmpty {
                s += " Nearby places and buildings: \(nearby.joined(separator: "; "))."
            }
            return s
        case .aestheticProfile(let ap):
            let top = topThreeArchetypes(ap)
            var lines: [String] = [
                "You are assisting a user of Jink, an NYC architecture exploration app. The user has completed an aesthetic profiling quiz. Below is their aesthetic profile — treat it as authoritative context for all questions.",
                "",
                "TOP ARCHETYPES:"
            ]
            for (i, entry) in top.enumerated() {
                guard let info = ArchetypeInfo.all[entry.name] else { continue }
                let pct = Int(entry.score * 100)
                lines.append("\(i + 1). \(entry.name) (\(pct)%) — \"\(info.tagline)\"")
                lines.append("   Core Concept: \(info.coreConcept)")
                lines.append("   Vibes: \(info.vibes.joined(separator: ", "))")
                lines.append("   Movements: \(info.movements.joined(separator: " · "))")
                lines.append("   Urban Expression: \(info.urbanExpression)")
                lines.append("")
            }
            lines.append("""
Always give *specific* named recommendations — actual NYC buildings with addresses, real artists/films/books, real neighborhoods and streets. Never give generic advice like "explore historic districts" without naming the exact one and why it fits this person's profile. Cross-reference their archetype blend when recommending: a Modernist-Classicist mix should get buildings that live in that tension. Use web search to verify addresses and details. Stay within NYC architecture, urban history, and culture.
""")
            return lines.joined(separator: "\n")
        }
    }

}

private func topThreeArchetypes(_ ap: AestheticProfile) -> [(name: String, score: Double)] {
    ap.all.sorted { $0.score > $1.score }.prefix(3).map { ($0.name, $0.score) }
}

// MARK: - Kit Personalization

/// Builds the optional "user lens" system message threaded into every
/// AskMore Grok call (except .aestheticProfile, which has its own bespoke
/// system context). Combines archetype top-1/top-2 with declared lore taste.
/// Returns nil when neither signal is present — preserves the pre-personalization
/// behavior for logged-out users.
enum KitPersonalization {
    static func systemMessage(
        archetype: AestheticProfile?,
        loreTaste: LoreTaste?
    ) -> String? {
        let topArchetypes: [(name: String, score: Double)] = archetype
            .map { topThreeArchetypes($0) } ?? []
        let taste = loreTaste?.picks ?? []

        if topArchetypes.isEmpty && taste.isEmpty { return nil }

        var lines: [String] = [
            "USER LENS — Use this to choose which fact to lead with. SELECTION BIAS ONLY, NEVER INVENTION BIAS. If the subject doesn't carry the user's preferred angle, say so plainly in one sentence and pivot to whatever is most striking. Never invent crime, film, supernatural, or any other lore to fit the user's taste."
        ]

        if let dom = topArchetypes.first {
            let pct = Int(dom.score * 100)
            if topArchetypes.count >= 2 {
                let second = topArchetypes[1]
                let pct2 = Int(second.score * 100)
                lines.append("Architectural eye: \(dom.name) (\(pct)%) + \(second.name) (\(pct2)%). Frame architecture, materials, and form through this blend.")
            } else {
                lines.append("Architectural eye: \(dom.name) (\(pct)%). Frame architecture, materials, and form through this lens.")
            }
        }

        if !taste.isEmpty {
            let labels = taste.map { $0.label }.joined(separator: ", ")
            lines.append("Lore interest: \(labels). When the subject genuinely carries these, lead with them. When it doesn't, do not stretch.")
        }

        return lines.joined(separator: " ")
    }
}

// MARK: - Suggested Prompts

/// Deterministic per-context prompt generator. No LLM call — small lookup
/// from (context type, top archetype, top lore category). Returns 3–4 chips.
enum KitSuggestedPrompts {
    static func prompts(
        for context: AskMoreContext,
        archetype: AestheticProfile?,
        loreTaste: LoreTaste?
    ) -> [String] {
        // .aestheticProfile keeps its bespoke list — return early.
        if case .aestheticProfile = context { return context.staticSuggestedPrompts }

        let topArch = archetype?.all.sorted { $0.score > $1.score }.first?.name
        let topTaste = loreTaste?.picks.first

        switch context {
        case .fullBuilding, .building:
            return buildingPrompts(topArch: topArch, topTaste: topTaste)
        case .mapPin:
            return pinPrompts(topArch: topArch, topTaste: topTaste)
        case .lore, .loreEvent:
            return lorePrompts(topTaste: topTaste)
        case .raEvent:
            return [
                "Tell me about this venue",
                "What's the lineup's significance?",
                "What scene does this belong to?"
            ]
        case .plaque:
            return [
                "Tell me the story behind this plaque",
                "What else happened on this block?",
                "Who else lived or worked nearby?"
            ]
        case .aestheticProfile:
            return context.staticSuggestedPrompts
        }
    }

    private static func buildingPrompts(topArch: String?, topTaste: LoreEvent.Category?) -> [String] {
        var out: [String] = []
        if let cat = topTaste {
            out.append(tastePrompt(cat, subject: "this building"))
        }
        if let arch = topArch {
            out.append(archetypePrompt(arch, subject: "this building"))
        }
        out.append("What's the most surprising thing about this building?")
        out.append("Who lived or worked here?")
        return Array(out.prefix(4))
    }

    private static func pinPrompts(topArch: String?, topTaste: LoreEvent.Category?) -> [String] {
        var out: [String] = []
        if let cat = topTaste {
            out.append(tastePrompt(cat, subject: "this block"))
        }
        if let arch = topArch {
            out.append(archetypePrompt(arch, subject: "this area"))
        }
        out.append("What happened on this block?")
        out.append("What's nearby that I should walk to?")
        return Array(out.prefix(4))
    }

    private static func lorePrompts(topTaste: LoreEvent.Category?) -> [String] {
        var out: [String] = []
        if let cat = topTaste {
            out.append(tastePrompt(cat, subject: "this story"))
        }
        out.append("Who were the key people involved?")
        out.append("What's the wider context of this?")
        out.append("Is there anything similar nearby?")
        return Array(out.prefix(4))
    }

    private static func tastePrompt(_ cat: LoreEvent.Category, subject: String) -> String {
        switch cat {
        case .crime:        return "Any documented crimes connected to \(subject)?"
        case .popcult:      return "Any films, TV, or music videos shot at \(subject)?"
        case .history:      return "What's the layered history of \(subject)?"
        case .weird:        return "What's strange or unusual about \(subject)?"
        case .disaster:     return "Has \(subject) survived any disasters?"
        case .supernatural: return "Any ghost stories or hauntings tied to \(subject)?"
        case .industrial:   return "What's the industrial or structural backstory of \(subject)?"
        case .skybridge:    return "What's the engineering story behind \(subject)?"
        }
    }

    private static func archetypePrompt(_ arch: String, subject: String) -> String {
        switch arch {
        case "Classicist":     return "How does \(subject) handle proportion and order?"
        case "Romantic":       return "Any drama here?"
        case "Stylist":        return "What makes \(subject) feel of its moment stylistically?"
        case "Modernist":      return "How does \(subject) treat ornament, form, and structure?"
        case "Industrialist":  return "How does the engineering of \(subject) show through?"
        case "Visionary":      return "What's radical or speculative about \(subject)?"
        case "Pop Culturalist": return "How does \(subject) sit in pop and street culture?"
        case "Vernacularist":  return "How does \(subject) reflect its neighborhood's vernacular?"
        case "Austerist":      return "What's restrained or essential about \(subject)?"
        default:               return "What architectural choices stand out at \(subject)?"
        }
    }
}

// Static fallback list lifted out of AskMoreContext.suggestedPrompts so
// the new generator can read the .aestheticProfile case without duplication.
private extension AskMoreContext {
    var staticSuggestedPrompts: [String] {
        switch self {
        case .aestheticProfile:
            return [
                "Where should I start in NYC?",
                "What does my top archetype say about me?",
                "Give me references that match my taste",
                "How do I sharpen my eye in NYC?"
            ]
        default: return []
        }
    }
}

// MARK: - Message model

private struct ChatMessage: Identifiable {
    let id = UUID()
    let role: Role
    var text: String
    var isComplete: Bool = false  // true once streaming finishes
    /// Real citation URLs harvested from the inline `[[n]](url)` tokens the
    /// web_search tool writes into the prose. Rendered via SourcesDisclosure
    /// under the bubble — same treatment as the building sheets.
    var sources: [URL] = []

    enum Role { case user, assistant }
}

// MARK: - Sheet

struct AskMoreSheet: View {
    let context: AskMoreContext
    @Environment(AppState.self) private var appState

    private static let maxTurns = 6  // 3 user + 3 assistant

    @State private var messages: [ChatMessage] = []  // only completed messages
    @State private var streamingText: String = ""     // live buffer, not in messages array
    /// Live web-search status while Kit is in its pre-prose search phase.
    /// nil = not searching; "" = searching, query unknown; else the query.
    @State private var searchStatus: String? = nil
    @State private var input: String = ""
    @State private var isStreaming = false
    @State private var isReady = false  // defers heavy content until after sheet animation
    /// Phase 4.3 — orb memory. Loaded once per sheet open via .task; passed
    /// into every streamResponse call so Kit can reference prior chats about
    /// this same building. Nil for non-building chats or logged-out users.
    @State private var cachedMemory: String? = nil
    @State private var showContribute = false
    @FocusState private var inputFocused: Bool

    // Count assistant turns (each = one full exchange)
    private var assistantTurnCount: Int { messages.filter { $0.role == .assistant }.count }
    private var sessionComplete: Bool { assistantTurnCount >= Self.maxTurns / 2 }

    // MARK: - Contribution

    /// The building this chat is anchored to, for the "add to map" flow. Only the
    /// building-anchored contexts carry one — a resolved map pin, a full building,
    /// or a (legacy) shallow building. Lore/event/profile chats can't contribute.
    private var contributionAnchor: Building? {
        switch context {
        case .fullBuilding(let b, _): return b
        case .mapPin(_, _, _, let anchor): return anchor
        default: return nil
        }
    }

    /// The pin coordinate, when the chat is about a dropped pin or a building with
    /// known coordinates — required to stage a contribution.
    private var contributionCoordinate: CLLocationCoordinate2D? {
        switch context {
        case .mapPin(let coord, _, _, _): return coord
        case .fullBuilding(let b, _):
            if let lat = b.latitude, let lng = b.longitude {
                return CLLocationCoordinate2D(latitude: lat, longitude: lng)
            }
            return nil
        default: return nil
        }
    }

    /// Contribution is offered once Kit has answered at least once on a
    /// building-anchored, located context. The lead is the chat itself.
    private var canContribute: Bool {
        LoreContributionService.contributeEnabled
            && assistantTurnCount >= 1 && contributionCoordinate != nil
            && (contributionAnchor != nil || isPinContext)
    }

    private var isPinContext: Bool {
        if case .mapPin = context { return true }
        return false
    }

    /// The most recent user question + Kit answer, used as the contribution lead.
    private var lastExchange: (question: String, answer: String) {
        let lastAnswer = messages.last(where: { $0.role == .assistant })?.text ?? ""
        // The question is the user turn immediately preceding that answer.
        var question = ""
        if let answerIdx = messages.lastIndex(where: { $0.role == .assistant }) {
            for i in stride(from: answerIdx - 1, through: 0, by: -1) where messages[i].role == .user {
                question = messages[i].text
                break
            }
        }
        return (question, lastAnswer)
    }

    /// Dynamic prompts — vary by user's archetype + lore taste. Computed each
    /// render so they update when AppState changes (e.g. user tunes Kit and
    /// returns to a still-open sheet).
    private var suggestedPrompts: [String] {
        KitSuggestedPrompts.prompts(
            for: context,
            archetype: appState.aestheticProfile,
            loreTaste: appState.loreTaste
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Drag indicator: the flat bar the other sheets use.
            Rectangle()
                .fill(AppColors.ink.hairline)
                .frame(width: 36, height: 4)
                .padding(.top, 10)
                .padding(.bottom, 12)

            // Header
            // Orange mono eyebrow over the title, as on the results sheet.
            VStack(alignment: .leading, spacing: 4) {
                Text(context.subtitle)
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(AppColors.accent)
                    .lineLimit(1)
                Text(context.title)
                    .font(.appTitle2)
                    .foregroundStyle(AppColors.ink.primary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.bottom, 14)

            Rectangle().fill(AppColors.ink.hairline.opacity(0.6)).frame(height: 1)

            // Message thread
            ScrollView {
                VStack(spacing: 12) {
                    if messages.isEmpty && !isStreaming {
                        VStack(spacing: 16) {
                            if suggestedPrompts.isEmpty {
                                Text("Search Kit about this \(contextNoun).")
                                    .font(.appBody)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                Text("History · People · Architecture · Lore")
                                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                                    .foregroundStyle(.tertiary)
                                    .multilineTextAlignment(.center)
                            } else {
                                Text("Your lens, read back.")
                                    .font(.appBody)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                Text("Search Kit for what your eye says about you, and where to walk next.")
                                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                                    .foregroundStyle(.tertiary)
                                    .multilineTextAlignment(.center)
                                SuggestedPromptsGrid(
                                    prompts: suggestedPrompts,
                                    onSelect: { prompt in
                                        input = prompt
                                        send()
                                    }
                                )
                                .padding(.top, 4)
                            }
                        }
                        .padding(.top, 40)
                        .padding(.horizontal, suggestedPrompts.isEmpty ? 32 : 20)
                    }
                    // Completed messages — stable, don't rebuild during streaming
                    ForEach(Array(messages.enumerated()), id: \.element.id) { idx, msg in
                        MessageBubble(
                            message: msg,
                            pairedQuestion: msg.role == .assistant && idx > 0 ? messages[idx - 1].text : nil,
                            contextType: context.contextType,
                            contextTitle: context.title,
                            userId: appState.currentUser?.id,
                            onSave: { saveConversation(upTo: idx) }
                        )
                    }
                    // Isolated streaming bubble — only this updates per chunk
                    if isStreaming {
                        StreamingBubble(text: streamingText, searchStatus: searchStatus)
                    }
                    Color.clear.frame(height: 8)
                }
                .padding(.vertical, 16)
            }
            .defaultScrollAnchor(.bottom)

            // Contribution affordance — turn this chat into map lore. Shown once
            // Kit has answered and the chat is building/pin-anchored.
            if canContribute {
                Button {
                    showContribute = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "mappin.and.ellipse")
                            .font(.system(size: 13, weight: .semibold))
                        Text("ADD THIS TO THE MAP")
                            .font(.appMonospacedCaption(size: 12, weight: .bold))
                            .tracking(1)
                    }
                    .foregroundStyle(AppColors.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, 4)
            }

            Rectangle().fill(AppColors.ink.hairline.opacity(0.6)).frame(height: 1)

            // Input area
            if sessionComplete {
                Text("End of thread.")
                    .font(.appFootnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                HStack(spacing: 10) {
                    TextField("Search Kit about anything", text: $input, axis: .vertical)
                        .font(.appBody)
                        .lineLimit(1...4)
                        .focused($inputFocused)
                        .disabled(isStreaming || !isReady)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        // Same box as the comment composer.
                        .background(AppColors.paper.inset, in: Rectangle())
                        .overlay(
                            Rectangle()
                                .stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1)
                        )

                    Button(action: send) {
                        Group {
                            if isStreaming {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.8)
                            } else {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(
                            isStreaming || input.trimmingCharacters(in: .whitespaces).isEmpty
                                ? AppColors.ink.hairline
                                : AppColors.accent,
                            in: Circle()
                        )
                    }
                    .disabled(isStreaming || input.trimmingCharacters(in: .whitespaces).isEmpty)
                    .animation(.easeInOut(duration: 0.15), value: isStreaming)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .background(AppColors.paper.background)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden) // we draw our own
        .task {
            // Wait for sheet animation (~0.35s) before becoming fully interactive
            try? await Task.sleep(nanoseconds: 350_000_000)
            isReady = true
            // Phase 4.3 — kick off the memory lookup in parallel. Cheap when
            // it returns nil (no BIN, no user, or no prior chats); attaches a
            // compact system message when there's something to recall.
            if let bin = context.bin,
               let userId = appState.currentUser?.id.uuidString {
                cachedMemory = await KitAIContext.priorConversations(forBin: bin, userId: userId)
            }
        }
        .sheet(isPresented: $showContribute) {
            if let coord = contributionCoordinate {
                ContributeLoreSheet(
                    seedQuestion: lastExchange.question,
                    seedAnswer: lastExchange.answer,
                    anchor: contributionAnchor,
                    coordinate: coord
                )
                .environment(appState)
            }
        }
    }

    // MARK: - Helpers

    private var contextNoun: String {
        switch context {
        case .building, .fullBuilding: return "building"
        case .lore: return "location"
        case .loreEvent: return "event"
        case .raEvent: return "event"
        case .plaque: return "plaque"
        case .mapPin: return "location"
        case .aestheticProfile: return "profile"
        }
    }

    private func send() {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !isStreaming, !sessionComplete else { return }

        input = ""
        inputFocused = false
        let userMsg = ChatMessage(role: .user, text: trimmed)
        messages.append(userMsg)
        streamingText = ""
        isStreaming = true

        // Build history from completed messages only
        let history = messages.map { ["role": $0.role == .user ? "user" : "assistant", "content": $0.text] }

        // Skip personalization for .aestheticProfile — that context already
        // bakes the profile into its bespoke system message. Adding the lens
        // line on top would be redundant noise.
        let personalization: String? = {
            if case .aestheticProfile = context { return nil }
            return KitPersonalization.systemMessage(
                archetype: appState.aestheticProfile,
                loreTaste: appState.loreTaste
            )
        }()

        Task {
            let ctx = await context.resolvedSystemContext()
            await KitAIService.streamResponse(
                messages: history,
                contextMessage: ctx,
                memoryMessage: cachedMemory,
                personalizationMessage: personalization,
                injectGeographicGrounding: context.contextType == "building",
                maxTokens: context.contextType == "aesthetic_profile" ? 600 : 350,
                onStatus: { query in
                    searchStatus = query
                },
                onChunk: { chunk in
                    searchStatus = nil  // prose has started — drop the status line
                    streamingText += chunk
                },
                onComplete: {
                    // Promote streamed text into completed messages array,
                    // stripping the inline [[n]](url) citation tokens and
                    // harvesting their URLs for the sources row.
                    let (clean, urls) = InlineCitations.extract(from: streamingText)
                    var completed = ChatMessage(
                        role: .assistant,
                        text: clean.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    completed.isComplete = true
                    completed.sources = urls
                    messages.append(completed)
                    streamingText = ""
                    searchStatus = nil
                    isStreaming = false
                    // Memory acknowledgement is a one-shot for this sheet —
                    // once Kit has nodded to the prior thread, every later
                    // turn should treat this as a fresh conversation.
                    cachedMemory = nil
                },
                onError: { errorMsg in
                    var errMsg = ChatMessage(role: .assistant, text: errorMsg)
                    errMsg.isComplete = true
                    messages.append(errMsg)
                    streamingText = ""
                    searchStatus = nil
                    isStreaming = false
                }
            )
        }
    }

    private func scrollToBottom() {
        // .defaultScrollAnchor(.bottom) handles auto-scroll
    }

    private func saveConversation(upTo index: Int) {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        let segment = Array(messages.prefix(index + 1))
        let msgs = segment.map { ["role": $0.role == .user ? "user" : "assistant", "content": $0.text] }
        let assistantAnswer = segment.last(where: { $0.role == .assistant })?.text ?? ""
        let capturedContext = context

        // Fire-and-forget. UI flips "Saved" the moment the user taps;
        // the quote-extractor + reverse-geocode run in parallel, then the
        // single insert lands. Failure is silent — the row simply doesn't
        // get created. The save button is already disabled on retap.
        Task {
            async let quoteTask = PullQuoteService.extract(from: assistantAnswer)
            async let neighborhoodTask: String? = {
                if let coord = capturedContext.coordinate {
                    return await KitAIContext.reverseGeocodeNeighborhood(lat: coord.latitude, lng: coord.longitude)
                }
                return nil
            }()
            let pullQuote = await quoteTask ?? PullQuoteService.heuristic(from: assistantAnswer)
            let neighborhood = await neighborhoodTask

            let row = SavedConversationRow(
                user_id: userId,
                context_title: capturedContext.title,
                context_subtitle: capturedContext.subtitle,
                context_type: capturedContext.contextType,
                bin: capturedContext.bin,
                pull_quote: pullQuote,
                neighborhood: neighborhood,
                messages: msgs
            )
            try? await SupabaseService.shared.client
                .from("saved_conversations")
                .insert(row)
                .execute()
            // Phase 4.2 — let the map repaint its dog-ear overlays without a
            // cold relaunch. PassportView already listens on this trigger.
            await MainActor.run { appState.passportRefreshTrigger += 1 }
        }
    }
}

private struct SavedConversationRow: Encodable {
    let user_id: String
    let context_title: String
    let context_subtitle: String
    let context_type: String
    let bin: String?
    let pull_quote: String?
    let neighborhood: String?
    let messages: [[String: String]]
}

// MARK: - Walking Loader

private struct WalkingLoader: View {
    @State private var bobbing = false
    var body: some View {
        Image(systemName: "figure.walk")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(.secondary)
            .offset(y: bobbing ? -4 : 2)
            .animation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true), value: bobbing)
            .onAppear { bobbing = true }
    }
}

// MARK: - Streaming Bubble (live, plain text only)

private struct StreamingBubble: View {
    let text: String
    var searchStatus: String? = nil

    var body: some View {
        HStack(alignment: .top) {
            Group {
                if text.isEmpty {
                    // Pre-prose phase: show what Kit is actually doing (the
                    // web-search loop) instead of a bare bobbing loader.
                    HStack(spacing: 10) {
                        WalkingLoader()
                        if let status = searchStatus {
                            Text(status.isEmpty
                                 ? "KIT IS SEARCHING THE WEB…"
                                 : "SEARCHING — \(status.uppercased())")
                                .font(.appMonospacedCaption(size: 10, weight: .bold))
                                .tracking(1)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeInOut(duration: 0.2), value: searchStatus)
                } else {
                    // Withhold a trailing half-arrived [[n]](url) token so raw
                    // citation markup never flashes mid-stream.
                    FormattedResponse(text: InlineCitations.stripStreaming(text))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(AppColors.paper.card, in: Rectangle())
            .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))
            Spacer(minLength: 48)
        }
        .padding(.horizontal, 20)
    }
}

// MARK: - Bubble

private struct MessageBubble: View {
    let message: ChatMessage
    var pairedQuestion: String?
    var contextType: String = ""
    var contextTitle: String = ""
    var userId: UUID?
    var onSave: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                if message.role == .user { Spacer(minLength: 48) }

                if message.role == .user {
                    Text(message.text.isEmpty ? "…" : message.text)
                        .font(.appBody)
                        .foregroundStyle(AppColors.accent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(AppColors.accent.opacity(0.12), in: Rectangle())
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        FormattedResponse(text: message.text)
                        // Same sources treatment as the building sheets —
                        // labeled, verified, tappable rows instead of raw
                        // URLs inline in the prose.
                        if !message.sources.isEmpty {
                            SourcesDisclosure(
                                sources: message.sources.prefix(3).map { url in
                                    (label: url.host?.replacingOccurrences(of: "www.", with: "") ?? url.absoluteString,
                                     url: url)
                                },
                                subject: contextTitle,
                                accent: AppColors.accent
                            )
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(AppColors.paper.card, in: Rectangle())
                    .overlay(Rectangle().stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1))
                }

                if message.role == .assistant { Spacer(minLength: 48) }
            }

            if message.role == .assistant && message.isComplete {
                MessageActions(
                    text: message.text,
                    question: pairedQuestion ?? "",
                    contextType: contextType,
                    contextTitle: contextTitle,
                    userId: userId,
                    onSave: onSave
                )
                .padding(.leading, 6)
            }
        }
        .padding(.horizontal, 20)
    }
}

// MARK: - Message Actions

private struct MessageActions: View {
    let text: String
    let question: String
    let contextType: String
    let contextTitle: String
    let userId: UUID?
    let onSave: (() -> Void)?
    @State private var feedback: Feedback? = nil
    @State private var copied = false
    @State private var saved = false

    enum Feedback { case up, down }

    private func strippedText(_ raw: String) -> String {
        var result = ""
        // Copy/share should carry clean prose — no citation tokens.
        let raw = InlineCitations.extract(from: raw).clean
        for line in raw.components(separatedBy: "\n") {
            var l = line
            while l.hasPrefix("#") { l = String(l.dropFirst()) }
            if l.hasPrefix(" ") { l = String(l.dropFirst()) }
            if l.hasPrefix("- ") { l = String(l.dropFirst(2)) }
            // Strip **bold** markers
            var stripped = ""
            var remaining = l[l.startIndex...]
            while !remaining.isEmpty {
                if let s = remaining.range(of: "**"),
                   let e = remaining[s.upperBound...].range(of: "**") {
                    stripped += remaining[remaining.startIndex..<s.lowerBound]
                    stripped += remaining[s.upperBound..<e.lowerBound]
                    remaining = remaining[e.upperBound...]
                } else {
                    stripped += remaining
                    break
                }
            }
            result += stripped + "\n"
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct FeedbackRow: Encodable {
        let user_id: String?
        let context_type: String
        let context_title: String
        let question: String
        let answer: String
        let feedback: String
    }

    private func logFeedback(_ value: Feedback) {
        let row = FeedbackRow(
            user_id: userId?.uuidString,
            context_type: contextType,
            context_title: contextTitle,
            question: question,
            answer: String(text.prefix(2000)),
            feedback: value == .up ? "up" : "down"
        )
        Task {
            try? await SupabaseService.shared.client
                .from("ask_more_feedback")
                .insert(row)
                .execute()
        }
    }

    var body: some View {
        HStack(spacing: 16) {
            // Copy
            Button {
                UIPasteboard.general.string = strippedText(text)
                copied = true
                Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(copied ? AppColors.accent : Color.primary.opacity(0.3))
                    .animation(.easeInOut(duration: 0.2), value: copied)
            }

            // Share
            Button {
                SharePresenter.present([strippedText(text)])
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Color.primary.opacity(0.3))
            }

            // Save Conversation
            Button {
                if !saved {
                    onSave?()
                    saved = true
                }
            } label: {
                Image(systemName: saved ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(saved ? AppColors.accent : Color.primary.opacity(0.3))
            }

            // Thumbs up
            Button {
                feedback = feedback == .up ? nil : .up
                if feedback == .up { logFeedback(.up) }
            } label: {
                Image(systemName: feedback == .up ? "hand.thumbsup.fill" : "hand.thumbsup")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(feedback == .up ? AppColors.accent : Color.primary.opacity(0.3))
            }

            // Thumbs down
            Button {
                feedback = feedback == .down ? nil : .down
                if feedback == .down { logFeedback(.down) }
            } label: {
                Image(systemName: feedback == .down ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(feedback == .down ? Color.red : Color.primary.opacity(0.3))
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Formatted Response

/// Parses lightweight markdown from Grok and renders it with SwiftUI native text.
/// Supports: ## headers, **bold**, - bullet lists, plain paragraphs.
private struct FormattedResponse: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                switch seg {
                case .header(let s):
                    Text(s.uppercased())
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .foregroundStyle(AppColors.accent)
                        .padding(.top, 4)
                case .bullet(let s):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("·")
                            .font(.appBody)
                            .foregroundStyle(AppColors.accent)
                        styledText(s)
                    }
                case .paragraph(let s):
                    styledText(s)
                }
            }
        }
    }

    private enum Segment { case header(String), bullet(String), paragraph(String) }

    private var segments: [Segment] {
        text.components(separatedBy: "\n").compactMap { line in
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.isEmpty { return nil }
            if l.hasPrefix("###") || l.hasPrefix("##") || l.hasPrefix("# ") {
                return .header(l.drop(while: { $0 == "#" || $0 == " " }).description)
            }
            if l.hasPrefix("- ") || l.hasPrefix("• ") {
                let body = String(l.dropFirst(2))
                return .bullet(body)
            }
            return .paragraph(l)
        }
    }

    /// Inline markdown via the shared `narrativeAttributed` — same renderer as
    /// the building sheets, so bold/italic parse natively, inline citations are
    /// stripped, and stray asterisks are scrubbed rather than displayed.
    private func styledText(_ raw: String) -> Text {
        Text(narrativeAttributed(raw))
            .font(.appBody)
            .foregroundStyle(.primary.opacity(0.85))
    }
}

// MARK: - "Ask More" trigger button (reusable)

/// The one ASK KIT affordance. The dossier's inked block — square corners, flat
/// accent fill, white four-point Spark glyph, mono all-caps label — as it has
/// always rendered on the building info sheet. Every surface that offers an Ask
/// Kit entry point uses this; only the `context` payload differs.
struct AskMoreButton: View {
    let context: AskMoreContext
    @Environment(AppState.self) private var appState
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            HStack(spacing: 8) {
                DossierGlyphs.Spark()
                    .fill(Color.white)
                    .frame(width: 15, height: 15)
                Text("SEARCH KIT")
                    .font(.appMonospacedCaption(size: 15, weight: .bold))
                    .tracking(2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .foregroundStyle(.white)
            .background(AppColors.accent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $isPresented) {
            AskMoreSheet(context: context)
                .environment(appState)
        }
    }
}

// MARK: - Suggested Prompts Grid

private struct SuggestedPromptsGrid: View {
    let prompts: [String]
    let onSelect: (String) -> Void

    var body: some View {
        VStack(spacing: 8) {
            ForEach(prompts, id: \.self) { prompt in
                Button { onSelect(prompt) } label: {
                    Text(prompt)
                        .font(.appFootnote)
                        .foregroundStyle(AppColors.accent)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(AppColors.paper.card, in: Rectangle())
                        .overlay(
                            Rectangle()
                                .stroke(AppColors.ink.hairline.opacity(0.45), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

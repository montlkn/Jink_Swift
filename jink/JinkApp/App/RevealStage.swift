import Foundation

/// How much of the app is visible, derived from what the user has actually done.
///
/// The old first session was staged *telling*: seven full-screen slides plus the
/// quiz before a stranger could touch anything, and real feedback was that every
/// slide is an instant skip. A screen that is always skipped is not
/// communication. This replaces it with staged *showing* — nothing is explained
/// in advance, surfaces appear as the behaviour that earns them happens.
///
/// **Two different things are called "the quiz" and they must not be confused.**
/// This file is about the *archetype quiz* (`OnboardingQuizView`): the swipe deck
/// that fits a taste vector, which is what gives Passport anything to show. The
/// *guessing game* — year, material, style, daily and shareable — is a separate,
/// unbuilt surface that will live inside Passport as a mode. Naming here says
/// "lens", never "guess", so the two cannot drift together again.
///
/// Two rules the implementation has to keep:
///
/// 1. The stage is **derived from counts already recorded**, never from a slide
///    counter or a "step" the app advances on its own. That makes it impossible
///    for the reveal to run ahead of what the user has done.
/// 2. Every advance is **narrated by Kit**, and no advance is announced without
///    also offering something. See `refresh`.
enum RevealStage: Int, Comparable {
    /// Map and Scan only. Passport is absent from the tab bar, there is no
    /// prompt of any kind. The single job of this stage is to get some buildings
    /// open — guest mode already allows that with no account.
    case cold = 0

    /// Enough buildings have been opened to have an opinion about. Kit offers to
    /// fit the lens (the archetype quiz).
    case lensOffered = 1

    /// The archetype quiz has been played. Passport appears, carrying its
    /// results.
    case full = 2

    static func < (lhs: RevealStage, rhs: RevealStage) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

@Observable
final class RevealStore {
    static let shared = RevealStore()

    /// How many *distinct actions* must happen before Kit offers the quiz.
    ///
    /// Originally this counted only opened buildings, which read the funnel too
    /// narrowly: someone who scanned a façade, liked it and saved it had told
    /// us far more about their taste than someone who opened three dossiers and
    /// bounced, and yet was never offered the lens. Any deliberate act counts —
    /// opening, liking, passing, saving, scanning.
    ///
    /// Distinct, not total: the token carries both the verb and the subject, so
    /// liking the same tower twice is one action while liking it and passing on
    /// its neighbour is two. That keeps the gate honest without making it
    /// count keystrokes.
    private static let lensThreshold = 3

    private let defaults = UserDefaults.standard
    private let actionsKey = "reveal_actions"
    /// Superseded by `actionsKey`. Read once, on first launch of the build that
    /// widened the gate, so a user mid-funnel keeps the credit they earned.
    private let legacyOpenedKey = "reveal_buildings_opened_bins"
    private let quizKey = "reveal_quiz_played"
    private let enrolledKey = "reveal_staged_enrolled"
    private let narrationKey = "reveal_pending_narration"
    private let openedKey = "reveal_opened_a_building"

    /// Whether this person has opened a building yet. Kit's asks (the route
    /// offer) wait for it, so a first minute shows a building before it asks for anything.
    private(set) var hasOpenedBuilding: Bool = true

    /// The stage the UI should render. Recomputed from the stored counts, never
    /// assigned from outside.
    private(set) var stage: RevealStage = .full

    /// A stage that has been reached but not yet narrated. Cleared by
    /// `narrationShown()` once Kit has said the line.
    private(set) var pendingNarration: RevealStage? = nil

    private init() {
        enrollIfNeeded()
        stage = computedStage()
        hasOpenedBuilding = !isEnrolled
            || defaults.bool(forKey: openedKey)
            || actions.contains { $0.hasPrefix("open:") }
        if let raw = defaults.object(forKey: narrationKey) as? Int {
            pendingNarration = RevealStage(rawValue: raw)
        }
    }

    // MARK: - Enrolment

    /// Only users who are meeting the app for the first time get the staged
    /// reveal. Someone who already onboarded on an earlier build has been using
    /// Passport for months; taking their tab away to "reveal" it later would be
    /// a regression dressed up as onboarding. The decision is made once and
    /// stored, so it cannot flip later when the counts change.
    private func enrollIfNeeded() {
        guard defaults.object(forKey: enrolledKey) == nil else { return }
        let isNew = OnboardingVersion.seen == 0
        defaults.set(isNew, forKey: enrolledKey)
        // Nothing is presented on first launch any more, so stamp the version
        // now. Otherwise this user would later be told "the app changed under
        // you" about a build they started on.
        if isNew { OnboardingVersion.markSeen() }
    }

    private var isEnrolled: Bool { defaults.bool(forKey: enrolledKey) }

    // MARK: - Derived stage

    /// Distinct action tokens, each `verb:subject`.
    private var actions: [String] {
        let current = defaults.stringArray(forKey: actionsKey) ?? []
        guard current.isEmpty else { return current }
        // One-time carry-over from the opened-bins-only gate.
        let legacy = (defaults.stringArray(forKey: legacyOpenedKey) ?? []).map { "open:\($0)" }
        return legacy
    }
    private var quizPlayed: Bool { defaults.bool(forKey: quizKey) }

    private func computedStage() -> RevealStage {
        guard isEnrolled else { return .full }
        if quizPlayed { return .full }
        if actions.count >= Self.lensThreshold { return .lensOffered }
        return .cold
    }

    /// Whether the map should carry a standing invitation to fit the lens.
    ///
    /// Declining Kit's card must not be terminal. Without this the funnel has a
    /// dead end: the card is spent, Passport is hidden, and the quiz's only
    /// other entry point lives inside Passport — so a single "not now" would
    /// strand the user at this stage forever. The card is the *invitation*; this
    /// is the *door*, and the door does not close.
    var canOfferLens: Bool { isEnrolled && !quizPlayed && stage == .lensOffered }

    /// Recompute and, if the stage moved forward, queue Kit's line for it.
    ///
    /// Only `.lensOffered` gets a card. It is an *offer* — it asks for something
    /// and the user can accept it — which is the one shape that survives being
    /// modal. `.full` deliberately gets none: it lands immediately after the
    /// quiz results screen, which is already the payoff and already Kit-voiced,
    /// so a card there would be a slide congratulating the user on finishing a
    /// slide. That is exactly the failure the carousel was deleted for, and a
    /// reveal system that quietly regrows one is worse than no reveal system.
    /// The results screen carries the Passport line instead and drops the user
    /// straight into the tab.
    private func refresh() {
        let next = computedStage()
        guard next > stage else { return }
        stage = next
        guard next == .lensOffered else { return }
        pendingNarration = next
        defaults.set(next.rawValue, forKey: narrationKey)
    }

    // MARK: - Signals

    /// A building dossier was opened. Called from `BuildingInfoView`, which is
    /// the single view behind every entry point (map, scan, search, lists), so
    /// a scan counts for free — a confirmed scan lands on this same dossier.
    func recordBuildingOpened(bin: String) {
        if !hasOpenedBuilding {
            hasOpenedBuilding = true
            defaults.set(true, forKey: openedKey)
        }
        recordAction(verb: "open", subject: bin)
    }

    /// Any deliberate act that says something about taste. `verb` keeps two
    /// different things done to one building distinct; `subject` keeps the same
    /// thing done twice from counting twice.
    ///
    /// Tokens are stored rather than counted so the gate cannot be walked by
    /// repetition. The list stops growing at the threshold; this is a gate, not
    /// analytics.
    func recordAction(verb: String, subject: String) {
        let clean = subject.replacingOccurrences(of: ".0", with: "")
        guard !clean.isEmpty else { return }
        let token = "\(verb):\(clean)"
        var rows = actions
        guard rows.count < Self.lensThreshold, !rows.contains(token) else { return }
        rows.append(token)
        defaults.set(rows, forKey: actionsKey)
        refresh()
    }

    /// The archetype quiz was submitted and scored.
    func recordQuizPlayed() {
        guard !quizPlayed else { return }
        defaults.set(true, forKey: quizKey)
        refresh()
    }

    func narrationShown() {
        pendingNarration = nil
        defaults.removeObject(forKey: narrationKey)
    }
}

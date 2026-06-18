import SwiftUI

// MARK: - AppMotion
//
// The motion vocabulary. Three named animations cover the app's transitions so
// timing is consistent instead of per-view-improvised.

enum AppMotion {
    /// Content swaps, expand/collapse, in-place updates.
    static let kitEase = Animation.easeOut(duration: 0.25)
    /// Sheet/cover present + settle.
    static let kitSettle = Animation.spring(response: 0.4, dampingFraction: 0.85)
    /// Slow ambient fades — Kit bubbles, whisper overlays.
    static let kitWhisper = Animation.easeInOut(duration: 0.6)
}

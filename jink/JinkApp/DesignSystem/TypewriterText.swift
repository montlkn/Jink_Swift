import SwiftUI

/// Text that types itself in.
///
/// Kit's lines used to fade in from the leading edge, which reads as a UI
/// element sliding into place rather than as someone thinking. Typing is the
/// only reveal that says "this is being written for you right now", which is
/// the whole reason the line is worth waiting a second for.
///
/// Reveals by character but lays out at FULL size from the first frame, using
/// a hidden copy of the finished string. Growing the frame as characters
/// arrive would reflow every row beneath it on every tick, and a summary that
/// jitters while it types is worse than one that just appears.
struct TypewriterText: View {
    let text: String
    var speed: Double = 0.012

    @State private var shown = ""

    var body: some View {
        Text(shown)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .topLeading) {
                Text(text).hidden()
            }
            .task(id: text) {
                shown = ""
                for ch in text {
                    if Task.isCancelled { return }
                    shown.append(ch)
                    try? await Task.sleep(nanoseconds: UInt64(speed * 1_000_000_000))
                }
            }
    }
}

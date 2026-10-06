import SwiftUI

struct PlaquePin: View {
    let plaque: PlaqueMark

    /// Kept for the map's cluster composition bar. Stories share one ink.
    static let edgeColor = AppColors.ink.primary

    var body: some View {
        StoryMark(size: 26, isPlaque: true, pointer: false)
    }
}

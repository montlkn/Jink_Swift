import SwiftUI

struct PlaquePin: View {
    let plaque: PlaqueMark

    /// Bronze, for the map's cluster composition bar. The pin itself is ink.
    static let edgeColor = Color(hex: "#7B5C2E")

    var body: some View {
        StoryMark(source: .plaque, size: 20, pointer: false)
    }
}

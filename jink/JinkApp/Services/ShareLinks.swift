import Foundation

// Canonical jink.quest URLs for anything the app can share.
//
// One builder, used twice per share: once for the URL handed to the activity
// sheet, once for the path printed in the share card's footer. They cannot
// disagree because they come from the same call.
//
// NOTE: the app does not yet handle inbound jink.quest URLs — there are no
// associated domains and `JinkApp.onOpenURL` routes auth only. These links are
// for recipients on the web; deep-linking back into the app is separate work.
enum JinkLink {
    static let host = "jink.quest"
    private static let base = "https://jink.quest"

    /// BINs are stored numerically upstream and arrive carrying a `.0` float
    /// tail often enough that every consumer has to strip it. See CLAUDE.md.
    private static func clean(_ id: String) -> String {
        id.replacingOccurrences(of: ".0", with: "")
          .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Per-entity pages do not exist on jink.quest yet — a `/b/<bin>` link
    /// serves a 404 today. Until the web side ships, every share links to the
    /// root; the card's footer still prints the entity's real path, so flipping
    /// this to `true` is the only change needed once the pages are live.
    private static let deepPagesLive = false

    private static func make(_ path: String) -> URL {
        let target = deepPagesLive ? base + path : base
        return URL(string: target) ?? URL(string: base)!
    }

    static func building(bin: String) -> URL { make(path(building: bin)) }
    static func lore(id: String) -> URL      { make(path(lore: id)) }
    static func place(id: String) -> URL     { make(path(place: id)) }
    static func stamp(slug: String) -> URL   { make(path(stamp: slug)) }
    static func daily(day: String) -> URL    { make(path(daily: day)) }

    // Paths, for the card footer.
    static func path(building bin: String) -> String { "/b/\(clean(bin))" }
    static func path(lore id: String) -> String      { "/l/\(clean(id))" }
    static func path(place id: String) -> String     { "/p/\(clean(id))" }
    static func path(stamp slug: String) -> String   { "/s/\(clean(slug))" }
    static func path(daily day: String) -> String    { "/d/\(day)" }

    /// Routes a saved-reference kind to its URL. Lore, plaques and wiki entries
    /// all live under /l/ — they are one table upstream.
    static func forSaved(kind: SavedRef.Kind, id: String) -> URL {
        switch kind {
        case .building: return building(bin: id)
        case .place, .venue, .raEvent: return place(id: id)
        case .lore, .plaque, .wiki: return lore(id: id)
        }
    }

    static func pathForSaved(kind: SavedRef.Kind, id: String) -> String {
        switch kind {
        case .building: return path(building: id)
        case .place, .venue, .raEvent: return path(place: id)
        case .lore, .plaque, .wiki: return path(lore: id)
        }
    }
}

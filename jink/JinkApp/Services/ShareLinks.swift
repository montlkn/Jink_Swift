import Foundation

// Canonical jink.quest URLs for anything the app can share.
//
// One builder, used twice per share: once for the URL handed to the activity
// sheet, once for the path printed in the share card's footer. They cannot
// disagree because they come from the same call.
//
// Inbound: jink.quest is an associated domain (applinks), so with the app
// installed these open it, and `DeepLink.route(_:)` says where. Without the
// app the site serves its homepage for every one of these paths.
enum JinkLink {
    static let host = "jink.quest"
    private static let base = "https://jink.quest"

    /// BINs are stored numerically upstream and arrive carrying a `.0` float
    /// tail often enough that every consumer has to strip it. See CLAUDE.md.
    private static func clean(_ id: String) -> String {
        id.replacingOccurrences(of: ".0", with: "")
          .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The site rewrites every entity path to its homepage (vercel.json), so a
    /// full path is safe to share, and it is what opens the right screen in
    /// the app.
    private static let deepPagesLive = true

    private static func make(_ path: String) -> URL {
        let target = deepPagesLive ? base + path : base
        return URL(string: target) ?? URL(string: base)!
    }

    static func building(bin: String) -> URL { make(path(building: bin)) }
    static func lore(id: String) -> URL      { make(path(lore: id)) }
    static func place(id: String) -> URL     { make(path(place: id)) }
    static func stamp(slug: String) -> URL   { make(path(stamp: slug)) }
    static func daily(day: String) -> URL    { make(path(daily: day)) }
    static func profile(username: String) -> URL { make(path(profile: username)) }
    /// Someone's sticker of a building: opens their profile on that cutout.
    static func cutout(userId: String, bin: String) -> URL { make(path(cutout: userId, bin: bin)) }
    /// A public list: opens its owner's profile on that list.
    static func list(ownerId: String, listId: String) -> URL { make(path(list: ownerId, listId: listId)) }

    // Path components. The cards no longer print these — they exist so the
    // deep links are ready the moment `deepPagesLive` flips.
    static func path(building bin: String) -> String { "/b/\(clean(bin))" }
    static func path(lore id: String) -> String      { "/l/\(clean(id))" }
    static func path(place id: String) -> String     { "/p/\(clean(id))" }
    static func path(stamp slug: String) -> String   { "/s/\(clean(slug))" }
    static func path(daily day: String) -> String    { "/d/\(day)" }
    static func path(profile username: String) -> String { "/u/\(username)" }
    static func path(cutout userId: String, bin: String) -> String { "/c/\(userId.lowercased())/\(clean(bin))" }
    static func path(list ownerId: String, listId: String) -> String { "/li/\(ownerId.lowercased())/\(listId.lowercased())" }

    /// Routes a saved-reference kind to its URL. Lore, plaques and wiki entries
    /// all live under /l/ — they are one table upstream.
    static func forSaved(kind: SavedRef.Kind, id: String) -> URL {
        switch kind {
        case .building: return building(bin: id)
        case .place, .venue, .raEvent, .culturalEvent: return place(id: id)
        case .lore, .plaque, .wiki: return lore(id: id)
        }
    }
}

/// Where an inbound jink.quest link goes in the app.
enum DeepLink: Equatable {
    case building(bin: String)
    case lore(id: String)
    case profile(username: String)
    case cutout(userId: String, bin: String)
    case list(ownerId: String, listId: String)

    /// Nil for anything that isn't one of our share paths (the homepage, a
    /// legal page): those just open the app.
    static func route(_ url: URL) -> DeepLink? {
        guard let host = url.host?.lowercased(),
              host == JinkLink.host || host == "www." + JinkLink.host else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2, !parts[1].isEmpty else { return nil }
        switch parts[0] {
        case "b": return .building(bin: parts[1])
        case "l": return .lore(id: parts[1])
        case "u": return .profile(username: parts[1])
        case "c": return parts.count >= 3 ? .cutout(userId: parts[1], bin: parts[2]) : nil
        case "li": return parts.count >= 3 ? .list(ownerId: parts[1], listId: parts[2]) : nil
        default:  return nil
        }
    }
}


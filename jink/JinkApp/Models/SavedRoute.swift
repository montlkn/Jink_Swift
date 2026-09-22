import Foundation

/// A route the user kept.
///
/// Stored as the whole `DiscoveryRoute` rather than as a list of ids: a route
/// is its chain plus the legs between, and half of what a saved route is worth
/// — the order, the venue stops Apple supplied, the minutes — has no canonical
/// row to be refetched from. Codable all the way down, so keeping it is one
/// encode.
struct SavedRoute: Identifiable, Codable, Sendable {
    let id: String
    /// What the wheel was asked for, so the reopened summary names the route
    /// the same way the wheel did.
    let intentRaw: String
    let savedAt: Date
    let route: DiscoveryRoute
    /// Frozen at save time. `resolvedNoun` answers for the hour it is asked,
    /// so deriving it on read would quietly rename a route saved at 9pm into
    /// something else at noon.
    let title: String
    /// Where the walk is, reverse-geocoded once from the route centre and then
    /// frozen. Nil until that lookup lands, and nil forever if it fails — the
    /// row still reads fine without it, which is why nothing waits on it.
    var neighborhood: String? = nil

    init(route: DiscoveryRoute, intent: JinkIntent, savedAt: Date = Date()) {
        // The route's own id (its stop chain) is the identity. Saving the same
        // route twice is not two routes.
        self.id = route.id
        self.intentRaw = intent.rawValue
        self.savedAt = savedAt
        self.route = route
        self.title = (TimeContext().resolvedNoun(for: intent) ?? intent.label).uppercased()
    }

    /// Rehydrate a row that came back from the cloud, where the title was
    /// frozen on whichever device saved it.
    init(id: String, intentRaw: String, savedAt: Date, route: DiscoveryRoute,
         title: String, neighborhood: String? = nil) {
        self.id = id
        self.intentRaw = intentRaw
        self.savedAt = savedAt
        self.route = route
        self.title = title
        self.neighborhood = neighborhood
    }

    var intent: JinkIntent { JinkIntent(rawValue: intentRaw) ?? .buildings }

    /// "A DRINK | SUNNYSIDE" — the mood plus where it is, because the mood
    /// alone doesn't distinguish the four drink routes you saved in four
    /// different parts of the city.
    var headline: String {
        guard let neighborhood, !neighborhood.isEmpty else { return title }
        return "\(title) | \(neighborhood.uppercased())"
    }

    var subtitle: String {
        "\(route.stops.count) stops · \(route.tourMinutes) min · \(route.tourDistanceLabel)"
    }

    var savedLabel: String {
        let f = DateFormatter()
        f.dateFormat = "d MMM"
        return f.string(from: savedAt).uppercased()
    }
}

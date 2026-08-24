import Foundation

/// What time it is *in New York*, which is the only clock this app's content
/// lives on.
///
/// Device time is the wrong answer and quietly so. A user in Sofia sees 19:42
/// while New York is at 12:42, so a daypart taken from the device would rank
/// nightlife for a city eating lunch. The failure is invisible in testing
/// because whoever writes the code is usually in the same timezone as the
/// buildings.
struct TimeContext {
    enum Daypart: String {
        case earlyMorning, morning, lunch, afternoon, earlyEvening, evening, lateNight

        /// Plain words, for Kit and for hints. Never shown as a label on the
        /// dial itself: the detents stay fixed so the control is learnable.
        var phrase: String {
            switch self {
            case .earlyMorning: return "this early"
            case .morning:      return "this morning"
            case .lunch:        return "around lunch"
            case .afternoon:    return "this afternoon"
            case .earlyEvening: return "early evening"
            case .evening:      return "tonight"
            case .lateNight:    return "this late"
            }
        }
    }

    static let cityTimeZone = TimeZone(identifier: "America/New_York")!

    let date: Date
    let hour: Int
    let isWeekend: Bool
    let daypart: Daypart

    init(now: Date = Date()) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.cityTimeZone
        self.date = now
        self.hour = cal.component(.hour, from: now)
        let weekday = cal.component(.weekday, from: now)
        self.isWeekend = (weekday == 1 || weekday == 7)

        switch hour {
        case 5..<8:   daypart = .earlyMorning
        case 8..<11:  daypart = .morning
        case 11..<15: daypart = .lunch
        case 15..<17: daypart = .afternoon
        case 17..<19: daypart = .earlyEvening
        case 19..<23: daypart = .evening
        default:      daypart = .lateNight
        }
    }

    /// Brunch is a weekend shape, not an hour. Kept separate from `daypart`
    /// because it changes what to SUGGEST without changing what time it is.
    var isBrunch: Bool { isWeekend && (9..<15).contains(hour) }

    /// "12:42 in New York" — shown only when the user is far from the city, so
    /// a result built on NYC hours does not read as a bug to someone whose own
    /// clock says something else entirely.
    var cityClock: String {
        let f = DateFormatter()
        f.timeZone = Self.cityTimeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm a"
        return f.string(from: date).lowercased()
    }

    /// What the intent actually resolves to at this hour, in the user's words.
    ///
    /// The detent label is fixed — a control that renames itself between
    /// sessions reads as instability — but "a drink" returning coffee shops at
    /// seven in the morning is a bait-and-switch if nothing says so. The label
    /// stays; this line under it tells the truth about what is coming back.
    ///
    /// Nil when the plain reading of the label is what you get, so the hint
    /// only speaks up when it would otherwise mislead.
    func resolvedNoun(for intent: JinkIntent) -> String? {
        switch intent {
        case .drink:
            switch daypart {
            case .earlyMorning, .morning: return "coffee"
            // Midday and afternoon need no qualifier: bars are open, and "a
            // drink" means exactly what it says. Labelling a lunchtime wine bar
            // "somewhere open early" was worse than saying nothing.
            case .lunch, .afternoon:      return nil
            default:                      return nil
            }
        case .food:
            switch daypart {
            case .earlyMorning:           return "breakfast"
            case .morning:                return isBrunch ? "brunch" : "breakfast"
            case .lunch:                  return "lunch"
            case .lateNight:              return "late food"
            default:                      return nil
            }
        case .buildings, .lore:
            return nil
        }
    }

    /// Which venue categories make sense at this hour, for a given intent.
    ///
    /// This is NOT a claim that any particular place is open — we have no
    /// opening hours, from Apple or from Foursquare's open dataset, and a route
    /// built at 6:42am put a shut restaurant first because of it.
    ///
    /// It is a claim about the KIND of place worth walking to at this hour,
    /// which is answerable from the clock alone. A bakery at seven in the
    /// morning is a good bet; a cocktail bar is not, and no venue-level data is
    /// needed to know that. It also sidesteps the objection that killed a hard
    /// clock filter: nothing here excludes a 24-hour diner, because Diner stays
    /// in the list at every hour.
    ///
    /// Values are Foursquare's own category labels. Verified against the live
    /// corpus rather than invented — `GET /api/search/venues/categories`
    /// returns the authoritative list.
    func categories(for intent: JinkIntent) -> [String] {
        switch intent {
        case .drink:
            switch daypart {
            case .earlyMorning, .morning:
                // Nothing pours at this hour. Coffee is the honest answer to
                // "a drink" before the city is awake.
                return ["Coffee Shop", "Café"]
            case .lunch, .afternoon:
                return ["Bar", "Wine Bar", "Pub", "Coffee Shop"]
            case .earlyEvening:
                return ["Cocktail Bar", "Wine Bar", "Bar", "Pub", "Lounge"]
            case .evening:
                return ["Cocktail Bar", "Bar", "Wine Bar", "Lounge", "Pub", "Night Club"]
            case .lateNight:
                return ["Night Club", "Cocktail Bar", "Bar", "Lounge"]
            }
        case .food:
            switch daypart {
            case .earlyMorning:
                return ["Diner", "Bakery", "Coffee Shop", "Breakfast Spot"]
            case .morning:
                return isBrunch
                    ? ["Breakfast Spot", "Diner", "Bakery", "Café", "Coffee Shop"]
                    : ["Breakfast Spot", "Bakery", "Coffee Shop", "Diner"]
            case .lunch:
                return ["Deli", "Pizzeria", "Diner", "Restaurant", "Café"]
            case .afternoon:
                return ["Café", "Bakery", "Deli", "Pizzeria", "Restaurant"]
            case .earlyEvening, .evening:
                return ["Restaurant", "Pizzeria", "Italian Restaurant",
                        "Asian Restaurant", "American Restaurant", "Korean Restaurant"]
            case .lateNight:
                // What is plausibly still serving. Diner earns its place here
                // rather than being filtered out by the clock.
                return ["Diner", "Pizzeria", "Deli"]
            }
        case .buildings, .lore:
            return []   // not venue-driven
        }
    }

    /// True when the device's own timezone is far enough from New York that the
    /// user would otherwise be confused by the results. Timezone offset rather
    /// than distance: it is the clock mismatch that misleads, not the miles.
    static var deviceIsFarFromCity: Bool {
        abs(TimeZone.current.secondsFromGMT() - cityTimeZone.secondsFromGMT()) >= 3 * 3600
    }
}

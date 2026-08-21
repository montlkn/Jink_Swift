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

    /// True when the device's own timezone is far enough from New York that the
    /// user would otherwise be confused by the results. Timezone offset rather
    /// than distance: it is the clock mismatch that misleads, not the miles.
    static var deviceIsFarFromCity: Bool {
        abs(TimeZone.current.secondsFromGMT() - cityTimeZone.secondsFromGMT()) >= 3 * 3600
    }
}

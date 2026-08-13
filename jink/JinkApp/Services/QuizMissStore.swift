import Foundation
import CoreLocation

/// Buildings the player guessed wrong, held so walking past one later can
/// settle it.
///
/// This is the retention loop the app has been missing. Guessing on the couch
/// opens a question; standing in front of the building closes it. Couch mode
/// manufactures curiosity, street mode redeems it — and unlike every other
/// prompt in the app, this one is a *callback to something the user did*, not a
/// cold offer the app decided to make. That distinction is the whole licence
/// for it to self-trigger: the dérive route offer fires when the app thinks the
/// moment is right, which is why it never fires when the user wants it and why
/// its own author has never used it once.
///
/// The moment this starts pinging about buildings the user never engaged with,
/// it becomes the dérive and earns the same muting. Only misses go in here.
@Observable
final class QuizMissStore {
    static let shared = QuizMissStore()

    private let defaults = UserDefaults.standard
    private let key = "quiz_missed_buildings_v1"
    /// A debt does not last forever. After this the building is just a building
    /// again and pinging about it would be the app talking to itself.
    private let expiry: TimeInterval = 60 * 60 * 24 * 30

    struct Miss: Codable, Identifiable, Equatable {
        let bin: String
        let name: String
        let latitude: Double
        let longitude: Double
        /// What the player should have said — the ping pays off immediately
        /// rather than sending them back into the app to find out.
        let answerText: String
        let prompt: String
        let missedAt: Date
        /// Set once redeemed in person so it is never offered twice.
        var settledAt: Date? = nil

        var id: String { bin }
        var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
    }

    private init() {}

    private(set) var misses: [Miss] {
        get {
            guard let data = defaults.data(forKey: key),
                  let rows = try? JSONDecoder().decode([Miss].self, from: data)
            else { return [] }
            let cutoff = Date().addingTimeInterval(-expiry)
            return rows.filter { $0.missedAt > cutoff }
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: key)
        }
    }

    /// Buildings still owed a second look.
    var outstanding: [Miss] { misses.filter { $0.settledAt == nil } }

    func record(_ answers: [DailyQuizAnswer]) {
        var rows = misses
        for a in answers where !a.correct {
            guard let lat = a.latitude, let lng = a.longitude else { continue }
            // Re-missing a building refreshes the debt rather than duplicating
            // it — the ping should fire once per building, not once per attempt.
            rows.removeAll { $0.bin == a.bin }
            rows.append(Miss(bin: a.bin, name: a.buildingName,
                             latitude: lat, longitude: lng,
                             answerText: a.answerText, prompt: a.prompt,
                             missedAt: Date()))
        }
        misses = rows
    }

    func settle(bin: String) {
        var rows = misses
        guard let i = rows.firstIndex(where: { $0.bin == bin }) else { return }
        rows[i].settledAt = Date()
        misses = rows
    }

    func clear() { defaults.removeObject(forKey: key) }
}

import Foundation
import Supabase

/// An ID that decodes from either a JSON number or a JSON string.
///
/// Supabase tables in this project are inconsistent about ID column types —
/// some are bigint, some are text, and a few are uuid rendered as text — so a
/// plain `Int` or `String` field breaks decoding the moment a table changes or
/// a join surfaces the other shape. `FlexId` accepts both and hands callers the
/// string form, which is what every consumer actually wants.
///
/// Lived in `AchievementsViewModel` until that feature was removed; it is used
/// by Stamps, Passport and `ProgressService`, so it belongs alongside the models.
enum FlexId: Decodable, Hashable {
    case int(Int)
    case string(String)

    var stringValue: String {
        switch self {
        case .int(let v): return String(v)
        case .string(let v): return v
        }
    }

    var jsonValue: AnyJSON {
        switch self {
        case .int(let v): return .integer(v)
        case .string(let v): return .string(v)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { self = .int(i) }
        else { self = .string(try c.decode(String.self)) }
    }
}

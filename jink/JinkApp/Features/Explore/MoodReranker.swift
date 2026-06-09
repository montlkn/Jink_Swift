import Foundation

// Per-mood weights — editorial choices, easy to tune here.
private enum Weights {
    struct Curious {
        static let surpriseMultiplier: Double = 1.2
        static let famePenalty: Double = -0.5
        static let visionaryBoost: Double = 25
        static let industrialistBoost: Double = 15
        static let popCulturalistBoost: Double = 10
    }
    struct Restless {
        static let fameMultiplier: Double = 0.8
        static let meritMultiplier: Double = 0.5
        static let modernistBoost: Double = 20
        static let popCulturalistBoost: Double = 15
        static let commercialUseBoost: Double = 15   // office/retail/mixed
        static let religiousUsePenalty: Double = -20
    }
    struct Contemplative {
        static let famePenalty: Double = -0.4
        static let surpriseDamp: Double = 0.5
        static let vernacularistBoost: Double = 20
        static let romanticBoost: Double = 15
        static let austeristBoost: Double = 15
        static let religiousUseBoost: Double = 25
        static let residentialUseBoost: Double = 15
        static let commercialUsePenalty: Double = -10
    }
}

enum MoodReranker {
    static func rerank(
        allBuildings: [Building],
        components: [String: KitCanonService.ScoreComponents],
        currentPickCount: Int,
        mood: JinkMood
    ) -> (picks: Set<String>, demoted: Set<String>) {
        guard currentPickCount > 0 else { return ([], []) }

        let scored = allBuildings.map { building -> (bin: String, score: Double) in
            let c = components[building.bin]
            let merit = c?.merit ?? 0
            let surprise = c?.surprise ?? 0
            let fame = c?.fame ?? 0

            let score: Double
            switch mood {
            case .curious:
                score = merit
                    + surprise * Weights.Curious.surpriseMultiplier
                    + fame * Weights.Curious.famePenalty
                    + archetypeBoost(building.aestheticProfile?.dominant?.name, mood: mood)
                    + useBoost(building.use, mood: mood)
            case .restless:
                score = merit * Weights.Restless.meritMultiplier
                    + surprise
                    + fame * Weights.Restless.fameMultiplier
                    + archetypeBoost(building.aestheticProfile?.dominant?.name, mood: mood)
                    + useBoost(building.use, mood: mood)
            case .contemplative:
                score = merit
                    + surprise * Weights.Contemplative.surpriseDamp
                    + fame * Weights.Contemplative.famePenalty
                    + archetypeBoost(building.aestheticProfile?.dominant?.name, mood: mood)
                    + useBoost(building.use, mood: mood)
            }
            return (building.bin, score)
        }

        let sorted = scored.sorted { $0.score > $1.score }
        let pickBins = Set(sorted.prefix(currentPickCount).map(\.bin))
        let demotedBins = Set(sorted.dropFirst(currentPickCount).map(\.bin))
        return (pickBins, demotedBins)
    }

    private static func archetypeBoost(_ dominant: String?, mood: JinkMood) -> Double {
        guard let name = dominant else { return 0 }
        switch mood {
        case .curious:
            switch name {
            case "Visionary":       return Weights.Curious.visionaryBoost
            case "Industrialist":   return Weights.Curious.industrialistBoost
            case "Pop Culturalist": return Weights.Curious.popCulturalistBoost
            default:                return 0
            }
        case .restless:
            switch name {
            case "Modernist":       return Weights.Restless.modernistBoost
            case "Pop Culturalist": return Weights.Restless.popCulturalistBoost
            default:                return 0
            }
        case .contemplative:
            switch name {
            case "Vernacularist":   return Weights.Contemplative.vernacularistBoost
            case "Romantic":        return Weights.Contemplative.romanticBoost
            case "Austerist":       return Weights.Contemplative.austeristBoost
            default:                return 0
            }
        }
    }

    private static func useBoost(_ use: String?, mood: JinkMood) -> Double {
        guard let u = use?.lowercased() else { return 0 }
        let isCommercial = u.contains("office") || u.contains("retail") || u.contains("mixed") || u.contains("commercial")
        let isReligious  = u.contains("religious") || u.contains("church") || u.contains("temple") || u.contains("mosque")
        let isResidential = u.contains("residential") || u.contains("residence") || u.contains("apartment") || u.contains("housing")

        switch mood {
        case .curious:
            return 0
        case .restless:
            if isCommercial { return Weights.Restless.commercialUseBoost }
            if isReligious  { return Weights.Restless.religiousUsePenalty }
            return 0
        case .contemplative:
            if isReligious    { return Weights.Contemplative.religiousUseBoost }
            if isResidential  { return Weights.Contemplative.residentialUseBoost }
            if isCommercial   { return Weights.Contemplative.commercialUsePenalty }
            return 0
        }
    }
}

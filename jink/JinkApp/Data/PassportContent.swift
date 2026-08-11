import Foundation
import CoreLocation

// MARK: - Stamp Definitions

struct StampDefinition: Identifiable {
    let id: String
    let slug: String
    let title: String
    let description: String
    let rarity: StampRarity
    let series: String
}

enum StampRarity: String {
    case common, rare, epic, legendary

    var displayName: String {
        rawValue.capitalized
    }
}



// MARK: - Static Content

enum PassportContent {

    // MARK: Stamps
    static let stampCollection: [StampDefinition] = [
        // Legacy / achievement-linked
        StampDefinition(id: "achievement_first_scan",    slug: "achievement_first_scan",    title: "Achievement: First Scan",    description: "You scanned your very first building. The city is your oyster.",                          rarity: .common,    series: "achievement"),
        StampDefinition(id: "achievement_weekly_warrior",slug: "achievement_weekly_warrior", title: "Achievement: Weekly Warrior", description: "Scanned buildings every day for a full week. Dedication personified.",                   rarity: .legendary, series: "achievement"),
        StampDefinition(id: "collection_master",         slug: "collection_master",          title: "Collection Master",           description: "Collected every stamp in a complete series. Legendary explorer.",                        rarity: .legendary, series: "achievement"),

        // Quest — Landmark line
        StampDefinition(id: "first_landmark",   slug: "first_landmark",   title: "Marked Territory",      description: "You found a building the city deemed worth protecting. The hunt begins here.",                               rarity: .common, series: "quest"),
        StampDefinition(id: "five_landmarks",   slug: "five_landmarks",   title: "Landmark Devotee",      description: "Five protected buildings, five stories the LPC thought too important to lose.",                             rarity: .rare,   series: "quest"),
        StampDefinition(id: "landmark_hunter",  slug: "landmark_hunter",  title: "The Preservationist",   description: "Twenty landmarks logged. You move through the city like someone who knows what's worth saving.",            rarity: .epic,   series: "quest"),

        // Quest — Historic district line
        StampDefinition(id: "first_district",   slug: "first_district",   title: "District Entered",       description: "You crossed into a historic district. The street grid just got a little more storied.",                    rarity: .common, series: "quest"),
        StampDefinition(id: "five_districts",   slug: "five_districts",   title: "District Cartographer",  description: "Five historic districts mapped. You're building a private atlas of the city's guarded quarters.",          rarity: .rare,   series: "quest"),

        // Quest — Architect collector
        StampDefinition(id: "architect_hunter", slug: "architect_hunter", title: "The Attribution",        description: "Ten different architects, ten different vocabularies. Your passport is becoming an architectural monograph.", rarity: .rare,   series: "quest"),

        // Quest — Daily featured building
        StampDefinition(id: "daily_find",       slug: "daily_find",       title: "Daily Find",             description: "You scanned today's featured building. The city rewarded your timing.",                                    rarity: .rare,   series: "quest"),

        // Building — Style entry stamps (5 scans — lower bar than "master" stamps at 10)
        StampDefinition(id: "deco_initiate",    slug: "deco_initiate",    title: "Deco Initiate",          description: "Five Art Deco buildings. The setbacks, the ornament, the sunburst grilles — you're starting to see it.",   rarity: .common, series: "building"),
        StampDefinition(id: "modernist_eye",    slug: "modernist_eye",    title: "Modernist Eye",          description: "Five Modernist buildings. Glass, steel, and the stubborn refusal of ornament.",                           rarity: .common, series: "building"),
        StampDefinition(id: "brutalist_eye",    slug: "brutalist_eye",    title: "Brutalist Eye",          description: "Five Brutalist buildings. Concrete poetry, whether you asked for it or not.",                             rarity: .common, series: "building"),
        StampDefinition(id: "beaux_arts_eye",   slug: "beaux_arts_eye",   title: "Beaux-Arts Eye",         description: "Five Beaux-Arts buildings. The columns, the rustication, the civic self-confidence.",                     rarity: .common, series: "building"),
        StampDefinition(id: "gothic_eye",       slug: "gothic_eye",       title: "Gothic Eye",             description: "Five Gothic Revival buildings. The pointed arches are watching you back.",                                rarity: .common, series: "building"),

        // Quest — Specific landmark buildings
        StampDefinition(id: "stamp_woolworth",      slug: "stamp_woolworth",      title: "The Woolworth Seal",   description: "You stood before the cathedral of commerce. Cass Gilbert's Gothic tower, the tallest in the world for seventeen years.",    rarity: .epic, series: "quest"),
        StampDefinition(id: "stamp_chrysler",       slug: "stamp_chrysler",       title: "Chrysler Devotee",     description: "The eagle gargoyles watched you arrive. William Van Alen's stainless steel crown, an Art Deco fever dream made permanent.", rarity: .epic, series: "quest"),
        StampDefinition(id: "stamp_flatiron",       slug: "stamp_flatiron",       title: "Flatiron Found",       description: "You found the prow. Daniel Burnham's 1902 blade, the building that gave the neighborhood its shape and its name.",           rarity: .epic, series: "quest"),
        StampDefinition(id: "stamp_grand_central",  slug: "stamp_grand_central",  title: "Terminal Pilgrim",     description: "You passed under the constellation ceiling. Grand Central — not a station but a city within a city, built to last forever.", rarity: .epic, series: "quest"),
        StampDefinition(id: "stamp_empire_state",   slug: "stamp_empire_state",   title: "Empire Witness",       description: "You logged the mooring mast. Shreve, Lamb & Harmon's limestone tower, the skyline's fixed point for ninety years.",         rarity: .epic, series: "quest"),
        StampDefinition(id: "stamp_brooklyn_bridge",slug: "stamp_brooklyn_bridge",title: "Bridge Walker",        description: "You documented the towers. John Roebling's gothic granite pylons — the bridge that proved New York could connect anything.",  rarity: .epic, series: "quest"),
    ]
}

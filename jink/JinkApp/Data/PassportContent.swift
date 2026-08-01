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



// MARK: - Passport List Definitions

struct PassportListBuilding: Identifiable {
    let id: String
    let bin: String
    let name: String
    let address: String
    let latitude: Double
    let longitude: Double
}

struct PassportListDefinition: Identifiable {
    let id: String
    let name: String
    let tagline: String
    let mood: String
    let buildings: [PassportListBuilding]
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


    // MARK: Passport Lists
    static let passportLists: [PassportListDefinition] = [
        PassportListDefinition(
            id: "deco_giants",
            name: "Deco Giants",
            tagline: "The gilded peaks of Manhattan",
            mood: "Opulent",
            buildings: [
                PassportListBuilding(id: "chrysler", bin: "1001830", name: "Chrysler Building", address: "405 Lexington Ave", latitude: 40.7516, longitude: -73.9755),
                PassportListBuilding(id: "empire_state", bin: "1001028", name: "Empire State Building", address: "350 Fifth Ave", latitude: 40.7484, longitude: -73.9857),
                PassportListBuilding(id: "rockefeller", bin: "1001830", name: "30 Rockefeller Plaza", address: "30 Rockefeller Plaza", latitude: 40.7587, longitude: -73.9787),
                PassportListBuilding(id: "one_wall_st", bin: "1000484", name: "One Wall Street", address: "1 Wall St", latitude: 40.7071, longitude: -74.0121),
                PassportListBuilding(id: "woolworth", bin: "1001831", name: "Woolworth Building", address: "233 Broadway", latitude: 40.7128, longitude: -74.0080),
            ]
        ),
        PassportListDefinition(
            id: "industrial_poetics",
            name: "Industrial Poetics",
            tagline: "Where iron meets sky",
            mood: "Raw",
            buildings: [
                PassportListBuilding(id: "high_line_1", bin: "1008882", name: "Standard High Line", address: "848 Washington St", latitude: 40.7393, longitude: -74.0084),
                PassportListBuilding(id: "chelsea_market", bin: "1008390", name: "Chelsea Market", address: "75 9th Ave", latitude: 40.7424, longitude: -74.0044),
                PassportListBuilding(id: "domino", bin: "3007685", name: "Domino Sugar Factory", address: "1 S 1st St, Brooklyn", latitude: 40.7140, longitude: -73.9625),
                PassportListBuilding(id: "brooklyn_navy", bin: "3050000", name: "Brooklyn Navy Yard", address: "63 Flushing Ave, Brooklyn", latitude: 40.6982, longitude: -73.9732),
            ]
        ),
        PassportListDefinition(
            id: "brutalist_beacons",
            name: "Brutalist Beacons",
            tagline: "Concrete poetry in motion",
            mood: "Bold",
            buildings: [
                PassportListBuilding(id: "ford_foundation", bin: "1001893", name: "Ford Foundation Building", address: "320 E 43rd St", latitude: 40.7505, longitude: -73.9739),
                PassportListBuilding(id: "bobst", bin: "1009847", name: "Bobst Library NYU", address: "70 Washington Square S", latitude: 40.7294, longitude: -73.9977),
                PassportListBuilding(id: "paul_hall", bin: "1009000", name: "Paul Hall Center", address: "17 Battery Pl", latitude: 40.7032, longitude: -74.0145),
                PassportListBuilding(id: "breuer", bin: "1001640", name: "Whitney Museum (Breuer)", address: "945 Madison Ave", latitude: 40.7729, longitude: -73.9634),
            ]
        ),
        PassportListDefinition(
            id: "seaside_escape",
            name: "Seaside Escape",
            tagline: "Where the city meets the water",
            mood: "Serene",
            buildings: [
                PassportListBuilding(id: "battery_park_1", bin: "1000001", name: "Castle Clinton", address: "Battery Park", latitude: 40.7034, longitude: -74.0170),
                PassportListBuilding(id: "pier17", bin: "1000002", name: "Pier 17", address: "89 South St", latitude: 40.7062, longitude: -74.0030),
                PassportListBuilding(id: "brooklyn_heights", bin: "3000100", name: "Brooklyn Heights Promenade", address: "Columbia Heights, Brooklyn", latitude: 40.6960, longitude: -73.9965),
                PassportListBuilding(id: "governors_island", bin: "5000100", name: "Fort Jay", address: "Governors Island", latitude: 40.6900, longitude: -74.0166),
            ]
        ),
    ]
}

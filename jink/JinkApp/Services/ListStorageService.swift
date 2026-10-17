import CryptoKit
import Foundation
import Supabase

// MARK: - Stored List Models

struct StoredList: Identifiable, Codable {
    let id: String
    var name: String
    var tagline: String
    var mood: String
    var buildingIds: [String]
    let createdAt: Date
    /// Public lists feed search and show on venue pages. Private by default.
    var isPublic: Bool

    init(id: String = UUID().uuidString, name: String, tagline: String = "", mood: String = "", buildingIds: [String] = [], createdAt: Date = Date(), isPublic: Bool = false) {
        self.id = id
        self.name = name
        self.tagline = tagline
        self.mood = mood
        self.buildingIds = buildingIds
        self.createdAt = createdAt
        self.isPublic = isPublic
    }

    // Lists cached on disk before `isPublic` existed have no such key.
    enum CodingKeys: String, CodingKey { case id, name, tagline, mood, buildingIds, createdAt, isPublic }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        tagline = try c.decode(String.self, forKey: .tagline)
        mood = try c.decode(String.self, forKey: .mood)
        buildingIds = try c.decode([String].self, forKey: .buildingIds)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        isPublic = try c.decodeIfPresent(Bool.self, forKey: .isPublic) ?? false
    }
}

/// A venue or Apple Maps place on a list, keyed on its search hit id.
/// On a public list each one needs 1-5 descriptors; the comment is optional.
struct StoredVenue: Identifiable, Codable {
    let id: String
    let venueId: String
    let name: String
    let category: String?
    let latitude: Double?
    let longitude: Double?
    let photoURL: String?
    var descriptors: [String]
    var comment: String?
    let addedAt: Date

    init(id: String = UUID().uuidString, venueId: String, name: String, category: String? = nil,
         latitude: Double? = nil, longitude: Double? = nil, photoURL: String? = nil,
         descriptors: [String] = [], comment: String? = nil, addedAt: Date = Date()) {
        self.id = id
        self.venueId = venueId
        self.name = name
        self.category = category
        self.latitude = latitude
        self.longitude = longitude
        self.photoURL = photoURL
        self.descriptors = descriptors
        self.comment = comment
        self.addedAt = addedAt
    }

    init(venue: VenueHit) {
        self.init(venueId: venue.fsqId, name: venue.name, category: venue.category,
                  latitude: venue.lat, longitude: venue.lng, photoURL: venue.photoUrl)
    }

    var isDescribed: Bool { !descriptors.isEmpty }

    /// A spot someone posted, kept as a venue entry with the id
    /// "spot:<post id>": the venue row already carries a name, place, photo,
    /// descriptors and comment, so spots need no table of their own. Who may
    /// see it on a public list is decided when the list is read
    /// (profile_list_items checks the post's visibility then), so a spot made
    /// private or deleted later drops off other people's view of the list.
    init(spot post: CommunityPost) {
        let name = post.caption.isEmpty ? (post.placeName ?? "Spot") : post.caption
        self.init(venueId: "spot:\(post.id)", name: String(name.prefix(120)),
                  category: SpotTag.label(for: post.tag).map { "Spot · \($0)" } ?? "Spot",
                  latitude: post.latitude, longitude: post.longitude, photoURL: post.imageUrl)
    }

    /// The post id when this entry is a spot.
    var spotPostId: String? { venueId.hasPrefix("spot:") ? String(venueId.dropFirst(5)) : nil }
}

/// The rules MAIN's `list_descriptors_ok` enforces, applied before sending so
/// a bad descriptor is caught in the editor, not lost in a background write.
enum ListDescriptor {
    static let maxCount = 5
    static let maxWords = 3
    static let maxChars = 32
    static let maxCommentChars = 280

    /// Lowercased, single-spaced, or nil when it can't be a descriptor.
    static func normalize(_ raw: String) -> String? {
        let words = raw.lowercased().split(whereSeparator: \.isWhitespace)
        let d = words.joined(separator: " ")
        guard !d.isEmpty, words.count <= maxWords, d.count <= maxChars else { return nil }
        return d
    }

    /// Normalized, deduped and capped descriptors plus a trimmed comment:
    /// what MAIN's checks accept.
    static func clean(_ descriptors: [String], _ comment: String?) -> ([String], String?) {
        var out: [String] = []
        for d in descriptors.compactMap(normalize) where !out.contains(d) { out.append(d) }
        let c = comment?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanComment = (c?.isEmpty ?? true) ? nil : String(c!.prefix(maxCommentChars))
        return (Array(out.prefix(maxCount)), cleanComment)
    }
}

struct StoredBuilding: Identifiable, Codable {
    let id: String
    let bin: String
    let name: String
    let address: String
    let latitude: Double?
    let longitude: Double?
    let addedAt: Date
    /// Same rules as a venue's: required on a public list, optional otherwise.
    var descriptors: [String]
    var comment: String?

    init(id: String = UUID().uuidString, bin: String, name: String, address: String, latitude: Double? = nil, longitude: Double? = nil, addedAt: Date = Date(),
         descriptors: [String] = [], comment: String? = nil) {
        self.id = id
        self.bin = bin
        self.name = name
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
        self.addedAt = addedAt
        self.descriptors = descriptors
        self.comment = comment
    }

    // Buildings cached on disk before descriptors existed have no such keys.
    enum CodingKeys: String, CodingKey { case id, bin, name, address, latitude, longitude, addedAt, descriptors, comment }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        bin = try c.decode(String.self, forKey: .bin)
        name = try c.decode(String.self, forKey: .name)
        address = try c.decode(String.self, forKey: .address)
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
        addedAt = try c.decode(Date.self, forKey: .addedAt)
        descriptors = try c.decodeIfPresent([String].self, forKey: .descriptors) ?? []
        comment = try c.decodeIfPresent(String.self, forKey: .comment)
    }

    var isDescribed: Bool { !descriptors.isEmpty }
}

struct StoredLore: Identifiable, Codable {
    let id: String
    let loreEventId: String
    let title: String
    let summary: String
    let category: String
    let address: String?
    let latitude: Double?
    let longitude: Double?
    /// External "read the original" link + hero image — carried so a saved
    /// plaque/wiki item can be reopened fully (not just refetched lore events).
    let sourceURL: String?
    let imageURL: String?
    let addedAt: Date
    /// Only places (parks, cemeteries, landmarks) take descriptors. Lore,
    /// plaques and wiki entries are stories, not somewhere to go.
    var descriptors: [String]
    var comment: String?

    init(id: String = UUID().uuidString, loreEventId: String, title: String, summary: String, category: String, address: String? = nil, latitude: Double? = nil, longitude: Double? = nil, sourceURL: String? = nil, imageURL: String? = nil, addedAt: Date = Date(),
         descriptors: [String] = [], comment: String? = nil) {
        self.id = id
        self.loreEventId = loreEventId
        self.title = title
        self.summary = summary
        self.category = category
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
        self.sourceURL = sourceURL
        self.imageURL = imageURL
        self.addedAt = addedAt
        self.descriptors = descriptors
        self.comment = comment
    }

    enum CodingKeys: String, CodingKey {
        case id, loreEventId, title, summary, category, address, latitude, longitude, sourceURL, imageURL, addedAt, descriptors, comment
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        loreEventId = try c.decode(String.self, forKey: .loreEventId)
        title = try c.decode(String.self, forKey: .title)
        summary = try c.decode(String.self, forKey: .summary)
        category = try c.decode(String.self, forKey: .category)
        address = try c.decodeIfPresent(String.self, forKey: .address)
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
        sourceURL = try c.decodeIfPresent(String.self, forKey: .sourceURL)
        imageURL = try c.decodeIfPresent(String.self, forKey: .imageURL)
        addedAt = try c.decode(Date.self, forKey: .addedAt)
        descriptors = try c.decodeIfPresent([String].self, forKey: .descriptors) ?? []
        comment = try c.decodeIfPresent(String.self, forKey: .comment)
    }

    var takesDescriptors: Bool { kind == .place }
    var isDescribed: Bool { !descriptors.isEmpty }

    /// Which detail sheet this reopens to, derived from `category`.
    var kind: SavedRef.Kind {
        switch category.lowercased() {
        case "plaque":                       return .plaque
        case "wikipedia", "atlasobscura", "wiki": return .wiki
        case "park", "cemetery", "landmark", "place": return .place
        default:                             return .lore
        }
    }
}

// MARK: - ListStorageService

/// Local UserDefaults is the offline cache + synchronous read source for views.
/// Every mutation also mirrors (best-effort, fire-and-forget) to Supabase
/// (`user_lists` / `user_list_buildings`, main project) so lists survive
/// reinstalls and sync across devices. `attachUser(_:)` (called from AppState on
/// sign-in) pulls the cloud copy and merges, then pushes any local-only rows up.
@Observable
final class ListStorageService {
    static let shared = ListStorageService()

    static let defaultLoreListId = "default-saved-lore"

    private let listsKey = "jink_stored_lists"
    private let buildingsKey = "jink_list_buildings"
    private let loreKey = "jink_list_lore"
    private let venuesKey = "jink_list_venues"

    private var lists: [StoredList] = []
    private var buildingsByListId: [String: [StoredBuilding]] = [:]
    private var loreByListId: [String: [StoredLore]] = [:]
    private var venuesByListId: [String: [StoredVenue]] = [:]

    /// Set once the signed-in user is known. nil ⇒ cloud calls are skipped and
    /// the service behaves exactly as the old local-only store.
    private var userId: String? = nil

    private var client: SupabaseClient { SupabaseService.shared.client }

    // MARK: - Default-list cloud id mapping

    /// The local sentinel id `default-saved-lore` is not a UUID, but the cloud
    /// tables' id/list_id columns are — pushing it raised 22P02 and silently
    /// kept every user's Saved Lore local-only. The cloud row instead uses a
    /// deterministic per-user UUID (same on every device/reinstall), translated
    /// at the cloud boundary in both directions.
    private var cloudDefaultLoreListId: String? {
        guard let userId else { return nil }
        return Self.deterministicUUID(from: "\(Self.defaultLoreListId):\(userId.lowercased())")
    }

    private static func deterministicUUID(from string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50   // version bits (v5-style)
        bytes[8] = (bytes[8] & 0x3F) | 0x80   // RFC 4122 variant
        return (NSUUID(uuidBytes: bytes) as UUID).uuidString.lowercased()
    }

    /// Local list id → the id the cloud row uses. Identity for everything but
    /// the default Saved Lore list.
    func cloudListId(for listId: String) -> String? {
        listId == Self.defaultLoreListId ? cloudDefaultLoreListId : listId
    }

    /// Cloud list id → local id (the reverse mapping, applied on sync-down).
    private func localListId(for cloudId: String) -> String {
        cloudId == cloudDefaultLoreListId ? Self.defaultLoreListId : cloudId
    }

    private init() {
        loadFromDisk()
    }

    /// Sign-out and account deletion. The on-device copy is the leaving
    /// account's cloud data; kept, it would show to whoever uses the phone next
    /// and be pushed up as "local-only" into the next account on sign-in.
    func signOutReset() {
        userId = nil
        lists = []
        buildingsByListId = [:]
        loreByListId = [:]
        venuesByListId = [:]
        saveToDisk()
    }

    // MARK: - Read

    func getAllLists() -> [StoredList] {
        return lists
    }

    func getBuildings(for listId: String) -> [StoredBuilding] {
        return buildingsByListId[listId] ?? []
    }

    func getLore(for listId: String) -> [StoredLore] {
        return loreByListId[listId] ?? []
    }

    func getVenues(for listId: String) -> [StoredVenue] {
        return venuesByListId[listId] ?? []
    }

    // MARK: - Create

    func createList(name: String, tagline: String = "", mood: String = "") -> StoredList {
        let list = StoredList(name: name, tagline: tagline, mood: mood)
        lists.append(list)
        buildingsByListId[list.id] = []
        saveToDisk()
        pushList(list)
        PostHogService.shared.listCreated(listId: list.id)
        return list
    }

    // MARK: - Delete

    func deleteList(id: String) {
        // The pinned "Saved Lore" list is non-deletable.
        guard id != Self.defaultLoreListId else { return }
        lists.removeAll { $0.id == id }
        buildingsByListId.removeValue(forKey: id)
        loreByListId.removeValue(forKey: id)
        venuesByListId.removeValue(forKey: id)
        saveToDisk()
        deleteListInCloud(id: id)
    }

    // MARK: - Update Metadata

    func updateMetadata(listId: String, name: String, tagline: String, mood: String) {
        guard let idx = lists.firstIndex(where: { $0.id == listId }) else { return }
        lists[idx].name = name
        lists[idx].tagline = tagline
        lists[idx].mood = mood
        saveToDisk()
        pushList(lists[idx])
    }

    // MARK: - Buildings

    func addBuilding(_ building: StoredBuilding, to listId: String) {
        var buildings = buildingsByListId[listId] ?? []
        guard !buildings.contains(where: { $0.bin == building.bin }) else { return }
        buildings.append(building)
        buildingsByListId[listId] = buildings
        if let idx = lists.firstIndex(where: { $0.id == listId }) {
            if !lists[idx].buildingIds.contains(building.id) {
                lists[idx].buildingIds.append(building.id)
            }
        }
        saveToDisk()
        pushBuilding(building, to: listId, position: buildings.count - 1)
        // Distinct from `wishlist_added`: a list is a curated collection, a
        // wishlist is an intent to visit. Firing both from one action would
        // double-count the save rate, so each path owns exactly one event.
        PostHogService.shared.buildingSaved(bin: building.bin, source: "list")
    }

    func removeBuilding(buildingId: String, from listId: String) {
        buildingsByListId[listId]?.removeAll { $0.id == buildingId }
        if let idx = lists.firstIndex(where: { $0.id == listId }) {
            lists[idx].buildingIds.removeAll { $0 == buildingId }
        }
        saveToDisk()
        deleteBuildingInCloud(buildingId: buildingId)
    }

    func updateOrder(listId: String, buildingIds: [String]) {
        guard var buildings = buildingsByListId[listId] else { return }
        let lookup = Dictionary(uniqueKeysWithValues: buildings.map { ($0.id, $0) })
        buildings = buildingIds.compactMap { lookup[$0] }
        buildingsByListId[listId] = buildings
        if let idx = lists.firstIndex(where: { $0.id == listId }) {
            lists[idx].buildingIds = buildingIds
        }
        saveToDisk()
        // Re-push each building with its new position.
        for (pos, b) in buildings.enumerated() { pushBuilding(b, to: listId, position: pos) }
    }

    // MARK: - Venues

    func addVenue(_ venue: StoredVenue, to listId: String) {
        var venues = venuesByListId[listId] ?? []
        guard !venues.contains(where: { $0.venueId == venue.venueId }) else { return }
        venues.append(venue)
        venuesByListId[listId] = venues
        saveToDisk()
        pushVenue(venue, to: listId, position: venues.count - 1)
        PostHogService.shared.venueSaved(venueId: venue.venueId, source: "list")
    }

    func removeVenue(rowId: String, from listId: String) {
        venuesByListId[listId]?.removeAll { $0.id == rowId }
        saveToDisk()
        deleteVenueInCloud(rowId: rowId)
    }

    /// Descriptors are normalized and capped here, so what is stored is
    /// always what MAIN's check accepts.
    func updateVenueNotes(rowId: String, in listId: String, descriptors: [String], comment: String?) {
        guard var venues = venuesByListId[listId],
              let idx = venues.firstIndex(where: { $0.id == rowId }) else { return }
        (venues[idx].descriptors, venues[idx].comment) = ListDescriptor.clean(descriptors, comment)
        venuesByListId[listId] = venues
        saveToDisk()
        pushVenue(venues[idx], to: listId, position: idx)
    }

    func updateBuildingNotes(rowId: String, in listId: String, descriptors: [String], comment: String?) {
        guard var buildings = buildingsByListId[listId],
              let idx = buildings.firstIndex(where: { $0.id == rowId }) else { return }
        (buildings[idx].descriptors, buildings[idx].comment) = ListDescriptor.clean(descriptors, comment)
        buildingsByListId[listId] = buildings
        saveToDisk()
        pushBuilding(buildings[idx], to: listId, position: idx)
    }

    func updateLoreNotes(rowId: String, in listId: String, descriptors: [String], comment: String?) {
        guard var items = loreByListId[listId],
              let idx = items.firstIndex(where: { $0.id == rowId }) else { return }
        (items[idx].descriptors, items[idx].comment) = ListDescriptor.clean(descriptors, comment)
        loreByListId[listId] = items
        saveToDisk()
        pushLore(items[idx], to: listId, position: idx)
    }

    /// Everything on a list that must be described before it can be public.
    func undescribedCount(listId: String) -> Int {
        getVenues(for: listId).filter { !$0.isDescribed }.count
            + getBuildings(for: listId).filter { !$0.isDescribed }.count
            + getLore(for: listId).filter { $0.takesDescriptors && !$0.isDescribed }.count
    }

    func isVenueSavedAnywhere(venueId: String) -> Bool {
        venuesByListId.values.contains { $0.contains { $0.venueId == venueId } }
    }

    enum PublishError: LocalizedError {
        case notSignedIn, undescribed(Int), failed(String)
        var errorDescription: String? {
            switch self {
            case .notSignedIn: return "Sign in to publish a list."
            case .undescribed(let n): return "\(n) place\(n == 1 ? "" : "s") still need\(n == 1 ? "s" : "") a descriptor."
            case .failed(let m): return m
            }
        }
    }

    /// Unlike the other writes this one is awaited: MAIN refuses to publish a
    /// list with an undescribed place, and the toggle must show that rather
    /// than flip locally and silently disagree with the cloud.
    func setPublic(_ isPublic: Bool, listId: String) async throws {
        guard let userId, let cloudId = cloudListId(for: listId) else { throw PublishError.notSignedIn }
        if isPublic {
            let missing = undescribedCount(listId: listId)
            if missing > 0 { throw PublishError.undescribed(missing) }
        }
        guard let idx = lists.firstIndex(where: { $0.id == listId }) else { return }
        // The list and its venue rows must exist in the cloud before the flip,
        // or the gate checks an empty list and the rows land after it.
        let list = lists[idx]
        do {
            _ = try await client.from("user_lists").upsert(
                CloudListInsert(id: cloudId, user_id: userId, name: list.name,
                                tagline: list.tagline, mood: list.mood)).execute()
            for (pos, v) in getVenues(for: listId).enumerated() {
                _ = try await client.from("user_list_venues")
                    .upsert(cloudVenueRow(v, listId: cloudId, userId: userId, position: pos)).execute()
            }
            for (pos, b) in getBuildings(for: listId).enumerated() {
                _ = try await client.from("user_list_buildings")
                    .upsert(cloudBuildingRow(b, listId: cloudId, userId: userId, position: pos)).execute()
            }
            for (pos, l) in getLore(for: listId).enumerated() {
                _ = try await client.from("user_list_lore")
                    .upsert(cloudLoreRow(l, listId: cloudId, userId: userId, position: pos)).execute()
            }
            struct Flip: Encodable { let is_public: Bool }
            _ = try await client.from("user_lists").update(Flip(is_public: isPublic))
                .eq("id", value: cloudId).execute()
        } catch {
            throw PublishError.failed(error.localizedDescription)
        }
        lists[idx].isPublic = isPublic
        saveToDisk()
    }

    // MARK: - Lore

    /// - Parameter recordTaste: false when the "save" is a replay of one that
    ///   already happened (the `user_saved_lore` migration). The affinity decays
    ///   on a 90-day half-life, so replaying a two-year-old bookmark with
    ///   today's timestamp doesn't recover history — it manufactures a burst of
    ///   fresh enthusiasm the user never expressed.
    func addLore(_ lore: StoredLore, to listId: String, recordTaste: Bool = true) {
        var items = loreByListId[listId] ?? []
        guard !items.contains(where: { $0.loreEventId == lore.loreEventId }) else { return }
        items.append(lore)
        loreByListId[listId] = items
        saveToDisk()
        pushLore(lore, to: listId, position: items.count - 1)
        PostHogService.shared.loreSaved(id: lore.loreEventId, category: lore.category)

        // Saving to a list is the strongest lore signal the app has: it is
        // effortful, named, and revisited. The dedup guard above means this
        // fires once per item, never once per list it lands in.
        if recordTaste, let userId {
            let kind = lore.kind
            Task {
                await AestheticService.shared.recordAction(
                    userId: userId, kind: kind, entityId: lore.loreEventId,
                    eventType: kind.saveEventType, category: lore.category
                )
            }
        }
    }

    func removeLore(loreId: String, from listId: String) {
        loreByListId[listId]?.removeAll { $0.id == loreId }
        saveToDisk()
        deleteLoreInCloud(loreId: loreId)
    }

    /// True when the given lore event is present in ANY list (default or custom).
    func isLoreSavedAnywhere(loreEventId: String) -> Bool {
        loreByListId.values.contains { items in
            items.contains { $0.loreEventId == loreEventId }
        }
    }

    // MARK: - Default "Saved Lore" list

    /// Lazily create (and persist) the pinned, non-deletable default lore list.
    @discardableResult
    func defaultLoreList() -> StoredList {
        if let existing = lists.first(where: { $0.id == Self.defaultLoreListId }) {
            return existing
        }
        let list = StoredList(id: Self.defaultLoreListId, name: "Saved Lore",
                              tagline: "Lore you've bookmarked")
        lists.append(list)
        buildingsByListId[list.id] = []
        loreByListId[list.id] = []
        saveToDisk()
        pushList(list)
        return list
    }

    func saveLoreToDefault(_ lore: StoredLore, recordTaste: Bool = true) {
        let list = defaultLoreList()
        addLore(lore, to: list.id, recordTaste: recordTaste)
    }

    /// One-time fold of legacy `user_saved_lore` bookmarks into the default list.
    /// Idempotent (addLore dedups on loreEventId) but gated behind a flag to skip
    /// the network round-trip on subsequent launches.
    func migrateSavedLore(userId: String) async {
        let flag = "jink_saved_lore_migrated"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }

        struct SavedRow: Decodable { let lore_event_id: String }
        struct EventRow: Decodable {
            let id: String
            let title: String
            let summary: String
            let category: String
            let address: String?
            let lat: Double?
            let lng: Double?
            let source_url: String?
            let image_url: String?
        }
        do {
            let saved: [SavedRow] = try await client
                .from("user_saved_lore")
                .select("lore_event_id")
                .eq("user_id", value: userId)
                .execute()
                .value
            let ids = saved.map(\.lore_event_id)
            if !ids.isEmpty {
                let events: [EventRow] = try await client
                    .from("lore_events")
                    .select("id,title,summary,category,address,lat,lng,source_url,image_url")
                    .in("id", values: ids)
                    .execute()
                    .value
                for e in events {
                    saveLoreToDefault(StoredLore(loreEventId: e.id, title: e.title, summary: e.summary,
                                                 category: e.category, address: e.address,
                                                 latitude: e.lat, longitude: e.lng,
                                                 sourceURL: e.source_url, imageURL: e.image_url),
                                     recordTaste: false)
                }
            }
            UserDefaults.standard.set(true, forKey: flag)
        } catch {
            print("[ListStorageService] migrateSavedLore failed: \(error)")
        }
    }

    // MARK: - Local Persistence

    private func saveToDisk() {
        let encoder = JSONEncoder()
        if let listsData = try? encoder.encode(lists) {
            UserDefaults.standard.set(listsData, forKey: listsKey)
        }
        if let buildingsData = try? encoder.encode(buildingsByListId) {
            UserDefaults.standard.set(buildingsData, forKey: buildingsKey)
        }
        if let loreData = try? encoder.encode(loreByListId) {
            UserDefaults.standard.set(loreData, forKey: loreKey)
        }
        if let venueData = try? encoder.encode(venuesByListId) {
            UserDefaults.standard.set(venueData, forKey: venuesKey)
        }
    }

    private func loadFromDisk() {
        let decoder = JSONDecoder()
        if let listsData = UserDefaults.standard.data(forKey: listsKey),
           let decoded = try? decoder.decode([StoredList].self, from: listsData) {
            lists = decoded
        }
        if let buildingsData = UserDefaults.standard.data(forKey: buildingsKey),
           let decoded = try? decoder.decode([String: [StoredBuilding]].self, from: buildingsData) {
            buildingsByListId = decoded
        }
        if let loreData = UserDefaults.standard.data(forKey: loreKey),
           let decoded = try? decoder.decode([String: [StoredLore]].self, from: loreData) {
            loreByListId = decoded
        }
        if let venueData = UserDefaults.standard.data(forKey: venuesKey),
           let decoded = try? decoder.decode([String: [StoredVenue]].self, from: venueData) {
            venuesByListId = decoded
        }
    }

    // MARK: - Cloud Sync

    // Cloud row shapes. We never SEND timestamps (the DB `default now()` fills
    // them) to sidestep any Date↔timestamptz encoding mismatch; on READ we
    // decode them as String and ignore them — local createdAt/addedAt is the
    // source of truth for display ordering. `position` orders buildings.

    /// Sent on upsert — no timestamp column.
    private struct CloudListInsert: Encodable {
        let id: String
        let user_id: String
        let name: String
        let tagline: String
        let mood: String
    }
    private struct CloudBuildingInsert: Encodable {
        let id: String
        let list_id: String
        let user_id: String
        let bin: String
        let name: String
        let address: String
        let latitude: Double?
        let longitude: Double?
        let position: Int
        let descriptors: [String]
        let comment: String?

        // Comment always sent, null included, so clearing it clears the cloud.
        enum CodingKeys: String, CodingKey {
            case id, list_id, user_id, bin, name, address, latitude, longitude, position, descriptors, comment
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(list_id, forKey: .list_id)
            try c.encode(user_id, forKey: .user_id)
            try c.encode(bin, forKey: .bin)
            try c.encode(name, forKey: .name)
            try c.encode(address, forKey: .address)
            try c.encodeIfPresent(latitude, forKey: .latitude)
            try c.encodeIfPresent(longitude, forKey: .longitude)
            try c.encode(position, forKey: .position)
            try c.encode(descriptors, forKey: .descriptors)
            try c.encode(comment, forKey: .comment)
        }
    }

    private func cloudBuildingRow(_ b: StoredBuilding, listId: String, userId: String, position: Int) -> CloudBuildingInsert {
        CloudBuildingInsert(id: b.id, list_id: listId, user_id: userId, bin: b.bin, name: b.name,
                            address: b.address, latitude: b.latitude, longitude: b.longitude,
                            position: position, descriptors: b.descriptors, comment: b.comment)
    }

    private func cloudLoreRow(_ l: StoredLore, listId: String, userId: String, position: Int) -> CloudLoreInsert {
        CloudLoreInsert(id: l.id, list_id: listId, user_id: userId,
                        lore_event_id: l.loreEventId, title: l.title, summary: l.summary,
                        category: l.category, address: l.address, lat: l.latitude, lng: l.longitude,
                        source_url: l.sourceURL, image_url: l.imageURL, position: position,
                        descriptors: l.descriptors, comment: l.comment)
    }

    /// Decoded on read.
    private struct CloudList: Decodable {
        let id: String
        let name: String
        let tagline: String
        let mood: String
        var is_public: Bool? = nil
    }
    private struct CloudVenue: Codable {
        let id: String
        let list_id: String
        var user_id: String? = nil
        let venue_id: String
        let name: String
        let category: String?
        let lat: Double?
        let lng: Double?
        let photo_url: String?
        let descriptors: [String]
        let comment: String?
        var position: Int? = nil

        // Synthesized encoding skips nil, so clearing a comment would leave
        // the old one in the cloud. The comment is always sent, null included.
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(list_id, forKey: .list_id)
            try c.encodeIfPresent(user_id, forKey: .user_id)
            try c.encode(venue_id, forKey: .venue_id)
            try c.encode(name, forKey: .name)
            try c.encodeIfPresent(category, forKey: .category)
            try c.encodeIfPresent(lat, forKey: .lat)
            try c.encodeIfPresent(lng, forKey: .lng)
            try c.encodeIfPresent(photo_url, forKey: .photo_url)
            try c.encode(descriptors, forKey: .descriptors)
            try c.encode(comment, forKey: .comment)
            try c.encodeIfPresent(position, forKey: .position)
        }
    }

    private func cloudVenueRow(_ v: StoredVenue, listId: String, userId: String, position: Int) -> CloudVenue {
        CloudVenue(id: v.id, list_id: listId, user_id: userId, venue_id: v.venueId, name: v.name,
                   category: v.category, lat: v.latitude, lng: v.longitude, photo_url: v.photoURL,
                   descriptors: v.descriptors, comment: v.comment, position: position)
    }
    private struct CloudBuilding: Decodable {
        let id: String
        let list_id: String
        let bin: String
        let name: String
        let address: String
        let latitude: Double?
        let longitude: Double?
        var descriptors: [String]? = nil
        var comment: String? = nil
    }
    private struct CloudLoreInsert: Encodable {
        let id: String
        let list_id: String
        let user_id: String
        let lore_event_id: String
        let title: String
        let summary: String
        let category: String
        let address: String?
        let lat: Double?
        let lng: Double?
        let source_url: String?
        let image_url: String?
        let position: Int
        let descriptors: [String]
        let comment: String?

        enum CodingKeys: String, CodingKey {
            case id, list_id, user_id, lore_event_id, title, summary, category, address, lat, lng
            case source_url, image_url, position, descriptors, comment
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(list_id, forKey: .list_id)
            try c.encode(user_id, forKey: .user_id)
            try c.encode(lore_event_id, forKey: .lore_event_id)
            try c.encode(title, forKey: .title)
            try c.encode(summary, forKey: .summary)
            try c.encode(category, forKey: .category)
            try c.encodeIfPresent(address, forKey: .address)
            try c.encodeIfPresent(lat, forKey: .lat)
            try c.encodeIfPresent(lng, forKey: .lng)
            try c.encodeIfPresent(source_url, forKey: .source_url)
            try c.encodeIfPresent(image_url, forKey: .image_url)
            try c.encode(position, forKey: .position)
            try c.encode(descriptors, forKey: .descriptors)
            try c.encode(comment, forKey: .comment)
        }
    }
    private struct CloudLore: Decodable {
        let id: String
        let list_id: String
        let lore_event_id: String
        let title: String
        let summary: String
        let category: String
        let address: String?
        let lat: Double?
        let lng: Double?
        let source_url: String?
        let image_url: String?
        var descriptors: [String]? = nil
        var comment: String? = nil
    }

    /// Attach the signed-in user and reconcile local ⇄ cloud. Cloud wins on
    /// conflicting list `id`s; local-only lists/buildings are pushed up so a
    /// device that has lists the cloud doesn't never loses them.
    func attachUser(_ id: String) async {
        userId = id
        await syncFromCloud()
    }

    private func syncFromCloud() async {
        guard let userId else { return }
        do {
            let rawCloudLists: [CloudList] = try await client
                .from("user_lists")
                .select("id, name, tagline, mood, is_public")
                .eq("user_id", value: userId)
                .execute()
                .value
            let rawCloudBuildings: [CloudBuilding] = try await client
                .from("user_list_buildings")
                .select("id, list_id, bin, name, address, latitude, longitude, descriptors, comment")
                .eq("user_id", value: userId)
                .order("position", ascending: true)
                .execute()
                .value
            var cloudLore: [CloudLore] = (try? await client
                .from("user_list_lore")
                .select("id, list_id, lore_event_id, title, summary, category, address, lat, lng, source_url, image_url, descriptors, comment")
                .eq("user_id", value: userId)
                .order("position", ascending: true)
                .execute()
                .value) ?? []
            let rawCloudVenues: [CloudVenue] = (try? await client
                .from("user_list_venues")
                .select("id, list_id, venue_id, name, category, lat, lng, photo_url, descriptors, comment")
                .eq("user_id", value: userId)
                .order("position", ascending: true)
                .execute()
                .value) ?? []

            // Translate the default Saved Lore list's cloud UUID back to the
            // local sentinel id so it merges with (not alongside) the pinned
            // local list. Mirrors the outgoing mapping in pushList/pushLore.
            let cloudLists = rawCloudLists.map { cl in
                CloudList(id: localListId(for: cl.id), name: cl.name, tagline: cl.tagline, mood: cl.mood,
                          is_public: cl.is_public)
            }
            let cloudBuildings = rawCloudBuildings.map { b in
                CloudBuilding(id: b.id, list_id: localListId(for: b.list_id), bin: b.bin, name: b.name,
                              address: b.address, latitude: b.latitude, longitude: b.longitude,
                              descriptors: b.descriptors, comment: b.comment)
            }
            cloudLore = cloudLore.map { l in
                CloudLore(id: l.id, list_id: localListId(for: l.list_id), lore_event_id: l.lore_event_id,
                          title: l.title, summary: l.summary, category: l.category,
                          address: l.address, lat: l.lat, lng: l.lng,
                          source_url: l.source_url, image_url: l.image_url,
                          descriptors: l.descriptors, comment: l.comment)
            }

            // Index cloud buildings by list.
            var cloudBuildingsByList: [String: [StoredBuilding]] = [:]
            for b in cloudBuildings {
                cloudBuildingsByList[b.list_id, default: []].append(
                    StoredBuilding(id: b.id, bin: b.bin, name: b.name, address: b.address,
                                   latitude: b.latitude, longitude: b.longitude,
                                   descriptors: b.descriptors ?? [], comment: b.comment)
                )
            }

            // Start from cloud (cloud wins on conflict).
            var mergedLists: [StoredList] = cloudLists.map { cl in
                let bldgs = cloudBuildingsByList[cl.id] ?? []
                return StoredList(id: cl.id, name: cl.name, tagline: cl.tagline, mood: cl.mood,
                                  buildingIds: bldgs.map { $0.id }, isPublic: cl.is_public ?? false)
            }
            var mergedBuildings: [String: [StoredBuilding]] = cloudBuildingsByList

            // Fold in local-only lists (and push them up). A local list counts
            // as "already in cloud" when its id matches OR its name matches an
            // existing cloud list — the latter guards against the same list
            // created on two devices (or offline then synced) getting distinct
            // ids and rendering as a duplicate. Name-matched locals are remapped
            // onto the cloud id so their buildings merge into the one true list.
            let cloudIds = Set(cloudLists.map { $0.id })
            var cloudIdByName: [String: String] = [:]
            for cl in cloudLists { cloudIdByName[cl.name.lowercased()] = cl.id }

            for local in lists where !cloudIds.contains(local.id) {
                if cloudIdByName[local.name.lowercased()] != nil { continue } // merged below by name
                mergedLists.append(local)
                let localB = buildingsByListId[local.id] ?? []
                mergedBuildings[local.id] = localB
                pushList(local)
                for (pos, b) in localB.enumerated() { pushBuilding(b, to: local.id, position: pos) }
            }

            // Fold in local-only buildings onto the cloud list they belong to —
            // matched by id, or by name when the local copy has a different id.
            for local in lists {
                guard let targetId = cloudIds.contains(local.id)
                        ? local.id
                        : cloudIdByName[local.name.lowercased()]
                else { continue }
                let localB = buildingsByListId[local.id] ?? []
                let cloudBins = Set((mergedBuildings[targetId] ?? []).map { $0.bin })
                for b in localB where !cloudBins.contains(b.bin) {
                    mergedBuildings[targetId, default: []].append(b)
                    pushBuilding(b, to: targetId, position: (mergedBuildings[targetId]?.count ?? 0))
                }
            }

            // Index cloud lore by list, then merge local-only lore (matched by
            // list id, or by name-mapped cloud id) up to the cloud.
            var mergedLore: [String: [StoredLore]] = [:]
            for l in cloudLore {
                mergedLore[l.list_id, default: []].append(
                    StoredLore(id: l.id, loreEventId: l.lore_event_id, title: l.title, summary: l.summary,
                               category: l.category, address: l.address, latitude: l.lat, longitude: l.lng,
                               sourceURL: l.source_url, imageURL: l.image_url,
                               descriptors: l.descriptors ?? [], comment: l.comment)
                )
            }
            for local in lists {
                guard let targetId = cloudIds.contains(local.id)
                        ? local.id
                        : cloudIdByName[local.name.lowercased()]
                        ?? (mergedLists.contains(where: { $0.id == local.id }) ? local.id : nil)
                else { continue }
                let localL = loreByListId[local.id] ?? []
                let cloudEventIds = Set((mergedLore[targetId] ?? []).map { $0.loreEventId })
                for l in localL where !cloudEventIds.contains(l.loreEventId) {
                    mergedLore[targetId, default: []].append(l)
                    pushLore(l, to: targetId, position: (mergedLore[targetId]?.count ?? 0))
                }
            }

            // Venues: cloud rows win; local-only rows (added offline) go up,
            // matched onto the cloud list the same way as lore.
            var mergedVenues: [String: [StoredVenue]] = [:]
            for v in rawCloudVenues {
                mergedVenues[localListId(for: v.list_id), default: []].append(
                    StoredVenue(id: v.id, venueId: v.venue_id, name: v.name, category: v.category,
                                latitude: v.lat, longitude: v.lng, photoURL: v.photo_url,
                                descriptors: v.descriptors, comment: v.comment)
                )
            }
            for local in lists {
                guard let targetId = cloudIds.contains(local.id)
                        ? local.id
                        : cloudIdByName[local.name.lowercased()]
                        ?? (mergedLists.contains(where: { $0.id == local.id }) ? local.id : nil)
                else { continue }
                let cloudVenueIds = Set((mergedVenues[targetId] ?? []).map { $0.venueId })
                for v in venuesByListId[local.id] ?? [] where !cloudVenueIds.contains(v.venueId) {
                    mergedVenues[targetId, default: []].append(v)
                    pushVenue(v, to: targetId, position: (mergedVenues[targetId]?.count ?? 1) - 1)
                }
            }

            lists = mergedLists
            buildingsByListId = mergedBuildings
            loreByListId = mergedLore
            venuesByListId = mergedVenues
            saveToDisk()
        } catch {
            print("[ListStorageService] syncFromCloud failed: \(error)")
        }
    }

    private func pushList(_ list: StoredList) {
        guard let userId, let cloudId = cloudListId(for: list.id) else { return }
        let row = CloudListInsert(id: cloudId, user_id: userId, name: list.name,
                                  tagline: list.tagline, mood: list.mood)
        Task {
            do {
                _ = try await client.from("user_lists").upsert(row).execute()
            } catch { print("[ListStorageService] pushList failed: \(error)") }
        }
    }

    private func pushBuilding(_ building: StoredBuilding, to listId: String, position: Int) {
        guard let userId, let cloudListId = cloudListId(for: listId) else { return }
        let row = cloudBuildingRow(building, listId: cloudListId, userId: userId, position: position)
        Task {
            do {
                _ = try await client.from("user_list_buildings").upsert(row).execute()
            } catch { print("[ListStorageService] pushBuilding failed: \(error)") }
        }
    }

    private func deleteListInCloud(id: String) {
        guard userId != nil, let cloudId = cloudListId(for: id) else { return }
        Task {
            do {
                _ = try await client.from("user_lists").delete().eq("id", value: cloudId).execute()
            } catch { print("[ListStorageService] deleteList(cloud) failed: \(error)") }
        }
    }

    private func deleteBuildingInCloud(buildingId: String) {
        guard userId != nil else { return }
        Task {
            do {
                _ = try await client.from("user_list_buildings").delete().eq("id", value: buildingId).execute()
            } catch { print("[ListStorageService] deleteBuilding(cloud) failed: \(error)") }
        }
    }

    private func pushLore(_ lore: StoredLore, to listId: String, position: Int) {
        guard let userId, let cloudListId = cloudListId(for: listId) else { return }
        let row = cloudLoreRow(lore, listId: cloudListId, userId: userId, position: position)
        Task {
            do {
                _ = try await client.from("user_list_lore").upsert(row).execute()
            } catch { print("[ListStorageService] pushLore failed: \(error)") }
        }
    }

    private func pushVenue(_ venue: StoredVenue, to listId: String, position: Int) {
        guard let userId, let cloudListId = cloudListId(for: listId) else { return }
        let row = cloudVenueRow(venue, listId: cloudListId, userId: userId, position: position)
        Task {
            do {
                _ = try await client.from("user_list_venues").upsert(row).execute()
            } catch { print("[ListStorageService] pushVenue failed: \(error)") }
        }
    }

    private func deleteVenueInCloud(rowId: String) {
        guard userId != nil else { return }
        Task {
            do {
                _ = try await client.from("user_list_venues").delete().eq("id", value: rowId).execute()
            } catch { print("[ListStorageService] deleteVenue(cloud) failed: \(error)") }
        }
    }

    private func deleteLoreInCloud(loreId: String) {
        guard userId != nil else { return }
        Task {
            do {
                _ = try await client.from("user_list_lore").delete().eq("id", value: loreId).execute()
            } catch { print("[ListStorageService] deleteLore(cloud) failed: \(error)") }
        }
    }
}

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

    init(id: String = UUID().uuidString, name: String, tagline: String = "", mood: String = "", buildingIds: [String] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.tagline = tagline
        self.mood = mood
        self.buildingIds = buildingIds
        self.createdAt = createdAt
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

    init(id: String = UUID().uuidString, bin: String, name: String, address: String, latitude: Double? = nil, longitude: Double? = nil, addedAt: Date = Date()) {
        self.id = id
        self.bin = bin
        self.name = name
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
        self.addedAt = addedAt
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

    private let listsKey = "jink_stored_lists"
    private let buildingsKey = "jink_list_buildings"

    private var lists: [StoredList] = []
    private var buildingsByListId: [String: [StoredBuilding]] = [:]

    /// Set once the signed-in user is known. nil ⇒ cloud calls are skipped and
    /// the service behaves exactly as the old local-only store.
    private var userId: String? = nil

    private var client: SupabaseClient { SupabaseService.shared.client }

    private init() {
        loadFromDisk()
    }

    // MARK: - Read

    func getAllLists() -> [StoredList] {
        return lists
    }

    func getBuildings(for listId: String) -> [StoredBuilding] {
        return buildingsByListId[listId] ?? []
    }

    // MARK: - Create

    func createList(name: String, tagline: String = "", mood: String = "") -> StoredList {
        let list = StoredList(name: name, tagline: tagline, mood: mood)
        lists.append(list)
        buildingsByListId[list.id] = []
        saveToDisk()
        pushList(list)
        return list
    }

    // MARK: - Delete

    func deleteList(id: String) {
        lists.removeAll { $0.id == id }
        buildingsByListId.removeValue(forKey: id)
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

    // MARK: - Local Persistence

    private func saveToDisk() {
        let encoder = JSONEncoder()
        if let listsData = try? encoder.encode(lists) {
            UserDefaults.standard.set(listsData, forKey: listsKey)
        }
        if let buildingsData = try? encoder.encode(buildingsByListId) {
            UserDefaults.standard.set(buildingsData, forKey: buildingsKey)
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
    }

    /// Decoded on read.
    private struct CloudList: Decodable {
        let id: String
        let name: String
        let tagline: String
        let mood: String
    }
    private struct CloudBuilding: Decodable {
        let id: String
        let list_id: String
        let bin: String
        let name: String
        let address: String
        let latitude: Double?
        let longitude: Double?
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
            let cloudLists: [CloudList] = try await client
                .from("user_lists")
                .select("id, name, tagline, mood")
                .eq("user_id", value: userId)
                .execute()
                .value
            let cloudBuildings: [CloudBuilding] = try await client
                .from("user_list_buildings")
                .select("id, list_id, bin, name, address, latitude, longitude")
                .eq("user_id", value: userId)
                .order("position", ascending: true)
                .execute()
                .value

            // Index cloud buildings by list.
            var cloudBuildingsByList: [String: [StoredBuilding]] = [:]
            for b in cloudBuildings {
                cloudBuildingsByList[b.list_id, default: []].append(
                    StoredBuilding(id: b.id, bin: b.bin, name: b.name, address: b.address,
                                   latitude: b.latitude, longitude: b.longitude)
                )
            }

            // Start from cloud (cloud wins on conflict).
            var mergedLists: [StoredList] = cloudLists.map { cl in
                let bldgs = cloudBuildingsByList[cl.id] ?? []
                return StoredList(id: cl.id, name: cl.name, tagline: cl.tagline, mood: cl.mood,
                                  buildingIds: bldgs.map { $0.id })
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

            lists = mergedLists
            buildingsByListId = mergedBuildings
            saveToDisk()
        } catch {
            print("[ListStorageService] syncFromCloud failed: \(error)")
        }
    }

    private func pushList(_ list: StoredList) {
        guard let userId else { return }
        let row = CloudListInsert(id: list.id, user_id: userId, name: list.name,
                                  tagline: list.tagline, mood: list.mood)
        Task {
            do {
                _ = try await client.from("user_lists").upsert(row).execute()
            } catch { print("[ListStorageService] pushList failed: \(error)") }
        }
    }

    private func pushBuilding(_ building: StoredBuilding, to listId: String, position: Int) {
        guard let userId else { return }
        let row = CloudBuildingInsert(id: building.id, list_id: listId, user_id: userId,
                                      bin: building.bin, name: building.name, address: building.address,
                                      latitude: building.latitude, longitude: building.longitude,
                                      position: position)
        Task {
            do {
                _ = try await client.from("user_list_buildings").upsert(row).execute()
            } catch { print("[ListStorageService] pushBuilding failed: \(error)") }
        }
    }

    private func deleteListInCloud(id: String) {
        guard userId != nil else { return }
        Task {
            do {
                _ = try await client.from("user_lists").delete().eq("id", value: id).execute()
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
}

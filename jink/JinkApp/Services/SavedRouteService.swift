import CoreLocation
import Foundation
import Supabase

/// The one route list.
///
/// UserDefaults is the synchronous read source — views never wait on the
/// network to draw a list the user already has — and every mutation mirrors,
/// best effort, to MAIN's `user_routes`. Same shape as ListStorageService, for
/// the same reason: a route survives a reinstall and shows up on the other
/// device, and a signed-out user still gets a working local list.
///
/// The whole route travels as one jsonb column rather than as rows of stop
/// ids. A route is assembled per user, per position, per hour, and nothing
/// server side owns its stops, its order, or the venue entries Apple supplied
/// — there is nothing to rehydrate it from, so it is stored whole.
@Observable
@MainActor
final class SavedRouteService {
    static let shared = SavedRouteService()

    private let key = "saved_routes_v1"

    /// Newest first.
    private(set) var routes: [SavedRoute] = []

    /// Set on sign-in. nil ⇒ cloud calls are skipped and this is the old
    /// local-only store, exactly.
    private var userId: String? = nil

    private var client: SupabaseClient { SupabaseService.shared.client }

    private init() { load() }

    // MARK: - Cloud wire types

    private struct Row: Codable {
        let user_id: String
        let route_key: String
        let title: String
        let intent: String
        let route: DiscoveryRoute
        let saved_at: Date
        let neighborhood: String?
    }

    // MARK: - Sync

    /// Pull the cloud copy, merge it with what is on this device, push anything
    /// the cloud has not seen. Called from AppState on sign-in.
    func attachUser(_ id: String) async {
        userId = id
        guard let remote: [Row] = try? await client
            .from("user_routes")
            .select("user_id,route_key,title,intent,route,saved_at,neighborhood")
            .eq("user_id", value: id)
            .order("saved_at", ascending: false)
            .execute()
            .value
        else { return }

        // Union by route key, newest save wins. A merge rather than a
        // replace: routes saved on this device while signed out are the
        // user's too, and a sync-down that dropped them would read as the
        // feature losing work.
        var byKey: [String: SavedRoute] = [:]
        for r in remote {
            byKey[r.route_key] = SavedRoute(
                id: r.route_key, intentRaw: r.intent, savedAt: r.saved_at,
                route: r.route, title: r.title, neighborhood: r.neighborhood
            )
        }
        var localOnly: [SavedRoute] = []
        for local in routes {
            if let existing = byKey[local.id] {
                if local.savedAt > existing.savedAt { byKey[local.id] = local }
            } else {
                byKey[local.id] = local
                localOnly.append(local)
            }
        }
        routes = byKey.values.sorted { $0.savedAt > $1.savedAt }
        persist()

        for route in localOnly { push(route) }
    }

    func detachUser() {
        userId = nil
    }

    /// Sign-out and account deletion: same reason as
    /// `ListStorageService.signOutReset`, the next account must not inherit
    /// these on sign-in.
    func signOutReset() {
        userId = nil
        routes = []
        persist()
    }

    private func push(_ saved: SavedRoute) {
        guard let userId else { return }
        let row = Row(
            user_id: userId, route_key: saved.id, title: saved.title,
            intent: saved.intentRaw, route: saved.route, saved_at: saved.savedAt,
            neighborhood: saved.neighborhood
        )
        Task {
            do {
                try await client
                    .from("user_routes")
                    .upsert(row, onConflict: "user_id,route_key")
                    .execute()
            } catch {
                print("[SavedRouteService] push failed: \(error)")
            }
        }
    }

    private func deleteInCloud(id: String) {
        guard let userId else { return }
        Task {
            do {
                try await client
                    .from("user_routes")
                    .delete()
                    .eq("user_id", value: userId)
                    .eq("route_key", value: id)
                    .execute()
            } catch {
                print("[SavedRouteService] delete failed: \(error)")
            }
        }
    }

    func contains(routeId: String) -> Bool {
        routes.contains { $0.id == routeId }
    }

    @discardableResult
    func save(_ route: DiscoveryRoute, intent: JinkIntent) -> SavedRoute {
        let saved = SavedRoute(route: route, intent: intent)
        // Re-saving the same chain refreshes its date rather than stacking a
        // duplicate: the id IS the stop chain.
        routes.removeAll { $0.id == saved.id }
        routes.insert(saved, at: 0)
        persist()
        push(saved)
        resolveNeighborhood(for: saved.id, center: route.center)
        return saved
    }

    func remove(id: String) {
        routes.removeAll { $0.id == id }
        persist()
        deleteInCloud(id: id)
    }

    func toggle(_ route: DiscoveryRoute, intent: JinkIntent) {
        if contains(routeId: route.id) {
            remove(id: route.id)
        } else {
            save(route, intent: intent)
        }
    }

    /// Fill in the area for routes that don't have one — rows saved before
    /// neighbourhoods existed, and any save whose geocode failed. Driven from
    /// the routes screen appearing, so it costs one lookup per unnamed route
    /// the user actually looks at.
    func backfillMissingNeighborhoods() {
        for route in routes where route.neighborhood == nil {
            resolveNeighborhood(for: route.id, center: route.route.center)
        }
    }

    /// Name the area, after the save has already landed.
    ///
    /// Not awaited by `save`: a reverse geocode is a network call, and making
    /// the SAVE button wait on one would put a visible pause on the one tap
    /// that should feel instantaneous. The row appears immediately with just
    /// the mood and gains its neighbourhood a moment later.
    private func resolveNeighborhood(for id: String, center: CLLocationCoordinate2D) {
        Task { @MainActor in
            guard let name = await KitAIContext.reverseGeocodeNeighborhood(
                lat: center.latitude, lng: center.longitude
            ), !name.isEmpty else { return }
            guard let idx = routes.firstIndex(where: { $0.id == id }) else { return }
            routes[idx].neighborhood = name
            persist()
            push(routes[idx])
        }
    }

    // MARK: - Disk

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key) else { return }
        routes = (try? JSONDecoder().decode([SavedRoute].self, from: data)) ?? []
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(routes) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

import SwiftUI
import Supabase
import Auth
import PostgREST

// MARK: - Saved Lore Row Model

struct SavedLoreEntry: Decodable, Identifiable {
    let id: String
    let loreEventId: String
    let savedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case loreEventId = "lore_event_id"
        case savedAt = "saved_at"
    }
}

// MARK: - SavedLoreTabView

struct SavedLoreTabView: View {
    @Environment(AppState.self) private var appState
    @State private var entries: [SavedLoreEntry] = []
    @State private var events: [String: LoreEvent] = [:]
    @State private var isLoading = false
    @State private var selectedEvent: LoreEvent? = nil

    var body: some View {
        Group {
            if isLoading && entries.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "bookmark")
                        .font(.appLargeTitle)
                        .foregroundStyle(.secondary)
                    Text("Nothing saved yet.")
                        .font(.appBody)
                        .foregroundStyle(.secondary)
                    Text("Bookmark lore events as you explore.")
                        .font(.appCaption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(entries) { entry in
                            if let event = events[entry.loreEventId] {
                                Button { selectedEvent = event } label: {
                                    SavedLoreCard(event: event, savedAt: entry.savedAt)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) { unsave(entry) } label: {
                                        Label("Remove", systemImage: "bookmark.slash")
                                    }
                                }
                            }
                        }
                        Color.clear.frame(height: 24)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                }
                .refreshable { await load() }
            }
        }
        .sheet(item: $selectedEvent) { event in
            LoreEventSheet(event: event)
                .environment(appState)
        }
        .task { await load() }
    }

    private func load() async {
        guard let userId = appState.currentUser?.id.uuidString else { return }
        isLoading = true
        do {
            let rows: [SavedLoreEntry] = try await SupabaseService.shared.client
                .from("user_saved_lore")
                .select("id,lore_event_id,saved_at")
                .eq("user_id", value: userId)
                .order("saved_at", ascending: false)
                .execute()
                .value
            entries = rows

            // Fetch full lore event details for any IDs we don't have yet
            let missing = rows.map(\.loreEventId).filter { events[$0] == nil }
            if !missing.isEmpty {
                let fetched: [LoreEvent] = try await SupabaseService.shared.client
                    .from("lore_events")
                    .select("id,title,summary,category,lat,lng,address,year,source_url,image_url,status,media")
                    .in("id", values: missing)
                    .execute()
                    .value
                for event in fetched { events[event.id] = event }
            }
        } catch {
            print("[SavedLore] load failed:", error)
        }
        isLoading = false
    }

    private func unsave(_ entry: SavedLoreEntry) {
        entries.removeAll { $0.id == entry.id }
        Task {
            _ = try? await SupabaseService.shared.client
                .from("user_saved_lore")
                .delete()
                .eq("id", value: entry.id)
                .execute()
        }
    }
}

// MARK: - SavedLoreCard

private struct SavedLoreCard: View {
    let event: LoreEvent
    let savedAt: Date

    private var accentColor: Color {
        switch event.category {
        case .crime:        return Color(hex: "#8B0000")
        case .popcult:      return Color(hex: "#6B21A8")
        case .history:      return Color(hex: "#1E3A5F")
        case .weird:        return Color(hex: "#065F46")
        case .disaster:     return Color(hex: "#7C2D12")
        case .supernatural: return Color(hex: "#3B0764")
        case .industrial:   return Color(hex: "#7F1D1D")
        case .skybridge:    return Color(hex: "#0E7490")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(event.category.icon)
                    .font(.appCaption)
                Text(event.category.label.uppercased())
                    .font(.appMonospacedCaption(size: 10, weight: .bold))
                    .foregroundStyle(accentColor)
                if let badge = event.status.badge {
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(badge)
                        .font(.appMonospacedCaption(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(savedAt.formatted(.dateTime.month(.abbreviated).day()))
                    .font(.appMonospacedCaption(size: 10))
                    .foregroundStyle(.tertiary)
            }

            Text(event.title)
                .font(.appSubheadlineSemi)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            Text(event.summary)
                .font(.appCaption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if let address = event.address {
                HStack(spacing: 4) {
                    Image(systemName: "mappin")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                    Text(address)
                        .font(.appMonospacedCaption(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(accentColor.opacity(0.2), lineWidth: 0.5)
        )
    }
}

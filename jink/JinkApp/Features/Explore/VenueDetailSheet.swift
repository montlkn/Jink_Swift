import SwiftUI
import CoreLocation
import UIKit
import Auth

// Venue (bar / POI) detail sheet. Mirrors BuildingInfoView's dossier design
// language: terminal-header chrome, a 220pt hero, a hard plate rule, the
// archetype/category mark, the title block, the dotted metadata ledger, and the
// inked utility strip. Venues carry no Grok lore yet, so the "Lore" register
// instead surfaces the host-building provenance line.
//
// Free FSQ Open Source Places fields (instagram / website / tel) drive the
// link-out actions — the venue's OWN pages, not a search guess. There is no free
// source for a real bar interior photo, so the hero degrades photo → website
// og:image → host-building Look Around → designed category tile.

struct VenueDetailSheet: View {
    let venue: VenueHit
    /// Recenter the map on this venue then dismiss — the reliable replacement for
    /// the old tap-to-recenter that failed when the search sheet covered the map.
    var onShowOnMap: (CLLocationCoordinate2D) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    private var isWanted: Bool { WishlistService.shared.contains(venue.savedRef) }
    @State private var showAddToList = false
    private var isListed: Bool { ListStorageService.shared.isVenueSavedAnywhere(venueId: venue.fsqId) }

    private var accentColor: Color { VenueCategory.color(for: venue.category) }

    private var badgeLabel: String {
        let raw = (venue.category ?? "").trimmingCharacters(in: .whitespaces)
        return raw.isEmpty ? "Venue" : raw.uppercased()
    }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView {
                VStack(spacing: 0) {
                    heroSection
                    Rectangle().fill(Color.primary).frame(height: 2)  // hard plate rule
                    content
                }
                .padding(.bottom, 40)
            }
            .ignoresSafeArea(edges: .top)
        }
        .navigationBarHidden(true)
        .terminalHeaderScreenChrome()
        .sheet(isPresented: $showAddToList) {
            SaveToListSheet(item: .venue(StoredVenue(venue: venue))).environment(appState)
        }
    }

    // MARK: - Hero

    private var heroSection: some View {
        Group {
            if let photo = venue.photoUrl, let url = URL(string: photo) {
                CachedFirstAvailableImage(urls: [url], contentMode: .fill) { borrowHero }
            } else {
                borrowHero
            }
        }
        .frame(height: 220)
        .frame(maxWidth: .infinity)
        .clipped()
    }

    private var borrowHero: some View {
        LookAroundThumb(
            bin: venue.bin ?? "",
            name: venue.name,
            address: nil,
            borough: nil,
            lat: venue.lat,
            lng: venue.lng,
            contentMode: .fill,
            snapshotSize: CGSize(width: 1200, height: 760)
        ) {
            VenueTilePlaceholder(category: venue.category, glyphSize: 44)
        }
    }

    // MARK: - Content

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Category mark
            HStack(alignment: .center, spacing: 8) {
                Rectangle().fill(accentColor).frame(width: 10, height: 10)
                Text(badgeLabel)
                    .font(.appMonospacedCaption(size: 11, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(accentColor)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.top, 4)

            // Title block
            VStack(alignment: .leading, spacing: 3) {
                Text(venue.name)
                    .font(.appTitle2)
                    .tracking(-0.5)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let snippet = venue.snippet, !snippet.isEmpty, snippet != venue.name {
                    Text(snippet.uppercased())
                        .font(.appMonospacedCaption(size: 11, weight: .regular))
                        .tracking(0.5)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            // Metadata ledger
            let facts = ledgerFacts
            if !facts.isEmpty {
                sectionRule
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(facts, id: \.0) { label, value in
                        LedgerRow(label: label, value: value)
                    }
                }
            }

            if let about = venue.about, !about.isEmpty {
                sectionRule
                VStack(alignment: .leading, spacing: 10) {
                    eyebrow("About")
                    Text(about)
                        .font(.appBody)
                        .lineSpacing(6)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // What people's public lists say about it.
            VenueOnListsSection(venueId: venue.fsqId)
                .environment(appState)

            // Provenance register (venues have no Grok lore yet)
            sectionRule
            provenanceSection

            // Actions
            sectionRule
            utilityStrip

            // Ask Kit — shared AskMoreButton. Same venue context payload the
            // sheet-level presentation used to carry.
            AskMoreButton(context: .building(
                name: venue.name,
                address: venue.category ?? "",
                year: venue.buildingYear.map(String.init),
                architect: nil,
                style: venue.category,
                description: venue.about
            ))
            .environment(appState)

            Spacer(minLength: 40)
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
    }

    private var provenanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            eyebrow("Provenance")
            if let year = venue.buildingYear {
                Text("Inside a building from \(String(year)). Kit reads the venue through its host architecture — the era is baked into how it ranks.")
                    .font(.appBody)
                    .lineSpacing(6)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("No host-building match for this one yet.")
                    .font(.appBody)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Utility strip (mirrors BuildingInfoView's inked register)

    private var utilityStrip: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                utilityButton(
                    glyph: AnyView(DossierGlyphs.Diamond(filled: isWanted).frame(width: 16, height: 16)),
                    label: isWanted ? "WANTED" : "WANT", active: isWanted
                ) { toggleWant() }
                utilityDivider
                utilityButton(glyph: isListed ? "text.badge.checkmark" : "text.badge.plus",
                              label: isListed ? "LISTED" : "LIST") {
                    guard appState.requireAccount(toDo: "make lists") else { return }
                    showAddToList = true
                }
                utilityDivider
                if let handle = normalizedInstagram {
                    utilityButton(glyph: "camera", label: "INSTAGRAM") { openInstagram(handle) }
                    utilityDivider
                }
                if let site = normalizedWebsite {
                    utilityButton(glyph: "globe", label: "WEBSITE") { open(site) }
                    utilityDivider
                }
                if let phone = venue.tel, !phone.isEmpty {
                    utilityButton(glyph: "phone", label: "CALL") { call(phone) }
                    utilityDivider
                }
                utilityButton(glyph: "map", label: "MAP") {
                    if let c = venue.coordinate { onShowOnMap(c) }
                    dismiss()
                }
            }
        }
        .overlay(Rectangle().stroke(Color.primary.opacity(0.85), lineWidth: 1))
    }

    private var utilityDivider: some View {
        Rectangle().fill(Color.primary.opacity(0.85)).frame(width: 1)
    }

    private func utilityButton(glyph: String, label: String, action: @escaping () -> Void) -> some View {
        utilityButton(glyph: AnyView(Image(systemName: glyph).font(.appSubheadline).foregroundStyle(.primary)),
                      label: label, active: false, action: action)
    }

    private func utilityButton(glyph: AnyView, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                glyph.foregroundStyle(active ? accentColor : .primary)
                Text(label)
                    .font(.appMonospacedCaption(size: 10, weight: .semibold))
                    .tracking(1)
                    .lineLimit(1)
                    .foregroundStyle(active ? accentColor : .primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(active ? accentColor.opacity(0.07) : Color.clear)
        }
        .buttonStyle(.plain)
    }

    private func toggleWant() {
        guard appState.requireAccount(toDo: "save venues"),
              let userId = appState.currentUser?.id.uuidString else { return }
        Task { await WishlistService.shared.toggle(venue.savedRef, userId: userId) }
    }

    // MARK: - Dossier vocabulary

    private var sectionRule: some View {
        Rectangle().fill(Color.primary.opacity(0.85)).frame(height: 1).padding(.vertical, 2)
    }

    private func eyebrow(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.appMonospacedCaption(size: 10, weight: .bold))
            .tracking(2)
            .foregroundStyle(.secondary)
    }

    private var ledgerFacts: [(String, String)] {
        var out: [(String, String)] = []
        if let cat = venue.category, !cat.isEmpty { out.append(("CATEGORY", cat)) }
        if let year = venue.buildingYear { out.append(("BUILT", String(year))) }
        return out
    }

    // MARK: - Link helpers

    /// Bare Instagram handle: strip any URL wrapper, leading @, trailing slash.
    private var normalizedInstagram: String? {
        guard var h = venue.instagram?.trimmingCharacters(in: .whitespaces), !h.isEmpty else { return nil }
        if let r = h.range(of: "instagram.com/") { h = String(h[r.upperBound...]) }
        h = h.trimmingCharacters(in: CharacterSet(charactersIn: "@/ "))
        h = h.split(separator: "/").first.map(String.init) ?? h
        h = h.split(separator: "?").first.map(String.init) ?? h
        return h.isEmpty ? nil : h
    }

    private var normalizedWebsite: String? {
        guard var s = venue.website?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        return s
    }

    private func openInstagram(_ handle: String) {
        let appURL = URL(string: "instagram://user?username=\(handle)")
        let webURL = URL(string: "https://instagram.com/\(handle)")
        if let appURL, UIApplication.shared.canOpenURL(appURL) {
            UIApplication.shared.open(appURL)
        } else if let webURL {
            UIApplication.shared.open(webURL)
        }
    }

    private func open(_ urlString: String) {
        if let url = URL(string: urlString) { UIApplication.shared.open(url) }
    }

    private func call(_ phone: String) {
        let digits = phone.filter { $0.isNumber || $0 == "+" }
        if let url = URL(string: "tel://\(digits)") { UIApplication.shared.open(url) }
    }
}

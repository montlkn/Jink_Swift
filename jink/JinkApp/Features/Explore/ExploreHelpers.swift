import SwiftUI
import MapKit

// MARK: - Triangle shape (shared by map pins)

struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.closeSubpath()
        }
    }
}

// MARK: - Archetype color helper

struct DiagonalHatchPattern: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let spacing: CGFloat = 6
        let offset = rect.height + rect.width
        
        for i in stride(from: 0, through: offset, by: spacing) {
            path.move(to: CGPoint(x: 0, y: i))
            path.addLine(to: CGPoint(x: i, y: 0))
        }
        return path
    }
}

func archetypeColor(for name: String?) -> Color {
    let lowerName = name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    if lowerName.isEmpty { return AppColors.accent }
    
    switch lowerName {
    case "classicist":      return AppColors.archetypes.classicist
    case "romantic":        return AppColors.archetypes.romantic
    case "stylist":         return AppColors.archetypes.stylist
    case "modernist":       return AppColors.archetypes.modernist
    case "industrialist":   return AppColors.archetypes.industrialist
    case "visionary":       return AppColors.archetypes.visionary
    case "pop culturalist": return AppColors.archetypes.popCulturalist
    case "vernacularist":   return AppColors.archetypes.vernacularist
    case "austerist":       return AppColors.archetypes.austerist
    default:
        // Priority 1: Vernacularist (Neighborly, Local, Colonial, Revival)
        if lowerName.contains("vernacular") || lowerName.contains("local") || lowerName.contains("rooted") || lowerName.contains("colonial") || lowerName.contains("revival") || lowerName.contains("neighborhood") || lowerName.contains("garden") {
            return AppColors.archetypes.vernacularist
        }
        // Priority 2: Classicist
        if lowerName.contains("classic") || lowerName.contains("renaissance") || lowerName.contains("beaux") || lowerName.contains("greek") {
            return AppColors.archetypes.classicist
        }
        // Priority 3: Modernist / Austerist
        if lowerName.contains("modern") || lowerName.contains("international") { return AppColors.archetypes.modernist }
        if lowerName.contains("brutalist") || lowerName.contains("austerist") || lowerName.contains("minimal") { return AppColors.archetypes.austerist }
        
        // Priority 4: Romantic
        if lowerName.contains("gothic") || lowerName.contains("tudor") || lowerName.contains("romantic") || lowerName.contains("queen anne") {
            return AppColors.archetypes.romantic
        }
        // Priority 5: Stylist
        if lowerName.contains("deco") || lowerName.contains("nouveau") || lowerName.contains("stylist") {
            return AppColors.archetypes.stylist
        }
        // Priority 6: Industrialist
        if lowerName.contains("industrial") || lowerName.contains("factory") || lowerName.contains("warehouse") {
            return AppColors.archetypes.industrialist
        }
        
        return AppColors.accent
    }
}

func canonicalArchetypeName(for name: String?) -> String {
    let lower = name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    switch lower {
    case "classicist":      return "Classicist"
    case "romantic":        return "Romantic"
    case "stylist":         return "Stylist"
    case "modernist":       return "Modernist"
    case "industrialist":   return "Industrialist"
    case "visionary":       return "Visionary"
    case "pop culturalist": return "Pop Culturalist"
    case "vernacularist":   return "Vernacularist"
    case "austerist":       return "Austerist"
    default:
        if lower.contains("vernacular") || lower.contains("colonial") || lower.contains("revival") || lower.contains("garden") { return "Vernacularist" }
        if lower.contains("classic") || lower.contains("renaissance") || lower.contains("beaux") || lower.contains("greek") { return "Classicist" }
        if lower.contains("modern") || lower.contains("international") { return "Modernist" }
        if lower.contains("brutalist") || lower.contains("minimal") { return "Austerist" }
        if lower.contains("gothic") || lower.contains("tudor") || lower.contains("romantic") { return "Romantic" }
        if lower.contains("deco") || lower.contains("nouveau") { return "Stylist" }
        if lower.contains("industrial") || lower.contains("warehouse") { return "Industrialist" }
        return name?.capitalized ?? "Unknown"
    }
}

// MARK: - MapItem

enum MapItem: Identifiable {
    case single(Building)
    case cluster(count: Int, coordinate: CLLocationCoordinate2D, dominantAesthetic: String?)

    var id: String {
        switch self {
        case .single(let b):
            return "s_\(b.bin)"
        case .cluster(let n, let c, _):
            return "c_\(n)_\(String(format: "%.4f", c.latitude))_\(String(format: "%.4f", c.longitude))"
        }
    }

    var coordinate: CLLocationCoordinate2D {
        switch self {
        case .single(let b):
            return CLLocationCoordinate2D(latitude: b.latitude ?? 0, longitude: b.longitude ?? 0)
        case .cluster(_, let c, _):
            return c
        }
    }
}

// MARK: - Clustering

nonisolated func computeMapItems(buildings: [Building], span: MKCoordinateSpan) -> [MapItem] {
    let cellSize = span.latitudeDelta / 12.0
    guard cellSize > 0 else { return buildings.map { .single($0) } }

    var cells: [CellKey: [Building]] = [:]
    for b in buildings {
        guard let lat = b.latitude, let lng = b.longitude else { continue }
        let key = CellKey(row: Int(floor(lat / cellSize)), col: Int(floor(lng / cellSize)))
        cells[key, default: []].append(b)
    }

    return cells.values.flatMap { group -> [MapItem] in
        if group.count == 1 {
            return [.single(group[0])]
        }
        let lat = group.compactMap(\.latitude).reduce(0, +) / Double(group.count)
        let lng = group.compactMap(\.longitude).reduce(0, +) / Double(group.count)
        let counts = group.compactMap { $0.primaryAesthetic?.lowercased() ?? $0.style?.lowercased() }
            .reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return [.cluster(count: group.count,
                         coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                         dominantAesthetic: counts.max(by: { $0.value < $1.value })?.key)]
    }
}

private struct CellKey: Hashable, Sendable {
    let row: Int; let col: Int
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(row); hasher.combine(col) }
    nonisolated static func == (lhs: CellKey, rhs: CellKey) -> Bool { lhs.row == rhs.row && lhs.col == rhs.col }
}

// MARK: - LoreMapItem

enum LoreMapItem: Identifiable {
    case single(LoreEvent)
    case cluster(count: Int, coordinate: CLLocationCoordinate2D, dominantCategory: LoreEvent.Category?)

    var id: String {
        switch self {
        case .single(let e):
            return "ls_\(e.id)"
        case .cluster(let n, let c, _):
            return "lc_\(n)_\(String(format: "%.4f", c.latitude))_\(String(format: "%.4f", c.longitude))"
        }
    }

    var coordinate: CLLocationCoordinate2D {
        switch self {
        case .single(let e): return CLLocationCoordinate2D(latitude: e.lat, longitude: e.lng)
        case .cluster(_, let c, _): return c
        }
    }
}

nonisolated func computeLoreMapItems(events: [LoreEvent], span: MKCoordinateSpan) -> [LoreMapItem] {
    let cellSize = span.latitudeDelta / 12.0
    guard cellSize > 0 else { return events.map { .single($0) } }

    var cells: [CellKey: [LoreEvent]] = [:]
    for e in events {
        let key = CellKey(row: Int(floor(e.lat / cellSize)), col: Int(floor(e.lng / cellSize)))
        cells[key, default: []].append(e)
    }

    return cells.values.flatMap { group -> [LoreMapItem] in
        if group.count == 1 { return [.single(group[0])] }
        let lat = group.map { $0.lat }.reduce(0, +) / Double(group.count)
        let lng = group.map { $0.lng }.reduce(0, +) / Double(group.count)
        let counts = group.map { $0.category }.reduce(into: [LoreEvent.Category: Int]()) { $0[$1, default: 0] += 1 }
        return [.cluster(count: group.count,
                         coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                         dominantCategory: counts.max(by: { $0.value < $1.value })?.key)]
    }
}

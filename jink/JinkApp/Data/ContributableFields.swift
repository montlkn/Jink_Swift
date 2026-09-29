import Foundation

// The registry of structured fields a user can correct/add per entity kind.
// This is definitional config (like ArchetypeDefinitions / PassportContent),
// not derivable data — it declares WHICH fields are contributable, how they
// label, and which INPUT control to render. `note` is the universal freeform
// kind, always offered in addition to a surface's structured fields.
struct ContributableField: Identifiable, Hashable, Sendable {
    /// How ContributeSheet renders the value editor for this field.
    enum Input: Sendable, Hashable {
        case text        // single-line text
        case multiline   // freeform note
        case year        // wheel of years
        case date        // wheel date picker
        case category    // pick-one chips
        case location    // maps-style address autocomplete
        case link        // URL
        case image       // one or more photos
    }

    let key: String          // DB field_key
    let label: String        // uppercase ledger label
    let placeholder: String
    var input: Input = .text
    /// Options for `.category` inputs. Derived from models, never hardcoded here.
    var options: [String] = []
    var id: String { key }
}

enum ContributableFields {
    /// The universal freeform "add a fact" field.
    static let note = ContributableField(
        key: "note", label: "NOTE",
        placeholder: "Something you know that isn't listed…",
        input: .multiline
    )

    /// The universal "cite a source" field — a plain URL.
    static let link = ContributableField(
        key: "link", label: "LINK",
        placeholder: "https://…",
        input: .link
    )

    /// The universal "add photos" field — one or more images.
    static let photo = ContributableField(
        key: "photo", label: "PHOTO",
        placeholder: "Add photos…",
        input: .image
    )

    /// Lore submissions. Filed through the lore flow rather than the contribute
    /// sheet — so it is deliberately absent from `fields(for:)` and never
    /// offered as an input — but it IS a contribution and shares the ledger,
    /// which is what this key labels.
    static let loreSubmission = ContributableField(
        key: "lore_submission", label: "LORE",
        placeholder: "", input: .multiline
    )

    /// Lore-event categories, sourced from the model so this never drifts.
    private static var loreCategories: [String] { LoreEvent.Category.allCases.map(\.label) }

    private static var building: [ContributableField] {
        [
            .init(key: "name",       label: "NAME",      placeholder: "Building or common name"),
            .init(key: "address",    label: "ADDRESS",   placeholder: "Search an address", input: .location),
            .init(key: "year_built", label: "BUILT",     placeholder: "Year completed", input: .year),
            .init(key: "architect",  label: "ARCHITECT", placeholder: "Architect or firm"),
            .init(key: "style",      label: "STYLE",     placeholder: "Architectural style"),
            .init(key: "materials",  label: "MATERIALS", placeholder: "Primary facade material"),
            .init(key: "use",        label: "USE",       placeholder: "Original / current use"),
        ]
    }

    private static var place: [ContributableField] {
        [
            .init(key: "name",     label: "NAME",     placeholder: "Correct name"),
            .init(key: "address",  label: "LOCATION", placeholder: "Search a location", input: .location),
            .init(key: "year",     label: "YEAR",     placeholder: "Year established", input: .year),
            .init(key: "category", label: "CATEGORY", placeholder: "Pick a category", input: .category, options: loreCategories),
        ]
    }

    /// Lore / plaque / wiki share a narrative-metadata shape.
    private static var loreFamily: [ContributableField] {
        [
            .init(key: "title",    label: "TITLE",    placeholder: "Name of this story or event"),
            .init(key: "date",     label: "DATE",     placeholder: "When it happened", input: .date),
            .init(key: "category", label: "CATEGORY", placeholder: "Pick a category", input: .category, options: loreCategories),
            .init(key: "location", label: "LOCATION", placeholder: "Search a location", input: .location),
        ]
    }

    /// Ordered structured fields for a `SavedRef.Kind`.
    static func fields(for kind: SavedRef.Kind) -> [ContributableField] {
        switch kind {
        case .building:            return building
        case .place:               return place
        case .lore, .plaque, .wiki: return loreFamily
        case .venue, .raEvent, .culturalEvent: return []
        }
    }

    /// Human label for a field key (registry label, else a title-cased fallback).
    static func label(forKey key: String) -> String {
        if key == note.key { return note.label }
        if key == link.key { return link.label }
        if key == photo.key { return photo.label }
        if key == loreSubmission.key { return loreSubmission.label }
        for group in [building, place, loreFamily] {
            if let f = group.first(where: { $0.key == key }) { return f.label }
        }
        return key.replacingOccurrences(of: "_", with: " ").uppercased()
    }
}

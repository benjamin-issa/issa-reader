import Foundation

/// What the things a rule names by id are called, and which there are to choose
/// from: this library's people, tags, series, collections and statuses, and the
/// reader's own rating categories.
public struct LibraryNames: Sendable, Equatable {
    public struct Option: Hashable, Sendable, Identifiable {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    private var names: [ShelfWords.NameKind: [String: String]] = [:]
    /// People by what they do: a library's editors are no use in a list of its
    /// narrators.
    private var people: [String: Set<String>] = [:]
    private var values: [String: Set<String>] = [:]
    private let statuses: [Option]
    private let dimensions: [Option]

    public init(books: [Book], statuses: [Status] = [], dimensions: [RatingDimension]? = nil) {
        // The books' own where the server's list has not come: a rule about a
        // status is not about one that has gone.
        let known = statuses.isEmpty ? books.compactMap(\.status) : statuses
        var seen: Set<String> = []
        self.statuses = known.filter { seen.insert($0.uuid).inserted }.map { .init(id: $0.uuid, name: $0.displayName) }
        self.dimensions = (dimensions ?? RatingDimension.standard).map { .init(id: $0.id, name: $0.label) }
        for book in books {
            for tag in book.tags { names[.tag, default: [:]][tag.uuid] = tag.name }
            for series in book.series { names[.series, default: [:]][series.uuid] = series.name }
            for collection in book.collections { names[.collection, default: [:]][collection.uuid] = collection.name }
            for (role, creators) in [("authors", book.authors), ("narrators", book.narrators)] {
                for creator in creators {
                    names[.person, default: [:]][creator.uuid] = creator.name
                    people[role, default: []].insert(creator.uuid)
                }
            }
            for creator in book.creators {
                names[.person, default: [:]][creator.uuid] = creator.name
                if creator.role == "trl" { people["translators", default: []].insert(creator.uuid) }
            }
            for identifier in book.identifiers {
                if let type = identifier.uuid { names[.identifier, default: [:]][type] = identifier.label }
            }
            for (field, value) in [
                ("language", book.language), ("alignedWith", book.alignedWith),
                ("alignedByStorytellerVersion", book.alignedByStorytellerVersion),
            ] {
                if let value, !value.isEmpty { values[field, default: []].insert(value) }
            }
        }
    }

    public func name(_ kind: ShelfWords.NameKind, _ id: String) -> String? {
        switch kind {
        case .status: statuses.first { $0.id == id }?.name
        case .ratingDimension: dimensions.first { $0.id == id }?.name
        default: names[kind]?[id]
        }
    }

    /// Everything there is to choose from for a field, in the order to show it.
    public func options(for field: ShelfField) -> [Option] {
        switch field.kind {
        case .status: return statuses
        case let .choice(choices): return choices.map { .init(id: $0, name: ShelfWords.option($0, of: field)) }
        case .list:
            guard let kind = ShelfWords.nameKind(of: field) else { return [] }
            let all = names[kind] ?? [:]
            let mine = people[field.id]
            return Self.sorted(field.isPeople && field.id != "creators" ? all.filter { mine?.contains($0.key) == true } : all)
        case .text: return (values[field.id] ?? []).sorted().map { .init(id: $0, name: $0) }
        case .number, .date: return []
        }
    }

    /// The reader's rating categories, for a rule about one.
    public var ratingDimensions: [Option] { dimensions }

    /// The library's series, or its kinds of identifier, for a rule about one of
    /// them.
    public func all(_ kind: ShelfWords.NameKind) -> [Option] { Self.sorted(names[kind] ?? [:]) }

    private static func sorted(_ names: [String: String]) -> [Option] {
        names.map { Option(id: $0.key, name: $0.value) }
            .sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
    }

    public var words: ShelfWords { ShelfWords { name($0, $1) } }
}

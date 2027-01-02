import Foundation

/// A reader's own shelf, which Storyteller 3 keeps for them and shows to no one
/// else.
///
/// Two kinds. On one the reader puts books themselves. The other is given rules
/// and gathers what matches: a smart shelf.
public struct Shelf: Codable, Hashable, Sendable, Identifiable {
    public var uuid: String
    public var name: String
    public var description: String?
    /// The rules of a smart shelf, and nil for one the reader fills.
    public var filter: ShelfRule?
    /// `createdAt`, `title` and the like, or `position` for the order the reader
    /// put them in.
    public var orderBy: String?
    public var orderDirection: String?
    public var limitCount: Int?
    /// One of `ShelfIcon`'s, chosen on the website.
    public var icon: String?
    /// `#31983D`, chosen on the website.
    public var color: String?
    /// The books the reader put here, in their order. Empty for a smart shelf,
    /// whose books are the server's answer: see `ShelfContents`.
    public var bookUUIDs: [String]

    public var id: String { uuid }
    public var isSmart: Bool { filter != nil }

    public init(
        uuid: String, name: String, description: String? = nil, filter: ShelfRule? = nil,
        orderBy: String? = nil, orderDirection: String? = nil, limitCount: Int? = nil,
        icon: String? = nil, color: String? = nil, bookUUIDs: [String] = [],
    ) {
        self.uuid = uuid
        self.name = name
        self.description = description
        self.filter = filter
        self.orderBy = orderBy
        self.orderDirection = orderDirection
        self.limitCount = limitCount
        self.icon = icon
        self.color = color
        self.bookUUIDs = bookUUIDs
    }

    private enum CodingKeys: String, CodingKey {
        case uuid, name, description, filter, orderBy, orderDirection, limitCount, icon, color
        case bookUUIDs = "books"
    }

    private struct Entry: Codable {
        var bookUuid: String
        var position: Double?
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        uuid = try container.decode(String.self, forKey: .uuid)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        filter = try container.decodeIfPresent(ShelfRule.self, forKey: .filter)
        orderBy = try container.decodeIfPresent(String.self, forKey: .orderBy)
        orderDirection = try container.decodeIfPresent(String.self, forKey: .orderDirection)
        limitCount = try container.decodeIfPresent(Int.self, forKey: .limitCount)
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
        color = try container.decodeIfPresent(String.self, forKey: .color)
        bookUUIDs = (try container.decodeIfPresent([Entry].self, forKey: .bookUUIDs) ?? [])
            .enumerated()
            .sorted { ($0.element.position ?? Double($0.offset), $0.offset) < ($1.element.position ?? Double($1.offset), $1.offset) }
            .map(\.element.bookUuid)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(uuid, forKey: .uuid)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encodeIfPresent(filter, forKey: .filter)
        try container.encodeIfPresent(orderBy, forKey: .orderBy)
        try container.encodeIfPresent(orderDirection, forKey: .orderDirection)
        try container.encodeIfPresent(limitCount, forKey: .limitCount)
        try container.encodeIfPresent(icon, forKey: .icon)
        try container.encodeIfPresent(color, forKey: .color)
        try container.encode(
            bookUUIDs.enumerated().map { Entry(bookUuid: $0.element, position: Double($0.offset)) }, forKey: .bookUUIDs)
    }

    /// The rules as one group, which is how they are shown and edited.
    public var rules: ShelfRuleGroup {
        get {
            switch filter {
            case let .group(group): group
            case let rule?: .init(rules: [rule])
            case nil: .init()
            }
        }
        set { filter = .group(newValue) }
    }

    /// The same name, and the same as another's but for capitals and spaces.
    public static func isSameName(_ one: String, _ other: String) -> Bool {
        one.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(other.trimmingCharacters(in: .whitespacesAndNewlines), options: [.caseInsensitive]) == .orderedSame
    }
}

/// How a smart shelf's books are ordered, and what each way is called.
public struct ShelfSort: Hashable, Sendable, Identifiable {
    public let field: String
    public let descending: Bool
    public var id: String { "\(field) \(direction)" }
    public var direction: String { descending ? "desc" : "asc" }

    public init(field: String, descending: Bool) {
        self.field = field
        self.descending = descending
    }

    /// The server's own order for a shelf that names none.
    public static let standard = ShelfSort(field: "createdAt", descending: true)

    public init(of shelf: Shelf) {
        self.init(
            field: shelf.orderBy ?? Self.standard.field,
            descending: shelf.orderDirection.map { $0 == "desc" } ?? Self.standard.descending)
    }

    /// The ways to offer. Both directions of what readers sort by.
    public static let all: [ShelfSort] = [
        "createdAt", "title", "authors", "lastRead", "userRating", "duration", "pageCount", "publicationDate",
        "seriesPosition",
    ].flatMap { field in
        [ShelfSort(field: field, descending: false), ShelfSort(field: field, descending: true)]
            .sorted { $0.comesFirst && !$1.comesFirst }
    }

    /// Of a field's two directions, the one more often wanted.
    private var comesFirst: Bool { ["title", "authors", "seriesPosition"].contains(field) != descending }

    /// "Date added, newest first".
    public var title: String {
        guard let named = ShelfField.named(field) else { return "The website’s order" }
        let order = switch named.kind {
        // The server puts them in order of merit: an S is its highest.
        case .choice where field == "alignmentGrade": descending ? "best first" : "worst first"
        case .date: descending ? "newest first" : "oldest first"
        case .text, .list, .status, .choice: descending ? "Z to A" : "A to Z"
        case .number(.seconds): descending ? "longest first" : "shortest first"
        case .number: descending ? "highest first" : "lowest first"
        }
        return "\(named.name), \(order)"
    }
}

/// The pictures a shelf can have on Storyteller's website, as this app draws
/// them. Its registry (`libraries/web-ui/src/icons/icon-registry.ts`) names the
/// SF Symbol for each. Three are this app's own choice: the Apple logo, Safari's
/// compass and Messages' bubble may stand for nothing but those.
public enum ShelfIcon {
    /// The symbol for a shelf, by its own picture or by its kind.
    public static func symbol(for shelf: Shelf) -> String {
        shelf.icon.flatMap { symbols[$0] } ?? (shelf.isSmart ? "line.3.horizontal.decrease" : "books.vertical")
    }

    public static let symbols: [String: String] = [
        "book": "book",
        "book-open": "book.pages",
        "bookmark": "bookmark",
        "library": "books.vertical",
        "notebook": "note.text",
        "headphones": "headphones",
        "music": "music.note",
        "microphone": "mic",
        "film": "film",
        "camera": "camera",
        "folder": "folder",
        "archive": "archivebox",
        "tag": "tag",
        "list": "list.bullet",
        "grid": "square.grid.2x2",
        "layers": "square.3.layers.3d",
        "leaf": "leaf",
        "tree": "tree",
        "flower": "camera.macro",
        "sun": "sun.max",
        "moon": "moon",
        "cloud": "cloud",
        "atom": "atom",
        "flask": "flask",
        "brain": "brain",
        "graduation": "graduationcap",
        "telescope": "scope",
        "palette": "paintpalette",
        "brush": "paintbrush",
        "pen": "pencil",
        "sparkles": "sparkles",
        "globe": "globe",
        "map": "map",
        "compass": "location.north.line",
        "plane": "airplane",
        "mountain": "mountain.2",
        "running": "figure.run",
        "trophy": "trophy",
        "target": "target",
        "flame": "flame",
        "coffee": "cup.and.saucer",
        "apple": "carrot",
        "wine": "wineglass",
        "user": "person",
        "users": "person.2",
        "heart": "heart",
        "message": "bubble.left",
        "star": "star",
        "lightning": "bolt",
        "shield": "shield",
        "crown": "crown",
        "diamond": "diamond",
        "infinity": "infinity",
        "clock": "clock",
        "calendar": "calendar",
    ]
}

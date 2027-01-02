import Foundation

/// What a smart shelf gathers: conditions, in groups that all, any or none of
/// them have to hold. Storyteller 3's filter, which the server runs: this app
/// shows one, changes it and hands it back.
public indirect enum ShelfRule: Hashable, Sendable {
    case group(ShelfRuleGroup)
    case condition(ShelfCondition)
    /// One this version has no words for. Shown as such, kept as it came, and
    /// taken off whole or not at all.
    case unknown(JSONValue)
}

public struct ShelfRuleGroup: Hashable, Sendable {
    public enum Match: String, Hashable, Sendable, CaseIterable {
        case all, any, none

        /// "all of these", as the menu beside "Books must match" says it.
        public var words: String {
            switch self {
            case .all: "all of these"
            case .any: "any of these"
            case .none: "none of these"
            }
        }
    }

    public var match: Match
    public var rules: [ShelfRule]

    public init(match: Match = .all, rules: [ShelfRule] = []) {
        self.match = match
        self.rules = rules
    }
}

/// One condition: a field, how it is compared, and with what.
public struct ShelfCondition: Hashable, Sendable {
    /// The server's name for the field; see `ShelfField`.
    public var field: String
    public var comparison: ShelfComparison
    public var value: ShelfValue?
    /// Which of several the field means: a category of the reader's, for their
    /// rating; a series, for a number in one; a kind, for an identifier.
    public var qualifier: String?
    /// Only this edition's: an ebook's pages, an audiobook's length.
    public var format: BookFormat?
    /// How many there are, and not which: a book with more than one author.
    public var counts: Bool

    public init(
        field: String, comparison: ShelfComparison, value: ShelfValue? = nil, qualifier: String? = nil,
        format: BookFormat? = nil, counts: Bool = false,
    ) {
        self.field = field
        self.comparison = comparison
        self.value = value
        self.qualifier = qualifier
        self.format = format
        self.counts = counts
    }
}

public enum ShelfComparison: String, Codable, Hashable, Sendable, CaseIterable {
    case `is`, isNot
    case contains, notContains, startsWith, endsWith
    case greaterThan, lessThan, greaterOrEqual, lessOrEqual, between
    case before, after
    case includes, includesAll, excludes, intersects
    case isAnyOf, isNoneOf
    case isEmpty, isNotEmpty

    /// Whether it needs something to compare with.
    public var takesValue: Bool { self != .isEmpty && self != .isNotEmpty }
    public var takesList: Bool { [.includes, .includesAll, .excludes, .isAnyOf, .isNoneOf].contains(self) }
}

/// What a field is compared with.
public enum ShelfValue: Hashable, Sendable {
    case text(String)
    case number(Double)
    /// Several: names, grades, or the library's own ids for people and tags.
    case list([String])
    case between(Bound, Bound)
    /// Dates, as `2027-01-02`.
    case dates(String, String)
    /// Another field of the same book, and how much of it.
    case field(Reference)

    public enum Bound: Hashable, Sendable {
        case number(Double)
        case field(Reference)
    }

    public struct Reference: Hashable, Sendable {
        /// Nil for the condition's own field, under another qualifier or format.
        public var field: String?
        public var qualifier: String?
        public var format: BookFormat?
        /// 0.8 for 80% of it.
        public var factor: Double?

        public init(field: String? = nil, qualifier: String? = nil, format: BookFormat? = nil, factor: Double? = nil) {
            self.field = field
            self.qualifier = qualifier
            self.format = format
            self.factor = factor
        }
    }
}

// MARK: - JSON

/// Read by hand, and never failing: what does not fit becomes `.unknown` whole,
/// so a rule from a newer server survives being opened and saved here.
extension ShelfRule: Codable {
    public init(from decoder: any Decoder) throws { self.init(try JSONValue(from: decoder)) }
    public func encode(to encoder: any Encoder) throws { try json.encode(to: encoder) }

    public init(_ json: JSONValue) {
        guard let object = json.object, let type = object["type"]?.string else {
            self = .unknown(json)
            return
        }
        switch (type, object.count) {
        case ("and", 2), ("or", 2):
            guard let children = object["children"]?.array else { fallthrough }
            self = .group(.init(match: type == "and" ? .all : .any, rules: children.map(ShelfRule.init)))
        case ("not", 2):
            guard let child = object["child"] else { fallthrough }
            // "None of these" is how a person says "not any of these".
            if case let .group(group) = ShelfRule(child), group.match == .any {
                self = .group(.init(match: .none, rules: group.rules))
            } else {
                self = .group(.init(match: .none, rules: [ShelfRule(child)]))
            }
        case ("condition", _):
            self = ShelfCondition(object).map(ShelfRule.condition) ?? .unknown(json)
        default:
            self = .unknown(json)
        }
    }

    public var json: JSONValue {
        switch self {
        case let .group(group):
            let children = group.rules.map(\.json)
            switch group.match {
            case .all: return .object(["type": .string("and"), "children": .array(children)])
            case .any: return .object(["type": .string("or"), "children": .array(children)])
            case .none:
                return .object([
                    "type": .string("not"),
                    "child": children.count == 1
                        ? children[0] : .object(["type": .string("or"), "children": .array(children)]),
                ])
            }
        case let .condition(condition): return condition.json
        case let .unknown(json): return json
        }
    }
}

extension ShelfCondition {
    private static let keys: Set<String> = ["type", "field", "operator", "value", "qualifier", "format", "aggregate"]

    /// Nil when there is anything here this version would drop or misread.
    init?(_ object: [String: JSONValue]) {
        guard Set(object.keys).isSubset(of: Self.keys),
              let field = object["field"]?.string, ShelfField.named(field) != nil,
              let comparison = object["operator"]?.string.flatMap(ShelfComparison.init(rawValue:))
        else { return nil }
        let aggregate = object["aggregate"] ?? .null
        guard aggregate == .null || aggregate == .string("count") else { return nil }
        var format: BookFormat?
        if let named = object["format"], named != .null {
            guard let known = named.string.flatMap(BookFormat.init(rawValue:)) else { return nil }
            format = known
        }
        if let qualifier = object["qualifier"], qualifier != .null, qualifier.string == nil { return nil }
        var value: ShelfValue?
        if comparison.takesValue {
            guard let given = object["value"].flatMap({ ShelfValue($0, for: comparison) }) else { return nil }
            value = given
        }
        self.init(
            field: field, comparison: comparison, value: value, qualifier: object["qualifier"]?.string,
            format: format, counts: aggregate != .null)
    }

    var json: JSONValue {
        var object: [String: JSONValue] = [
            "type": .string("condition"), "field": .string(field), "operator": .string(comparison.rawValue),
        ]
        if comparison.takesValue { object["value"] = value?.json }
        if let qualifier { object["qualifier"] = .string(qualifier) }
        if let format { object["format"] = .string(format.rawValue) }
        if counts { object["aggregate"] = .string("count") }
        return .object(object)
    }
}

extension ShelfValue {
    init?(_ json: JSONValue, for comparison: ShelfComparison) {
        switch json {
        case let .string(text): self = .text(text)
        case let .number(number): self = .number(number)
        case let .array(items) where comparison == .between:
            guard items.count == 2 else { return nil }
            if let from = items[0].string, let to = items[1].string {
                self = .dates(from, to)
            } else if let from = Bound(items[0]), let to = Bound(items[1]) {
                self = .between(from, to)
            } else {
                return nil
            }
        case let .array(items):
            let texts = items.compactMap(\.string)
            guard texts.count == items.count else { return nil }
            self = .list(texts)
        case .object:
            guard let reference = Reference(json) else { return nil }
            self = .field(reference)
        case .null, .bool: return nil
        }
    }

    var json: JSONValue {
        switch self {
        case let .text(text): .string(text)
        case let .number(number): .number(number)
        case let .list(items): .array(items.map(JSONValue.string))
        case let .between(from, to): .array([from.json, to.json])
        case let .dates(from, to): .array([.string(from), .string(to)])
        case let .field(reference): reference.json
        }
    }
}

extension ShelfValue.Bound {
    init?(_ json: JSONValue) {
        if let number = json.number {
            self = .number(number)
        } else if let reference = ShelfValue.Reference(json) {
            self = .field(reference)
        } else {
            return nil
        }
    }

    var json: JSONValue {
        switch self {
        case let .number(number): .number(number)
        case let .field(reference): reference.json
        }
    }
}

extension ShelfValue.Reference {
    init?(_ json: JSONValue) {
        guard let object = json.object, Set(object.keys).isSubset(of: ["ref", "factor"]),
              let named = object["ref"]?.object, Set(named.keys).isSubset(of: ["field", "qualifier", "format"])
        else { return nil }
        var format: BookFormat?
        if let given = named["format"]?.string {
            guard let known = BookFormat(rawValue: given) else { return nil }
            format = known
        }
        if let field = named["field"]?.string, ShelfField.named(field) == nil { return nil }
        self.init(
            field: named["field"]?.string, qualifier: named["qualifier"]?.string, format: format,
            factor: object["factor"]?.number)
    }

    var json: JSONValue {
        var named: [String: JSONValue] = [:]
        if let field { named["field"] = .string(field) }
        if let qualifier { named["qualifier"] = .string(qualifier) }
        if let format { named["format"] = .string(format.rawValue) }
        var object: [String: JSONValue] = ["ref": .object(named)]
        if let factor { object["factor"] = .number(factor) }
        return .object(object)
    }
}

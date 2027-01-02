import Foundation

/// Says a smart shelf's rules in words.
///
/// "Length" and "is less than 6 hours" on a row; the two together where a whole
/// group is one line.
public struct ShelfWords: Sendable {
    /// What the library calls something a rule knows by its id: a person, a tag,
    /// a status, a category of the reader's. Nil when it has gone.
    public typealias Names = @Sendable (_ kind: NameKind, _ id: String) -> String?

    public enum NameKind: Hashable, Sendable {
        case status, tag, series, collection, person, ratingDimension, identifier
    }

    private let names: Names

    public init(names: @escaping Names) { self.names = names }

    // MARK: - A rule

    /// "Length", or "Number of authors", or "Your rating for Prose".
    public func subject(of condition: ShelfCondition) -> String {
        guard let field = ShelfField.named(condition.field) else { return condition.field }
        var words = condition.counts ? "Number of \(Self.plural(field.noun))" : field.name
        if let qualifier = condition.qualifier {
            switch condition.field {
            case "userRating": words += " for \(names(.ratingDimension, qualifier) ?? qualifier)"
            case "seriesPosition": words = "Number in \(names(.series, qualifier) ?? "a series")"
            case "identifiers": words = names(.identifier, qualifier) ?? words
            case "creators": words = Self.role(qualifier)
            default: break
            }
        }
        if let format = condition.format { words += " of the \(Self.edition(format))" }
        return words
    }

    /// "is less than 6 hours".
    public func predicate(of condition: ShelfCondition) -> String {
        let field = ShelfField.named(condition.field)
        let verb = verb(condition.comparison, for: field, counting: condition.counts)
        guard condition.comparison.takesValue else { return verb }
        guard let value = condition.value else { return "\(verb) …" }
        if condition.comparison == .intersects, case let .field(other) = value {
            return "\(verb) \(other.qualifier.map { Self.role($0).lowercased() } ?? reference(other, for: field))"
        }
        return "\(verb) \(said(value, for: field, counting: condition.counts, all: condition.comparison == .includesAll))"
    }

    /// A rule as one line of a group.
    public func sentence(for rule: ShelfRule) -> String {
        switch rule {
        case let .condition(condition):
            // "It has a read-along", where the field's own name is no subject.
            let subject = condition.field == "format" ? "It" : subject(of: condition)
            return "\(subject) \(predicate(of: condition))"
        case let .group(group):
            let parts = group.rules.map { sentence(for: $0) }
            guard !parts.isEmpty else { return "No rules yet" }
            switch group.match {
            case .all: return parts.joined(separator: ", and ")
            case .any: return parts.joined(separator: ", or ")
            case .none: return "Not: " + parts.joined(separator: ", nor ")
            }
        case .unknown: return Self.unknown
        }
    }

    /// For a rule this version cannot show.
    public static let unknown = "A rule made on Storyteller’s website"

    /// What goes before the comparison where the two are on a row of their own: "It
    /// is", and then `choice`.
    public static func lead(for field: ShelfField, counting: Bool = false) -> String {
        if counting { return "It is" }
        return switch field.kind {
        case .number, .date, .status: "It is"
        case .list: "It has"
        case .choice: field.id == "format" ? "It" : "It is"
        case .text: "It"
        }
    }

    /// The comparison by itself, for the list a reader picks from: "less than".
    public func choice(_ comparison: ShelfComparison, for field: ShelfField, counting: Bool = false) -> String {
        let isFormat = field.id == "format"
        // Said alone, so that no two in the list read the same.
        switch comparison {
        case .isAnyOf: return isFormat ? "has any of" : field.kind == .text ? "is any of" : "any of"
        case .isNoneOf: return isFormat ? "has none of" : field.kind == .text ? "is none of" : "none of"
        case .includes: return "any of"
        case .includesAll: return "all of"
        case .excludes: return "none of"
        default: break
        }
        let verb = verb(comparison, for: field, counting: counting)
        guard !isFormat, counting || field.kind != .text else { return verb }
        switch (comparison, field.kind) {
        case (.intersects, _): return "one who is also the"
        case (.isEmpty, .list): return "none at all"
        case (.isNotEmpty, .list): return "at least one"
        case (.isEmpty, _): return field.group == .you ? "not there yet" : "not known"
        case (.isNot, .date): return "not on"
        case (.is, .date): return "on"
        case (.after, .date): return "on or after"
        case (.is, .status), (.is, .choice): return "this"
        case (.isNot, .status), (.isNot, .choice): return "not this"
        case (.isNot, _): return "not"
        default: return verb.hasPrefix("is ") ? String(verb.dropFirst(3)) : verb
        }
    }

    /// The comparison as it follows the field's name on one line, in the Mac's
    /// pop-up: "is less than".
    public func phrase(_ comparison: ShelfComparison, for field: ShelfField, counting: Bool = false) -> String {
        switch comparison {
        case .includes: return field.isPeople ? "is any of" : "include any of"
        case .isAnyOf: return field.id == "format" ? "has any of" : "is any of"
        case .isNoneOf: return field.id == "format" ? "has none of" : "is none of"
        default: return verb(comparison, for: field, counting: counting)
        }
    }

    private func verb(_ comparison: ShelfComparison, for field: ShelfField?, counting: Bool) -> String {
        let isNumber = counting || { if case .number = field?.kind { true } else { false } }()
        let isList = !counting && field?.kind == .list
        if field?.id == "format" {
            return [.isNot, .isNoneOf].contains(comparison) ? "doesn’t have" : "has"
        }
        switch comparison {
        case .is: return isNumber ? "is exactly" : "is"
        case .isNot: return "isn’t"
        case .contains: return "contains"
        case .notContains: return "doesn’t contain"
        case .startsWith: return "starts with"
        case .endsWith: return "ends with"
        case .greaterThan: return "is more than"
        case .lessThan: return "is less than"
        case .greaterOrEqual: return "is at least"
        case .lessOrEqual: return "is at most"
        case .between: return "is between"
        case .before: return "is before"
        // The server holds a day against a day and its hour, as text, so what
        // comes after a day begins with it.
        case .after: return "is on or after"
        case .includes: return field?.isPeople == true ? "is" : "include"
        case .includesAll: return field?.isPeople == true ? "are all of" : "include all of"
        case .excludes: return field?.isPeople == true ? "isn’t" : "don’t include"
        case .intersects: return "is also the"
        case .isAnyOf: return "is"
        case .isNoneOf: return "isn’t"
        case .isEmpty: return isList ? "aren’t known" : field?.group == .you ? "isn’t there yet" : "isn’t known"
        case .isNotEmpty: return isList ? "are known" : field?.group == .you ? "is there" : "is known"
        }
    }

    // MARK: - A value

    private func said(_ value: ShelfValue, for field: ShelfField?, counting: Bool, all: Bool = false) -> String {
        switch value {
        case let .text(text):
            switch field?.kind {
            case .status: return text.isEmpty ? "…" : names(.status, text) ?? "a status that’s gone"
            case .choice: return Self.option(text, of: field)
            case .date: return Self.date(text)
            default: return text.isEmpty ? "…" : "“\(text)”"
            }
        case let .number(number): return Self.number(number, unit: counting ? .count : unit(of: field))
        case let .list(items):
            guard !items.isEmpty else { return "…" }
            return Self.listed(items.map { item in
                switch field?.kind {
                case .status: names(.status, item) ?? "a status that’s gone"
                case .list: Self.nameKind(of: field).flatMap { names($0, item) } ?? "one that’s gone"
                case .choice: Self.option(item, of: field)
                default: "“\(item)”"
                }
            }, all: all)
        case let .between(from, to):
            let unit = counting ? ShelfField.Unit.count : unit(of: field)
            func bound(_ bound: ShelfValue.Bound) -> String {
                switch bound {
                case let .number(number): Self.number(number, unit: unit)
                case let .field(other): reference(other, for: field)
                }
            }
            return "\(bound(from)) and \(bound(to))"
        case let .dates(from, to): return "\(Self.date(from)) and \(Self.date(to))"
        case let .field(other): return reference(other, for: field)
        }
    }

    private func reference(_ other: ShelfValue.Reference, for field: ShelfField?) -> String {
        let target = other.field.flatMap(ShelfField.named) ?? field
        var words = target.map { $0.name.prefix(1).lowercased() + $0.name.dropFirst() } ?? "another field"
        if let qualifier = other.qualifier, (other.field ?? field?.id) == "userRating" {
            words += " for \(names(.ratingDimension, qualifier) ?? qualifier)"
        }
        if let format = other.format { words += " of the \(Self.edition(format))" }
        guard let factor = other.factor, factor != 1 else { return "its \(words)" }
        return "\((factor * 100).formatted(.number.precision(.fractionLength(0 ... 1))))% of its \(words)"
    }

    public static func nameKind(of field: ShelfField?) -> NameKind? {
        switch field?.id {
        case "tags": .tag
        case "series": .series
        case "collections": .collection
        case "status": .status
        default: field?.isPeople == true ? .person : nil
        }
    }

    private func unit(of field: ShelfField?) -> ShelfField.Unit {
        if case let .number(unit) = field?.kind { unit } else { .count }
    }

    /// What was typed in a box, as a number: nil for nothing that is one. The
    /// digits may be the reader's own, which are not everybody's 0 to 9.
    public static func typed(_ text: String) -> Double? {
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines).map { character -> String in
            if ",٫".contains(character) { return "." }
            return character.wholeNumberValue.map(String.init) ?? String(character)
        }.joined()
        guard plain.allSatisfy({ $0.isNumber || $0 == "." }), let number = Double(plain), number.isFinite else { return nil }
        return number
    }

    /// A number for a box: no thousands marks, which would not read back.
    public static func box(_ number: Double, isWhole: Bool, locale: Locale = .current) -> String {
        number.formatted(.number.grouping(.never).precision(.fractionLength(0 ... (isWhole ? 0 : 2))).locale(locale))
    }

    /// "6 hours", "4 stars", "50%".
    public static func number(_ number: Double, unit: ShelfField.Unit) -> String {
        let plain = number.formatted(.number.precision(.fractionLength(0 ... 2)))
        switch unit {
        case .count: return plain
        case .stars: return number == 1 ? "1 star" : "\(plain) stars"
        case .percent: return "\(plain)%"
        case .ratio: return "\((number * 100).formatted(.number.precision(.fractionLength(0 ... 1))))%"
        case .bytes: return "\((number / 1_048_576).formatted(.number.precision(.fractionLength(0 ... 1)))) MB"
        case .seconds:
            guard number.isFinite, number >= 0, number < 1e9 else { return plain }
            let minutes = Int((number / 60).rounded())
            let (hours, rest) = (minutes / 60, minutes % 60)
            let parts = [
                hours > 0 ? (hours == 1 ? "1 hour" : "\(hours) hours") : nil,
                rest > 0 || hours == 0 ? (rest == 1 ? "1 minute" : "\(rest) minutes") : nil,
            ].compactMap { $0 }
            return parts.joined(separator: " ")
        }
    }

    /// What the server calls a day, read for a person.
    static func date(_ text: String) -> String {
        guard let day = day(text) else { return text.isEmpty ? "…" : text }
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = .gmt
        return day.formatted(style)
    }

    /// The day a rule's date names, at midnight UTC. The server compares dates as
    /// text, so a day is all there is to it.
    public static func day(_ text: String) -> Date? {
        try? Date(String(text.prefix(10)), strategy: dayStyle)
    }

    public static func text(ofDay day: Date) -> String { day.formatted(dayStyle) }

    private static var dayStyle: Date.ISO8601FormatStyle { .init(timeZone: .gmt).year().month().day() }

    /// A choice's own words: "A", "a read-along".
    public static func option(_ value: String, of field: ShelfField?) -> String {
        if field?.id == "format" {
            return switch value {
            case "ebook": "an ebook"
            case "audiobook": "an audiobook"
            case "readaloud": "a read-along"
            case "ebook-only": "only an ebook"
            case "audiobook-only": "only an audiobook"
            case "readaloud-only": "only a read-along"
            // An ebook and an audiobook, and nothing made of them yet.
            case "missing-readaloud": "a read-along still to make"
            case "missing-files": "missing files"
            case "no-media": "nothing to open"
            default: value
            }
        }
        return value
    }

    /// "A, B or C", or "A, B and C".
    private static func listed(_ items: [String], all: Bool) -> String {
        guard let last = items.last, items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + (all ? " and " : " or ") + last
    }

    private static func edition(_ format: BookFormat) -> String {
        switch format {
        case .ebook: "ebook"
        case .audiobook: "audiobook"
        case .readaloud: "read-along"
        }
    }

    public static func role(_ code: String) -> String {
        switch code {
        case "aut": "Author"
        case "nrt": "Narrator"
        case "trl": "Translator"
        case "edt": "Editor"
        case "ill": "Illustrator"
        default: "Contributor"
        }
    }

    private static func plural(_ noun: String) -> String {
        switch noun {
        case "series": noun
        case "person credited": "people credited"
        default: noun + "s"
        }
    }
}

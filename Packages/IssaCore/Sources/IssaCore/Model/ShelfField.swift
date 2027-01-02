import Foundation

/// A field of a book that a smart shelf can ask about, as the server has them in
/// `src/fields/registry.ts` (web-v3.0.1), with this app's words for each.
public struct ShelfField: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case text
        case number(Unit)
        case date
        /// A reading status, by the library's id for it.
        case status
        /// People, tags, series or collections, by the library's ids.
        case list
        case choice([String])
    }

    public enum Unit: Hashable, Sendable {
        case count, seconds, bytes, stars
        /// 0...1, said as a percentage.
        case ratio
        /// 0...100.
        case percent
    }

    public enum Group: String, Hashable, Sendable, CaseIterable {
        case you = "You"
        case book = "The book"
        case size = "Size and length"
        case dates = "Dates"
        case readAlong = "Read-along"
    }

    /// The server's name for it.
    public let id: String
    public let name: String
    public let group: Group
    public let kind: Kind
    public var isCountable = false
    public var isSortable = false
    /// The editions it can be asked of one at a time.
    public var formats: [BookFormat] = []
    /// What one of them is called when they are counted or compared: "author".
    public var noun = ""
    /// Chosen from what the library has, and not typed.
    public var isFromLibrary = false

    public static func named(_ id: String) -> ShelfField? { byID[id] }
    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    public static let grades = AlignmentGrade.allCases.map(\.rawValue)
    static let formatChoices = [
        "ebook", "audiobook", "readaloud", "ebook-only", "audiobook-only", "readaloud-only",
        "missing-readaloud", "missing-files", "no-media",
    ]

    public static let all: [ShelfField] = [
        .init(id: "status", name: "Status", group: .you, kind: .status, isSortable: true),
        .init(id: "userRating", name: "Your rating", group: .you, kind: .number(.stars), isSortable: true),
        .init(id: "review", name: "Your review", group: .you, kind: .text),
        .init(id: "readingPosition", name: "How far you’ve read", group: .you, kind: .number(.ratio)),
        .init(id: "lastRead", name: "Last read", group: .you, kind: .date, isSortable: true),

        .init(id: "title", name: "Title", group: .book, kind: .text, isSortable: true),
        .init(id: "subtitle", name: "Subtitle", group: .book, kind: .text),
        .init(id: "authors", name: "Author", group: .book, kind: .list, isCountable: true, isSortable: true,
              noun: "author"),
        .init(id: "narrators", name: "Narrator", group: .book, kind: .list, isCountable: true, noun: "narrator"),
        .init(id: "translators", name: "Translator", group: .book, kind: .list, isCountable: true, noun: "translator"),
        .init(id: "creators", name: "Anyone credited", group: .book, kind: .list, isCountable: true,
              noun: "person credited"),
        .init(id: "series", name: "Series", group: .book, kind: .list, isCountable: true, noun: "series"),
        .init(id: "seriesPosition", name: "Number in its series", group: .book, kind: .number(.count), isSortable: true),
        .init(id: "tags", name: "Tags", group: .book, kind: .list, isCountable: true, noun: "tag"),
        .init(id: "collections", name: "Collections", group: .book, kind: .list, isCountable: true, noun: "collection"),
        .init(id: "language", name: "Language", group: .book, kind: .text, isSortable: true, isFromLibrary: true),
        .init(id: "description", name: "Description", group: .book, kind: .text),
        .init(id: "identifiers", name: "Identifier", group: .book, kind: .text, isCountable: true,
              formats: [.ebook, .audiobook, .readaloud], noun: "identifier"),
        .init(id: "search", name: "Anything about it", group: .book, kind: .text),

        .init(id: "format", name: "Editions", group: .size, kind: .choice(formatChoices)),
        .init(id: "duration", name: "Length", group: .size, kind: .number(.seconds), isSortable: true,
              formats: [.audiobook, .readaloud]),
        .init(id: "pageCount", name: "Pages", group: .size, kind: .number(.count), isSortable: true,
              formats: [.ebook, .readaloud]),
        .init(id: "fileSize", name: "File size", group: .size, kind: .number(.bytes), isSortable: true,
              formats: [.ebook, .audiobook, .readaloud]),

        .init(id: "createdAt", name: "Date added", group: .dates, kind: .date, isSortable: true),
        .init(id: "updatedAt", name: "Last changed", group: .dates, kind: .date, isSortable: true),
        .init(id: "publicationDate", name: "Date published", group: .dates, kind: .date, isSortable: true),
        .init(id: "releaseDate", name: "Audiobook released", group: .dates, kind: .date, isSortable: true,
              formats: [.audiobook, .readaloud]),

        .init(id: "alignmentGrade", name: "Grade", group: .readAlong, kind: .choice(grades), isSortable: true),
        .init(id: "alignmentPreviousGrade", name: "Grade before the last try", group: .readAlong, kind: .choice(grades)),
        .init(id: "alignmentSentenceCoverage", name: "Sentences matched", group: .readAlong, kind: .number(.percent),
              isSortable: true),
        .init(id: "alignmentAudioCoverage", name: "Audio matched", group: .readAlong, kind: .number(.percent),
              isSortable: true),
        .init(id: "alignmentConfidence", name: "Confidence", group: .readAlong, kind: .number(.percent),
              isSortable: true),
        .init(id: "alignedAt", name: "Date made", group: .readAlong, kind: .date, isSortable: true),
        .init(id: "alignedWith", name: "Made with", group: .readAlong, kind: .text, isFromLibrary: true),
        .init(id: "alignedByStorytellerVersion", name: "Made by version", group: .readAlong, kind: .text,
              isFromLibrary: true),
    ]

    // MARK: - How it can be compared

    /// The comparisons worth offering for this field, the likeliest first.
    public func comparisons(counting: Bool = false) -> [ShelfComparison] {
        let numbers: [ShelfComparison] = [.lessThan, .lessOrEqual, .greaterThan, .greaterOrEqual, .is, .isNot, .between]
        if counting { return numbers }
        switch kind {
        case .text:
            if id == "search" { return [.contains] }
            let matches: [ShelfComparison] = [.contains, .notContains, .is, .isNot, .startsWith, .endsWith]
            if id == "review" { return [.isNotEmpty, .isEmpty] + matches }
            return isFromLibrary
                ? [.isAnyOf, .isNoneOf] + matches + [.isEmpty, .isNotEmpty]
                : matches + [.isAnyOf, .isNoneOf, .isEmpty, .isNotEmpty]
        case .number: return numbers + [.isEmpty, .isNotEmpty]
        // Not "on" or "not on", which the server takes and no book answers to: it
        // holds the day against the day and its hour. A rule that has one keeps it.
        case .date: return [.after, .before, .between, .isEmpty, .isNotEmpty]
        case .status: return [.is, .isNot, .isAnyOf, .isNoneOf, .isEmpty, .isNotEmpty]
        case .list: return [.includes, .includesAll, .excludes, .isEmpty, .isNotEmpty]
            + (isPeople ? [.intersects] : [])
        case .choice: return [.is, .isNot, .isAnyOf, .isNoneOf]
        }
    }

    /// Whether it names people, who can be one and the same in two parts: an
    /// author who reads their own book.
    public var isPeople: Bool { ["authors", "narrators", "translators", "creators"].contains(id) }

    /// The role a person has here, as the server writes one.
    public var role: String? {
        switch id {
        case "authors": "aut"
        case "narrators": "nrt"
        case "translators": "trl"
        default: nil
        }
    }

    /// The number fields another can be held against: those in the same unit.
    public var comparable: [ShelfField] {
        guard case let .number(unit) = kind else { return [] }
        return Self.all.filter { $0.kind == .number(unit) && $0.id != id }
    }

    /// A first condition on this field, as sensible as can be guessed.
    public func blank() -> ShelfCondition {
        switch kind {
        case .text:
            if id == "review" { return .init(field: id, comparison: .isNotEmpty) }
            return isFromLibrary
                ? .init(field: id, comparison: .isAnyOf, value: .list([]))
                : .init(field: id, comparison: .contains, value: .text(""))
        case let .number(unit):
            let (comparison, value): (ShelfComparison, Double) = switch unit {
            case .count: id == "pageCount" ? (.greaterThan, 300) : (.is, 1)
            case .seconds: (.lessThan, 6 * 3600)
            case .bytes: (.greaterThan, 100 * 1024 * 1024)
            case .stars: (.greaterOrEqual, 4)
            case .ratio: (.greaterThan, 0.5)
            case .percent: (.greaterOrEqual, 90)
            }
            return .init(field: id, comparison: comparison, value: .number(value))
        case .date: return .init(field: id, comparison: .after, value: .text(""))
        case .status: return .init(field: id, comparison: .is, value: .text(""))
        case .list: return .init(field: id, comparison: .includes, value: .list([]))
        case let .choice(options): return .init(field: id, comparison: .is, value: .text(options[0]))
        }
    }
}

/// Rules worth one tap.
public struct ShelfQuickRule: Hashable, Sendable, Identifiable {
    public let name: String
    public let condition: ShelfCondition
    public var id: String { name }

    public static let all: [ShelfQuickRule] = [
        .init(name: "Rated 4 or more",
              condition: .init(field: "userRating", comparison: .greaterOrEqual, value: .number(4))),
        .init(name: "Not rated yet", condition: .init(field: "userRating", comparison: .isEmpty)),
        .init(name: "You reviewed it", condition: .init(field: "review", comparison: .isNotEmpty)),
        .init(name: "Has a read-along", condition: .init(field: "format", comparison: .is, value: .text("readaloud"))),
        .init(name: "Over 300 pages",
              condition: .init(field: "pageCount", comparison: .greaterThan, value: .number(300))),
        .init(name: "Read by its author",
              condition: .init(field: "creators", comparison: .intersects, value: .field(.init(qualifier: "nrt")),
                               qualifier: "aut")),
    ]
}

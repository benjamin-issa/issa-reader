import Foundation
import Synchronization

/// How a bounded read treats a book's front and back matter.
public enum ParatextPolicy: Sendable, Hashable {
    /// The open book: classified paratext is skipped when the reader's
    /// Settings switch says so.
    case readerSetting
    /// A finished earlier series volume: classified paratext is always
    /// skipped regardless of Settings, failing closed when unclassified.
    case forced
}

/// What a question may read: the book currently open up to the reader's place,
/// plus any earlier downloaded whole-number books of its series (oldest first).
///
/// Captured by value on the main actor when a question is asked, so neither
/// turning pages nor a catalogue sync can widen what a running question or its
/// follow-ups are allowed to see.
///
/// Earlier volumes are always bounded at `.endOfBook` with `.forced` paratext
/// filtering, so their classified intros and next-book previews never leak even
/// when the reader turns the Settings switch off.
public struct AskScope: Sendable {
    public struct Volume: Sendable {
        public let source: BookSource
        public let boundary: ReadingBoundary
        /// Whole-number position in the series (e.g. `4`), nil outside a series.
        public let bookNumber: Int?
        /// How reads of this volume treat paratext: the reader's switch for
        /// the open book, forced filtering for an earlier volume.
        let paratext: ParatextPolicy

        public init(
            source: BookSource,
            boundary: ReadingBoundary,
            bookNumber: Int? = nil,
        ) {
            self.source = source
            self.boundary = boundary
            self.bookNumber = bookNumber
            self.paratext = .readerSetting
        }

        /// A finished earlier volume: bounded at `.endOfBook` with forced
        /// paratext filtering.
        public static func earlier(source: BookSource, bookNumber: Int) -> Volume {
            Volume(earlierSource: source, bookNumber: bookNumber)
        }

        fileprivate init(earlierSource: BookSource, bookNumber: Int) {
            self.source = earlierSource
            self.boundary = .endOfBook
            self.bookNumber = bookNumber
            self.paratext = .forced
        }

        public var bookUUID: String { source.bookUUID }

        /// True for a finished earlier volume, false for the open book.
        public var isEarlier: Bool { paratext == .forced }

        /// Numeric label sent in prompts ("2"), never a book title.
        public var numberLabel: String? { bookNumber.map(String.init) }
    }

    public let current: Volume
    /// Earlier volumes in ascending series order (oldest first).
    public let earlier: [Volume]
    /// Earlier whole-number books in the library that were not searched
    /// (not on device, or failed to open/classify — named honestly in the footer).
    public let missingNumbers: [Int]

    public init(
        current: Volume,
        earlier: [Volume] = [],
        missingNumbers: [Int] = [],
    ) {
        self.current = Volume(
            source: current.source,
            boundary: current.boundary,
            bookNumber: current.bookNumber,
        )
        // Normalise every earlier entry through `.earlier`, structurally rejecting
        // the current book itself, duplicates, or any volume numbered >= current.
        var seenUUIDs: Set<String> = [current.bookUUID]
        var normalized: [Volume] = []
        for vol in earlier {
            guard let num = vol.bookNumber, num >= 1 else { continue }
            if let currentNum = current.bookNumber, num >= currentNum { continue }
            guard seenUUIDs.insert(vol.bookUUID).inserted else { continue }
            normalized.append(.earlier(source: vol.source, bookNumber: num))
        }
        normalized.sort { ($0.bookNumber ?? 0) < ($1.bookNumber ?? 0) }
        self.earlier = normalized
        self.missingNumbers = Array(Set(missingNumbers)).sorted()
    }

    /// The same earlier books, asked from a new place in the open book — what
    /// asking a question again takes from the answer it replaces.
    public func withCurrent(source: BookSource, boundary: ReadingBoundary) -> AskScope {
        AskScope(
            current: Volume(source: source, boundary: boundary, bookNumber: current.bookNumber),
            earlier: earlier,
            missingNumbers: missingNumbers,
        )
    }

    /// Returns a narrower scope with `failedUUIDs` dropped and their book
    /// numbers recorded in `missingNumbers` (fail-closed honest footer).
    func dropping(failedUUIDs: Set<String>) -> AskScope {
        guard !failedUUIDs.isEmpty else { return self }
        var kept: [Volume] = []
        var missing = missingNumbers
        for vol in earlier {
            if failedUUIDs.contains(vol.bookUUID) {
                if let n = vol.bookNumber { missing.append(n) }
            } else {
                kept.append(vol)
            }
        }
        return AskScope(current: current, earlier: kept, missingNumbers: missing)
    }

    /// Every volume in chronological series order (earlier books, then current).
    public var volumes: [Volume] { earlier + [current] }

    public var isSeries: Bool { !earlier.isEmpty }

    public func volume(for bookUUID: String) -> Volume? {
        guard !bookUUID.isEmpty else { return nil }
        if current.bookUUID == bookUUID { return current }
        return earlier.first { $0.bookUUID == bookUUID }
    }

    /// Chronological sort index (`0 ..< earlier.count` for earlier volumes,
    /// `earlier.count` for the current book).
    public func volumeOrder(for bookUUID: String) -> Int {
        if current.bookUUID == bookUUID || bookUUID.isEmpty { return earlier.count }
        return earlier.firstIndex { $0.bookUUID == bookUUID } ?? earlier.count
    }

    /// Numeric book label for an excerpt (`"2"`), or `nil` outside a series.
    public func bookLabel(for passage: Passage) -> String? {
        guard isSeries else { return nil }
        return volume(for: passage.bookUUID)?.numberLabel
    }

    /// Whether `passage` comes from an earlier book rather than the open book.
    public func isEarlierBook(_ passage: Passage) -> Bool {
        !passage.bookUUID.isEmpty && passage.bookUUID != current.bookUUID
    }

    /// Honest footer naming which earlier books were searched and any that
    /// were not searched. Matches `ReadingBoundary.footer` verbatim when no
    /// earlier volumes or missing books are present.
    public var footer: String {
        guard isSeries || !missingNumbers.isEmpty else { return current.boundary.footer }
        let searched = isSeries
            ? "Searched \(Self.formatBookList(earlier.compactMap(\.bookNumber))) and this book up to this point."
            : "Searched this book up to this point."
        return searched + Self.notSearched(missingNumbers)
            + " The AI model can hallucinate or generate incorrect answers."
    }

    /// `" Book 2 wasn't searched."`, with its leading space, or nothing when
    /// no book was left out. One wording for the footer and the prompt.
    static func notSearched(_ numbers: [Int]) -> String {
        guard !numbers.isEmpty else { return "" }
        return " \(formatBookList(numbers)) \(numbers.count == 1 ? "wasn't" : "weren't") searched."
    }

    /// Concise list of book numbers: `"Book 1"`, `"Books 1–3"`, `"Books 1, 3"`.
    public static func formatBookList(_ numbers: [Int]) -> String {
        let sorted = Array(Set(numbers)).sorted()
        guard let first = sorted.first, let last = sorted.last else { return "earlier books" }
        if sorted.count == 1 { return "Book \(first)" }
        if sorted.count == last - first + 1 { return "Books \(first)–\(last)" }
        return "Books " + sorted.map(String.init).joined(separator: ", ")
    }
}

// MARK: -

/// The scope a conversation is asked in, where the engine and its `searchBook`
/// tool both read it.
///
/// The engine narrows the scope — an earlier volume that fails to index or to
/// classify is dropped, and the rest are guarded — and the tool has to search
/// exactly the books the engine does. One box they both hold says so; two
/// copies kept in step by hand could only try to.
public final class AskScopeBox: Sendable {
    private let state: Mutex<AskScope?>

    public init(_ scope: AskScope?) {
        state = Mutex(scope)
    }

    public internal(set) var scope: AskScope? {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

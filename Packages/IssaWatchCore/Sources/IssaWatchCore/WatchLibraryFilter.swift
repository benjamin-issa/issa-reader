import Foundation
import IssaCore

/// One book in the Watch's Library list.
public struct WatchLibraryEntry: Equatable, Sendable, Identifiable {
    public enum Availability: Equatable, Sendable {
        case offered
        /// Listed, with a sentence in place of a download: the file is
        /// larger than this Watch can address.
        case tooLarge
    }

    public var id: String
    public var title: String
    public var author: String?
    /// The narration's length in seconds.
    public var duration: Double?
    /// The read-along's size, or nil where the server did not say.
    public var bytes: Int64?
    public var availability: Availability
    /// Whether the book is being read (`ReadingOrder.isReading`), as the
    /// library said when the list was fetched.
    public var isReading: Bool
    /// The timestamp of the book's place in the library, in milliseconds,
    /// where it has one: how recently it was read.
    public var readAt: Double?

    public init(
        id: String, title: String, author: String? = nil, duration: Double? = nil, bytes: Int64? = nil,
        availability: Availability = .offered, isReading: Bool = false, readAt: Double? = nil,
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.duration = duration
        self.bytes = bytes
        self.availability = availability
        self.isReading = isReading
        self.readAt = readAt
    }
}

/// Which of the library's books the Watch offers.
///
/// The Watch plays a book from its read-along: the one file that carries the
/// narration and the timing that says where in the book each second of it is.
/// So it lists the books the server can serve one for, and no others. A book
/// with only an audiobook, or only its text, is not on the list at all. A
/// read-along the server has a row for and no file behind is not either: a
/// row is made when alignment is asked for, and a download of it would fail.
public enum WatchLibraryFilter {
    /// The largest file this device can hold a size for, where that is less
    /// than any file could be: 2 GiB less one byte on a Watch whose `Int` is
    /// 32 bits. Nil on every other.
    public static var deviceCeiling: Int64? {
        MemoryLayout<Int>.size < MemoryLayout<Int64>.size ? Int64(Int.max) : nil
    }

    /// What the too-large row says.
    public static let tooLargeText = "Too large for this Watch."

    /// Past this, a number is not a book's size, whatever the server called
    /// it: 16 TB. Read as no size given, which keeps every sum the Watch
    /// makes of sizes far inside what an `Int64` holds.
    static let largestPlausibleBytes: Int64 = 1 << 44

    /// The books being read first, most recently read first, then the rest
    /// A to Z (`ReadingOrder`): what the Library lists under its two
    /// captions.
    public static func ordered(_ entries: [WatchLibraryEntry]) -> ReadingOrder.Groups<WatchLibraryEntry> {
        ReadingOrder.groups(entries, isReading: \.isReading, readAt: \.readAt, title: \.title, id: \.id)
    }

    /// - Parameter ceiling: the largest file offered. The device's own
    ///   unless a test stands where a 32-bit Watch would.
    /// - Returns: in the Library's order, `ordered(_:)`.
    public static func entries(from books: [Book], ceiling: Int64? = deviceCeiling) -> [WatchLibraryEntry] {
        let entries = books
            .filter { $0.servableFormats.contains(.readaloud) }
            .map { book in
                // The size at its full width: on a 32-bit Watch the plain
                // `fileSize` is nil for exactly the books that are too large,
                // and nil has to go on meaning "the server did not say".
                let bytes = book.readaloud?.$fileSize.flatMap { $0 > 0 && $0 <= largestPlausibleBytes ? $0 : nil }
                let tooLarge = ceiling.map { limit in (bytes ?? 0) > limit } ?? false
                return WatchLibraryEntry(
                    id: book.uuid, title: book.title,
                    author: book.byline.isEmpty ? nil : book.byline,
                    duration: book.narrationDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                    bytes: bytes, availability: tooLarge ? .tooLarge : .offered,
                    isReading: ReadingOrder.isReading(book), readAt: book.position?.timestamp)
            }
        return ordered(entries).all
    }
}

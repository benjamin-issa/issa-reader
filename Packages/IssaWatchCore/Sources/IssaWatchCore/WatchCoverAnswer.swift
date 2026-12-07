import Foundation
import IssaCore

/// What came of asking the library for a book's cover.
public enum WatchCoverAnswer: Equatable, Sendable {
    /// The cover's bytes.
    case cover(Data)
    /// The library says the book has none.
    case absent
    /// No answer: the asking was called off, which is what happens to a
    /// Library row that scrolls away, or the library could not be reached
    /// or said something else. Worth asking again.
    case unanswered

    /// The answer an asking that threw stands for. Only the library's own
    /// "not found" says there is no cover; every other error says only that
    /// this asking came to nothing.
    public init(_ error: any Error) {
        self = (error as? StorytellerError) == .notFound ? .absent : .unanswered
    }
}

/// The books whose covers the library has said it does not have, so that a
/// row scrolling by does not ask again each time it appears.
///
/// Only a definite answer is remembered. A cover whose asking was called off,
/// or failed, is asked for again the next time its row is drawn: remembered
/// as missing, it would be a letter tile until the app was next launched.
public struct WatchCoverAbsences: Equatable, Sendable {
    private var books: Set<String> = []

    public init() {}

    /// Whether the library has said this book has no cover.
    public func isAbsent(_ bookID: String) -> Bool {
        books.contains(bookID)
    }

    /// What the library answered for a book.
    public mutating func note(_ answer: WatchCoverAnswer, for bookID: String) {
        switch answer {
        case .absent: books.insert(bookID)
        case .cover: books.remove(bookID)
        case .unanswered: break
        }
    }
}

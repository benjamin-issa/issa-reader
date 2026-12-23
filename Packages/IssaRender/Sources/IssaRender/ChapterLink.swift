import Foundation

/// One link in a chapter that a tap can follow.
///
/// Kept beside the text rather than read back out of it. The text carries the
/// same link as `.issaLink`, for drawing; what it leads to, and where it starts
/// and ends once the spaces are taken off, is here.
public struct ChapterLink: Sendable, Hashable, Identifiable {
    /// The characters to tap, with no space or line break at either end: the
    /// blank after a line that ends in a note number is not the number.
    public let range: NSRange
    /// As the book wrote it. `EPUBPackage.link(_:from:)` says where it leads.
    public let href: String
    /// Which of the document's links it is, counting from 0 and counting the
    /// ones that are not marked. This is how `NoteFinder` finds it again.
    public let ordinal: Int
    /// Whether the publisher marked it as the number of a note. A link that is
    /// not so marked can still turn out to be one; see `NoteFinder`.
    public let isMarkedNote: Bool

    public var id: Int { ordinal }

    public init(range: NSRange, href: String, ordinal: Int, isMarkedNote: Bool) {
        self.range = range
        self.href = href
        self.ordinal = ordinal
        self.isMarkedNote = isMarkedNote
    }
}

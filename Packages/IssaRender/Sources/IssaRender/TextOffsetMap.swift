import Foundation
import IssaEPUB

/// Turns an offset into a chapter as this app draws it into one into the
/// chapter's own file, and back.
///
/// The two are not the same number. A chapter's markup is indented and wrapped,
/// and none of that is drawn: in an ordinary book the file is a tenth longer
/// than its words, so the same number names two places that drift apart all the
/// way down the chapter.
///
/// It matters because Storyteller 3.0 keeps a reading place as an offset into
/// the file. It counts every UTF-16 unit of every text node under `<body>`, in
/// document order, and one for every element with nothing in it
/// (`characterCountFromNode` in its `progress/characterCounts/fromNode.ts`), and
/// so does this.
///
/// Built by `HTMLContentParser` as it renders, because nothing else sees both
/// texts at once. Kotlin's is `TextOffsetMap.kt`, and the parity goldens hold
/// the two to the same table.
public struct TextOffsetMap: Hashable, Sendable {
    /// A place where the two texts stop, or start, moving in step. From it to
    /// the next, one character of either is one of the other.
    struct Anchor: Hashable, Sendable {
        var text: Int
        var source: Int
    }

    private(set) var anchors: [Anchor]
    private let textLength: Int
    private let sourceLength: Int

    /// A table that knows nothing, and answers nil to everything: for text that
    /// did not come from a chapter.
    public init() {
        self.init(anchors: [], textLength: 0, sourceLength: 0)
    }

    init(anchors: [Anchor], textLength: Int, sourceLength: Int) {
        self.anchors = anchors
        self.textLength = textLength
        self.sourceLength = sourceLength
    }

    /// Where in the file the drawn character at `offset` is, or nil when the
    /// chapter has no such character.
    public func source(at offset: Int) -> Int? {
        guard offset >= 0, offset <= textLength, let index = last(where: { $0.text <= offset }) else { return nil }
        let anchor = anchors[index]
        return min(anchor.source + (offset - anchor.text), sourceLength)
    }

    /// The drawn character nearest the file's `offset`: that one where it is
    /// drawn, and the next that is where it is indentation. Nil when there is no
    /// text, or the offset is past the end of the file and so is from another.
    public func text(at offset: Int) -> Int? {
        guard offset >= 0, offset <= sourceLength, textLength > 0, !anchors.isEmpty else { return nil }
        // Before the first character drawn.
        guard let index = last(where: { $0.source <= offset }) else { return 0 }
        let anchor = anchors[index]
        let next = index + 1 < anchors.count ? anchors[index + 1].text : textLength
        return min(anchor.text + (offset - anchor.source), next, textLength - 1)
    }

    /// The last anchor `holds` is true of. Both numbers only ever grow, so it is
    /// true of the first ones and false of the rest.
    private func last(where holds: (Anchor) -> Bool) -> Int? {
        var low = 0
        var high = anchors.count
        while low < high {
            let middle = (low + high) / 2
            if holds(anchors[middle]) { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? low - 1 : nil
    }
}

extension TextOffsetMap {
    /// Counts through a chapter's file as the parser walks it.
    struct Tally {
        /// How much of the file has been walked.
        private(set) var source = 0
        private var anchors: [Anchor] = []

        /// Says that the next character drawn, number `text`, is the file's
        /// character here. Costs nothing while the two are in step.
        mutating func draw(at text: Int, from ahead: Int = 0) {
            let here = Anchor(text: text, source: source + ahead)
            if let last = anchors.last {
                if here.text - last.text == here.source - last.source { return }
                if here.text == last.text {
                    anchors[anchors.count - 1] = here
                    return
                }
            }
            anchors.append(here)
        }

        /// Walks past so much of the file.
        mutating func pass(_ units: Int) { source += units }

        /// Walks past an element the chapter does not draw, and all in it.
        mutating func pass(over node: EPUBXMLNode) { source += Self.length(of: node) }

        /// What the server counts for an element: its text and its children's,
        /// or one when it has neither.
        static func length(of node: EPUBXMLNode) -> Int {
            if node.children.isEmpty { return node.text.isEmpty ? 1 : node.text.utf16.count }
            return node.children.reduce(node.text.utf16.count) { $0 + length(of: $1) + $1.tail.utf16.count }
        }

        /// The table, once the blank ends of the drawn text have been trimmed.
        func finished(trimming lead: Int, to length: Int) -> TextOffsetMap {
            var kept: [Anchor] = []
            kept.reserveCapacity(anchors.count)
            for anchor in anchors {
                let moved = Anchor(text: anchor.text - lead, source: anchor.source)
                guard moved.text < length || moved.text <= 0 else { break }
                if moved.text <= 0 {
                    // The last of these is where the first character left is.
                    kept = [Anchor(text: 0, source: moved.source - moved.text)]
                } else {
                    kept.append(moved)
                }
            }
            return TextOffsetMap(anchors: kept, textLength: length, sourceLength: source)
        }
    }
}

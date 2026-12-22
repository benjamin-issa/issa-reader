import CoreGraphics
import Foundation

/// How tall a chapter that scrolls is, and how far it goes: its lines, what
/// stands after the last of them, and the height it is seen through.
///
/// All heights are from the top of the chapter. The view adds its own bars and
/// margins, and nothing here knows about them.
public struct ScrollExtent: Equatable, Sendable {
    /// The height of the lines, `ChapterLayout.contentHeight`.
    public let content: CGFloat
    /// The height of the footer after them.
    public let tail: CGFloat
    /// The height the reader sees between the bars: what a page would be.
    public let viewport: CGFloat

    public init(content: CGFloat, tail: CGFloat, viewport: CGFloat) {
        self.content = max(content, 0)
        self.tail = max(tail, 0)
        self.viewport = max(viewport, 0)
    }

    /// The whole of what scrolls. A chapter shorter than the screen is still
    /// one screen tall, so it can be pulled at either end like any other.
    public var height: CGFloat { max((content + tail).rounded(.up), viewport) }

    /// The furthest down the top of the view can be.
    public var furthest: CGFloat { height - viewport }

    public func clamped(_ top: CGFloat) -> CGFloat { min(max(top, 0), furthest) }

    /// How far from an end still counts as being at it.
    public static let edgeTolerance: CGFloat = 1

    public func isAtStart(_ top: CGFloat) -> Bool { top <= Self.edgeTolerance }
    public func isAtEnd(_ top: CGFloat) -> Bool { top >= furthest - Self.edgeTolerance }

    /// How far past an end the view has been pulled: below the end, positive;
    /// above the start, negative; and nothing in between.
    public func overscroll(_ top: CGFloat) -> CGFloat {
        if top > furthest { return top - furthest }
        return min(top, 0)
    }

    /// Where to put the top of the view so that a sentence being read aloud can
    /// be followed, or nil when it can already and nothing should move.
    ///
    /// About a third down, so that the reader has where the voice came from
    /// above it and more of what it is coming to below. A sentence too tall for
    /// that is put as low as shows its end, and one taller than the screen with
    /// its first line at the top.
    public func top(following sentence: ClosedRange<CGFloat>, from top: CGFloat) -> CGFloat? {
        guard !isWhole(sentence, from: top) else { return nil }
        let wanted = self.top(showing: sentence)
        return abs(wanted - top) > Self.edgeTolerance ? wanted : nil
    }

    /// The same place, wherever the view is now: for a sentence in a chapter
    /// that has only just been opened.
    public func top(showing sentence: ClosedRange<CGFloat>) -> CGFloat {
        let third = sentence.lowerBound - viewport / 3
        return clamped(min(max(third, sentence.upperBound - viewport), sentence.lowerBound))
    }

    /// Whether every line of something is in view.
    public func isWhole(_ lines: ClosedRange<CGFloat>, from top: CGFloat) -> Bool {
        lines.lowerBound >= top - Self.edgeTolerance
            && lines.upperBound <= top + viewport + Self.edgeTolerance
    }

    /// Whether any of it is.
    public func isInView(_ lines: ClosedRange<CGFloat>, from top: CGFloat) -> Bool {
        lines.lowerBound < top + viewport - Self.edgeTolerance
            && lines.upperBound > top + Self.edgeTolerance
    }
}

/// One piece of a chapter that scrolls: a page's lines, at their own height.
///
/// Pages already tile the column, each ending where the next begins. Drawn as
/// they are, a mark or the sentence being read that ran over the join would be
/// two shapes with rounded corners meeting in the middle of it, and the tail of
/// a letter that hangs below its line would be cut off. So each piece draws a
/// few lines more than it shows, on both sides, and is cut to its own.
public struct ScrollTile: Equatable, Sendable, Identifiable {
    /// Which of the chapter's pages it is.
    public let index: Int
    /// Where it begins in the chapter, on a whole point: a join between two
    /// pixels would be a line across any colour that runs over it.
    public let top: CGFloat
    public let height: CGFloat
    /// What it draws: its own lines and a few either side, also on whole
    /// points.
    public let page: RenderedPage

    public var id: Int { index }
    public var bottom: CGFloat { top + height }
    /// How much of what is drawn is above what is shown.
    public var overlap: CGFloat { top - page.yOffset }
}

public extension ChapterLayout {
    /// How many lines a tile draws past each of its edges. Two, because the
    /// shape of a mark on one line is decided by the line either side of it.
    private static var tileOverlap: Int { 2 }

    /// The piece of the scrolling chapter that one of its pages is, or nil when
    /// there is no such page.
    func tile(_ index: Int) -> ScrollTile? {
        guard pages.indices.contains(index) else { return nil }
        let page = pages[index]
        let top = index == 0 ? 0 : page.yOffset.rounded(.down)
        let bottom = pages.indices.contains(index + 1)
            ? pages[index + 1].yOffset.rounded(.down) : contentHeight.rounded(.up)
        guard !lineBoxes.isEmpty else {
            return ScrollTile(index: index, top: top, height: max(bottom - top, 0), page: page)
        }
        // The first line of the page, and the first of the next.
        let first = lineBoxes.firstIndex { $0.top >= page.yOffset - 0.01 } ?? lineBoxes.count - 1
        let next = page.contentBottom.isFinite
            ? lineBoxes.firstIndex { $0.top >= page.contentBottom - 0.01 } ?? lineBoxes.count
            : lineBoxes.count
        let above = lineBoxes[max(first - Self.tileOverlap, 0)]
        let below = lineBoxes[min(max(next - 1, first) + Self.tileOverlap, lineBoxes.count - 1)]
        let drawnTop = min(above.top.rounded(.down), top)
        let drawnBottom = max(below.bottom.rounded(.up), bottom)
        return ScrollTile(
            index: index, top: top, height: max(bottom - top, 0),
            page: RenderedPage(
                index: page.index, yOffset: drawnTop, height: drawnBottom - drawnTop,
                contentBottom: drawnBottom,
                characterRange: NSRange(location: above.start, length: max(below.end - above.start, 0))))
    }

    /// The pages with anything of them between two heights.
    func pageIndices(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        guard !pages.isEmpty else { return 0 ..< 0 }
        let first = pageIndex(at: top)
        var end = first + 1
        while end < pages.count, pages[end].yOffset < bottom { end += 1 }
        return first ..< end
    }

    /// The page a height is on: the first above the chapter, the last below it.
    func pageIndex(at y: CGFloat) -> Int {
        var low = 0
        var high = pages.count
        while low < high {
            let middle = (low + high) / 2
            if pages[middle].yOffset > y { high = middle } else { low = middle + 1 }
        }
        return max(low - 1, 0)
    }

    /// Where the lines holding a stretch of the text stand.
    func heights(of range: NSRange) -> ClosedRange<CGFloat>? {
        guard !lineBoxes.isEmpty, range.length > 0 else { return nil }
        let top = offset(ofCharacter: range.location)
        let last = NSMaxRange(range) - 1
        let bottom = lineBoxes.last { $0.start <= last }?.bottom ?? top
        return top ... max(top, bottom)
    }

    /// Where to put the top of the view to open it on a character: the top of
    /// its line, and for the chapter's first line the top of the chapter, so a
    /// heading keeps the space it was given above it.
    func top(openingOn character: Int) -> CGFloat {
        guard let first = lineBoxes.first, character >= first.end else { return 0 }
        return offset(ofCharacter: character)
    }

    /// The characters of the line that opens the view: the reader's place, as a
    /// stretch of text. Empty in a chapter with no lines.
    func line(ofCharacter index: Int) -> NSRange {
        let top = offset(ofCharacter: index)
        guard let line = lineBoxes.first(where: { $0.top >= top - 0.01 }) else {
            return NSRange(location: 0, length: 0)
        }
        return NSRange(location: line.start, length: max(line.end - line.start, 0))
    }

    /// The sentence a character is in, by its id, where the book marks them.
    func fragment(at index: Int) -> String? {
        guard index >= 0, index < attributedText.length else { return nil }
        return attributedText.attribute(.issaFragmentID, at: index, effectiveRange: nil) as? String
    }

    /// Whether a sentence is on a page: the page it begins on, of the
    /// chapter's own; and on a stretch of the column, any of it.
    func isFragment(_ id: String, on page: RenderedPage) -> Bool {
        guard page.index == RenderedPage.viewportIndex else {
            return self.page(containingFragment: id)?.index == page.index
        }
        guard let range = fragmentRange(for: id) else { return false }
        return NSIntersectionRange(range, page.characterRange).length > 0
    }

    /// Everything on a stretch of the column, whole or not: what a finger can
    /// land on, where `page(forViewport:height:)` is what has been read.
    ///
    /// Its top is the stretch's own, so a point in the view is a point on it.
    func page(touching top: CGFloat, height: CGFloat) -> RenderedPage {
        let bottom = top + height
        let inView = lineBoxes.filter { $0.bottom > top && $0.top < bottom }
        guard let first = inView.first, let last = inView.last else {
            return page(forViewport: top, height: height)
        }
        return RenderedPage(
            index: RenderedPage.viewportIndex, yOffset: top, height: height, contentBottom: bottom,
            characterRange: NSRange(location: first.start, length: max(last.end - first.start, 0)))
    }

    /// Where one screen on, or back, begins: the line cut off or last seen at
    /// one edge is the first or the last at the other, so the eye has a line to
    /// go on from. Nil at the end it is asked to go past.
    func top(steppingFrom top: CGFloat, forward: Bool, in extent: ScrollExtent) -> CGFloat? {
        let seen = page(forViewport: top, height: extent.viewport)
        let wanted: CGFloat
        if forward {
            guard !extent.isAtEnd(top) else { return nil }
            let last = lineBoxes.last { $0.end <= NSMaxRange(seen.characterRange) }?.top ?? top
            // A picture as tall as the screen is the only line there is, and
            // the next screen is what is under it.
            wanted = last > top + ScrollExtent.edgeTolerance ? last : top + extent.viewport
        } else {
            guard !extent.isAtStart(top) else { return nil }
            let firstBottom = lineBoxes.first { $0.start >= seen.characterRange.location }?.bottom ?? top
            let raw = min(firstBottom, top + extent.viewport / 2) - extent.viewport
            // To the top of a line, and never less than some of the way.
            let line = offset(ofCharacter: character(atOrBelow: max(raw, 0)))
            wanted = raw <= 0 ? 0 : min(line, top - 1)
        }
        let landed = extent.clamped(wanted)
        return abs(landed - top) > ScrollExtent.edgeTolerance ? landed : nil
    }
}

public extension RenderedPage {
    /// The same page, counted from a character on it: what a reader's place is
    /// when the place is not the first line in view.
    func opening(at character: Int) -> RenderedPage {
        RenderedPage(
            index: index, yOffset: yOffset, height: height, contentBottom: contentBottom,
            characterRange: NSRange(
                location: character, length: max(NSMaxRange(characterRange) - character, 0)))
    }
}

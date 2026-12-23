import CoreGraphics
import Foundation

/// The chapter as one tall column, for a view that scrolls it.
///
/// The layout already is one: pages are cut from it. What a scrolling view needs
/// besides the cuts is where a line is, which line is at a height, and what a
/// stretch of the column that is not one of the pages has on it. Heights are
/// all from the top of the chapter.
public extension ChapterLayout {
    /// How far a height may be out and still be the line's. A scroll view
    /// rounds where it stops to a pixel, and a place put back at the top of a
    /// line has to come back as that line and not the next.
    private static var tolerance: CGFloat { 0.5 }

    /// The height of the whole chapter, to the foot of its last line.
    var contentHeight: CGFloat { lineBoxes.last?.bottom ?? 0 }

    /// The height of what a page has on it, to where the next page begins. The
    /// last page's ends with its last line, where `contentBottom` is infinite.
    func contentHeight(of page: RenderedPage) -> CGFloat {
        let bottom = page.contentBottom.isFinite ? page.contentBottom : contentHeight
        return max(0, bottom - page.yOffset)
    }

    /// The lines that are whole within a stretch of the column, as a page.
    ///
    /// It answers what a page answers (what is spoken, which links are on it,
    /// which sentence begins on it, how far the reader has read) for whatever
    /// the reader has scrolled to. It is not one of `pages`, and its `index`
    /// says so. A line cut by either edge is not on it: half a line is not a
    /// line that has been read, and Ask answers from what has.
    ///
    /// Its top is its first line's and not `top`, so a point in the view is a
    /// point on it once `yOffset - top` is taken off.
    ///
    /// When no line fits whole, because a picture is taller than the view, the
    /// line that fills most of it is the one that is on it.
    func page(forViewport top: CGFloat, height: CGFloat) -> RenderedPage {
        let bottom = top + height
        let first = lineIndex(atOrBelow: top)
        var last = first
        while last < lineBoxes.count, lineBoxes[last].bottom <= bottom + Self.tolerance { last += 1 }
        if first < last {
            return synthetic(lineBoxes[first], through: lineBoxes[last - 1], height: height)
        }
        // The line cut by the top edge and the one cut by the bottom.
        let cut = [first - 1, first].filter(lineBoxes.indices.contains)
            .map { index in
                (index, min(lineBoxes[index].bottom, bottom) - max(lineBoxes[index].top, top))
            }
            .filter { $0.1 > 0 }
            .max { $0.1 < $1.1 }
        if let (index, _) = cut {
            return synthetic(lineBoxes[index], through: lineBoxes[index], height: height)
        }
        // Nothing here but the space between two paragraphs, or past an end.
        let place = lineBoxes.indices.contains(first) ? lineBoxes[first].start : attributedText.length
        return RenderedPage(
            index: RenderedPage.viewportIndex, yOffset: top, height: height, contentBottom: top,
            characterRange: NSRange(location: place, length: 0))
    }

    private func synthetic(_ first: LineBox, through last: LineBox, height: CGFloat) -> RenderedPage {
        RenderedPage(
            index: RenderedPage.viewportIndex, yOffset: first.top, height: height,
            contentBottom: last.bottom,
            characterRange: NSRange(location: first.start, length: last.end - first.start))
    }

    /// The top of the line holding a character: where to scroll to for the
    /// reader to find it on the first line. The last line's for a character
    /// past the end, and 0 for a chapter with no lines.
    func offset(ofCharacter index: Int) -> CGFloat {
        let after = lineBoxes.firstIndex(sortedBy: { $0.end > index })
        return (after < lineBoxes.count ? lineBoxes[after] : lineBoxes.last)?.top ?? 0
    }

    /// The character that opens the first whole line at or below a height: the
    /// reader's place, when that height is the top of what they can see.
    ///
    /// The other half of `offset(ofCharacter:)`: put back where it says, the
    /// same line is the answer again, however many times. The last line's below
    /// all of them.
    func character(atOrBelow y: CGFloat) -> Int {
        let index = lineIndex(atOrBelow: y)
        return (index < lineBoxes.count ? lineBoxes[index] : lineBoxes.last)?.start ?? 0
    }

    private func lineIndex(atOrBelow y: CGFloat) -> Int {
        lineBoxes.firstIndex(sortedBy: { $0.top >= y - Self.tolerance })
    }
}

public extension RenderedPage {
    /// The `index` of a page that is not one of the chapter's: what
    /// `ChapterLayout.page(forViewport:height:)` returns.
    static var viewportIndex: Int { -1 }
}

private extension [LineBox] {
    /// The first line a condition holds for, when it holds for every line after
    /// that one too; `count` when it holds for none. Halving rather than
    /// walking, because it is asked on every frame of a scroll.
    func firstIndex(sortedBy holds: (LineBox) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if holds(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

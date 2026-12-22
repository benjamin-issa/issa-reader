import CoreGraphics
import Foundation

/// Finding the link under a finger, and the links on a page.
public extension ChapterLayout {
    /// The link a tap is meant for, or nil when it is meant for none.
    ///
    /// Not `characterIndex(at:)` and then a search for the link holding that
    /// character. That answers with the nearest character on the line however
    /// far off it is, so the whole blank after a paragraph ending in a note
    /// number was the number. This measures from the link's own rectangles.
    ///
    /// - Parameters:
    ///   - point: in the page's coordinates, like every other lookup here.
    ///   - reach: how far outside the link's own words still counts, on every
    ///     side. A note number is six points wide and a finger is not, so the
    ///     caller widens it, and by less where a tap has another meaning: at
    ///     the page's edges it turns the page. Where two links are in reach the
    ///     nearer one is meant.
    func link(at point: CGPoint, on page: RenderedPage, reach: CGFloat) -> ChapterLink? {
        var nearest: (link: ChapterLink, distance: CGFloat)?
        for link in links(on: page) {
            for rect in rects(for: link, on: page) {
                let across = max(rect.minX - point.x, 0, point.x - rect.maxX)
                let down = max(rect.minY - point.y, 0, point.y - rect.maxY)
                guard across <= reach, down <= reach else { continue }
                let distance = (across * across + down * down).squareRoot()
                if distance < nearest?.distance ?? .infinity { nearest = (link, distance) }
            }
        }
        return nearest?.link
    }

    /// The links with any of their words on a page, in reading order: what
    /// VoiceOver offers for it, since the page is one element to it and a
    /// number nobody can touch is a number nobody can follow.
    func links(on page: RenderedPage) -> [ChapterLink] {
        links.filter { NSIntersectionRange($0.range, page.characterRange).length > 0 }
    }

    /// The rectangles a link's words cover on a page, one or more to a line.
    ///
    /// Only this page's part of a link that runs over the turn. And as a mark
    /// is measured, not as a selection is: a selection running on to the next
    /// line is stretched to the column's edge, and the blank there is not the
    /// link.
    func rects(for link: ChapterLink, on page: RenderedPage) -> [CGRect] {
        let here = NSIntersectionRange(link.range, page.characterRange)
        guard here.length > 0, let textRange = textRange(from: here) else { return [] }
        return segmentLines(in: textRange, type: .highlight, on: page).flatMap { $0 }
    }
}

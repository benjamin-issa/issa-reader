import CoreGraphics
import Foundation
import IssaRender

/// Where the pages on screen stand in the reader's page view: one page inside
/// its margins, or the two of a spread either side of the fold.
///
/// The page view reports a touch in its own coordinates, margins and all, and
/// `ChapterLayout` answers in a page's, whose zero is the corner of its text.
/// This is the one place that turns either into the other, so that what is
/// drawn, what a finger lands on and what is hung beside a word cannot each
/// have their own idea of where the page is.
struct PagePlacement: Equatable, Sendable {
    /// A point in a page's own coordinates, and which page of a spread it is
    /// on: the right one when `facing`.
    struct PagePoint: Equatable, Sendable {
        var point: CGPoint
        var facing: Bool
    }

    /// The top left corner of the text on the one page, or on a spread's left.
    let origin: CGPoint
    /// The same corner of a spread's right page; nil with one page.
    let facingOrigin: CGPoint?
    /// Where a spread's right page begins to take the touches: the fold.
    private let divider: CGFloat

    /// - Parameters:
    ///   - sideMargin: the page's own margin, `ReaderStyle.pageMargin`. A
    ///     spread has already spent it (`ReaderLayout.Spread`).
    ///   - topMargin: what the page view draws above the first line. Nothing,
    ///     where a bar of the reader's stands in for it: that bar is above
    ///     this view entirely.
    init(layout: ReaderLayout, sideMargin: CGFloat, topMargin: CGFloat) {
        guard let spread = layout.spread else {
            origin = CGPoint(x: sideMargin, y: topMargin)
            facingOrigin = nil
            divider = .infinity
            return
        }
        // A spread is placed in the window, and the page view begins after a
        // leading rail, if there is one.
        let start = layout.railSide == .leading ? layout.railWidth : 0
        origin = CGPoint(x: spread.leftX - start, y: topMargin)
        facingOrigin = CGPoint(x: spread.rightX - start, y: topMargin)
        divider = spread.divider - start
    }

    /// The one column of a chapter that scrolls, and the page a finger lands on
    /// there: `ReaderModel.pageUnderFinger`, which begins where the drawing
    /// does and not where the reading does.
    ///
    /// - Parameter above: how far above the page view the drawing begins, behind
    ///   the bars.
    init(column: ScrollColumn, above: CGFloat) {
        origin = CGPoint(x: column.x, y: -above)
        facingOrigin = nil
        divider = .infinity
    }

    private func origin(facing: Bool) -> CGPoint {
        facing ? facingOrigin ?? origin : origin
    }

    /// A point in the page view, in the coordinates of the page it is beside.
    func pagePoint(_ point: CGPoint) -> PagePoint {
        let facing = point.x >= divider
        let origin = origin(facing: facing)
        return PagePoint(point: CGPoint(x: point.x - origin.x, y: point.y - origin.y), facing: facing)
    }

    /// And back: a point on a page, in the page view's coordinates.
    func viewPoint(_ placed: PagePoint) -> CGPoint {
        let origin = origin(facing: placed.facing)
        return CGPoint(x: placed.point.x + origin.x, y: placed.point.y + origin.y)
    }

    /// A rectangle on a page, in the page view's coordinates.
    func viewRect(_ rect: CGRect, facing: Bool) -> CGRect {
        let origin = origin(facing: facing)
        return rect.offsetBy(dx: origin.x, dy: origin.y)
    }
}

extension ReaderModel {
    /// Where a stretch of the chapter's text stands in the page view, in
    /// reading order: a rectangle for each run of each line that is on screen.
    ///
    /// For something hung beside words rather than drawn on the page: a note's
    /// popover at its mark. The first is where the words begin, as far as they
    /// can be seen. Empty when none of them can.
    func viewRects(forRange range: NSRange, placedBy placement: PagePlacement) -> [CGRect] {
        guard let layout else { return [] }
        return pagesPlaced.flatMap { page, facing in
            layout.rects(forRange: range, on: page)
                // A line that ends exactly where the page begins is counted
                // among the page's own, which the page's clip hides when it is
                // painted. Hung beside, it would be beside nothing.
                .filter { $0.maxY > 1 }
                .map { placement.viewRect($0, facing: facing) }
        }
    }

    /// What `PagePlacement` places: the page or two on screen; and in a chapter
    /// that scrolls everything drawn of it, whose corner is above the first
    /// line read, and which has the lines an edge cuts.
    private var pagesPlaced: [(page: RenderedPage, facing: Bool)] {
        zip(pageUnderFinger.map { [$0] } ?? shownPages, [false, true]).map { (page: $0, facing: $1) }
    }

    /// Where the Mac's dictionary hangs a definition: the first letter of the
    /// words looked up, in the page view, and the font it is in. Nil when none
    /// of them is on screen.
    func definitionAnchor(for range: NSRange, placedBy placement: PagePlacement) -> DefinitionAnchor? {
        guard let layout else { return nil }
        return pagesPlaced.lazy.compactMap { page, facing in
            layout.definitionAnchor(for: range, on: page).map {
                DefinitionAnchor(
                    font: $0.font, baseline: placement.viewPoint(.init(point: $0.baseline, facing: facing)))
            }
        }.first
    }
}

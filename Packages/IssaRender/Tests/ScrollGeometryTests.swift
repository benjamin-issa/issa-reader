import CoreGraphics
import Foundation
import IssaCore
import IssaUI
import Testing

@testable import IssaRender

/// The arithmetic of a chapter that scrolls. `ScrollGeometryTest` in
/// `Android/render` holds the Android layout to the same cases.
@Suite("A chapter that scrolls")
@MainActor
struct ScrollGeometryTests {
    // MARK: - The choice

    @Test("a choice this build does not know reads as pages, and so does none")
    func unknownChoice() {
        #expect(PageLayout(stored: nil) == .pages)
        #expect(PageLayout(stored: "spiral") == .pages)
        #expect(PageLayout(stored: "scroll") == .scroll)
        #expect(PageLayout.availableLayouts == [.pages, .scroll])
    }

    // MARK: - The column

    @Test("a phone's column is its page, and a wide window's is no wider than reads well")
    func columnWidth() {
        let phone = ScrollColumn.resolve(.standard, width: 402, margin: 24, fontSize: 18)
        #expect(phone == ScrollColumn(x: 24, width: 354))
        let wide = ScrollColumn.resolve(.standard, width: 1180, margin: 24, fontSize: 18)
        #expect(wide.width == 648)
        #expect(abs((wide.x * 2 + wide.width) - 1180) <= 1, "in the middle of the window")
        // Large type is given the width it needs.
        let large = ScrollColumn.resolve(.standard, width: 1180, margin: 24, fontSize: 30)
        #expect(large.width == 1080)
    }

    /// iPhone Duo's inner display, 951 points wide with a rail of 60: lying
    /// flat there is one column across the fold, and bent there is none on it.
    @Test("on a display that folds it is one column, and clear of a hinge that is bent")
    func foldedColumn() {
        let window = ReaderLayoutTests.inner
        func column(_ folds: [AdaptiveLayout.Region]) -> ScrollColumn {
            let layout = ReaderLayout.resolve(
                ReaderLayoutTests.innerSignals(folds: folds), window: window,
                insets: ReaderLayoutTests.innerInsets, margin: 24)
            #expect(layout.withOneColumn.spread == nil)
            #expect(layout.withOneColumn.railWidth == layout.railWidth)
            return ScrollColumn.resolve(
                layout, width: window.width - layout.railWidth, margin: 24, fontSize: 18)
        }
        let fold = CGRect(x: window.width / 2, y: 0, width: 0, height: window.height)
        let flat = column([AdaptiveLayout.Region(frame: fold, isActive: false)])
        #expect(flat.width == 648)
        #expect(flat.x < fold.minX && flat.x + flat.width > fold.maxX)
        let bent = column([AdaptiveLayout.Region(frame: fold, isActive: true)])
        #expect(bent.x > fold.maxX, "no line runs into the hinge")
        #expect(bent.width >= ReaderLayout.minimumSpreadPage)
    }

    // MARK: - The tiles

    @Test("the tiles cover the chapter once, on whole points, and draw a little more than they show")
    func tiles() throws {
        let layout = try ViewportTests.column()
        let tiles = layout.pages.indices.compactMap(layout.tile)
        #expect(tiles.count == layout.pages.count)
        #expect(tiles.count > 4)
        #expect(tiles.first?.top == 0)
        #expect(tiles.last?.bottom == layout.contentHeight.rounded(.up))
        for (tile, next) in zip(tiles, tiles.dropFirst()) {
            #expect(tile.bottom == next.top)
            #expect(tile.top == tile.top.rounded() && tile.page.yOffset == tile.page.yOffset.rounded())
            #expect(tile.overlap >= 0)
            // Both draw the line either side of the join.
            #expect(NSMaxRange(tile.page.characterRange) > next.page.characterRange.location)
            #expect(tile.page.contentBottom > next.top)
        }
        // Every line is whole within what some tile draws and shows.
        for line in layout.lineBoxes {
            let holders = tiles.filter { $0.bottom > line.top && $0.top < line.bottom }
            #expect(!holders.isEmpty)
            #expect(holders.allSatisfy {
                $0.page.yOffset <= line.top + 0.01 && $0.page.contentBottom >= line.bottom - 0.01
            })
        }
        #expect(layout.tile(tiles.count) == nil)
        #expect(layout.tile(-1) == nil)
    }

    @Test("the pages between two heights are the ones that show there")
    func pagesInView() throws {
        let layout = try ViewportTests.column()
        for top in stride(from: CGFloat(-50), to: layout.contentHeight + 50, by: 37) {
            let bottom = top + 150
            let pages = layout.pageIndices(from: top, to: bottom)
            #expect(!pages.isEmpty)
            for page in layout.pages {
                let shows = page.yOffset < bottom
                    && page.yOffset + layout.contentHeight(of: page) > top
                if shows { #expect(pages.contains(page.index), "page \(page.index) at \(top)") }
            }
        }
    }

    // MARK: - How far it goes

    @Test("the end is the last line and the footer at the foot of the screen, and a short chapter has both ends at once")
    func extent() {
        let long = ScrollExtent(content: 2000.4, tail: 130, viewport: 600)
        #expect(long.height == 2131)
        #expect(long.furthest == 1531)
        #expect(long.isAtStart(0.5) && !long.isAtStart(2))
        #expect(long.isAtEnd(1530.5) && !long.isAtEnd(1529))
        #expect(long.overscroll(1540) == 9)
        #expect(long.overscroll(-9) == -9)
        #expect(long.overscroll(700) == 0)
        let short = ScrollExtent(content: 100, tail: 130, viewport: 600)
        #expect(short.height == 600 && short.furthest == 0)
        #expect(short.isAtStart(0) && short.isAtEnd(0))
        #expect(short.overscroll(12) == 12 && short.overscroll(-12) == -12)
    }

    @Test("a sentence that can be read moves nothing, and one that cannot is brought a third of the way down")
    func following() {
        let extent = ScrollExtent(content: 3000, tail: 100, viewport: 600)
        #expect(extent.top(following: 700 ... 760, from: 500) == nil)
        #expect(extent.top(following: 1060 ... 1120, from: 500) == 860, "cut by the bottom edge")
        #expect(extent.top(following: 480 ... 540, from: 500) == 280, "cut by the top one")
        #expect(extent.top(following: 40 ... 80, from: 500) == 0, "no further than the start")
        #expect(extent.top(following: 2950 ... 3000, from: 500) == 2500, "nor than the end")
        #expect(extent.top(following: 1000 ... 1550, from: 100) == 950, "a long one with its end in view")
        #expect(extent.top(following: 1000 ... 1700, from: 100) == 1000, "a longer one from its start")
        #expect(extent.top(following: 1000 ... 1700, from: 1000) == nil)
    }

    // MARK: - A screen at a time

    @Test("stepping down a chapter misses no line, repeats one, and stops at the end; and back again")
    func stepping() throws {
        let layout = try ViewportTests.column()
        let extent = ScrollExtent(content: layout.contentHeight, tail: 60, viewport: 200)
        var top: CGFloat = 0
        var read = layout.page(forViewport: top, height: 200).characterRange
        var steps = 0
        while let next = layout.top(steppingFrom: top, forward: true, in: extent), steps < 200 {
            #expect(next > top)
            let seen = layout.page(forViewport: next, height: 200).characterRange
            #expect(seen.location <= NSMaxRange(read), "a line was missed at \(next)")
            read = seen
            top = next
            steps += 1
        }
        #expect(steps > 4 && steps < 200)
        #expect(extent.isAtEnd(top))
        #expect(NSMaxRange(read) == layout.attributedText.length)

        steps = 0
        while let next = layout.top(steppingFrom: top, forward: false, in: extent), steps < 200 {
            #expect(next < top)
            let seen = layout.page(forViewport: next, height: 200).characterRange
            #expect(NSMaxRange(seen) >= read.location, "a line was missed at \(next)")
            read = seen
            top = next
            steps += 1
        }
        #expect(top == 0)
        #expect(steps < 200)
    }

    // MARK: - Under a finger

    @Test("a point in the view is the character drawn there, on a cut line and behind a bar too")
    func touching() throws {
        let layout = try ViewportTests.column()
        let middle = layout.lineBoxes[layout.lineBoxes.count / 2]
        // The view begins half way down the line.
        let top = (middle.top + middle.bottom) / 2
        let page = layout.page(touching: top, height: 200)
        #expect(page.yOffset == top)
        #expect(page.characterRange.location == middle.start)
        let index = try #require(layout.characterIndex(at: CGPoint(x: 1, y: 1), on: page))
        #expect(NSLocationInRange(index, NSRange(location: middle.start, length: middle.end - middle.start)))
        // Which the page that has been read does not count.
        #expect(layout.page(forViewport: top, height: 200).characterRange.location == middle.end)
    }

    // MARK: - Coming back

    static func locator(
        fragment: String? = nil, offset: Int? = nil, quote: String? = nil, progression: Double? = nil,
    ) -> ReadiumLocator {
        ReadiumLocator(
            href: "ch.xhtml", type: "application/xhtml+xml",
            locations: .init(fragments: fragment.map { [$0] }, progression: progression, charOffset: offset),
            text: quote.map { ReadiumLocator.Text(highlight: $0) })
    }

    /// A page names the first sentence to begin on it, which is not its first
    /// line: found by that, a scrolling page opened lower every time.
    @Test("a place is found by its line and not by the sentence beginning below it")
    func lineBeforeSentence() {
        let text = "One long sentence that runs over the break and on to the page. Then the next one begins."
        let ranges = ["s1": NSRange(location: 0, length: 62), "s2": NSRange(location: 63, length: 25)]
        let quote = LocatorAnchoring.quote(from: text, at: 24)?.highlight
        let place = Self.locator(fragment: "s2", offset: 24, quote: quote)
        #expect(LocatorAnchoring.characterOffset(for: place, in: text, fragmentRanges: ranges) == 63)
        #expect(LocatorAnchoring.lineOffset(for: place, in: text, fragmentRanges: ranges) == 24)
        // Where the chapter has grown by a word above it.
        #expect(LocatorAnchoring.lineOffset(for: place, in: "Now. " + text, fragmentRanges: ranges) == 29)
        // Another app's, which has only the sentence.
        #expect(LocatorAnchoring.lineOffset(
            for: Self.locator(fragment: "s2"), in: text, fragmentRanges: ranges) == 63)
        // And one whose words are gone.
        #expect(LocatorAnchoring.lineOffset(
            for: Self.locator(fragment: "s2", offset: 24, quote: "nothing of the kind is here"),
            in: text, fragmentRanges: ranges) == 63)
    }

    @Test("a place on a blank line comes back to the blank line")
    func blankLine() {
        let text = "The first paragraph.\n\n\nThe second paragraph, after a space."
        let quote = LocatorAnchoring.quote(from: text, at: 21)?.highlight
        #expect(quote?.hasPrefix("The second") == true)
        #expect(LocatorAnchoring.lineOffset(
            for: Self.locator(offset: 21, quote: quote), in: text, fragmentRanges: [:]) == 21)
    }
}

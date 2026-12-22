import CoreGraphics
import Foundation
import IssaEPUB
import Testing

@testable import IssaRender

/// The chapter as one column. `ViewportTest` in `Android/render` holds the
/// Android layout's arithmetic to the same cases.
@Suite("A chapter as one tall column")
@MainActor
struct ViewportTests {
    static func column(_ body: String? = nil, height: CGFloat = 200) throws -> ChapterLayout {
        let body = body ?? (0 ..< 20).map {
            "<h2>Part \($0)</h2><p>The harbour board paid for oil and for wicks and for a new bucket "
                + "every second spring, and it had never once paid for the evenings.</p>"
        }.joined()
        let result = try ChapterLinkTests.parse(body)
        let layout = ChapterLayout(
            text: result.text, fragmentRanges: result.fragmentRanges, links: result.links)
        layout.layout(pageSize: CGSize(width: 320, height: height))
        return layout
    }

    @Test("the lines cover the chapter's text once, top to bottom")
    func lines() throws {
        let layout = try Self.column()
        let lines = layout.lineBoxes
        #expect(lines.count > 60)
        #expect(lines.first?.start == 0)
        #expect(lines.last?.end == layout.attributedText.length)
        for (line, next) in zip(lines, lines.dropFirst()) {
            #expect(line.end == next.start)
            #expect(line.bottom <= next.top + 0.01)
        }
        // And they are the lines the pages were cut from.
        for page in layout.pages {
            #expect(lines.contains { $0.start == page.characterRange.location })
        }
    }

    @Test("a page's content ends where the next begins, and the last page's with its last line")
    func contentHeight() throws {
        let layout = try Self.column()
        #expect(layout.pages.count > 4)
        #expect(layout.pages.last?.contentBottom == .infinity)
        var y: CGFloat = 0
        for page in layout.pages {
            #expect(abs(page.yOffset - y) < 0.01, "page \(page.index) begins where the one before it ended")
            let height = layout.contentHeight(of: page)
            #expect(height.isFinite && height > 0 && height <= page.height + 0.01)
            y += height
        }
        #expect(abs(y - layout.contentHeight) < 0.01)
        #expect(layout.contentHeight == layout.lineBoxes.last?.bottom)
    }

    /// Saved at one size of screen and opened at another: the same line is at
    /// the top, however many times.
    @Test("a place put back at the top is the same place: a middle line, the last, and all the rest")
    func roundTrip() throws {
        let layout = try Self.column()
        let lines = layout.lineBoxes
        for line in [lines[lines.count / 2], lines[lines.count - 1], lines[0]] + lines {
            let y = layout.offset(ofCharacter: line.start)
            #expect(y == line.top)
            #expect(layout.character(atOrBelow: y) == line.start)
            // From the middle of the line, and from its last character.
            #expect(layout.offset(ofCharacter: (line.start + line.end) / 2) == line.top)
            #expect(layout.offset(ofCharacter: line.end - 1) == line.top)
            // A screen rounds where it stops to its own pixels.
            for scale: CGFloat in [2, 3] {
                #expect(layout.character(atOrBelow: (y * scale).rounded(.up) / scale) == line.start)
            }
        }
    }

    @Test("a line cut by the top edge is not the first whole one")
    func cutLine() throws {
        let layout = try Self.column()
        let middle = layout.lineBoxes.count / 2
        let line = layout.lineBoxes[middle]
        let next = layout.lineBoxes[middle + 1]
        #expect(layout.character(atOrBelow: line.top + 3) == next.start)
        #expect(layout.character(atOrBelow: line.top - 3) == line.start)
    }

    @Test("past either end there is still an answer")
    func pastTheEnds() throws {
        let layout = try Self.column()
        let last = try #require(layout.lineBoxes.last)
        #expect(layout.character(atOrBelow: -500) == 0)
        #expect(layout.character(atOrBelow: last.top + 5) == last.start)
        #expect(layout.character(atOrBelow: 1e9) == last.start)
        #expect(layout.offset(ofCharacter: layout.attributedText.length) == last.top)
        #expect(layout.offset(ofCharacter: 1_000_000) == last.top)
        #expect(layout.offset(ofCharacter: -1) == 0)

        let empty = ChapterLayout(text: NSAttributedString(), fragmentRanges: [:])
        empty.layout(pageSize: CGSize(width: 320, height: 200))
        #expect(empty.offset(ofCharacter: 0) == 0)
        #expect(empty.character(atOrBelow: 40) == 0)
        #expect(empty.page(forViewport: 0, height: 200).characterRange.length == 0)
    }

    @Test("what is on screen is the whole lines on it and no half ones")
    func viewport() throws {
        let layout = try Self.column()
        let lines = layout.lineBoxes
        for index in [0, lines.count / 2, lines.count - 6] {
            // Cut through the line before and the one after.
            let top = index == 0 ? 0 : lines[index - 1].top + 4
            let bottom = lines[index + 4].bottom + 4
            let page = layout.page(forViewport: top, height: bottom - top)
            #expect(page.characterRange.location == lines[index].start)
            #expect(NSMaxRange(page.characterRange) == lines[index + 4].end)
            #expect(page.yOffset == lines[index].top)
            #expect(page.contentBottom == lines[index + 4].bottom)
            #expect(page.height == bottom - top)
            #expect(page.index == RenderedPage.viewportIndex)
            #expect(!layout.pages.contains { $0.index == page.index })
        }
    }

    @Test("a line exactly at either edge is whole")
    func exactEdges() throws {
        let layout = try Self.column()
        let lines = layout.lineBoxes
        let middle = lines.count / 2
        let page = layout.page(
            forViewport: lines[middle].top, height: lines[middle + 2].bottom - lines[middle].top)
        #expect(page.characterRange.location == lines[middle].start)
        #expect(NSMaxRange(page.characterRange) == lines[middle + 2].end)
    }

    @Test("the last lines are on screen when the column is scrolled to its end, and past it")
    func atTheEnd() throws {
        let layout = try Self.column()
        let end = layout.contentHeight
        for over: CGFloat in [0, 60] {
            let page = layout.page(forViewport: end - 200 + over, height: 200)
            #expect(NSMaxRange(page.characterRange) == layout.attributedText.length)
            #expect(page.contentBottom == end)
        }
        let beyond = layout.page(forViewport: end + 10, height: 200)
        #expect(beyond.characterRange == NSRange(location: layout.attributedText.length, length: 0))
    }

    @Test("a screen inside one tall line is showing that line")
    func tallerThanTheScreen() throws {
        let layout = try Self.column("<p>one</p><p>two</p><p>three</p>")
        let line = layout.lineBoxes[1]
        let page = layout.page(forViewport: line.top + 6, height: 5)
        #expect(page.characterRange.location == line.start)
        #expect(NSMaxRange(page.characterRange) == line.end)
    }

    @Test("what is on screen answers what a page does")
    func answersLikeAPage() throws {
        let body = (0 ..< 20).map {
            "<p id=\"p\($0)\">Lamp \($0) was for the <a href=\"#\($0)\">evening \($0)</a>.</p>"
        }.joined()
        let layout = try Self.column(body)
        let line = layout.lineBoxes[10]
        let top = line.top - 5
        let page = layout.page(forViewport: top, height: 100)
        let first = try #require(layout.links(on: page).first)
        #expect(first.href == "#10")
        let rect = try #require(layout.rects(for: first, on: page).first)
        // A finger on the screen is `yOffset - top` lower than on the page.
        let onScreen = CGPoint(x: rect.midX, y: rect.midY + page.yOffset - top)
        let onPage = CGPoint(x: onScreen.x, y: onScreen.y - (page.yOffset - top))
        #expect(layout.link(at: onPage, on: page, reach: 0) == first)
        #expect(layout.spokenText(on: page).hasPrefix("Lamp 10 was"))
    }
}

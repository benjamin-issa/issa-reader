import CoreGraphics
import Foundation
import IssaEPUB
import IssaUI
import Testing

@testable import IssaRender

/// Finding a link under a finger. `ChapterLinkLayoutTest` in
/// `Android/render-android` holds the Android layout to the same cases.
@Suite("Finding a link on a page")
@MainActor
struct LinkLayoutTests {
    init() { IssaFonts.register() }

    static let filler = "The harbour board paid for oil and for wicks and for a new bucket every second spring. "

    /// Three links to a page and several pages of them, the last of each three
    /// at the end of its paragraph.
    static func chapter(paragraphs: Int = 12) throws -> ChapterLayout {
        let body = (0 ..< paragraphs).map { index in
            """
            <p id="p\(index)">\(filler)<a href="#a\(index)">quay \(index)</a> \(filler)\
            word<sup><a href="#b\(index)">\(index)</a></sup> \(filler)end.<a href="#c\(index)">*</a></p>
            """
        }.joined()
        let result = try ChapterLinkTests.parse(body)
        let layout = ChapterLayout(
            text: result.text, fragmentRanges: result.fragmentRanges, links: result.links)
        layout.layout(pageSize: CGSize(width: 320, height: 480))
        return layout
    }

    static func centre(of link: ChapterLink, in layout: ChapterLayout, on page: RenderedPage) throws -> CGPoint {
        let rect = try #require(layout.rects(for: link, on: page).first)
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    @Test("a tap reaches the link that was tapped: every one on a middle page and the last")
    func everyLink() throws {
        let layout = try Self.chapter()
        #expect(layout.pages.count > 3)
        for page in [layout.pages[layout.pages.count / 2], try #require(layout.pages.last)] {
            let links = layout.links(on: page)
            #expect(links.count >= 2, "a page with one link proves nothing")
            for link in links where !layout.rects(for: link, on: page).isEmpty {
                let point = try Self.centre(of: link, in: layout, on: page)
                #expect(layout.link(at: point, on: page, reach: 0) == link)
                #expect(layout.link(at: point, on: page, reach: 22) == link)
            }
        }
        let last = try #require(layout.links.last)
        #expect(layout.links(on: try #require(layout.pages.last)).last == last)
    }

    @Test("a finger just beside a number still means it, and one further off does not")
    func reach() throws {
        let layout = try Self.chapter()
        let page = layout.pages[1]
        let link = try #require(layout.links(on: page).first { $0.href.hasPrefix("#b") })
        let rect = try #require(layout.rects(for: link, on: page).first)
        let beside = CGPoint(x: rect.midX, y: rect.minY - 10)
        #expect(layout.link(at: beside, on: page, reach: 0) == nil)
        #expect(layout.link(at: beside, on: page, reach: 12) == link)
        #expect(layout.link(at: beside, on: page, reach: 8) == nil)
    }

    /// `characterIndex(at:)` answers with the line's last character for all of
    /// this blank, so a rule built on it opened the note from half an inch away.
    @Test("the blank after a line that ends in a note is not the note")
    func blankAfterALineEnd() throws {
        let layout = try Self.chapter()
        var tried = 0
        for page in layout.pages {
            for link in layout.links(on: page) where link.href.hasPrefix("#c") {
                guard let rect = layout.rects(for: link, on: page).last, rect.maxX < 240 else { continue }
                tried += 1
                #expect(rect.width < 20, "the mark is one character wide, not the rest of the line")
                let blank = CGPoint(x: rect.maxX + 40, y: rect.midY)
                #expect(layout.link(at: blank, on: page, reach: 22) == nil)
                #expect(layout.link(at: blank, on: page, reach: 0) == nil)
            }
        }
        #expect(tried > 1)
    }

    @Test("between two links in reach the nearer one is meant")
    func nearest() throws {
        let result = try ChapterLinkTests.parse(#"<p>ab<a href="1">1</a> cd <a href="2">2</a> ef</p>"#)
        let layout = ChapterLayout(text: result.text, fragmentRanges: [:], links: result.links)
        layout.layout(pageSize: CGSize(width: 320, height: 200))
        let page = layout.pages[0]
        let first = try #require(layout.rects(for: layout.links[0], on: page).first)
        let second = try #require(layout.rects(for: layout.links[1], on: page).first)
        let gap = second.minX - first.maxX
        let y = first.midY
        #expect(layout.link(at: CGPoint(x: first.maxX + gap * 0.4, y: y), on: page, reach: 44)?.href == "1")
        #expect(layout.link(at: CGPoint(x: first.maxX + gap * 0.6, y: y), on: page, reach: 44)?.href == "2")
    }

    @Test("a link that runs over the turn is on both pages, each with its own part")
    func overTheTurn() throws {
        let long = String(repeating: "lamp and wick ", count: 120)
        let result = try ChapterLinkTests.parse("<p>start <a href=\"1\">\(long)</a></p>")
        let layout = ChapterLayout(text: result.text, fragmentRanges: [:], links: result.links)
        layout.layout(pageSize: CGSize(width: 320, height: 200))
        #expect(layout.pages.count > 2)
        for page in layout.pages {
            #expect(layout.links(on: page).count == 1)
            let rects = layout.rects(for: layout.links[0], on: page)
            #expect(!rects.isEmpty)
            let height = layout.contentHeight(of: page)
            for rect in rects {
                #expect(rect.minY > -1 && rect.maxY < height + 1, "page \(page.index): \(rect)")
            }
        }
    }

    @Test("a page lists its own links in reading order and nobody else's")
    func listing() throws {
        let layout = try Self.chapter()
        var seen: [Int] = []
        for page in layout.pages {
            let ordinals = layout.links(on: page).map(\.ordinal)
            #expect(ordinals == ordinals.sorted())
            for link in layout.links(on: page) {
                #expect(NSIntersectionRange(link.range, page.characterRange).length > 0)
            }
            seen += ordinals
        }
        #expect(Set(seen) == Set(layout.links.map(\.ordinal)))
        #expect(seen.count <= layout.links.count + layout.pages.count, "none listed on a page it is not on")
    }

    /// The narrated sentence is washed as one bar to a line. A raised number in
    /// the middle of it sits on a baseline of its own, and must not split it.
    @Test("a raised number does not break the mark over its sentence")
    func markIsOneBar() throws {
        func rows(_ mark: String) throws -> [[CGRect]] {
            let result = try ChapterLinkTests.parse(
                "<p><span id=\"s\">\(Self.filler)word\(mark) and \(Self.filler)</span></p>")
            let layout = ChapterLayout(text: result.text, fragmentRanges: result.fragmentRanges)
            layout.layout(pageSize: CGSize(width: 320, height: 480))
            return layout.highlightLines(forFragment: "s", on: layout.pages[0])
        }
        let plain = try rows("12")
        for tag in ["sup", "sub"] {
            #expect(try rows("<\(tag)>12</\(tag)>").count == plain.count, "\(tag)")
        }
    }

    // MARK: - Ink

    @Test("a new page colour repaints the links in their own ink, and only them")
    func recolourKeepsLinks() throws {
        let layout = try Self.chapter(paragraphs: 3)
        var night = ReaderStyle()
        night.theme = .night
        layout.recolour(to: night.textColor, linkColour: night.linkColor)
        #expect(layout.links.count == 9)
        for link in [layout.links[0], layout.links[4], layout.links[8]] {
            func ink(_ index: Int) -> PlatformColor? {
                layout.attributedText.attribute(.foregroundColor, at: index, effectiveRange: nil)
                    as? PlatformColor
            }
            #expect(ink(link.range.location) == night.linkColor)
            #expect(ink(link.range.location - 1) == night.textColor)
            #expect(layout.attributedText.attribute(
                .underlineStyle, at: link.range.location, effectiveRange: nil) != nil)
        }
    }

    /// The one way this could go wrong unseen: the page turns dark and the links
    /// keep the brown they had on paper.
    @Test("a caller that names no link ink leaves none of the old page's behind")
    func recolourWithoutLinkInk() throws {
        let layout = try Self.chapter(paragraphs: 1)
        let wanted = PlatformColor(ReaderTheme.night.text)
        layout.recolour(to: wanted)
        layout.attributedText.enumerateAttribute(
            .foregroundColor, in: NSRange(location: 0, length: layout.attributedText.length),
        ) { value, _, _ in
            #expect(value as? PlatformColor == wanted)
        }
    }
}

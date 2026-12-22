import CoreGraphics
import Foundation
import IssaUI
import Testing

@testable import IssaRender

/// Where the Mac's definition is told a word stands. The system draws the word
/// again on top of the page's, so a wrong baseline is seen at once: these find
/// the page's own letters, in pixels, and ask that the baseline be under them.
@MainActor
@Suite("Where a word stands on the page")
struct DefinitionAnchorTests {
    /// The bundled faces, so the lines break and sit as the reader's do.
    init() { IssaFonts.register() }

    static let size = CGSize(width: 340, height: 300)

    /// Paragraphs enough for several pages, each with the words the tests look
    /// for: with no letter that hangs below the line.
    static func layout(_ style: ReaderStyle = ReaderStyle()) throws -> ChapterLayout {
        let paragraph = "The hare went home at last, and there he sat beside the warm hearth until the others came in from the field."
        let xhtml = "<html><body>" + String(repeating: "<p>\(paragraph)</p>", count: 12) + "</body></html>"
        let parsed = try HTMLContentParser(style: style).parse(xhtml: Data(xhtml.utf8), baseHref: "c.xhtml")
        let layout = ChapterLayout(text: parsed.text, fragmentRanges: parsed.fragmentRanges)
        layout.layout(pageSize: size)
        return layout
    }

    /// The row of the lowest ink in part of a page, in points from its top.
    static func lowestInk(_ layout: ChapterLayout, page: RenderedPage, in area: CGRect) throws -> CGFloat {
        let scale = 4
        let width = Int(size.width) * scale, height = Int(size.height) * scale
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        layout.draw(page: page, in: context)

        let columns = Int(area.minX * CGFloat(scale)) ..< min(width, Int(area.maxX * CGFloat(scale)))
        let rows = max(0, Int(area.minY * CGFloat(scale))) ..< min(height, Int(area.maxY * CGFloat(scale)))
        let inked = rows.last { row in columns.contains { pixels[(row * width + $0) * 4] < 128 } }
        return CGFloat(try #require(inked, "nothing is drawn there") + 1) / CGFloat(scale)
    }

    /// Every place a word has in the chapter, with the page it is on.
    static func places(of word: String, in layout: ChapterLayout) -> [(range: NSRange, page: RenderedPage)] {
        let text = layout.attributedText.string as NSString
        var found: [(NSRange, RenderedPage)] = []
        var from = 0
        while from < text.length {
            let range = text.range(of: word, range: NSRange(location: from, length: text.length - from))
            guard range.location != NSNotFound else { break }
            if let page = layout.pages.first(where: { NSLocationInRange(range.location, $0.characterRange) }) {
                found.append((range, page))
            }
            from = NSMaxRange(range)
        }
        return found
    }

    @Test("the baseline is under the word's own letters, on every page and at every line spacing",
          arguments: ReaderStyle.LineSpacing.allCases)
    func baselineIsUnderTheLetters(_ spacing: ReaderStyle.LineSpacing) throws {
        let layout = try Self.layout(ReaderStyle(lineSpacing: spacing))
        #expect(layout.pages.count > 2)
        let places = Self.places(of: "hearth", in: layout)
        #expect(places.count == 12)
        // The first, one from the middle, and the last, which is on another page.
        for place in [places[0], places[places.count / 2], places[places.count - 1]] {
            let anchor = try #require(layout.definitionAnchor(for: place.range, on: place.page))
            let line = try #require(layout.rects(forRange: place.range, on: place.page).first)
            let ink = try Self.lowestInk(layout, page: place.page, in: line)
            #expect(abs(anchor.baseline.y - ink) <= 1, "\(spacing): baseline \(anchor.baseline.y), letters end at \(ink)")
            #expect(anchor.baseline.x == line.minX)
        }
    }

    @Test("the font is the one the word is set in")
    func fontIsTheWords() throws {
        let style = ReaderStyle()
        let xhtml = "<html><body><h1>Down the hole</h1><p>The hare went home.</p></body></html>"
        let parsed = try HTMLContentParser(style: style).parse(xhtml: Data(xhtml.utf8), baseHref: "c.xhtml")
        let layout = ChapterLayout(text: parsed.text, fragmentRanges: parsed.fragmentRanges)
        layout.layout(pageSize: Self.size)
        let page = try #require(layout.pages.first)
        let text = parsed.text.string as NSString
        let heading = try #require(layout.definitionAnchor(for: text.range(of: "hole"), on: page))
        let prose = try #require(layout.definitionAnchor(for: text.range(of: "home"), on: page))
        #expect(heading.font.pointSize > prose.font.pointSize)
        #expect(prose.font.pointSize == style.fontSize)
    }

    @Test("the last word of a page is not at the top of the next, nor the first at the foot of the one before")
    func atThePagesEdge() throws {
        let layout = try Self.layout()
        for (page, next) in zip(layout.pages, layout.pages.dropFirst()) {
            let last = NSRange(location: NSMaxRange(page.characterRange) - 4, length: 2)
            let first = NSRange(location: next.characterRange.location, length: 2)
            #expect(layout.definitionAnchor(for: last, on: page) != nil)
            #expect(layout.definitionAnchor(for: last, on: next) == nil, "page \(next.index)")
            #expect(layout.definitionAnchor(for: first, on: next) != nil)
            #expect(layout.definitionAnchor(for: first, on: page) == nil, "page \(page.index)")
        }
    }

    @Test("nothing for a word on another page, an empty range, or one outside the chapter")
    func nothingElsewhere() throws {
        let layout = try Self.layout()
        let last = try #require(Self.places(of: "hearth", in: layout).last)
        #expect(last.page.index > 0)
        #expect(layout.definitionAnchor(for: last.range, on: layout.pages[0]) == nil)
        #expect(layout.definitionAnchor(for: NSRange(location: 3, length: 0), on: layout.pages[0]) == nil)
        let end = layout.attributedText.length
        #expect(layout.definitionAnchor(for: NSRange(location: end - 1, length: 5), on: layout.pages[0]) == nil)
        #expect(layout.definitionAnchor(for: NSRange(location: NSNotFound, length: 3), on: layout.pages[0]) == nil)
    }
}

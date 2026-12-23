import CoreGraphics
import Foundation
import IssaEPUB
import IssaUI
import Testing

@testable import IssaRender

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Links and raised numbers, as the parser marks them. `ChapterLinkTest` in
/// `Android/render` holds the Kotlin parser to the same cases.
@Suite("Links and raised numbers in a chapter")
struct ChapterLinkTests {
    init() { IssaFonts.register() }

    static func parse(
        _ body: String, css: String = "", style: ReaderStyle = ReaderStyle(),
        isLive: ((String) -> Bool)? = { _ in true },
    ) throws -> HTMLContentParser.Result {
        let source = """
        <html><head><style>\(css)</style></head><body>\(body)</body></html>
        """
        return try HTMLContentParser(style: style, isLiveLink: isLive)
            .parse(xhtml: Data(source.utf8), baseHref: "ch.xhtml")
    }

    static func words(_ link: ChapterLink, in result: HTMLContentParser.Result) -> String {
        (result.text.string as NSString).substring(with: link.range)
    }

    /// The font size and shift of the first place some words occur.
    static func setting(
        of words: String, in result: HTMLContentParser.Result,
    ) throws -> (size: CGFloat, shift: CGFloat) {
        let range = (result.text.string as NSString).range(of: words)
        try #require(range.location != NSNotFound)
        let attributes = result.text.attributes(at: range.location, effectiveRange: nil)
        return (try #require(attributes[.font] as? PlatformFont).pointSize,
                attributes[.baselineOffset] as? CGFloat ?? 0)
    }

    // MARK: - Links

    /// The rule everything else rests on: a saved place is an offset into this
    /// string.
    @Test("marking links changes no character and moves no id")
    func textIsTheSame() throws {
        for (key, path) in try ParityGoldenTests.books() {
            guard let package = try? ParityGoldenTests.open(path) else { continue }
            for item in package.spine {
                guard let data = try? package.archive.read(item.href) else { continue }
                let plain = try? HTMLContentParser(style: ReaderStyle()).parse(xhtml: data, baseHref: item.href)
                let marked = try? HTMLContentParser(style: ReaderStyle(), isLiveLink: { _ in true })
                    .parse(xhtml: data, baseHref: item.href)
                #expect(plain?.text.string == marked?.text.string, "\(key) \(item.href)")
                #expect(plain?.fragmentRanges == marked?.fragmentRanges, "\(key) \(item.href)")
                #expect(plain?.links.isEmpty ?? true)
            }
        }
    }

    @Test("a live link is inked, underlined and numbered, and never the system's own kind")
    func liveLink() throws {
        let result = try Self.parse("<p>The <a href=\"#quay\">old quay</a> at noon.</p>")
        let link = try #require(result.links.first)
        #expect(result.links.count == 1)
        #expect(Self.words(link, in: result) == "old quay")
        #expect(link.href == "#quay")
        #expect(link.ordinal == 0)
        #expect(!link.isMarkedNote)

        let attributes = result.text.attributes(at: link.range.location, effectiveRange: nil)
        #expect(attributes[.issaLink] as? Int == 0)
        #expect(attributes[.foregroundColor] as? PlatformColor == ReaderStyle().linkColor)
        #expect(attributes[.underlineStyle] as? Int == NSUnderlineStyle.single.rawValue)
        #expect(attributes[.link] == nil)

        let after = result.text.attributes(at: NSMaxRange(link.range), effectiveRange: nil)
        #expect(after[.issaLink] == nil)
        #expect(after[.foregroundColor] as? PlatformColor == ReaderStyle().textColor)
        #expect(after[.underlineStyle] == nil)
    }

    @Test("a picture in a link can be pressed, and has no line ruled under it")
    func linkedPicture() throws {
        let package = try EPUBPackage.open(url: ParityGoldenTests.repoRoot
            .appending(path: "Packages/IssaEPUB/Tests/Fixtures/alice.epub"))
        let images = ArchiveImageSource(archive: package.archive)
        let picture = try #require(package.manifest.values.first { $0.mediaType.hasPrefix("image/") }).href
        let body = "<p>Before.</p><p><a href=\"#plan\"><img src=\"/\(picture)\" alt=\"A plan\"/></a></p>"
        let result = try HTMLContentParser(
            style: ReaderStyle(), loadImage: { _ in images.image(for: picture) }, isLiveLink: { _ in true })
            .parse(xhtml: Data("<html><body>\(body)</body></html>".utf8), baseHref: "ch.xhtml")
        let link = try #require(result.links.first)
        #expect(Self.words(link, in: result) == "\u{FFFC}")
        let attributes = result.text.attributes(at: link.range.location, effectiveRange: nil)
        #expect(attributes[.issaLink] as? Int == 0)
        #expect(attributes[.underlineStyle] == nil)
    }

    @Test("with nobody to follow them, links are marked nowhere")
    func noneMarked() throws {
        let result = try Self.parse("<p>The <a href=\"#quay\">old quay</a>.</p>", isLive: nil)
        #expect(result.links.isEmpty)
        result.text.enumerateAttributes(in: NSRange(location: 0, length: result.text.length)) { found, _, _ in
            #expect(found[.issaLink] == nil && found[.underlineStyle] == nil)
        }
    }

    /// `<a name="_ftn1">` is how a book made with a word processor marks a note.
    @Test("a place with a name and no id can be led to, and claims no characters")
    func namedPlaces() throws {
        let result = try Self.parse("""
        <p>One<a href="#_ftn1" name="_ftnref1">[1]</a>.</p><p id="p"><a href="#_ftnref1" name="_ftn1">[1]</a> Two.</p>
        <p><a name="last"/>Three.</p><p name="no">Four.</p>
        """)
        let text = result.text.string as NSString
        #expect(result.fragmentRanges["_ftnref1"] == text.range(of: "[1]"))
        #expect(result.fragmentRanges["_ftn1"] == NSRange(location: text.range(of: "[1] Two").location, length: 3))
        #expect(result.fragmentRanges["last"] == NSRange(location: text.range(of: "Three").location, length: 0))
        #expect(result.fragmentRanges["no"] == nil)
        var claimed: Set<String> = []
        result.text.enumerateAttribute(
            .issaFragmentID, in: NSRange(location: 0, length: text.length)) { id, _, _ in
            if let id = id as? String { claimed.insert(id) }
        }
        #expect(claimed == ["p"])
    }

    @Test("an id is the place meant when a name is the same, before it or after")
    func idsBeforeNames() throws {
        for body in ["<p><a name=\"n\">One</a></p><p id=\"n\">Two</p>", "<p id=\"n\">Two</p><p><a name=\"n\">One</a></p>"] {
            let result = try Self.parse(body)
            let range = try #require(result.fragmentRanges["n"])
            #expect((result.text.string as NSString).substring(with: range).hasPrefix("Two"), "\(body)")
        }
    }

    @Test("a refused link is plain words, and the ones after it keep their numbers")
    func refusedLink() throws {
        let result = try Self.parse("""
        <p><a id="page_1"/><a href="one">one</a> <a href="bad">two</a> <a href="">three</a> <a href="four">four</a></p>
        """, isLive: { $0 != "bad" })
        #expect(result.links.map(\.href) == ["one", "four"])
        #expect(result.links.map(\.ordinal) == [0, 2])
        #expect(result.links.map { Self.words($0, in: result) } == ["one", "four"])
    }

    /// The note finder reads the file again and counts for itself.
    @Test("the renderer and the note finder number a chapter's links alike")
    func sameNumbers() throws {
        let body = """
        <p><a href="a">a</a><script><a href="x">x</a></script><sup><a href="b">b</a></sup></p>
        <ul><li><a href="c"><b>c</b></a></li></ul><p><a href="d"> </a><a href="e">e</a></p>
        """
        let result = try Self.parse(body)
        let root = try EPUBXML.parse(Data("<html><body>\(body)</body></html>".utf8))
        let counted = ChapterMarkup.links(in: root).map { $0["href"] }
        #expect(counted == ["a", "b", "c", "d", "e"])
        for link in result.links { #expect(counted[link.ordinal] == link.href) }
        // The one round a space can be neither seen nor aimed at.
        #expect(result.links.map(\.href) == ["a", "b", "c", "e"])
    }

    @Test("a link is its words, without the spaces round them")
    func trimmedRange() throws {
        let result = try Self.parse("""
          <p> <a href="a"> first </a> and <a href="b">\u{A0}last\u{A0}</a> </p>
        """)
        #expect(result.links.map { Self.words($0, in: result) } == ["first", "last"])
    }

    @Test("a link round a whole paragraph ends with its last word")
    func roundABlock() throws {
        let result = try Self.parse(#"<p>x</p><a href="a"><p>The Ferry</p></a><p>y</p>"#)
        #expect(result.links.map { Self.words($0, in: result) } == ["The Ferry"])
    }

    @Test("the publisher's own mark for a note is passed on")
    func markedNote() throws {
        let result = try Self.parse("""
        <p xmlns:epub="e">a<a epub:type="noteref" href="1">1</a> b<a role="doc-noteref" href="2">2</a> c<a href="3">3</a></p>
        """)
        #expect(result.links.map(\.isMarkedNote) == [true, true, false])
    }

    // MARK: - Raised and lowered

    @Test("a raised mark is smaller and higher, a lowered one smaller and lower")
    func raisedAndLowered() throws {
        let style = ReaderStyle()
        let result = try Self.parse("<p>H<sub>2</sub>O on the 3<sup>rd</sup> day</p>", isLive: nil)
        #expect(result.text.string == "H2O on the 3rd day")
        let body = try Self.setting(of: "O on", in: result)
        #expect(body.size == style.fontSize && body.shift == 0)
        let raised = try Self.setting(of: "rd", in: result)
        #expect(abs(raised.size - style.fontSize * 0.7) < 0.01)
        #expect(raised.shift > style.fontSize * 0.1)
        let lowered = try Self.setting(of: "2", in: result)
        #expect(abs(lowered.size - style.fontSize * 0.7) < 0.01)
        #expect(lowered.shift < -style.fontSize * 0.02)
    }

    @Test("a class raises a mark as a tag does", arguments: [
        ("<span class=\"up\">7</span>", 0.7, true),
        ("<a class=\"up\" href=\"x\">7</a>", 0.7, true),
        // The book's own size stands when it is smaller, and not when it is
        // too large to be lifted without pushing the line apart.
        ("<span class=\"up tiny\">7</span>", 0.5, true),
        ("<span class=\"up most\">7</span>", 0.7, true),
        // One step, however it is nested.
        ("<sup><span class=\"up\">7</span></sup>", 0.7, true),
        ("<span class=\"up\"><sup><small>7</small></sup></span>", 0.7, true),
        // A reset says baseline and then lifts the mark by other means.
        ("<sup class=\"flat\">7</sup>", 0.7, true),
        ("<span class=\"flat\">7</span>", 1, false),
    ])
    func raisedByClass(_ markup: String, _ scale: Double, _ isRaised: Bool) throws {
        let style = ReaderStyle()
        let result = try Self.parse("<p>quay\(markup) and on</p>", css: """
        .up {vertical-align: super} .flat {vertical-align: baseline}
        .tiny {font-size: 50%} .most {font-size: 90%}
        """)
        let found = try Self.setting(of: "7", in: result)
        #expect(abs(found.size - style.fontSize * scale) < 0.01)
        #expect((found.shift > 0) == isRaised)
    }

    @Test("a paragraph or a table's cell said to be super is set as it always was")
    func blocksAreNotRaised() throws {
        let style = ReaderStyle()
        let result = try Self.parse(
            #"<p class="up">words</p><table><tr><td class="up">cell</td></tr></table>"#,
            css: ".up {vertical-align: super}")
        for words in ["words", "cell"] {
            let found = try Self.setting(of: words, in: result)
            #expect(found.size == style.fontSize && found.shift == 0)
        }
    }

    @Test("a raised mark in a heading is measured against the heading")
    func inAHeading() throws {
        let result = try Self.parse("<h1>The Ferry<sup>1</sup></h1>")
        let heading = try Self.setting(of: "The Ferry", in: result)
        let mark = try Self.setting(of: "1", in: result)
        #expect(abs(mark.size - heading.size * 0.7) < 0.01)
    }

    /// The reason the shift is capped. Every face the app ships, at every
    /// spacing: a page with notes on it is spaced like a page without.
    @Test("a raised or lowered mark makes no line taller", arguments: ["sup", "sub"])
    @MainActor
    func lineHeightIsUnchanged(_ tag: String) throws {
        let words = "The harbour board paid for oil and for wicks and a new bucket every second spring. "
        for face in IssaFonts.allFaces {
            for spacing in ReaderStyle.LineSpacing.allCases {
                var style = ReaderStyle()
                style.typeface = .bundled(face.family)
                style.lineSpacing = spacing
                func heights(_ mark: String) throws -> [CGFloat] {
                    let result = try Self.parse("<p>\(words)\(words)board\(mark) \(words)</p>", style: style)
                    let layout = ChapterLayout(text: result.text, fragmentRanges: result.fragmentRanges)
                    layout.layout(pageSize: CGSize(width: 320, height: 600))
                    return layout.lineBoxes.map { $0.bottom - $0.top }
                }
                let plain = try heights("")
                let marked = try heights("<\(tag)>12</\(tag)>")
                let usual = try #require(plain.first)
                #expect(marked.count >= plain.count && plain.count > 3)
                for height in marked {
                    #expect(abs(height - usual) < 0.01, "\(face.family) \(spacing): \(height), not \(usual)")
                }
            }
        }
    }

    // MARK: - A note by itself

    @Test("a note is set as the chapter sets it, with its picture and its class")
    func noteByItself() throws {
        let package = try NotesBook.open()
        let href = "OEBPS/ch1.xhtml"
        let images = ArchiveImageSource(archive: package.archive)
        let parser = HTMLContentParser(
            style: ReaderStyle(), loadImage: { images.image(for: $0) },
            loadStyleSheet: { (try? package.archive.read($0)).map { data in
                var sheet = EPUBStyleSheet()
                sheet.add(css: String(decoding: data, as: UTF8.self))
                return sheet
            } },
            isLiveLink: { package.link($0, from: href) != nil })
        let chapter = try parser.parse(xhtml: package.archive.read(href), baseHref: href)

        let second = try #require(chapter.links.first { $0.href == "#n2" })
        let note = try #require(NoteFinder.note(forLink: second.ordinal, in: href, of: package))
        let result = parser.parse(elements: note.elements, in: note.document, baseHref: note.href)
        #expect(result.text.string.hasPrefix("The board met on the first Tuesday"))
        #expect(result.text.string.hasSuffix("Nobody else would sit in it."))
        let plate = (result.text.string as NSString).range(of: "\u{FFFC}")
        try #require(plate.location != NSNotFound)
        #expect(result.text.attribute(.issaImageAlt, at: plate.location, effectiveRange: nil) as? String
            == "A plan of the board's room")

        let first = try #require(chapter.links.first { $0.href == "#n1" })
        let short = try #require(NoteFinder.note(forLink: first.ordinal, in: href, of: package))
        let set = parser.parse(elements: short.elements, in: short.document, baseHref: short.href)
        #expect(set.text.string == "Forty by her own count. The board counted thirty-eight.")
        #expect(set.links.isEmpty)
    }
}

import Foundation
import Testing

@testable import IssaEPUB

@Suite("Real and simulated book pages")
struct BookPagesTests {
    // MARK: - Synthetic EPUB builder

    private static func makeEPUB(
        navExtra: String = "",
        ncxPageList: String? = nil,
        chapters: [(name: String, body: String)],
    ) throws -> EPUBPackage {
        let container = """
        <?xml version="1.0"?>
        <container version="1.0"><rootfiles>
        <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
        </rootfiles></container>
        """
        let ncxItem = ncxPageList == nil ? "" :
            #"<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>"#
        let opf = """
        <?xml version="1.0"?>
        <package version="3.0">
        <metadata><title>Sample</title></metadata>
        <manifest>
        <item id="nav" href="xhtml/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        \(ncxItem)
        \(chapters.map {
            "<item id=\"\($0.name)\" href=\"xhtml/\($0.name).xhtml\" media-type=\"application/xhtml+xml\"/>"
        }.joined(separator: "\n"))
        </manifest>
        <spine>\(chapters.map { "<itemref idref=\"\($0.name)\"/>" }.joined())</spine>
        </package>
        """
        let nav = """
        <?xml version="1.0"?>
        <html xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="toc"><ol>
        <li><a href="\(chapters[0].name).xhtml">Start</a></li>
        </ol></nav>
        \(navExtra)
        </body></html>
        """
        var entries: [ZIPBytes.Entry] = [
            .init(name: "mimetype", payload: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", payload: Data(container.utf8)),
            .init(name: "OEBPS/content.opf", payload: Data(opf.utf8)),
            .init(name: "OEBPS/xhtml/nav.xhtml", payload: Data(nav.utf8)),
        ]
        if let ncxPageList {
            let ncx = """
            <?xml version="1.0"?>
            <ncx>
            <navMap><navPoint id="n1"><navLabel><text>Start</text></navLabel><content src="xhtml/\(chapters[0].name).xhtml"/></navPoint></navMap>
            <pageList>
            <navLabel><text>Pages</text></navLabel>
            \(ncxPageList)
            </pageList>
            </ncx>
            """
            entries.append(.init(name: "OEBPS/toc.ncx", payload: Data(ncx.utf8)))
        }
        for chapter in chapters {
            let html = "<?xml version=\"1.0\"?><html><head><title>\(chapter.name)</title></head><body>\(chapter.body)</body></html>"
            entries.append(.init(name: "OEBPS/xhtml/\(chapter.name).xhtml", payload: Data(html.utf8)))
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("book-pages-\(UUID().uuidString).epub")
        try ZIPBytes.archive(entries).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try EPUBPackage.open(url: url)
    }

    private static func prose(_ chars: Int) -> String {
        let sentence = "The quick brown fox jumps over the lazy dog. "
        let repeats = max(1, (chars + sentence.count - 1) / sentence.count)
        return "<p>" + String(repeating: sentence, count: repeats).prefix(chars) + "</p>"
    }

    // MARK: - EPUB 3 Nav & EPUB 2 NCX parsing

    @Test("parses EPUB 3 nav page-list and ignores TOC")
    func parsesEPUB3NavPageList() throws {
        let navPageList = """
        <nav epub:type="page-list"><ol>
        <li><a href="ch1.xhtml#p_iv">iv</a></li>
        <li><a href="ch1.xhtml#p1">1</a></li>
        <li><a href="ch1.xhtml#p2">2</a></li>
        </ol></nav>
        """
        let pkg = try Self.makeEPUB(
            navExtra: navPageList,
            chapters: [("ch1", Self.prose(3600))],
        )
        #expect(pkg.pageList.map(\.title) == ["iv", "1", "2"])
        #expect(pkg.pageList.map(\.fragment) == ["p_iv", "p1", "p2"])
    }

    @Test("hybrid EPUB 3 with TOC in nav falls back to NCX pageList and skips Pages header")
    func hybridEPUB3ReadsNCXPageList() throws {
        let ncxTargets = """
        <pageTarget id="pt0" type="front"><navLabel><text>iii</text></navLabel><content src="xhtml/ch1.xhtml#p_iii"/></pageTarget>
        <pageTarget id="pt1" type="normal"><navLabel><text>1</text></navLabel><content src="xhtml/ch1.xhtml#p1"/></pageTarget>
        <pageTarget id="pt2" type="normal"><navLabel><text>2</text></navLabel><content src="xhtml/ch1.xhtml#p2"/></pageTarget>
        """
        let pkg = try Self.makeEPUB(
            ncxPageList: ncxTargets,
            chapters: [("ch1", Self.prose(3600))],
        )
        #expect(pkg.pageList.map(\.title) == ["iii", "1", "2"])
        #expect(!pkg.pageList.contains { $0.title == "Pages" })
    }

    // MARK: - Non-number / moved front-matter UX

    @Test("moved front matter at end of book never produces of-iv or of-6 totals")
    func movedFrontMatterNeverCorruptsTotal() throws {
        // Real-world quirk: copyright/dedication pages (iv, 4) moved to the end
        // of the spine after the final body page (5).
        let ncxTargets = """
        <pageTarget type="front"><navLabel><text>iii</text></navLabel><content src="xhtml/front.xhtml"/></pageTarget>
        <pageTarget type="normal"><navLabel><text>1</text></navLabel><content src="xhtml/ch1.xhtml#p1"/></pageTarget>
        <pageTarget type="normal"><navLabel><text>2</text></navLabel><content src="xhtml/ch1.xhtml#p2"/></pageTarget>
        <pageTarget type="normal"><navLabel><text>3</text></navLabel><content src="xhtml/ch1.xhtml#p3"/></pageTarget>
        <pageTarget type="normal"><navLabel><text>5</text></navLabel><content src="xhtml/ch1.xhtml#p5"/></pageTarget>
        <pageTarget type="front"><navLabel><text>iv</text></navLabel><content src="xhtml/back_roman.xhtml"/></pageTarget>
        <pageTarget type="normal"><navLabel><text>4</text></navLabel><content src="xhtml/back_arabic.xhtml"/></pageTarget>
        """
        let pkg = try Self.makeEPUB(
            ncxPageList: ncxTargets,
            chapters: [
                ("cover", "<p>Cover</p>"),
                ("front", Self.prose(400)),
                ("ch1", Self.prose(9000)),
                ("back_roman", Self.prose(400)),
                ("back_arabic", Self.prose(400)),
                ("preview", Self.prose(5000)),
            ],
        )
        let pages = try #require(BookPages.build(for: pkg))
        #expect(pages.source == .real)
        #expect(pages.totalPages == 5)

        // Cover before first marker -> nil (percentage fallback)
        #expect(pages.display(spineIndex: 0, screenStart: 0, screenEnd: 100, chapterLength: 100, fragmentOffset: { _ in nil }) == nil)

        // Front-matter Roman -> bare "iii", never "iii / 5"
        let frontDisplay = pages.display(spineIndex: 1, screenStart: 0, screenEnd: 400, chapterLength: 400, fragmentOffset: { _ in nil })
        #expect(frontDisplay?.footerText == "iii")
        #expect(frontDisplay?.spokenText == "Page iii")

        // Body page -> "3 / 5", never "3 / iv" or "3 / 4"
        let offsets = ["p1": 40, "p2": 2000, "p3": 4000, "p5": 7000]
        let bodyDisplay = pages.display(spineIndex: 2, screenStart: 3800, screenEnd: 4500, chapterLength: 9000, fragmentOffset: { offsets[$0] })
        #expect(bodyDisplay?.footerText == "3 / 5")
        #expect(bodyDisplay?.spokenText == "Page 3 of 5")

        // Chapter opening with marker right after heading -> picks first marker on screen ("1 / 5")
        let openingDisplay = pages.display(spineIndex: 2, screenStart: 0, screenEnd: 900, chapterLength: 9000, fragmentOffset: { offsets[$0] })
        #expect(openingDisplay?.footerText == "1 / 5")

        // Moved Roman page at back -> bare "iv"
        let backRoman = pages.display(spineIndex: 3, screenStart: 0, screenEnd: 400, chapterLength: 400, fragmentOffset: { _ in nil })
        #expect(backRoman?.footerText == "iv")

        // Moved Arabic page at back -> "4 / 5"
        let backArabic = pages.display(spineIndex: 4, screenStart: 0, screenEnd: 400, chapterLength: 400, fragmentOffset: { _ in nil })
        #expect(backArabic?.footerText == "4 / 5")

        // Unnumbered bonus preview after last marked spine -> nil (percentage fallback)
        #expect(pages.display(spineIndex: 5, screenStart: 0, screenEnd: 1000, chapterLength: 5000, fragmentOffset: { _ in nil }) == nil)
    }

    @Test("stacked blank-page markers at one spot collapse to the last one")
    func stackedMarkersCollapseToLast() throws {
        let navPageList = """
        <nav epub:type="page-list"><ol>
        <li><a href="ch1.xhtml#p1">1</a></li>
        <li><a href="ch1.xhtml#p2">2</a></li>
        <li><a href="ch1.xhtml#p3">3</a></li>
        </ol></nav>
        """
        let pkg = try Self.makeEPUB(navExtra: navPageList, chapters: [("ch1", Self.prose(5400))])
        let pages = try #require(BookPages.build(for: pkg))
        // p1 and p2 share offset 0 (blank page 1); p3 starts later.
        let offsets = ["p1": 0, "p2": 0, "p3": 2000]
        let first = pages.display(spineIndex: 0, screenStart: 0, screenEnd: 900, chapterLength: 5400, fragmentOffset: { offsets[$0] })
        #expect(first?.footerText == "2 / 3")
    }

    @Test("cleans decorated publisher labels without breaking titled labels")
    func cleansDecoratedLabels() {
        #expect(BookPages.cleanLabel("[Pg 12]") == "12")
        #expect(BookPages.cleanLabel("{xiv}") == "xiv")
        #expect(BookPages.cleanLabel("p. 5") == "5")
        #expect(BookPages.cleanLabel("Page i") == "i")
        #expect(BookPages.cleanLabel("Cover Page") == "Cover Page")
        #expect(BookPages.cleanLabel("-12") == "-12")
    }

    // MARK: - Validity & simulated fallback

    @Test("stub closing-excerpt page list falls back to simulated pages")
    func stubPageListFallsBackToSimulated() throws {
        let ncxTargets = """
        <pageTarget type="normal"><navLabel><text>1</text></navLabel><content src="xhtml/preview.xhtml#p1"/></pageTarget>
        <pageTarget type="normal"><navLabel><text>2</text></navLabel><content src="xhtml/preview.xhtml#p2"/></pageTarget>
        """
        let pkg = try Self.makeEPUB(
            ncxPageList: ncxTargets,
            chapters: [
                ("ch1", Self.prose(20000)),
                ("preview", Self.prose(1000)),
            ],
        )
        let pages = try #require(BookPages.build(for: pkg))
        #expect(pages.source == .simulated)
        #expect(pages.totalPages >= 11)
    }

    @Test("read-along span markup does not inflate simulated page counts")
    func readalongMarkupDoesNotInflateSimulatedPages() throws {
        let plain = "<p>" + String(repeating: "Hello world again. ", count: 200) + "</p>"
        let aligned = "<p>" + String(repeating: "<span id=\"sentence-000123\">Hello world again. </span>", count: 200) + "</p>"

        let plainLen = BookPages.visibleTextLength(of: Data(plain.utf8))
        let alignedLen = BookPages.visibleTextLength(of: Data(aligned.utf8))
        #expect(plainLen == alignedLen)
    }

    @Test("simulated Go to Page round-trips back to the requested page number")
    func simulatedGoToPageRoundTrips() throws {
        let pkg = try Self.makeEPUB(chapters: [
            ("ch1", Self.prose(5400)),
            ("ch2", Self.prose(5400)),
        ])
        let pages = try #require(BookPages.build(for: pkg))
        #expect(pages.source == .simulated)
        #expect(pages.totalPages == 6)

        for requested in 1 ... pages.totalPages {
            let target = try #require(pages.target(for: "\(requested)"))
            guard case let .progression(spineIndex, progression) = target else {
                Issue.record("expected progression target")
                return
            }
            let chapterLen = 5400
            let start = Int(progression * Double(chapterLen))
            let end = min(chapterLen, start + 900)
            let shown = pages.display(
                spineIndex: spineIndex,
                screenStart: start,
                screenEnd: end,
                chapterLength: chapterLen,
                fragmentOffset: { _ in nil },
            )
            #expect(shown?.footerText == "\(requested) / \(pages.totalPages)")
        }
    }

    @Test("real Go to Page matches Roman labels and skipped blank Arabic pages")
    func realGoToPageHandlesRomanAndSkipped() throws {
        let navPageList = """
        <nav epub:type="page-list"><ol>
        <li><a href="front.xhtml#p_iv">iv</a></li>
        <li><a href="ch1.xhtml#p1">1</a></li>
        <li><a href="ch1.xhtml#p2">2</a></li>
        <li><a href="ch1.xhtml#p4">4</a></li>
        </ol></nav>
        """
        let pkg = try Self.makeEPUB(
            navExtra: navPageList,
            chapters: [("front", Self.prose(400)), ("ch1", Self.prose(7200))],
        )
        let pages = try #require(BookPages.build(for: pkg))
        #expect(pages.target(for: "IV") == .fragment(spineIndex: 0, fragment: "p_iv"))
        #expect(pages.target(for: "p. 2") == .fragment(spineIndex: 1, fragment: "p2"))
        // Page 3 was skipped (blank in print) -> lands on nearest lower page (2).
        #expect(pages.target(for: "3") == .fragment(spineIndex: 1, fragment: "p2"))
        #expect(pages.target(for: "999") == nil)
    }

    @Test("a page's label is a number in either numeral system, and a word that shares its letters is not")
    func numberLikeLabels() {
        for label in ["1", "61", "iv", "XIV", "xcix", "MCMXII"] { #expect(BookPages.isNumberLike(label), "\(label)") }
        for label in ["", "0", "Civil", "iiii", "cover", "12a", "p. 4"] { #expect(!BookPages.isNumberLike(label), "\(label)") }
    }

    @Test("image-only book builds no simulated pages")
    func imageOnlyBookBuildsNoPages() throws {
        let pkg = try Self.makeEPUB(chapters: [("p1", "<img src=\"cover.jpg\"/>")])
        #expect(BookPages.build(for: pkg) == nil)
    }
}

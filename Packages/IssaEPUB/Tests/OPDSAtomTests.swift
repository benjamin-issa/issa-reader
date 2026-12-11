import Foundation
import IssaCore
import Testing

@testable import IssaEPUB

/// The hand-written catalog in `Fixtures/opds`, as the tests and
/// `Tools/opds-fixture-server.py` both read it.
enum OPDSFixture {
    /// Where the fixture catalog is taken to be served from.
    static let base = URL(string: "https://catalog.example.org/opds/")!

    static func data(_ name: String) throws -> Data {
        let parts = name.split(separator: ".")
        let url = try #require(Bundle.module.url(
            forResource: "Fixtures/opds/\(parts[0])", withExtension: String(parts[1])))
        return try Data(contentsOf: url)
    }

    /// A fixture feed, read as if served from `base` under its own name.
    static func atom(_ name: String) throws -> OPDSFeed {
        try OPDSAtom.feed(from: data(name), url: base.appending(path: name))
    }
}

@Suite("Reading an OPDS 1.2 catalog")
struct OPDSAtomTests {
    // MARK: - A navigation feed

    @Test("the first page is its title, its folders, and where to search")
    func rootFeed() throws {
        let feed = try OPDSFixture.atom("root.xml")
        #expect(feed.title == "Maple Street Library")
        #expect(feed.kind == .navigation)
        #expect(feed.entries.map(\.title) == ["All Books", "New Arrivals", "Shelves"])
        #expect(feed.start?.absoluteString == "https://catalog.example.org/opds/root.xml")
        #expect(feed.next == nil)
        #expect(feed.up == nil)
        #expect(feed.search == .description(URL(string: "https://catalog.example.org/opds/opensearch.xml")!))
    }

    /// The three ways the fixture's folders say where they lead: a
    /// subsection, a sort relation with a relative address, and a link with
    /// no relation at all.
    @Test("a folder leads where its link says, however it says it")
    func navigationTargets() throws {
        let feed = try OPDSFixture.atom("root.xml")
        let targets = feed.entries.map { entry -> String? in
            if case let .navigation(url) = entry.content { return url.absoluteString }
            return nil
        }
        #expect(targets == [
            "https://catalog.example.org/opds/acquisition.xml",
            "https://catalog.example.org/opds/paged-1.xml",
            "https://catalog.example.org/opds/shelves.xml",
        ])
        #expect(feed.entries[0].summary == "Every book in the library, by title.")
        #expect(feed.entries.allSatisfy { !$0.isPublication && $0.download == nil })
    }

    @Test("a page below the first says where up is")
    func upLink() throws {
        let feed = try OPDSFixture.atom("shelves.xml")
        #expect(feed.up?.absoluteString == "https://catalog.example.org/opds/root.xml")
        #expect(feed.entries.map(\.title) == ["Adventure", "Gothic"])
    }

    // MARK: - An acquisition feed

    @Test("a page of books is an acquisition feed, with a search address of its own")
    func acquisitionFeed() throws {
        let feed = try OPDSFixture.atom("acquisition.xml")
        #expect(feed.title == "All Books")
        #expect(feed.kind == .acquisition)
        #expect(feed.entries.count == 6)
        #expect(feed.entries.allSatisfy { $0.isPublication })
        #expect(feed.up?.absoluteString == "https://catalog.example.org/opds/root.xml")
        #expect(feed.search == .template(
            "search?q={searchTerms}", base: URL(string: "https://catalog.example.org/opds/acquisition.xml")!))
    }

    @Test("a book is its id, title, authors, plain-text summary and pictures")
    func bookFields() throws {
        let feed = try OPDSFixture.atom("acquisition.xml")
        let alice = try #require(feed.entries.first)
        #expect(alice.id == "urn:maple:book:alice")
        #expect(alice.title == "Alice's Adventures in Wonderland")
        #expect(alice.authors == ["Lewis Carroll"])
        #expect(alice.summary == "Alice follows a white rabbit down a hole & into Wonderland.\n\nFirst published in 1865.")
        #expect(alice.cover?.absoluteString == "https://catalog.example.org/opds/covers/alice.png")
        #expect(alice.thumbnail?.absoluteString == "https://catalog.example.org/opds/covers/alice-thumb.png")
        #expect(alice.listImage == alice.thumbnail)

        let lighthouse = try #require(feed.entries.last)
        #expect(lighthouse.authors == ["A. Fixture", "B. Fixture"])
        #expect(lighthouse.byline == "A. Fixture, B. Fixture")
        #expect(lighthouse.summary == nil)
        #expect(lighthouse.cover == nil)
    }

    /// `content type="xhtml"` arrives as elements; its paragraphs must not
    /// run together.
    @Test("an XHTML summary keeps its paragraphs")
    func xhtmlSummary() throws {
        let feed = try OPDSFixture.atom("acquisition.xml")
        let book = try #require(feed.entries.first { $0.id == "urn:maple:book:time-machine" })
        #expect(book.summary == "A Victorian inventor travels to the year 802,701.\n\nHe finds the Eloi and the Morlocks.")
        // A root-relative cover among relative ones.
        #expect(book.cover?.absoluteString == "https://catalog.example.org/opds/covers/time-machine.png")
        #expect(book.listImage == book.cover)
    }

    // MARK: - The format rule

    /// By identity, entry by entry: which books can be downloaded and through
    /// which link, and which are "Not supported".
    @Test("only an EPUB offered outright can be downloaded")
    func formatRule() throws {
        let feed = try OPDSFixture.atom("acquisition.xml")
        let downloads = Dictionary(uniqueKeysWithValues: feed.entries.map {
            ($0.id, $0.download?.url.absoluteString)
        })
        #expect(downloads == [
            // An EPUB beside a PDF: the EPUB is taken.
            "urn:maple:book:alice": "https://catalog.example.org/opds/books/alice.epub",
            // The plain acquisition relation, and a type with a parameter.
            "urn:maple:book:time-machine": "https://catalog.example.org/opds/books/time-machine.epub",
            // A PDF alone.
            "urn:maple:book:dracula": nil,
            // An EPUB, but only lent.
            "urn:maple:book:peter-and-wendy": nil,
            // kepub and MOBI.
            "urn:maple:book:frankenstein": nil,
            // Sold, with a sample: neither is the book.
            "urn:maple:book:lighthouse": nil,
        ])
    }

    @Test("every way a catalog offers a book is kept, with its type, relation and size")
    func acquisitionLinks() throws {
        let feed = try OPDSFixture.atom("acquisition.xml")
        guard case let .publication(links) = feed.entries[0].content else {
            Issue.record("Alice is not a book")
            return
        }
        #expect(links.map(\.type) == ["application/epub+zip", "application/pdf"])
        #expect(links.map(\.rel) == [OPDSAcquisitionLink.openAccess, OPDSAcquisitionLink.openAccess])
        #expect(links.map(\.size) == [189_231, nil])

        guard case let .publication(sold) = try #require(feed.entries.last).content else {
            Issue.record("The Lighthouse Book is not a book")
            return
        }
        #expect(sold.map(\.rel) == [
            "http://opds-spec.org/acquisition/buy", "http://opds-spec.org/acquisition/sample",
        ])
        // The shop is on another host; the address is kept as written.
        #expect(sold[0].url.absoluteString == "https://shop.example.org/buy/lighthouse")
    }

    // MARK: - Pages

    @Test("a paged feed names its next page, and the last page names none")
    func paging() throws {
        let first = try OPDSFixture.atom("paged-1.xml")
        #expect(first.next?.absoluteString == "https://catalog.example.org/opds/paged-2.xml")
        #expect(first.entries.map(\.id) == ["urn:maple:book:alice", "urn:maple:book:dracula"])

        let second = try OPDSFixture.atom("paged-2.xml")
        #expect(second.next == nil)
        #expect(second.entries.map(\.id) == ["urn:maple:book:time-machine", "urn:maple:book:peter-and-wendy"])
    }

    // MARK: - Relative links

    @Test("links are read against the address the feed was served from")
    func relativeLinks() throws {
        let data = try OPDSFixture.data("acquisition.xml")
        let elsewhere = try OPDSAtom.feed(
            from: data, url: URL(string: "http://192.168.1.10:8080/library/opds/acquisition.xml?key=abc")!)
        let alice = try #require(elsewhere.entries.first)
        #expect(alice.download?.url.absoluteString == "http://192.168.1.10:8080/library/opds/books/alice.epub")
        #expect(alice.cover?.absoluteString == "http://192.168.1.10:8080/library/opds/covers/alice.png")
        #expect(elsewhere.start?.absoluteString == "http://192.168.1.10:8080/opds/root.xml")
    }

    @Test("xml:base moves the address a feed's and an entry's links are read against")
    func xmlBase() throws {
        let xml = """
            <feed xmlns="http://www.w3.org/2005/Atom" xml:base="https://mirror.example.org/catalog/">
              <title>Mirror</title>
              <link rel="next" href="page2.xml"/>
              <entry xml:base="shelf/">
                <id>a</id><title>A</title>
                <link rel="http://opds-spec.org/acquisition" href="a.epub" type="application/epub+zip"/>
              </entry>
            </feed>
            """
        let feed = try OPDSAtom.feed(from: Data(xml.utf8), url: OPDSFixture.base)
        #expect(feed.next?.absoluteString == "https://mirror.example.org/catalog/page2.xml")
        #expect(feed.entries.first?.download?.url.absoluteString == "https://mirror.example.org/catalog/shelf/a.epub")
    }

    // MARK: - A sloppy feed

    @Test("a careless feed is read for what it has, and never fails")
    func sloppyFeed() throws {
        let feed = try OPDSFixture.atom("sloppy.xml")
        #expect(feed.title.isEmpty)
        #expect(feed.kind == .acquisition)
        #expect(feed.next?.absoluteString == "https://catalog.example.org/opds/sloppy.xml?page=2")
        // A description at a `javascript:` address is no search at all.
        #expect(feed.search == nil)
        #expect(feed.entries.map(\.title) == [
            "A Folder With Spaces",
            "Untitled",
            "Kept: first of two with one id",
            "Kept as a book with no way to get it",
            "Type in capitals",
        ])
    }

    @Test("an entry with no id is known by the address it points at")
    func missingIDs() throws {
        let feed = try OPDSFixture.atom("sloppy.xml")
        #expect(feed.entries[0].id == "https://catalog.example.org/opds/folder/one")
        #expect(feed.entries[0].content == .navigation(URL(string: "https://catalog.example.org/opds/folder/one")!))
        #expect(feed.entries[1].id == "https://catalog.example.org/opds/books/untitled.epub")
        #expect(feed.entries[1].download != nil)
        #expect(Set(feed.entries.map(\.id)).count == feed.entries.count, "ids are unique within a page")
    }

    @Test("markup, scripts and entities in a feed's text come out as plain text")
    func hostileText() throws {
        let feed = try OPDSFixture.atom("sloppy.xml")
        let entry = try #require(feed.entries.first { $0.id == "dup" })
        #expect(entry.summary == "Café & crème — 2 < 3\nSecond line")
        #expect(entry.authors == ["Mary Shelley"])
    }

    @Test("links that are not web addresses are dropped, and a link with no type is not an EPUB")
    func hostileLinks() throws {
        let feed = try OPDSFixture.atom("sloppy.xml")
        let entry = try #require(feed.entries.first { $0.id == "dup" })
        #expect(entry.cover == nil, "a data: cover is not fetched")
        #expect(entry.thumbnail == nil, "nor a javascript: one")
        // An acquisition link that only looks like an EPUB by its file name.
        #expect(entry.isPublication)
        #expect(entry.download == nil)

        let unreachable = try #require(feed.entries.first { $0.id == "bad-scheme" })
        #expect(unreachable.content == .publication([]), "file: and ftp: links are not kept")
        #expect(unreachable.download == nil)

        let upper = try #require(feed.entries.first { $0.id == "upper" })
        #expect(upper.download?.url.absoluteString == "HTTP://Books.Example.ORG/Upper.EPUB")
    }

    @Test("a page is cut off at the most entries a list will take")
    func entryCap() throws {
        let entries = (0 ..< OPDSAtom.maximumEntries + 50).map {
            "<entry><id>e\($0)</id><title>T</title><link href=\"f/\($0)\"/></entry>"
        }.joined()
        let xml = "<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>Big</title>\(entries)</feed>"
        let feed = try OPDSAtom.feed(from: Data(xml.utf8), url: OPDSFixture.base)
        #expect(feed.entries.count == OPDSAtom.maximumEntries)
    }

    @Test("very long text is cut to a length a row can draw")
    func textCaps() throws {
        let long = String(repeating: "word ", count: 5000)
        let xml = """
            <feed xmlns="http://www.w3.org/2005/Atom"><title>\(long)</title>
            <entry><id>a</id><title>\(long)</title><summary>\(long)</summary><link href="x"/></entry></feed>
            """
        let feed = try OPDSAtom.feed(from: Data(xml.utf8), url: OPDSFixture.base)
        #expect(feed.title.count <= OPDSText.lineLimit + 1)
        let entry = try #require(feed.entries.first)
        #expect(entry.title.count <= OPDSText.lineLimit + 1)
        #expect((entry.summary ?? "").count <= OPDSText.summaryLimit + 1)
    }

    // MARK: - What a server writes around the feed

    @Test("blank lines or a byte-order mark before the declaration are not a reason to refuse a feed")
    func leadingWhitespace() throws {
        let titles = ["Alice's Adventures in Wonderland", "The Time Machine"]
        #expect(try OPDSFixture.atom("leading-whitespace.xml").entries.map(\.title) == titles)

        // The same blank lines behind a byte-order mark, and in front of one,
        // through the reader the apps hand to the client.
        let body = try OPDSFixture.data("leading-whitespace.xml")
        let mark = Data([0xEF, 0xBB, 0xBF])
        for variant in [mark + body, Data("\r\n".utf8) + mark + body] {
            let feed = try OPDSDocuments().feed(
                from: variant, contentType: "text/xml", url: OPDSFixture.base.appending(path: "leading-whitespace.xml"))
            #expect(feed.entries.map(\.title) == titles)
        }
    }

    @Test("HTML's named entities written bare in a feed are read as the characters they name")
    func htmlEntities() throws {
        let feed = try OPDSFixture.atom("html-entities.xml")
        #expect(feed.entries.map(\.title) == ["Alice's Adventures in Wonderland", "The Time Machine"])
        #expect(feed.entries.first?.summary == "Read aloud at the Café Royal.")
    }

    @Test("an OpenSearch description is read past blank lines, a byte-order mark and HTML entities")
    func openSearchForgiven() {
        let xml = "\n\u{FEFF}" + """
            <?xml version="1.0" encoding="UTF-8"?>
            <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
              <ShortName>Caf&eacute;&nbsp;Books</ShortName>
              <Url type="application/atom+xml;profile=opds-catalog" template="https://books.example.org/s/{searchTerms}"/>
            </OpenSearchDescription>
            """
        #expect(OpenSearchDescription.template(from: Data(xml.utf8)) == "https://books.example.org/s/{searchTerms}")
    }

    // MARK: - What is not a feed

    @Test("a web page, an empty body and another XML document are not a catalog")
    func notAFeed() {
        let bodies = [
            "<!DOCTYPE html><html><body><p>Sign in</p></body></html>",
            "",
            "<rss version=\"2.0\"><channel><title>News</title></channel></rss>",
            "<entry xmlns=\"http://www.w3.org/2005/Atom\"><title>One entry</title></entry>",
            "<feed><entry>",
        ]
        for body in bodies {
            #expect(throws: OPDSError.notACatalog) {
                try OPDSAtom.feed(from: Data(body.utf8), url: OPDSFixture.base)
            }
        }
    }

    /// The XML reader's own depth limit, reached through a feed.
    @Test("a feed nested deeper than any feed is refused, not walked")
    func depthBomb() {
        let depth = 5000
        let xml = "<feed>" + String(repeating: "<a>", count: depth) + String(repeating: "</a>", count: depth) + "</feed>"
        #expect(throws: OPDSError.notACatalog) {
            try OPDSAtom.feed(from: Data(xml.utf8), url: OPDSFixture.base)
        }
    }

    // MARK: - OpenSearch

    @Test("an OpenSearch description gives the catalog's own template, not the web page's")
    func openSearch() throws {
        let template = OpenSearchDescription.template(from: try OPDSFixture.data("opensearch.xml"))
        #expect(template == "/opds/search?q={searchTerms}&page={startPage?}")
    }

    @Test("a description with no catalog results offers no search")
    func openSearchWithoutCatalog() {
        let html = """
            <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
              <Url type="text/html" template="https://www.example.org/?q={searchTerms}"/>
              <Url type="application/atom+xml" template="https://www.example.org/feed"/>
            </OpenSearchDescription>
            """
        #expect(OpenSearchDescription.template(from: Data(html.utf8)) == nil)
        #expect(OpenSearchDescription.template(from: Data("<html/>".utf8)) == nil)
        #expect(OpenSearchDescription.template(from: Data()) == nil)
    }

    @Test("a plain Atom template is taken when it is all a description offers")
    func openSearchPlainAtom() {
        let xml = """
            <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
              <Url type="application/atom+xml" template="https://books.example.org/s/{searchTerms}"/>
            </OpenSearchDescription>
            """
        #expect(OpenSearchDescription.template(from: Data(xml.utf8)) == "https://books.example.org/s/{searchTerms}")
    }
}

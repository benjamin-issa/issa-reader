import Foundation
import IssaCore
import Testing

@testable import IssaEPUB

@Suite("Reading an OPDS 2.0 catalog")
struct OPDS2Tests {
    private static let url = URL(string: "https://catalog.example.org/opds2/home.json")!

    private func fixture() throws -> OPDSFeed {
        try OPDS2.feed(from: OPDSFixture.data("opds2.json"), url: Self.url)
    }

    @Test("a JSON page reads into the same feed an Atom page does")
    func feed() throws {
        let feed = try fixture()
        #expect(feed.title == "Maple Street Library")
        #expect(feed.kind == .acquisition)
        #expect(feed.next?.absoluteString == "https://catalog.example.org/opds2/home.json?page=2")
        #expect(feed.start?.absoluteString == "https://catalog.example.org/opds2/home.json")
        #expect(feed.search == .template("/opds2/search{?query}", base: Self.url))
    }

    @Test("places come first, then books, then each group under its heading")
    func entriesAndGroups() throws {
        let feed = try fixture()
        #expect(feed.entries.map(\.title) == [
            "New Arrivals", "Shelves",
            "Alice's Adventures in Wonderland", "Dracula",
            "The Time Machine", "Peter and Wendy", "Authors",
        ])
        #expect(feed.entries.map(\.group) == [nil, nil, nil, nil, "Staff Picks", "Staff Picks", "Browse"])
        #expect(feed.entries[0].content == .navigation(URL(string: "https://catalog.example.org/opds2/new.json")!))
        #expect(feed.entries[1].content == .navigation(URL(string: "https://catalog.example.org/opds2/shelves.json")!))
        #expect(feed.entries[6].content == .navigation(URL(string: "https://catalog.example.org/opds2/authors.json")!))
    }

    @Test("a book's fields are read from every shape the format allows")
    func publications() throws {
        let feed = try fixture()
        let alice = feed.entries[2]
        #expect(alice.id == "urn:maple:book:alice")
        #expect(alice.authors == ["Lewis Carroll"])
        #expect(alice.summary == "Alice follows a white rabbit down a hole.")
        // By width: the widest is the cover, the narrowest the thumbnail.
        #expect(alice.cover?.absoluteString == "https://catalog.example.org/opds2/covers/alice.png")
        #expect(alice.thumbnail?.absoluteString == "https://catalog.example.org/opds2/covers/alice-thumb.png")

        let dracula = feed.entries[3]
        #expect(dracula.title == "Dracula", "a language map gives its English")
        #expect(dracula.authors == ["Bram Stoker"])
        #expect(dracula.cover?.absoluteString == "https://catalog.example.org/opds2/covers/dracula.png")
        #expect(dracula.thumbnail == nil)

        #expect(feed.entries[4].authors == ["H. G. Wells", "A. Fixture"])
        #expect(feed.entries[5].authors == ["J. M. Barrie"])
        // No identifier: known by the address its file is at.
        #expect(feed.entries[5].id == "https://catalog.example.org/opds2/borrow/peter-and-wendy")
    }

    @Test("the format rule is the same one: an EPUB offered outright")
    func formatRule() throws {
        let feed = try fixture()
        let downloads = feed.entries.filter(\.isPublication).map { $0.download?.url.absoluteString }
        #expect(downloads == [
            "https://catalog.example.org/opds2/books/alice.epub",
            nil,
            "https://catalog.example.org/opds2/books/time-machine.epub",
            nil,
        ])
    }

    @Test("JSON that is not a catalog page is refused")
    func notAFeed() {
        let bodies = [
            #"{"error": "not found"}"#,
            #"{"metadata": {"title": "No collections"}}"#,
            #"[1, 2, 3]"#,
            #"{"metadata": "wrong shape", "links": []}"#,
            "{",
        ]
        for body in bodies {
            #expect(throws: OPDSError.notACatalog) {
                try OPDS2.feed(from: Data(body.utf8), url: Self.url)
            }
        }
    }

    @Test("fields in a shape nobody expected lose the field, not the page")
    func wrongShapes() throws {
        let json = """
            {"metadata": {"title": 7},
             "links": [{"rel": 3, "href": "next.json"}, "junk", {"rel": "next"}, {"rel": "next", "href": "javascript:alert(1)"}],
             "navigation": [{"title": "No address"}, {"href": "ok.json"}],
             "publications": [
               {"metadata": {"author": 12}, "links": "nope"},
               {"metadata": {"title": "Kept", "author": [null, 4, "A. Fixture"]},
                "links": [{"rel": "http://opds-spec.org/acquisition", "href": "kept.epub", "type": "application/epub+zip"}],
                "images": [{"href": "data:image/png;base64,AA=="}]}
             ]}
            """
        let feed = try OPDS2.feed(from: Data(json.utf8), url: Self.url)
        #expect(feed.title.isEmpty)
        #expect(feed.next == nil)
        #expect(feed.entries.map(\.title) == ["Untitled", "Kept"])
        #expect(feed.entries[0].content == .navigation(URL(string: "https://catalog.example.org/opds2/ok.json")!))
        #expect(feed.entries[1].authors == ["A. Fixture"])
        #expect(feed.entries[1].cover == nil)
        #expect(feed.entries[1].download?.url.absoluteString == "https://catalog.example.org/opds2/kept.epub")
    }
}

@Suite("Telling a catalog's documents apart")
struct OPDSDocumentsTests {
    private let documents = OPDSDocuments()
    private static let url = URL(string: "https://catalog.example.org/opds/root.xml")!

    @Test("the first byte decides, whatever the server called it")
    func sniffing() throws {
        let atom = try OPDSFixture.data("root.xml")
        let json = try OPDSFixture.data("opds2.json")
        // Named right, named wrong, and not named at all.
        for type in ["application/atom+xml;profile=opds-catalog", "text/plain", "application/json", nil] {
            #expect(try documents.feed(from: atom, contentType: type, url: Self.url).entries.count == 3)
            #expect(try documents.feed(from: json, contentType: type, url: Self.url).entries.count == 7)
        }
    }

    @Test("a byte-order mark and leading space do not hide what a document is")
    func leadingBytes() throws {
        let atom = Data([0xEF, 0xBB, 0xBF]) + Data("\n  ".utf8) + (try OPDSFixture.data("opds2.json"))
        #expect(OPDSDocuments.format(of: atom, contentType: nil) == .json)
        #expect(OPDSDocuments.format(of: Data("  \r\n<feed/>".utf8), contentType: "application/json") == .atom)
        #expect(OPDSDocuments.format(of: Data(), contentType: "application/opds+json") == .json)
        #expect(OPDSDocuments.format(of: Data(), contentType: "text/xml") == .atom)
        #expect(OPDSDocuments.format(of: Data("hello".utf8), contentType: "text/plain") == nil)
    }

    @Test("what is neither is not a catalog")
    func neither() {
        for body in ["Not Found", "", "<html><body>Sign in</body></html>", #"{"message": "Unauthorized"}"#] {
            #expect(throws: OPDSError.notACatalog) {
                try documents.feed(from: Data(body.utf8), contentType: "text/html", url: Self.url)
            }
        }
    }

    @Test("the search template comes from the description the client was handed")
    func searchTemplate() throws {
        let description = try OPDSFixture.data("opensearch.xml")
        #expect(documents.searchTemplate(fromDescription: description)
            == "/opds/search?q={searchTerms}&page={startPage?}")
    }
}

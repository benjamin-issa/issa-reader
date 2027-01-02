import Foundation
import IssaCore
import Testing

@testable import IssaEPUB
@testable import IssaRender

/// Where the app says a character is in a chapter's file, against where
/// Storyteller 3.0 says it is.
///
/// The numbers in `Fixtures/parity-source` are the server's:
/// `Tools/scripts/make-source-offset-fixtures.mjs` writes them with its counting
/// rule and its XML library. `SourceOffsetTest` reads the same files on Android.
@Suite("Where a drawn character is in the chapter's file")
struct SourceOffsetTests {
    struct Word: Decodable {
        let at: Int
        let word: String
    }

    struct Chapter: Decodable {
        let spineIndex: Int
        let href: String
        let length: Int
        let places: [String: Int]
        let words: [Word]
    }

    struct Book: Decodable {
        let epub: String
        let chapters: [Chapter]
    }

    static func books() throws -> [(name: String, book: Book)] {
        let folder = ParityGoldenTests.repoRoot
            .appending(path: "Packages/IssaRender/Tests/Fixtures/parity-source", directoryHint: .isDirectory)
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { ($0.deletingPathExtension().lastPathComponent,
                    try JSONDecoder().decode(Book.self, from: Data(contentsOf: $0))) }
    }

    @Test("every fixture chapter agrees with the server on where its words are")
    func wordsAreWhereTheServerSays() throws {
        var checked = 0
        for (name, book) in try Self.books() {
            let package = try ParityGoldenTests.open(book.epub)
            let images = ArchiveImageSource(archive: package.archive)
            for chapter in book.chapters {
                let drawn = try HTMLContentParser(style: ReaderStyle(), loadImage: { images.image(for: $0) })
                    .parse(xhtml: package.archive.read(chapter.href), baseHref: chapter.href)
                let text = drawn.text.string as NSString
                if text.length > 0 {
                    let end = try #require(drawn.offsets.source(at: text.length))
                    #expect(end <= chapter.length, "\(name) \(chapter.href) runs past its file")
                }
                for word in chapter.words {
                    checked += 1
                    let here = try #require(drawn.offsets.text(at: word.at), "\(name) \(chapter.href) \(word.at)")
                    #expect(text.substring(from: here).hasPrefix(word.word),
                            "\(name) \(chapter.href): \(word.word) at \(word.at), drawn at \(here)")
                    #expect(drawn.offsets.source(at: here) == word.at, "\(name) \(chapter.href): \(word.word)")
                }
                for (id, at) in chapter.places {
                    guard let range = drawn.fragmentRanges[id], range.length > 0 else { continue }
                    #expect(drawn.offsets.source(at: range.location) == at, "\(name) \(chapter.href) #\(id)")
                }
            }
        }
        #expect(checked > 500, "only \(checked) words were checked")
    }

    private func chapter(_ body: String) throws -> HTMLContentParser.Result {
        try HTMLContentParser(style: ReaderStyle()).parse(
            xhtml: Data("""
                <html xmlns="http://www.w3.org/1999/xhtml"><head><title>T</title></head><body>\(body)</body></html>
                """.utf8),
            baseHref: "ch.xhtml")
    }

    @Test("every drawn character goes to the file and comes back")
    func roundTrip() throws {
        let drawn = try chapter("""

              <h1 id="a">One</h1>
              <p>Two  <b> three</b><br/>four<img src="x"/> &nbsp;five</p>
              <script>var x = 1</script>
              <p/>
              <pre>six
              seven</pre>
              <p>\u{1F600} eight</p>

            """)
        let text = drawn.text.string as NSString
        for index in 0 ..< text.length where text.character(at: index) != 10 {
            let at = try #require(drawn.offsets.source(at: index))
            #expect(drawn.offsets.text(at: at) == index, "\(text.substring(from: index))")
        }
    }

    @Test("indentation goes to the next word, and a place past the end nowhere")
    func indentation() throws {
        let drawn = try chapter("\n      <p>One</p>\n      <p>Two</p>\n")
        #expect(drawn.text.string == "One\nTwo")
        #expect(drawn.offsets.text(at: 0) == 0)
        #expect(drawn.offsets.text(at: 7) == 0)
        #expect(drawn.offsets.source(at: 0) == 7)
        // Between the two, in the file's indentation.
        #expect(drawn.offsets.text(at: 13) == 4)
        #expect(drawn.offsets.source(at: 4) == 17)
        #expect(drawn.offsets.text(at: 999) == nil)
        #expect(drawn.offsets.text(at: -1) == nil)
        #expect(TextOffsetMap().text(at: 0) == nil)
        #expect(TextOffsetMap().source(at: 0) == nil)
    }

    /// A place Storyteller worked out lands on its own word, and this app's own
    /// where it always did.
    @Test("a place from the server and a place from here are told apart")
    func toldApart() throws {
        let drawn = try chapter(
            (1 ... 40).map { "\n        <p>Paragraph \($0) says what it has to say.</p>" }.joined())
        let wanted = (drawn.text.string as NSString).range(of: "Paragraph 31 ").location
        let inFile = try #require(drawn.offsets.source(at: wanted))
        try #require(inFile > wanted + 200, "the two counts are the same, so this proves nothing")

        func land(_ locations: String, _ rest: String = "") throws -> Int? {
            let json = """
                {"href":"ch.xhtml","type":"application/xhtml+xml","locations":{"progression":0.1,\(locations)}\(rest)}
                """
            return LocatorAnchoring.characterOffset(
                for: try JSONDecoder().decode(ReadiumLocator.self, from: Data(json.utf8)),
                in: drawn.text.string, fragmentRanges: drawn.fragmentRanges, offsets: drawn.offsets)
        }
        #expect(try land(#""charOffset":\#(inFile),"cssSelector":":nth-child(2)""#) == wanted)
        // 1.14.0's own, which said where it was on the page under that name.
        #expect(try land(#""charOffset":\#(wanted)"#, #","text":{"highlight":"gone"}"#) == wanted)
        #expect(try land(
            #""charOffset":\#(inFile),"textOffset":\#(wanted)"#, #","text":{"highlight":"gone"}"#) == wanted)
    }
}

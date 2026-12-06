import Foundation
import Testing

@testable import IssaCore

/// A book's `fileSize` is an `Int?`, and on the Watches that run `arm64_32`
/// an `Int` stops at 2 GB. A size past that used to fail the decode, and with
/// it the format, the book and the catalogue refresh.
///
/// These run on a Mac, where an `Int` holds every size there is. They pin
/// what is the same at any width: the wire shape, and that the number is read
/// at 64 bits and narrowed afterwards by a conversion that answers nil. The
/// narrowing itself is exercised at `Int32`, which is what a 32-bit `Int` is.
/// What only a 32-bit run could add is the sight of `book.readaloud?.fileSize`
/// coming back nil for such a book while the book itself decodes.
@Suite("A size too large for the device's Int")
struct PlatformByteCountTests {
    /// 3 GiB: a long read-along, and one more than a 32-bit `Int` can hold.
    static let large: Int64 = 3 * 1024 * 1024 * 1024

    /// The captured library, with one book's file made that large. The
    /// library is 2.14.21's, whose books are text alone, so the file is an
    /// ebook's; the three formats hold a size the same way (`everyHolder`).
    static func libraryWithALargeBook() throws -> (data: Data, uuid: String) {
        let captured = try JSONSerialization.jsonObject(with: BookDecodingTests.fixture("books"))
        var books = try #require(captured as? [[String: Any]])
        let index = try #require(books.firstIndex { $0["ebook"] is [String: Any] })
        var ebook = try #require(books[index]["ebook"] as? [String: Any])
        ebook["fileSize"] = NSNumber(value: large)
        books[index]["ebook"] = ebook
        let uuid = try #require(books[index]["uuid"] as? String)
        return (try JSONSerialization.data(withJSONObject: books), uuid)
    }

    @Test("a book with a 3 GiB file decodes, and so does every book beside it")
    func aLargeBookDecodes() throws {
        #expect(Self.large > Int64(Int32.max))
        let (data, uuid) = try Self.libraryWithALargeBook()
        let books = try JSONDecoder().decode([Book].self, from: data)
        #expect(books.count == 5, "one large book cost the catalogue its others")
        let book = try #require(books.first { $0.uuid == uuid })
        // The server's number, whatever the device.
        #expect(book.ebook?.$fileSize == Self.large)
        // And as an `Int` wherever an `Int` can hold it, which is here.
        #expect(book.ebook?.fileSize == Int(exactly: Self.large))
        if MemoryLayout<Int>.size == 8 {
            #expect(book.ebook?.fileSize == 3_221_225_472)
        }
        // The sizes the server did send still read as they always have.
        let captured = try JSONDecoder().decode([Book].self, from: BookDecodingTests.fixture("books"))
        let sizes = captured.compactMap { $0.ebook?.fileSize }
        #expect(sizes.contains(24_835_567))
    }

    @Test("narrowed to 32 bits, a size reads as itself up to 2 GB and as nothing past it")
    func narrowing() {
        #expect(PlatformByteCount.narrowed(Self.large, to: Int32.self) == nil)
        #expect(PlatformByteCount.narrowed(Int64(Int32.max) + 1, to: Int32.self) == nil)
        #expect(PlatformByteCount.narrowed(Int64(Int32.max), to: Int32.self) == Int32.max)
        #expect(PlatformByteCount.narrowed(640_000_000, to: Int32.self) == 640_000_000)
        #expect(PlatformByteCount.narrowed(0, to: Int32.self) == 0)
        // At the width the property is read at.
        #expect(PlatformByteCount.narrowed(640_000_000) == 640_000_000)
        #expect(PlatformByteCount.narrowed(Int64(Int.max)) == Int.max)
    }

    @Test("set as an Int, a size is kept at its full width")
    func setting() {
        var format = EbookFormat(uuid: "e", fileSize: 24_835_567, identifiers: [])
        #expect(format.fileSize == 24_835_567)
        #expect(format.$fileSize == 24_835_567)
        format.fileSize = nil
        #expect(format.$fileSize == nil)
        format.$fileSize = Self.large
        #expect(format.fileSize == Int(exactly: Self.large))
        // And left out of the initialiser, it is no size.
        #expect(EbookFormat(uuid: "e", identifiers: []).fileSize == nil)
    }

    /// The JSON every earlier build wrote and read: a number where there is a
    /// size, and no key where there is none. The catalogue is cached in this
    /// shape, so it has to be read back by this build and by the one before.
    @Test("a size is written as a number, and no size as no key")
    func wireShape() throws {
        let sized = EbookFormat(uuid: "e", fileSize: 24_835_567, identifiers: [])
        let written = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(sized)) as? [String: Any])
        #expect(written["fileSize"] as? Int == 24_835_567)

        let unsized = EbookFormat(uuid: "e", identifiers: [])
        let bare = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(unsized)) as? [String: Any])
        #expect(!bare.keys.contains("fileSize"), "no size was written as a key")

        #expect(try JSONDecoder().decode(EbookFormat.self, from: JSONEncoder().encode(sized)) == sized)
        #expect(try JSONDecoder().decode(EbookFormat.self, from: JSONEncoder().encode(unsized)) == unsized)
    }

    @Test("an absent size and a null one are both no size")
    func absentAndNull() throws {
        for json in [#"{"uuid":"e","identifiers":[]}"#, #"{"uuid":"e","identifiers":[],"fileSize":null}"#] {
            let format = try JSONDecoder().decode(EbookFormat.self, from: Data(json.utf8))
            #expect(format.fileSize == nil)
            #expect(format.$fileSize == nil)
        }
    }

    /// Unchanged from a plain `Int?`: tolerance is for a number that is a
    /// size and does not fit, not for something that is not a size at all.
    @Test("what is not a whole number is still refused", arguments: [
        #"{"uuid":"e","identifiers":[],"fileSize":"24835567"}"#,
        #"{"uuid":"e","identifiers":[],"fileSize":1.5}"#,
        #"{"uuid":"e","identifiers":[],"fileSize":1e30}"#,
        #"{"uuid":"e","identifiers":[],"fileSize":true}"#,
    ])
    func notASize(_ json: String) {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(EbookFormat.self, from: Data(json.utf8))
        }
    }

    @Test("all three formats and a manifest's tracks read a size the same way")
    func everyHolder() throws {
        let json = #"{"uuid":"x","identifiers":[],"fileSize":3221225472}"#
        #expect(try JSONDecoder().decode(EbookFormat.self, from: Data(json.utf8)).$fileSize == Self.large)
        #expect(try JSONDecoder().decode(AudiobookFormat.self, from: Data(json.utf8)).$fileSize == Self.large)
        #expect(try JSONDecoder().decode(ReadaloudFormat.self, from: Data(json.utf8)).$fileSize == Self.large)

        let track = try JSONDecoder().decode(
            AudiobookManifest.Track.self, from: Data(#"{"href":"a.mp3","size":3221225472}"#.utf8))
        #expect(track.$size == Self.large)
        #expect(track.size == Int(exactly: Self.large))
        #expect(AudiobookManifest.Track(href: "a.mp3", size: 12).size == 12)
        #expect(AudiobookManifest.Track(href: "a.mp3").size == nil)
        let bare = try #require(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(AudiobookManifest.Track(href: "a.mp3"))) as? [String: Any])
        #expect(!bare.keys.contains("size"))
    }

    /// The wrapper outside a keyed container, which no model here is: it
    /// still reads and writes a number or a null.
    @Test("on its own a size is a number or a null")
    func unkeyed() throws {
        let sizes = try JSONDecoder().decode([PlatformByteCount].self, from: Data("[5, null, 3221225472]".utf8))
        #expect(sizes.map(\.projectedValue) == [5, nil, Self.large])
        let written = String(decoding: try JSONEncoder().encode(sizes), as: UTF8.self)
        #expect(written == "[5,null,3221225472]")
    }
}

import Foundation

@testable import IssaEPUB

/// The book links and footnotes are tested against: `Fixtures/notes`, kept
/// unpacked so that its text can be read where it lies, and zipped here.
///
/// Every word of it is invented, so none of it is anyone's prose but this
/// repository's. `NotesBook` in `IssaRenderTests` and in `Android/testing` zip
/// the same folder.
///
/// - `ch1.xhtml`, "The Lamp Room": notes the publisher marked, as an EPUB 3
///   book marks them. One is a paragraph, one several with a picture among
///   them, and one is in another file. Web, mail and refused links, and a link
///   to an id with an accent in it.
/// - `ch2.xhtml`, "The Ferry": notes nobody marked, as an EPUB 2 book has them,
///   a raised number that leads to a note that leads back, in this file and in
///   the next. Two passages that refer to each other in words, and a chapter
///   number that leads to a heading that leads back: neither is a note.
/// - `notes.xhtml`: the marked endnotes, as a list, and the unmarked ones, as
///   plain paragraphs.
/// - `loose.xhtml`: a note in a file that is not in the reading order.
enum NotesBook {
    static let members = [
        "mimetype", "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/nav.xhtml", "OEBPS/book.css",
        "OEBPS/ch1.xhtml", "OEBPS/ch2.xhtml", "OEBPS/notes.xhtml", "OEBPS/loose.xhtml",
    ]

    static func open() throws -> EPUBPackage {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/notes")
        var entries = try members.map { name in
            ZIPBytes.Entry(name: name, payload: try Data(contentsOf: folder.appending(path: name)))
        }
        // The plan of the board's room. Nothing here looks at a picture, so it
        // is a PNG's first eight bytes; the suite that draws it makes a whole one.
        entries.append(.init(
            name: "OEBPS/images/plan.png",
            payload: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))
        return try EPUBPackage.open(archive: EPUBArchive(data: ZIPBytes.archive(entries)))
    }
}

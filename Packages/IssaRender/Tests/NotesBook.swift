import Foundation
import IssaEPUB

/// The book links and footnotes are tested against, zipped from the folder
/// `Packages/IssaEPUB/Tests/Fixtures/notes`. `NotesBook` in `IssaEPUBTests`
/// says what is in it.
enum NotesBook {
    /// What the goldens call the book. There is no such file: only its text is
    /// committed.
    static let path = "Packages/IssaEPUB/Tests/Fixtures/notes.epub"

    static let members = [
        "mimetype", "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/nav.xhtml", "OEBPS/book.css",
        "OEBPS/ch1.xhtml", "OEBPS/ch2.xhtml", "OEBPS/notes.xhtml", "OEBPS/loose.xhtml",
    ]

    static func open() throws -> EPUBPackage {
        let folder = ParityGoldenTests.repoRoot.appending(path: "Packages/IssaEPUB/Tests/Fixtures/notes")
        var entries = try members.map { name in (name, try Data(contentsOf: folder.appending(path: name))) }
        // The plan of the board's room, drawn here because it cannot be read as text.
        entries.append(("OEBPS/images/plan.png", try ArchiveImageSourceTests.png(width: 160, height: 100)))
        return try EPUBPackage.open(archive: ArchiveImageSourceTests.archive(entries))
    }
}

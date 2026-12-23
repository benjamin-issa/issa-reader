import CryptoKit
import Foundation
import Testing

@testable import IssaEPUB
@testable import IssaRender

/// The rendered string of every chapter of every fixture book, as the reader
/// and the Ask index build it — written down, so the Android client can be
/// held to it.
///
/// A position's `charOffset` is a UTF-16 index into this string, and so is
/// every Ask passage and spoiler boundary. The Android port builds the same
/// string with its own parser (`Android/render`, `ChapterParser`), and a
/// position saved on one device only lands on the same sentence on the other
/// if the two strings are identical, character for character. This suite is
/// the Swift half of that contract: with `ISSA_WRITE_PARITY_GOLDENS=1` it
/// writes `Fixtures/parity/<package>-<book>.json`; otherwise it checks the
/// parser still produces what those files say, so a change on this side that
/// would move every saved position on the other is caught here first.
/// `ParserParityTest` in `Android/render` reads the same files.
///
/// Parsed exactly as `AskIndexStore.parseChapter` parses: a plain
/// `ReaderStyle()` and `ArchiveImageSource`, because each plate contributes an
/// object-replacement character and a newline to the string. Styling is not
/// recorded — it never changes the characters (`IndexOffsetTests`).
///
///     ISSA_WRITE_PARITY_GOLDENS=1 swift test --filter ParityGoldenTests
///
/// Until the files have been written once there is nothing to check, and the
/// suite says so and passes — except on a release run, which must see it
/// check.
@Suite("The rendered string, written down for the Android client")
struct ParityGoldenTests {
    struct Chapter: Codable, Equatable {
        let spineIndex: Int
        let href: String
        /// The chapter could not be parsed at all (a DRM sample, say). The
        /// other client must fail on it too, rather than invent text.
        var failed = false
        var utf16Length: Int?
        /// SHA-256 of the string's UTF-16LE code units: the exact comparison.
        var sha256: String?
        /// The string itself, so a mismatch can be read rather than only
        /// detected.
        var text: String?
        /// Fragment id → `[location, length]` in UTF-16 units.
        var fragmentRanges: [String: [Int]]?
        /// Where each plate's U+FFFC sits.
        var plates: [Int]?
    }

    struct Book: Codable, Equatable {
        /// Repository-relative path of the EPUB.
        let epub: String
        var failed = false
        var chapters: [Chapter] = []
    }

    static let fixtureDirectories = [
        "Packages/IssaEPUB/Tests/Fixtures",
        "Packages/IssaRender/Tests/Fixtures",
        "Packages/IssaPlayback/Tests/Fixtures",
        "Packages/IssaAsk/Tests/Fixtures",
    ]

    static var repoRoot: URL {
        // Packages/IssaRender/Tests/ParityGoldenTests.swift
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static var goldenDirectory: URL {
        repoRoot.appending(path: "Packages/IssaRender/Tests/Fixtures/parity", directoryHint: .isDirectory)
    }

    /// Every fixture book, keyed `<package>-<book>`: `alice.epub` lives in
    /// three packages, and each copy is checked. `NotesBook` is among them,
    /// though it is a folder.
    static func books() throws -> [(key: String, path: String)] {
        var books: [(key: String, path: String)] = []
        for directory in fixtureDirectories {
            let url = repoRoot.appending(path: directory, directoryHint: .isDirectory)
            let package = url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
            var paths = Set(try FileManager.default.contentsOfDirectory(atPath: url.path)
                .filter { $0.hasSuffix(".epub") }
                .map { "\(directory)/\($0)" })
            if NotesBook.path.hasPrefix(directory + "/") { paths.insert(NotesBook.path) }
            for path in paths.sorted() {
                let stem = String(path.dropFirst(directory.count + 1).dropLast(".epub".count))
                books.append((key: "\(package)-\(stem)", path: path))
            }
        }
        return books
    }

    /// A book `books()` lists.
    static func open(_ path: String) throws -> EPUBPackage {
        path == NotesBook.path
            ? try NotesBook.open()
            : try EPUBPackage.open(url: repoRoot.appending(path: path))
    }

    /// One book, parsed chapter by chapter as the Ask index parses it.
    static func render(path: String) -> Book {
        var book = Book(epub: path)
        guard let package = try? open(path) else {
            book.failed = true
            return book
        }
        let images = ArchiveImageSource(archive: package.archive)
        for (index, item) in package.spine.enumerated() {
            var chapter = Chapter(spineIndex: index, href: item.href)
            guard let data = try? package.archive.read(item.href),
                  let parsed = try? HTMLContentParser(
                      style: ReaderStyle(), loadImage: { images.image(for: $0) },
                  ).parse(xhtml: data, baseHref: item.href)
            else {
                chapter.failed = true
                book.chapters.append(chapter)
                continue
            }
            let text = parsed.text.string
            let units = Array(text.utf16)
            var bytes = Data(capacity: units.count * 2)
            for unit in units {
                bytes.append(UInt8(unit & 0xFF))
                bytes.append(UInt8(unit >> 8))
            }
            chapter.utf16Length = units.count
            chapter.sha256 = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            chapter.text = text
            chapter.fragmentRanges = parsed.fragmentRanges.mapValues { [$0.location, $0.length] }
            chapter.plates = units.indices.filter { units[$0] == 0xFFFC }
            book.chapters.append(chapter)
        }
        return book
    }

    @Test("every fixture chapter renders to the string written down for it")
    func chaptersMatch() throws {
        let writing = ProcessInfo.processInfo.environment["ISSA_WRITE_PARITY_GOLDENS"] == "1"
        let releaseRun = ProcessInfo.processInfo.environment["ISSA_RELEASE_RUN"] == "1"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        if writing {
            try FileManager.default.createDirectory(at: Self.goldenDirectory, withIntermediateDirectories: true)
        }
        var checked = 0
        for (key, path) in try Self.books() {
            let fresh = Self.render(path: path)
            let file = Self.goldenDirectory.appending(path: "\(key).json")
            if writing {
                try encoder.encode(fresh).write(to: file, options: .atomic)
                continue
            }
            guard let data = try? Data(contentsOf: file) else { continue }
            let golden = try JSONDecoder().decode(Book.self, from: data)
            #expect(golden.failed == fresh.failed, "\(key): whether the book opens changed")
            #expect(golden.chapters.count == fresh.chapters.count, "\(key): the spine changed")
            for (old, new) in zip(golden.chapters, fresh.chapters) where old != new {
                Issue.record("\(key) spine \(old.spineIndex) (\(old.href)) no longer renders to its golden string")
            }
            checked += 1
        }
        if !writing, checked == 0 {
            // Nothing written yet. A release run must see the contract checked.
            if releaseRun {
                Issue.record("""
                    No parity goldens in \(Self.goldenDirectory.path). Write them once with \
                    ISSA_WRITE_PARITY_GOLDENS=1 swift test --filter ParityGoldenTests and commit them.
                    """)
            }
        }
    }
}

/// The links, notes and raised numbers of every fixture book, written down for
/// the Android client the same way and for the same reason.
///
/// In files of their own, `Fixtures/parity-links/<package>-<book>.json`, because
/// the ones above say what the *text* is, and links are not text: those files
/// stayed as they were, byte for byte, when links came. `LinkParityTest` in
/// `Android/render` reads these.
///
///     ISSA_WRITE_PARITY_GOLDENS=1 swift test --filter LinkGoldenTests
///
/// A book with links and no file fails, rather than being passed over: a new
/// fixture nobody wrote down is one the two clients could disagree about.
@Suite("The links and notes, written down for the Android client")
struct LinkGoldenTests {
    struct Link: Codable, Equatable {
        let ordinal: Int
        let href: String
        /// `[location, length]` in UTF-16 units.
        let range: [Int]
        let isMarkedNote: Bool
        /// Where it leads: `web …`, `mail …`, `place 3 n1`, `offSpine … x1`,
        /// `refused`.
        let to: String
        var note: Note?
    }

    struct Note: Codable, Equatable {
        var marker: String?
        /// As the panel shows it.
        let text: String
        let isCut: Bool
    }

    struct Chapter: Codable, Equatable {
        let spineIndex: Int
        let href: String
        var links: [Link] = []
        var raised: [[Int]] = []
        var lowered: [[Int]] = []
    }

    struct Book: Codable, Equatable {
        let epub: String
        var chapters: [Chapter] = []
    }

    static var goldenDirectory: URL {
        ParityGoldenTests.repoRoot
            .appending(path: "Packages/IssaRender/Tests/Fixtures/parity-links", directoryHint: .isDirectory)
    }

    static func describe(_ link: BookLink?) -> String {
        switch link {
        case let .web(url): "web \(url.absoluteString)"
        case let .mail(address): "mail \(address)"
        case let .place(index, fragment): "place \(index) \(fragment ?? "")"
        case let .offSpine(href, fragment): "offSpine \(href) \(fragment)"
        case nil: "refused"
        }
    }

    static func render(path: String) -> Book? {
        guard let package = try? ParityGoldenTests.open(path) else { return nil }
        var book = Book(epub: path)
        let images = ArchiveImageSource(archive: package.archive)
        // Every link marked, so that the ones that lead nowhere are here too.
        let parser = HTMLContentParser(
            style: ReaderStyle(), loadImage: { images.image(for: $0) },
            loadStyleSheet: { href in
                guard let data = try? package.archive.read(href) else { return nil }
                var sheet = EPUBStyleSheet()
                sheet.add(css: String(decoding: data, as: UTF8.self))
                return sheet
            },
            isLiveLink: { _ in true })
        // Each file read once, not once for each of its links.
        var documents: [String: NoteFinder.Document] = [:]
        func load(_ href: String) -> NoteFinder.Document? {
            if let known = documents[href] { return known }
            guard let data = try? package.archive.read(href),
                  let root = try? EPUBXML.parse(data, substitutingHTMLEntities: true)
            else { return nil }
            documents[href] = NoteFinder.Document(href: href, root: root)
            return documents[href]
        }
        for (index, item) in package.spine.enumerated() {
            guard let data = try? package.archive.read(item.href),
                  let parsed = try? parser.parse(xhtml: data, baseHref: item.href)
            else { continue }
            var chapter = Chapter(spineIndex: index, href: item.href)
            chapter.links = parsed.links.map { link in
                let note = NoteFinder.note(
                    forLink: link.ordinal, in: item.href, of: package, load: load,
                ).map { note in
                    Note(
                        marker: note.marker,
                        text: parser.parse(
                            elements: note.elements, in: note.document, baseHref: note.href).text.string,
                        isCut: note.isCut)
                }
                return Link(
                    ordinal: link.ordinal, href: link.href,
                    range: [link.range.location, link.range.length], isMarkedNote: link.isMarkedNote,
                    to: describe(package.link(link.href, from: item.href)), note: note)
            }
            parsed.text.enumerateAttribute(
                .baselineOffset, in: NSRange(location: 0, length: parsed.text.length),
            ) { value, range, _ in
                guard let shift = value as? CGFloat, shift != 0 else { return }
                let marks: WritableKeyPath<Chapter, [[Int]]> = shift > 0 ? \.raised : \.lowered
                // One mark, though an italic letter in it is a run of its own.
                if let last = chapter[keyPath: marks].last, last[0] + last[1] == range.location {
                    chapter[keyPath: marks][chapter[keyPath: marks].count - 1][1] += range.length
                } else {
                    chapter[keyPath: marks].append([range.location, range.length])
                }
            }
            if !chapter.links.isEmpty || !chapter.raised.isEmpty || !chapter.lowered.isEmpty {
                book.chapters.append(chapter)
            }
        }
        return book.chapters.isEmpty ? nil : book
    }

    @Test("every fixture book's links lead where they were written down to lead")
    func linksMatch() throws {
        let writing = ProcessInfo.processInfo.environment["ISSA_WRITE_PARITY_GOLDENS"] == "1"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        if writing {
            try FileManager.default.createDirectory(at: Self.goldenDirectory, withIntermediateDirectories: true)
        }
        var checked = 0
        for (key, path) in try ParityGoldenTests.books() {
            let file = Self.goldenDirectory.appending(path: "\(key).json")
            guard let fresh = Self.render(path: path) else {
                #expect(!FileManager.default.fileExists(atPath: file.path), "\(key) has no links now")
                continue
            }
            if writing {
                try encoder.encode(fresh).write(to: file, options: .atomic)
                continue
            }
            let data = try #require(
                try? Data(contentsOf: file),
                "\(key) has links and no golden: ISSA_WRITE_PARITY_GOLDENS=1 swift test --filter LinkGoldenTests")
            let golden = try JSONDecoder().decode(Book.self, from: data)
            #expect(golden.chapters.map(\.href) == fresh.chapters.map(\.href), "\(key)")
            for (old, new) in zip(golden.chapters, fresh.chapters) where old != new {
                let link = zip(old.links, new.links).first { $0 != $1 }
                Issue.record("\(key) spine \(old.spineIndex): \(link.map { "\($0)" } ?? "marks differ")")
            }
            checked += 1
        }
        #expect(writing || checked > 2)
    }

    /// The other way round. A golden whose book has gone would stop being
    /// checked without a word.
    @Test("every links golden still has its book")
    func everyGoldenHasItsBook() throws {
        let books = Set(try ParityGoldenTests.books().map(\.key))
        for name in try FileManager.default.contentsOfDirectory(atPath: Self.goldenDirectory.path)
            where name.hasSuffix(".json") {
            let key = String(name.dropLast(".json".count))
            #expect(books.contains(key), "\(key): there is no such book")
        }
    }
}

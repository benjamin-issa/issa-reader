import Foundation
import Testing

@testable import IssaEPUB

/// Which links are notes, and what of the book is shown for one. `NoteFinderTest`
/// in `Android/epub` holds the Kotlin client to the same cases.
@Suite("Telling a note from a link")
struct NoteFinderTests {
    // MARK: - Reaching the code

    static func fixture(_ path: String) throws -> EPUBPackage {
        // The Franklin book is IssaAsk's. Read where it lies, so there is one copy.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try EPUBPackage.open(url: root.appending(path: path))
    }

    /// A document's links as `(ordinal, href)`.
    static func links(in href: String, of package: EPUBPackage) throws -> [EPUBXMLNode] {
        ChapterMarkup.links(in: try EPUBXML.parse(
            package.archive.read(href), substitutingHTMLEntities: true))
    }

    /// The note a link in the fixture leads to, found by the link's own href.
    static func note(
        _ href: String, in document: String, of package: EPUBPackage,
    ) throws -> BookNote? {
        let ordinal = try #require(links(in: document, of: package).firstIndex { $0["href"] == href })
        return NoteFinder.note(forLink: ordinal, in: document, of: package)
    }

    /// What a note says, with a `|` between its elements.
    static func words(_ note: BookNote?) -> String? {
        note.map(\.elements)?
            .map { $0.allText.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .joined(separator: " | ")
    }

    /// Follows the first link in a body written here. Other files are given as
    /// `name: body`.
    static func follow(
        _ body: String, link: Int = 0, others: [String: String] = [:],
    ) throws -> BookNote? {
        func document(_ name: String, _ body: String) -> NoteFinder.Document? {
            let source = "<html><body>\(body)</body></html>"
            guard let root = try? EPUBXML.parse(Data(source.utf8), substitutingHTMLEntities: true)
            else { return nil }
            return NoteFinder.Document(href: name, root: root)
        }
        let source = try #require(document("ch.xhtml", body))
        let search = NoteFinder.Search(reference: try #require(source.links.dropFirst(link).first), in: source) {
            name in others[name].flatMap { document(name, $0) }
        }
        return search?.note(at: .place(spineIndex: 0, fragment: nil))
    }

    // MARK: - The rule

    @Test("a note's number, in every dress it is printed in", arguments: [
        ("1", "1"), ("42", "42"), ("1234", "1234"), ("[3]", "3"), ("(3)", "3"), ("[ 3 ]", "3"),
        ("327.", "327"), ("[3].", "3"), ("3)", "3"), (" 7 ", "7"), ("\u{B9}\u{B2}", "12"),
        ("iv", "iv"), ("XIV", "XIV"), ("[xii]", "xii"), ("mdcclxxvi", "mdcclxxvi"),
        ("a", "a"), ("B", "B"), ("*", "*"), ("**", "**"), ("\u{2020}", "\u{2020}"),
        ("\u{2021}", "\u{2021}"), ("\u{A7}", "\u{A7}"), ("[*]", "*"),
    ])
    func markers(_ label: String, _ marker: String) {
        #expect(NoteFinder.marker(in: label) == marker)
    }

    @Test("words, pages and dates are not a note's number", arguments: [
        "", " ", "12345", "note 3", "page 3", "ab", "iiii", "vx", "here", "3a", "1, 2", "*\u{2020}", "****",
        "[]", "()", "[3", "\u{21A9}", "1.2", "-", "Chapter",
    ])
    func notMarkers(_ label: String) {
        #expect(NoteFinder.marker(in: label) == nil)
    }

    @Test("a way back the publisher marked is a jump, whatever it leads to")
    func markedWayBack() throws {
        #expect(try Self.follow("""
        <aside epub:type="footnote" xmlns:epub="e" id="r"><p>Text</p></aside><p>x <a role="doc-backlink" href="#r">1</a></p>
        """) == nil)
    }

    @Test("a reference the publisher marked is a note, whatever it is printed as", arguments: [
        #"epub:type="noteref""#, #"role="doc-noteref""#, #"epub:type="other noteref""#,
    ])
    func markedReference(_ mark: String) throws {
        let note = try Self.follow("""
        <p xmlns:epub="e">The <a \(mark) href="#n">quay</a> at noon.</p><h2>Notes</h2><p id="n">A stone one.</p>
        """)
        #expect(Self.words(note) == "A stone one.")
        #expect(note?.marker == nil)
    }

    @Test("a link into something the publisher marked as a note is one", arguments: [
        #"epub:type="footnote""#, #"epub:type="endnote""#, #"epub:type="rearnote""#, #"epub:type="note""#,
        #"role="doc-footnote""#, #"role="doc-endnote""#,
    ])
    func markedNote(_ mark: String) throws {
        let note = try Self.follow("""
        <p xmlns:epub="e">The quay<a href="#n">9</a></p>
        <div xmlns:epub="e" \(mark)><p>9. <span id="n">A stone</span> one.</p> <p>Long gone.</p></div>
        """)
        #expect(Self.words(note) == "A stone one. Long gone.")
        #expect(note?.marker == "9")
        #expect(note?.isCut == false)
    }

    @Test("the list that holds the notes is not a note")
    func listOfNotes() throws {
        #expect(try Self.follow("""
        <p>The quay<a href="#all">9</a></p>
        <section xmlns:epub="e" epub:type="endnotes" id="all"><p>One.</p><p>Two.</p></section>
        """) == nil)
    }

    @Test("without the publisher's word, a number that is led back to is a note")
    func unmarked() throws {
        let note = try Self.follow("""
        <p>The quay<a id="r" href="#n">[9]</a> at noon.</p><p id="n"><a href="#r">[9]</a> A stone one.</p>
        """)
        #expect(Self.words(note) == "A stone one.")
        #expect(note?.marker == "9")
    }

    /// Each of these is one thing short of the case above.
    @Test("a number that is one thing short of a note is a jump", arguments: [
        // Nothing leads back.
        "<p>The quay<a id=\"r\" href=\"#n\">9</a></p><p id=\"n\">9 A stone one.</p>",
        // It leads back to somewhere else.
        "<p>The quay<a id=\"r\" href=\"#n\">9</a></p><p id=\"q\">Another.</p><p id=\"n\"><a href=\"#q\">9</a> A stone one.</p>",
        // It is a word.
        "<p>The <a id=\"r\" href=\"#n\">quay</a></p><p id=\"n\"><a href=\"#r\">9</a> A stone one.</p>",
        // It opens its paragraph, as a note's own number does.
        "<p><a id=\"r\" href=\"#n\">9</a> The quay.</p><p id=\"n\">Built in stone.<a href=\"#r\">9</a></p>",
        // It leads to a heading, or to a whole section, that leads back.
        "<p>See part <a id=\"r\" href=\"#n\">9</a></p><h2 id=\"n\"><a href=\"#r\">Part 9</a></h2>",
        "<p>See part <a id=\"r\" href=\"#n\">9</a></p><section id=\"n\"><p><a href=\"#r\">Back</a></p></section>",
        // It leads to the paragraph it is in.
        "<p id=\"n\">The quay <a id=\"r\" href=\"#n\">9</a></p>",
        // It leads nowhere, or to a file and not a place in it.
        "<p>The quay<a href=\"#gone\">9</a></p>",
        "<p>The quay<a href=\"ch.xhtml\">9</a></p>",
        "<p>The quay<a href=\"https://example.org/#n\">9</a></p><p id=\"n\">x</p>",
    ])
    func oneThingShort(_ body: String) throws {
        #expect(try Self.follow(body) == nil)
    }

    // MARK: - Real books

    /// Counted by hand from the book's own markup: 119 notes, each with its
    /// reference and its way back, and 43 numbers in the index and the text that
    /// lead to a page.
    @Test("Franklin's Autobiography: every note, no way back, no page number")
    func franklin() throws {
        let package = try Self.fixture("IssaAsk/Tests/Fixtures/franklin.epub")
        // Each file read once, not once for each of its links.
        var documents: [String: NoteFinder.Document] = [:]
        for href in Set(package.spine.map(\.href)) {
            documents[href] = NoteFinder.Document(href: href, root: try EPUBXML.parse(
                package.archive.read(href), substitutingHTMLEntities: true))
        }
        var notes = 0
        var waysBack = 0
        var others = 0
        for (href, document) in documents {
            for (ordinal, link) in document.links.enumerated()
                where NoteFinder.marker(in: link.allText) != nil {
                let note = NoteFinder.note(forLink: ordinal, in: href, of: package) { documents[$0] }
                let target = link["href"] ?? ""
                if target.contains("#Footnote_") {
                    notes += 1
                    let words = try #require(Self.words(note), "\(target) is a note and was not found to be")
                    // Its own number and its way back are gone, and there is
                    // something left.
                    #expect(!words.isEmpty && !words.hasPrefix("["), "\(target): \(words.prefix(20))")
                } else if target.contains("#FNanchor_") {
                    waysBack += 1
                    #expect(note == nil, "\(target) is the way back")
                } else {
                    others += 1
                    #expect(note == nil, "\(target) is a page")
                }
            }
        }
        #expect(notes == 119)
        #expect(waysBack == 119)
        #expect(others == 43)
    }

    @Test("books with no notes have none", arguments: ["alice", "time-machine"])
    func noNotes(_ name: String) throws {
        let package = try Self.fixture("IssaEPUB/Tests/Fixtures/\(name).epub")
        var followed = 0
        for href in Set(package.spine.map(\.href)) {
            for ordinal in try Self.links(in: href, of: package).indices {
                followed += 1
                #expect(NoteFinder.note(forLink: ordinal, in: href, of: package) == nil)
            }
        }
        #expect(followed > 10)
    }

    // MARK: - What is shown

    @Test("a marked note loses its number and keeps its italics")
    func markedNoteText() throws {
        let note = try #require(try Self.note("#n1", in: "OEBPS/ch1.xhtml", of: NotesBook.open()))
        #expect(note.marker == "1")
        #expect(Self.words(note) == "Forty by her own count. The board counted thirty-eight.")
        #expect(note.elements.first?.firstDescendant(named: "i")?.allText == "board")
        #expect(note.place == .place(spineIndex: 0, fragment: "n1"))
        #expect(note.href == "OEBPS/ch1.xhtml")
        #expect(note.isCut == false)
    }

    @Test("a note of several paragraphs is shown whole, with its picture")
    func severalParagraphs() throws {
        let note = try #require(try Self.note("#n2", in: "OEBPS/ch1.xhtml", of: NotesBook.open()))
        let words = try #require(Self.words(note))
        #expect(words.hasPrefix("The board met on the first Tuesday"))
        #expect(words.hasSuffix("Nobody else would sit in it."))
        #expect(note.elements.first?.firstDescendant(named: "img")?["src"] == "images/plan.png")
        #expect(note.isCut == false)
    }

    @Test("an endnote in the next file is that one and not the list it is in")
    func nextFile() throws {
        let note = try #require(try Self.note("notes.xhtml#en1", in: "OEBPS/ch1.xhtml", of: NotesBook.open()))
        #expect(Self.words(note) == "The inspector's report calls it \"a decorative border\".")
        #expect(note.place == .place(spineIndex: 2, fragment: "en1"))
        #expect(note.href == "OEBPS/notes.xhtml")
    }

    @Test("an unmarked note is found in the same file, the next one, and at the end of a line")
    func unmarkedInFixture() throws {
        let package = try NotesBook.open()
        #expect(Self.words(try Self.note("ch2.xhtml#Footnote_1", in: "OEBPS/ch2.xhtml", of: package))
            == "Forty-one feet and a hand, by the builder's own stick.")
        #expect(Self.words(try Self.note("notes.xhtml#Footnote_2", in: "OEBPS/ch2.xhtml", of: package))
            == "Foul was anything the ferryman's knee said it was.")
        let last = try Self.note("notes.xhtml#Footnote_3", in: "OEBPS/ch2.xhtml", of: package)
        #expect(Self.words(last) == "At eleven minutes past four, in December.")
        #expect(last?.marker == "*")
    }

    @Test("two passages that point at each other are not a note, nor is a chapter's number")
    func crossReferences() throws {
        let package = try NotesBook.open()
        for href in ["#rule", "#rule-from", "notes.xhtml#h3"] {
            #expect(try Self.note(href, in: "OEBPS/ch2.xhtml", of: package) == nil, "\(href)")
        }
        #expect(try Self.note("ch2.xhtml#to-3", in: "OEBPS/notes.xhtml", of: package) == nil)
    }

    @Test("a note in a file with no page can be read, and has no page to go to")
    func looseFile() throws {
        let note = try #require(try Self.note("loose.xhtml#x1", in: "OEBPS/ch2.xhtml", of: NotesBook.open()))
        #expect(Self.words(note) == "They were found in the bucket.")
        #expect(note.place == .offSpine(href: "OEBPS/loose.xhtml", fragment: "x1"))
    }

    /// The danger of the rule: two scenes that refer to each other by number.
    @Test("a note known only by its number never shows more than its own paragraph")
    func onlyItsOwnParagraph() throws {
        let note = try #require(try Self.follow("""
        <p class="a">As told before<a id="r" href="#n">2</a>.</p>
        <div id="n"><p><a href="#r">2</a> The boat was late.</p><p>And the captain was dead.</p></div>
        """))
        #expect(Self.words(note) == "The boat was late.")
        #expect(note.isCut, "there is more, and the panel has to be able to say so")
    }

    @Test("an item's second paragraph belongs to a marked reference's note, and the next item does not")
    func listItem() throws {
        let note = try Self.follow("""
        <p>One<a role="doc-noteref" href="#n">1</a></p>
        <ol><li><p id="n">First.</p> <p>Second.</p></li><li><p id="m">Other.</p></li></ol>
        <p>Two<a role="doc-noteref" href="#m">2</a></p>
        """)
        #expect(Self.words(note) == "First. Second.")
    }

    @Test("a note set as plain paragraphs runs to the next one")
    func plainParagraphs() throws {
        let others = ["n.xhtml": """
        <p class="n"><a id="n1"/>1. First.</p><p class="n">More of it.</p><blockquote>Quoted.</blockquote>
        <p class="n"><a id="n2"/>2. Second.</p><p class="end">The End.</p>
        """]
        let body = """
        <p>One<a role="doc-noteref" href="n.xhtml#n1">1</a>
        and two<a role="doc-noteref" href="n.xhtml#n2">2</a></p>
        """
        #expect(Self.words(try Self.follow(body, others: others)) == "First. | More of it. | Quoted.")
        #expect(Self.words(try Self.follow(body, link: 1, others: others)) == "Second.")
    }

    // MARK: - Where a note begins and ends

    /// Files of notes with their ids on empty anchors between the paragraphs,
    /// and the chapter's own box with the same notes at the end of it.
    static let idsBetween: [(name: String, notes: @Sendable (String) -> String, isInChapter: Bool)] = [
        ("under a heading", { "<div class=\"notes\"><h2>Notes</h2>\($0)</div>" }, false),
        ("first in their box", { "<div class=\"notes\">\($0)</div>" }, false),
        ("in no box", { "<h2>Notes</h2>\($0)" }, false),
        ("in a section", { "<section>\($0)</section>" }, false),
        ("in the chapter's box", { $0 }, true),
    ]

    @Test("an id printed between two paragraphs names the one after it",
          arguments: ["", "role=\"doc-noteref\""], idsBetween.indices)
    func idBetweenParagraphs(_ mark: String, _ layout: Int) throws {
        let (name, box, isInChapter) = Self.idsBetween[layout]
        let file = isInChapter ? "ch.xhtml" : "notes.xhtml"
        let story = (1 ... 3).map {
            "<p class=\"s\">Said<a \(mark) id=\"r\($0)\" href=\"\(file)#n\($0)\">[\($0)]</a>.</p>"
        }.joined()
        func follow(_ index: Int, _ written: [String], _ separator: String) throws -> String? {
            let notes = box(written.enumerated().map { "\(separator.replacing("#", with: "\($0 + 1)"))\($1)" }
                .joined(separator: "\n"))
            let body = "<div class=\"chapter\"><h1>The Quay</h1>\(story)\(isInChapter ? notes : "")</div>"
            return Self.words(try Self.follow(body, link: index, others: ["notes.xhtml": notes]))
        }
        let linked = ["One.", "Two.", "A penny."].enumerated().map {
            "<p><a href=\"ch.xhtml#r\($0 + 1)\">[\($0 + 1)]</a> \($1)</p>"
        }
        for (index, words) in ["One.", "Two.", "A penny."].enumerated() {
            #expect(try follow(index, linked, "<a id=\"n#\"/>") == words, "\(name), \(index)")
            // The anchor in a paragraph by itself is the same thing.
            #expect(try follow(index, linked, "<p><a id=\"n#\"/></p>") == words, "\(name), \(index)")
        }
        // With no way back in them, only the publisher's word makes them notes.
        let plain = ["1. One.", "2. Two.", "3. A penny."].map { "<p>\($0)</p>" }
        for (index, words) in ["One.", "Two.", "A penny."].enumerated() {
            #expect(try follow(index, plain, "<a id=\"n#\"/>") == (mark.isEmpty ? nil : words), "\(name), \(index)")
        }
    }

    @Test("an id with nothing after it, or with words before the next paragraph, is a jump")
    func idBeforeNothing() throws {
        for notes in ["<div><p>1. One.</p><a id=\"n\"/></div>", "<div><p>1. One.</p><a id=\"n\"/>Loose. <p>2. Two.</p></div>"] {
            #expect(try Self.follow("""
            <p>Said<a role="doc-noteref" href="n.xhtml#n">2</a>.</p>
            """, others: ["n.xhtml": notes]) == nil)
        }
    }

    @Test("an anchor that opens the box round one note still shows all of it")
    func anchorInItsOwnBox() throws {
        for box in ["div", "li", "aside"] {
            let note = try Self.follow("""
            <p>Said<a role="doc-noteref" id="r" href="n.xhtml#n2">2</a>.</p>
            """, others: ["n.xhtml": """
            <h2>Notes</h2><\(box)><a id="n1"/><p>1. One.</p></\(box)>
            <\(box)><a id="n2"/><p>2. Two.</p><p>More. <a href="ch.xhtml#r">back</a></p></\(box)>
            <\(box)><a id="n3"/><p>3. Three.</p></\(box)>
            """])
            #expect(Self.words(note) == "Two.More.", "\(box)")
        }
    }

    /// Shown from its start, the paragraph would be the first note, and cut
    /// before the one that was tapped.
    @Test("one paragraph that holds many notes is none of them", arguments: ["", "role=\"doc-noteref\""], [
        "<a id=\"n#\" href=\"ch.xhtml#r#\">#</a> Note #.<br/>",
        "<a id=\"n#\"/><a href=\"ch.xhtml#r#\">[#]</a> Note #.<br/>",
        "<span id=\"n#\">#. Note #. <a href=\"ch.xhtml#r#\">#</a></span><br/>",
        "#. Note #. <a id=\"n#\" href=\"ch.xhtml#r#\">back</a><br/>",
        "<a id=\"n#\"/>#. Note #.<br/>",
        // One after another on the same line.
        "<a id=\"n#\" href=\"ch.xhtml#r#\">#</a> Note #.",
        "<a id=\"n#\"/><a href=\"ch.xhtml#r#\">[#]</a> Note #.",
    ])
    func manyInOneParagraph(_ mark: String, _ written: String) throws {
        let story = (1 ... 5).map { "<p>Said<a \(mark) id=\"r\($0)\" href=\"n.xhtml#n\($0)\">\($0)</a>.</p>" }
        let notes = (1 ... 5).map { written.replacing("#r#", with: "~r\($0)").replacing("#", with: "\($0)")
            .replacing("~", with: "#") }.joined(separator: "\n")
        for body in [story, [story[0]], [story[2]], [story[4]]] {
            // Whether or not this chapter refers to the others.
            for link in body.indices {
                #expect(try Self.follow(
                    body.joined(), link: link, others: ["n.xhtml": "<h2>Notes</h2><p>\(notes)</p>"]) == nil, "\(link)")
            }
        }
    }

    @Test("a note of two lines, or named by the way back it ends with, is still one note")
    func oneInAParagraph() throws {
        for (written, shown) in [
            ("1. Text of it. <a id=\"n\" href=\"ch.xhtml#r\">back</a>", "Text of it."),
            ("<a id=\"n\"/><a href=\"ch.xhtml#r\">1</a> He wrote:<br/>two lines,<br/>1. and a list.", "He wrote:two lines,1. and a list."),
            ("<a href=\"ch.xhtml#r\">1</a> He wrote:<br/>two lines. <a id=\"n\" href=\"ch.xhtml#r\">back</a>", "He wrote:two lines."),
            ("<a id=\"n\"/><a href=\"ch.xhtml#r\">1</a> See <a href=\"#m\">2</a> and page <a href=\"ch9.xhtml#p\">30</a>.",
             "See 2 and page 30."),
        ] {
            #expect(Self.words(try Self.follow("""
            <p>Said<a role="doc-noteref" id="r" href="n.xhtml#n">1</a>.</p>
            """, others: ["n.xhtml": "<h2>Notes</h2><p class=\"n\">\(written)</p><p id=\"m\">2. Other.</p>"])) == shown)
        }
    }

    /// A file of notes for the whole book, tapped in a chapter that refers to
    /// one of them. The ones after it are to chapters not yet read.
    @Test("a chapter's last note does not run on into the next chapter's", arguments: [
        "#. ", "[#] ", "(#) ", "#) ", "#: ", "#\u{A0}", "<sup>#</sup> ", "<b>#</b>. ",
    ])
    func nextChaptersNotes(_ number: String) throws {
        func note(_ index: Int, _ words: String) -> String {
            "<p class=\"n\" id=\"n\(index)\">\(number.replacing("#", with: "\(index)"))\(words)</p>"
        }
        let notes = note(11, "Eleven.") + note(12, "Twelve.") + "<p class=\"n\">More of twelve.</p>"
            + note(13, "Thirteen.") + note(14, "Fourteen.")
        for (index, words) in [(11, "Eleven."), (12, "Twelve. | More of twelve."), (14, "Fourteen.")] {
            let body = "<p>Said<a role=\"doc-noteref\" href=\"n.xhtml#n\(index)\">\(index)</a>.</p>"
            for file in [notes, "<h2>Notes</h2><div class=\"notes\">\(notes)</div>"] {
                #expect(Self.words(try Self.follow(body, others: ["n.xhtml": file])) == words, "\(index)")
            }
        }
        // The first in the box, where the box opens with it.
        let body = "<p>Said<a role=\"doc-noteref\" href=\"n.xhtml#n12\">12</a>.</p>"
        #expect(Self.words(try Self.follow(body, others: [
            "n.xhtml": "<h2>Notes</h2><div>\(note(12, "Twelve."))\(note(13, "Thirteen."))</div>",
        ])) == "Twelve.")
        // The list of them is not a note, though this chapter refers to none.
        #expect(try Self.follow("<p>Said<a role=\"doc-noteref\" href=\"n.xhtml#all\">12</a>.</p>", others: [
            "n.xhtml": "<section id=\"all\">\(notes)</section>",
        ]) == nil)
    }

    @Test("a note's own paragraph may open with a number, when nothing names it")
    func numberedParagraphs() throws {
        #expect(Self.words(try Self.follow("""
        <p>Said<a role="doc-noteref" href="n.xhtml#n4">4</a>.</p>
        """, others: ["n.xhtml": """
        <p class="n" id="n4">4. The rules:</p><p class="n">1. Pay.</p><p class="n" id="x">2 May was a Tuesday.</p>
        <p class="n" id="n5">5. Other.</p>
        """])) == "The rules: | 1. Pay. | 2 May was a Tuesday.")
    }

    @Test("a place an older book gave a name and no id is found, and an id of the same name first")
    func names() throws {
        let body = """
        <p>The quay<a href="#_ftn1" name="_ftnref1">[1]</a> at noon<a href="#_ftn2" name="_ftnref2">[2]</a>.</p>
        <p><a href="#_ftnref1" name="_ftn1">[1]</a> A stone one.</p>
        <p><a href="#_ftnref2" name="_ftn2">[2]</a> By the clock.</p>
        """
        #expect(Self.words(try Self.follow(body)) == "A stone one.")
        #expect(Self.words(try Self.follow(body, link: 1)) == "By the clock.")
        for link in [2, 3] { #expect(try Self.follow(body, link: link) == nil, "the way back is a jump") }

        #expect(Self.words(try Self.follow("""
        <p>Said<a role="doc-noteref" href="#n">1</a>.</p><h2>Notes</h2>
        <p><a name="n"/>Named.</p><h2>More</h2><p id="n">Known by its id.</p>
        """)) == "Known by its id.")
    }

    // MARK: - A file with no page

    /// There is nowhere to jump to, so whatever is marked has to open.
    @Test("a link to a table in a loose file shows the table, and one to a picture is not a link")
    func looseTable() throws {
        let package = try NotesBook.open(with: [
            "OEBPS/ch1.xhtml": """
            <html><body><p><a href="tables.xhtml#t1">Table 1</a> <a href="tables.xhtml#t2">Table 2</a>
            <a href="tables.xhtml#t3">Table 3</a> <a href="tables.xhtml#t4">4</a> <a href="images/plan.png#x">the plan</a>
            <a role="doc-backlink" href="tables.xhtml#t1">back</a></p></body></html>
            """,
            "OEBPS/tables.xhtml": """
            <html><body><table id="t1"><tr><td>Lamps</td><td>40</td></tr></table>
            <h2 id="t2">Table 2</h2><table><tr id="a"><td>1.</td><td>Wicks</td></tr><tr id="b"><td>2.</td><td>Oil</td></tr></table>
            <h2>Another</h2>
            <a id="t3"/><table><tr id="c"><td>1.</td><td>Boats</td></tr><tr id="d"><td>2.</td><td>Oars</td></tr></table>
            <p id="t4">\(String(repeating: "lamp ", count: 1_100))</p></body></html>
            """,
        ])
        func shown(_ href: String) throws -> BookNote? { try Self.note(href, in: "OEBPS/ch1.xhtml", of: package) }
        #expect(Self.words(try shown("tables.xhtml#t1")) == "Lamps40")
        #expect(Self.words(try shown("tables.xhtml#t2")) == "Table 2 | 1.Wicks2.Oil")
        let last = try #require(try shown("tables.xhtml#t3"))
        #expect(Self.words(last) == "1.Boats2.Oars")
        #expect(last.place == .offSpine(href: "OEBPS/tables.xhtml", fragment: "t3"))
        #expect(!last.isCut)
        #expect(try shown("tables.xhtml#t4")?.isCut == true)

        #expect(package.link("images/plan.png#x", from: "OEBPS/ch1.xhtml") == nil)
        #expect(package.link("book.css#x", from: "OEBPS/ch1.xhtml") == nil)
        #expect(try shown("images/plan.png#x") == nil)
        // The way back the publisher marked is the one thing still not shown.
        #expect(NoteFinder.note(forLink: 5, in: "OEBPS/ch1.xhtml", of: package) == nil)
    }

    @Test("a note set as a term and its meaning shows the meaning")
    func definitionList() throws {
        let note = try Self.follow("""
        <p>One<a role="doc-noteref" href="#n">1</a> two<a role="doc-noteref" href="#m">2</a></p>
        <dl><dt id="n">1</dt><dd>First.</dd><dt id="m">2</dt><dd>Second.</dd></dl>
        """)
        #expect(Self.words(note) == "First.")
    }

    @Test("a number that opens a note is taken off only when it is the note's number", arguments: [
        ("<sup>1</sup> Quayside.", "Quayside."), ("[1] Quayside.", "Quayside."), ("1. Quayside.", "Quayside."),
        ("1\u{A0}Quayside.", "Quayside."), ("<b>1</b>. Quayside.", "Quayside."), ("(1) Quayside.", "Quayside."),
        ("1 May 1790.", "1 May 1790."), ("1.5 miles.", "1.5 miles."), ("12 men.", "12 men."),
        ("Quayside 1.", "Quayside 1."),
    ])
    func leadingNumber(_ written: String, _ shown: String) throws {
        let note = try Self.follow("""
        <p>One<a role="doc-noteref" href="#n">1</a></p><h2>Notes</h2><p id="n">\(written)</p>
        """)
        #expect(Self.words(note) == shown)
    }

    @Test("every way back is taken off, and a link in the middle is kept")
    func waysBack() throws {
        let note = try #require(try Self.follow("""
        <p id="p">One<a role="doc-noteref" id="r" href="#n">1</a></p><h2>Notes</h2>
        <p id="n"><a href="#r">1</a>. See <a href="#m">note 2</a>, and wait. [<a href="#r">back</a>] <a href="#p">\u{21A9}</a></p>
        <p id="m">2. Other.</p>
        """))
        #expect(Self.words(note) == "See note 2, and wait.")
        // The kept link can still be followed from the file it was written in.
        #expect(note.elements.flatMap { ChapterMarkup.links(in: $0) }.map(\.linkOrdinal) == [2])
    }

    @Test("a note that says nothing is a jump")
    func emptyNote() throws {
        #expect(try Self.follow("""
        <p>One<a role="doc-noteref" id="r" href="#n">1</a></p><h2>Notes</h2><p id="n"><a href="#r">1</a>.</p>
        """) == nil)
    }

    @Test("a very long note is cut between two words, and says so")
    func longNote() throws {
        func note(_ words: Int) throws -> BookNote? {
            let long = String(repeating: "lamp ", count: words)
            return try Self.follow("""
            <p>One<a role="doc-noteref" href="#n">1</a></p>
            <aside xmlns:epub="e" epub:type="footnote" id="n"><p>\(long)</p><p>The end.</p></aside>
            """)
        }
        let short = try #require(try note(500))
        #expect(!short.isCut)
        #expect(Self.words(short)?.hasSuffix("The end.") == true)

        let long = try #require(try note(1_100))
        #expect(long.isCut)
        let words = try #require(Self.words(long))
        #expect(words.utf16.count <= NoteFinder.characterLimit + 1)
        #expect(words.utf16.count > NoteFinder.characterLimit - 10)
        #expect(words.hasSuffix("lamp\u{2026}"))
    }

    @Test("the book is as it was after a note is lifted out of it")
    func bookIsUntouched() throws {
        let source = """
        <html><body><p>One<a role="doc-noteref" id="r" href="#n">1</a></p>
        <p id="n"><a href="#r">1</a> Quayside.</p></body></html>
        """
        let root = try EPUBXML.parse(Data(source.utf8), substitutingHTMLEntities: true)
        let before = root.allText
        let document = NoteFinder.Document(href: "a", root: root)
        let search = NoteFinder.Search(reference: document.links[0], in: document) { _ in nil }
        #expect(Self.words(search?.note(at: .place(spineIndex: 0, fragment: nil))) == "Quayside.")
        #expect(root.allText == before)
        #expect(document.links.count == 2 && document.links.allSatisfy { $0.linkOrdinal == nil })
    }

    @Test("a link that is not there is nothing")
    func badOrdinal() throws {
        let package = try NotesBook.open()
        #expect(NoteFinder.note(forLink: 999, in: "OEBPS/ch1.xhtml", of: package) == nil)
        #expect(NoteFinder.note(forLink: -1, in: "OEBPS/ch1.xhtml", of: package) == nil)
        #expect(NoteFinder.note(forLink: 0, in: "OEBPS/none.xhtml", of: package) == nil)
    }
}

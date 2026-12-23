import Foundation

/// A footnote or endnote, lifted out of the book so it can be read without
/// leaving the page.
///
/// The elements are copies: the way back to the text and the number the note
/// opens with are taken out of them, and the book is left as it was. Render
/// them with `HTMLContentParser.parse(elements:in:baseHref:)`, which is the
/// chapter's own parser, so the note keeps its italics, its pictures and the
/// face the reader chose.
public struct BookNote: Sendable {
    /// The mark printed in the text, without its brackets: `3`, `iv`, `*`. Nil
    /// when the publisher marked a word or a picture as the reference instead.
    public let marker: String?
    public let elements: [EPUBXMLNode]
    /// The document the note was written in, for the stylesheets it links.
    public let document: EPUBXMLNode
    /// That document's archive path, which its pictures and its own links are
    /// written relative to.
    public let href: String
    /// Where the note is in the book: a `.place` to go to, or `.offSpine` when
    /// it has no page.
    public let place: BookLink
    /// Whether the book says more there than is held here, because the note is
    /// past `NoteFinder.characterLimit` or because only its first paragraph
    /// could be shown safely.
    public let isCut: Bool
}

/// Decides whether a link is the number of a note, and lifts out the note.
///
/// **A link is a note only when there is good reason to say so.** The other
/// answer, a jump, is what every link did before, and is never wrong; showing
/// a paragraph from later in the story as if it were a note is. So the
/// publisher's own markup is believed, and without it a link has to look like a
/// note number and lead to something that leads back.
///
/// It runs when a link is tapped, on whatever thread it is called on, and
/// parses the file the link is in and the one it goes to. Nothing here touches
/// the page, and nothing about the note is kept.
public enum NoteFinder {
    /// The most of one note that is held, in UTF-16 units of its text.
    public static let characterLimit = 5_000

    /// The note a link leads to, or nil when the link is an ordinary jump.
    ///
    /// - Parameters:
    ///   - ordinal: which of the document's links it is (`ChapterLink.ordinal`).
    ///   - href: archive path of the document the link is in: the chapter's, or
    ///     for a link inside a note, `BookNote.href`.
    public static func note(forLink ordinal: Int, in href: String, of package: EPUBPackage) -> BookNote? {
        note(forLink: ordinal, in: href, of: package) { path in
            guard let data = try? package.archive.read(path),
                  let root = try? EPUBXML.parse(data, substitutingHTMLEntities: true)
            else { return nil }
            return Document(href: path, root: root)
        }
    }

    static func note(
        forLink ordinal: Int, in href: String, of package: EPUBPackage, load: (String) -> Document?,
    ) -> BookNote? {
        guard let source = load(EPUBArchive.normalize(href)), source.links.indices.contains(ordinal),
              let search = Search(reference: source.links[ordinal], in: source, load: load),
              let written = ChapterMarkup.linkHref(of: search.reference),
              let place = package.link(written, from: source.href)
        else { return nil }
        return search.note(at: place)
    }

    /// The note number a link's words amount to, without what it is dressed in,
    /// or nil when they are not one.
    ///
    /// One to four digits, a roman numeral, one letter, or one of `* † ‡ §`,
    /// which printers double and treble when they run out. In brackets or not,
    /// with a full stop after it or not, and in superscript figures or not.
    static func marker(in label: String) -> String? {
        var text = plainFigures(label).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if text.hasSuffix(".") { text.removeLast() }
        if let first = text.first, let last = text.last, text.count > 2,
           (first == "[" && last == "]") || (first == "(" && last == ")") {
            text = text.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
        } else if text.hasSuffix(")") {
            text.removeLast()
        }
        guard let first = text.first else { return nil }
        if symbols.contains(first) {
            return text.count <= 3 && text.allSatisfy({ $0 == first }) ? text : nil
        }
        if text.count == 1, first.isLetter { return text }
        if text.count <= 4, text.allSatisfy({ $0.isASCII && $0.isNumber }) { return text }
        return isRomanNumeral(text) ? text : nil
    }

    static let symbols: Set<Character> = ["*", "†", "‡", "§"]

    /// Superscript figures as ordinary ones: a book without `<sup>` may print
    /// its note numbers as the characters `¹²³`.
    static func plainFigures(_ text: String) -> String {
        let raised: [Character: Character] = [
            "⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4",
            "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9",
        ]
        return String(text.map { raised[$0] ?? $0 })
    }

    static func isRomanNumeral(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        var rest = Substring(text.lowercased())
        for place in [
            ["mmm", "mm", "m"],
            ["cm", "dccc", "dcc", "dc", "cd", "d", "ccc", "cc", "c"],
            ["xc", "lxxx", "lxx", "lx", "xl", "l", "xxx", "xx", "x"],
            ["ix", "viii", "vii", "vi", "iv", "v", "iii", "ii", "i"],
        ] {
            if let hit = place.first(where: { rest.hasPrefix($0) }) { rest = rest.dropFirst(hit.count) }
        }
        return rest.isEmpty
    }

    // MARK: - A document

    /// One of the book's files, with its links and its ids to hand.
    final class Document {
        let href: String
        let root: EPUBXMLNode
        /// In the order the renderer numbers them.
        let links: [EPUBXMLNode]
        private let elements: [String: EPUBXMLNode]

        init(href: String, root: EPUBXMLNode) {
            self.href = href
            self.root = root
            links = ChapterMarkup.links(in: root)
            var elements: [String: EPUBXMLNode] = [:]
            var named: [String: EPUBXMLNode] = [:]
            func index(_ node: EPUBXMLNode) {
                if let id = node["id"], elements[id] == nil { elements[id] = node }
                if let name = ChapterMarkup.anchorName(of: node), named[name] == nil { named[name] = node }
                for child in node.children { index(child) }
            }
            index(root)
            // An older book's names after every id, so that neither hides one.
            self.elements = elements.merging(named) { id, _ in id }
        }

        func element(for fragment: String) -> EPUBXMLNode? {
            BookLink.identifier(for: fragment) { elements[$0] != nil }.flatMap { elements[$0] }
        }
    }

    // MARK: - One link

    /// One link being followed: what it is in, and what it names.
    struct Search {
        let reference: EPUBXMLNode
        let source: Document
        let target: Document
        /// The element the link names. Often an empty `<a id="note_3"/>` at the
        /// head of the note rather than the note.
        let anchor: EPUBXMLNode
        /// The paragraph the link is in.
        let home: EPUBXMLNode?
        /// What the links that look like note numbers lead to, here and in the
        /// document the link is in: where notes begin.
        private let numbered: Set<ObjectIdentifier>

        init?(reference: EPUBXMLNode, in source: Document, load: (String) -> Document?) {
            guard let href = ChapterMarkup.linkHref(of: reference),
                  let (path, fragment) = Self.destination(of: href, in: source.href),
                  let target = path == source.href ? source : load(path),
                  let anchor = target.element(for: fragment),
                  // A link inside the thing it names is not a reference to it.
                  !anchor.holds(reference)
            else { return nil }
            self.reference = reference
            self.source = source
            self.target = target
            self.anchor = anchor
            home = reference.block

            var numbered: Set<ObjectIdentifier> = []
            for document in source === target ? [source] : [source, target] {
                for link in document.links
                    where ChapterMarkup.isMarkedNoteReference(link)
                    || NoteFinder.marker(in: link.allText) != nil {
                    guard let href = ChapterMarkup.linkHref(of: link),
                          let (path, fragment) = Self.destination(of: href, in: document.href),
                          path == target.href, let element = target.element(for: fragment)
                    else { continue }
                    numbered.insert(ObjectIdentifier(element))
                }
            }
            self.numbered = numbered
        }

        /// A link's file and id, when it names a place inside the book.
        private static func destination(of href: String, in base: String) -> (path: String, fragment: String)? {
            let written = href.trimmingCharacters(in: .whitespacesAndNewlines)
            guard BookLink.scheme(of: written) == nil,
                  let fragment = EPUBPackage.fragmentIdentifier(of: written)
            else { return nil }
            return (EPUBPackage.resolve(written, relativeTo: base), fragment)
        }

        /// The element a link in one of the two documents names, when that is
        /// in one of the two as well.
        private func destination(of link: EPUBXMLNode, in document: Document) -> EPUBXMLNode? {
            guard let href = ChapterMarkup.linkHref(of: link),
                  let (path, fragment) = Self.destination(of: href, in: document.href)
            else { return nil }
            return [source, target].first { $0.href == path }?.element(for: fragment)
        }

        // MARK: The rule

        /// The first of these that applies:
        ///
        /// 1. The publisher marked the link as a way back: a jump.
        /// 2. The publisher marked the link as a note's number, or marked what
        ///    it leads to as a note: a note.
        /// 3. The link looks like a note's number, does not open its own
        ///    paragraph, and leads to a paragraph that leads back to the one it
        ///    is in: a note, of which only that paragraph is shown.
        ///
        /// Both halves of the third are needed. A note's own number is a link
        /// too, looks the same and is led back to as well; what tells it apart
        /// is that a note opens with it and a sentence does not. And a contents
        /// page is full of numbers that lead somewhere, and nothing there leads
        /// back.
        ///
        /// A place in a file with no page is shown when none of them applies.
        /// There is nowhere to jump to, and the page marked the link.
        func note(at place: BookLink) -> BookNote? {
            guard !ChapterMarkup.isMarkedBackLink(reference) else { return nil }
            let marker = NoteFinder.marker(in: reference.allText)
            let marked = markedNote
            let start = startOfNote()
            var shown: [EPUBXMLNode] = []
            var isCut = false
            if ChapterMarkup.isMarkedNoteReference(reference) || marked != nil {
                shown = wholeNote(in: marked, from: start)
            } else if marker != nil, let home, let start, start !== home,
                      Self.canBeOneNote(start), leadsBack(from: start, to: home),
                      !home.textBefore(reference).isBlank {
                let whole = wholeNote(in: nil, from: start)
                if !whole.isEmpty { shown = [Self.firstParagraph(of: start)] }
                isCut = whole.textLength > shown.textLength
            }
            if shown.isEmpty, case .offSpine = place { shown = passage(from: start) }
            guard var elements = lifted(shown, marker: marker) else { return nil }
            if NoteFinder.cut(&elements, to: NoteFinder.characterLimit) { isCut = true }
            return BookNote(
                marker: marker, elements: elements, document: target.root, href: target.href,
                place: place, isCut: isCut)
        }

        /// The note the publisher marked around the anchor, unless the link is
        /// inside it: a note that mentions its own number is not opening itself.
        private var markedNote: EPUBXMLNode? {
            var node: EPUBXMLNode? = anchor
            while let candidate = node {
                if ChapterMarkup.isMarkedNote(candidate) { return candidate.holds(reference) ? nil : candidate }
                node = candidate.parent
            }
            return nil
        }

        // MARK: Where it begins

        /// The block the note begins with, going by where its anchor stands, or
        /// nil when that does not say, and the link is then a jump.
        ///
        /// The anchor is that block, or is inside it, or is an empty
        /// `<a id="note_3"/>` printed between two paragraphs. What is round one
        /// of those is round every note in the file, or round the whole chapter,
        /// and opens with the first of them: the note is what comes next. In the
        /// same way a paragraph can hold many notes with a `<br/>` between them,
        /// and shown from its start would be the wrong one.
        private func startOfNote() -> EPUBXMLNode? {
            // By itself in an empty paragraph, it marks what is after that.
            var mark = anchor
            while !mark.hasContent, let parent = mark.parent, !parent.hasContent { mark = parent }
            if !mark.hasContent {
                let around = mark.parent?.block
                if let next = (around ?? target.root).block(after: mark) {
                    guard !next.holds(reference) else { return nil }
                    if let around, isWrapper(around, of: next) { return around }
                    return next
                }
            }
            guard let around = anchor.block else { return anchor.hasContent ? anchor : nil }
            let isParagraph = around.blocks.count == 1
            if around === anchor {
                return isParagraph && around.lines().dropFirst().contains(where: opensNote) ? nil : anchor
            }
            guard !around.holds(reference), !holdsSeveralNotes(around) else { return nil }
            // Words before it do not matter in a paragraph: many a note is named
            // by the way back it ends with. In anything larger they are other
            // paragraphs.
            let before = around.textBefore(anchor)
            guard isParagraph || before.isBlank || NoteFinder.marker(in: before) != nil
                || (anchor.hasContent && isBox(around, round: anchor))
            else { return nil }
            return around
        }

        /// Whether the paragraph the anchor is inside holds a note besides the
        /// one it names, or opens with something else.
        private func holdsSeveralNotes(_ around: EPUBXMLNode) -> Bool {
            if holdsAnotherNote(around, besides: anchor) { return true }
            // Something else in it that a note's number leads to, or that is one.
            if around.firstInside(where: {
                !$0.holds(anchor) && !anchor.holds($0)
                    && (numbered.contains(ObjectIdentifier($0)) || isAnotherNumber($0))
            }) != nil { return true }

            let lines = around.lines()
            let own = lines.firstIndex { line in line.elements.contains { $0 === anchor } }
            for (index, line) in lines.enumerated() where index != own && opensNote(line) { return true }
            guard let own, own > 0 else { return false }
            // It is not the first line, and a note opens there.
            return NoteFinder.opensWithMarker(lines[own].slots)
                || (!anchor.hasContent && lines[own].head.contains { $0 === anchor })
        }

        /// Whether a link is the number of a note besides the one the anchor
        /// names: it leads out of the file to somewhere this link is not, and a
        /// link could lead back to it. A page or a chapter that a note mentions
        /// is a number that leads out as well, but nothing leads back to one.
        private func isAnotherNumber(_ link: EPUBXMLNode) -> Bool {
            guard let href = ChapterMarkup.linkHref(of: link), NoteFinder.marker(in: link.allText) != nil,
                  let (path, _) = Self.destination(of: href, in: target.href), path != target.href,
                  home == nil || destination(of: link, in: target)?.block !== home
            else { return false }
            let marks = link.marksBefore
            return !marks.contains { $0 === anchor } && (link.isNamed || marks.contains(where: \.isNamed))
        }

        /// Whether a line inside a paragraph opens another note: with what a
        /// number leads to, with a number that leads back to somewhere else, or
        /// with a number printed beside a name that a link could know it by.
        private func opensNote(_ line: Line) -> Bool {
            if line.head.contains(where: { numbered.contains(ObjectIdentifier($0)) }) { return true }
            if let link = line.head.first(where: { ChapterMarkup.linkHref(of: $0) != nil }),
               NoteFinder.marker(in: link.allText) != nil {
                return home == nil || destination(of: link, in: target)?.block !== home
            }
            return line.elements.contains(where: \.isNamed) && NoteFinder.opensWithMarker(line.slots)
        }

        /// Whether a block could be a note on its own, with nobody's word for
        /// it. A heading, a section or a whole list that is linked both ways is
        /// a cross-reference, and showing one would show the story.
        private static func canBeOneNote(_ block: EPUBXMLNode) -> Bool {
            ["p", "div", "li", "dd", "dt", "aside", "blockquote", "figcaption", "tr"]
                .contains(block.name.lowercased())
        }

        /// Whether a block holds a link to the paragraph the reference is in.
        ///
        /// Paragraphs are compared and not ids. The way back often names an
        /// empty anchor printed beside the reference, and not the reference.
        /// A link the publisher marked as a note's number does not count: that
        /// one says the block is the text, and this link the note's.
        private func leadsBack(from block: EPUBXMLNode, to home: EPUBXMLNode) -> Bool {
            block.links.contains {
                !ChapterMarkup.isMarkedNoteReference($0) && destination(of: $0, in: target)?.block === home
            }
        }

        /// The one paragraph shown when nobody but the rule says this is a note.
        ///
        /// Two paragraphs of a story can point at each other by number, and the
        /// rule cannot tell those from a note. So it never shows more than the
        /// block that was linked, and of a `div`, which can hold a chapter, no
        /// more than its first paragraph.
        private static func firstParagraph(of block: EPUBXMLNode) -> EPUBXMLNode {
            var shown = block
            while ["div", "blockquote"].contains(shown.name.lowercased()),
                  let next = shown.children.first(where: { ChapterMarkup.isBlock($0.name) && $0.hasContent }),
                  shown.textBefore(next).isBlank {
                shown = next
            }
            return shown
        }

        // MARK: The whole of a note

        /// Every block of a note the publisher vouched for, going on from the
        /// one it begins with.
        private func wholeNote(in marked: EPUBXMLNode?, from start: EPUBXMLNode?) -> [EPUBXMLNode] {
            if let marked {
                if marked === anchor { return [marked] }
                // Inside it is a paragraph of several, so it is not one note.
                let isShared = start == nil
                    && anchor.block.map { marked.holds($0) && holdsSeveralNotes($0) } ?? false
                if !isShared, !holdsAnotherNote(marked, besides: start ?? anchor) { return [marked] }
            }
            guard var note = start else { return [] }
            // An item, or a box drawn round one note, is the note: its second
            // paragraph belongs to it as much as its first.
            while let parent = note.parent, isWrapper(parent, of: note) { note = parent }

            switch note.name.lowercased() {
            case "p": return [note] + paragraphs(following: note)
            case "dt": return [note] + definitions(following: note)
            case "section", "article", "main", "ol", "ul", "dl", "table":
                // A link to the whole list of notes. Which of them it meant is
                // not known, so it goes there like any other link.
                return isListOfNotes(note) ? [] : [note]
            // One that was linked itself is taken at its word.
            case "div" where note !== anchor: return isListOfNotes(note) ? [] : [note]
            // The words over a note are not the note.
            case let name where ChapterMarkup.isHeading(name): return []
            default: return [note]
            }
        }

        private func isListOfNotes(_ block: EPUBXMLNode) -> Bool {
            block.blocks.filter { item in
                beginsNote(item) && !item.blocks.dropFirst().contains(where: beginsNote)
            }.count > 1
        }

        /// What a link into a file with no page shows when it is not to a note:
        /// a table, or a list too long to print. What the link names, and under
        /// a heading everything up to the next one.
        private func passage(from start: EPUBXMLNode?) -> [EPUBXMLNode] {
            guard let start else { return [] }
            if ChapterMarkup.isHeading(start.name) {
                return [start] + start.siblingsAfter.prefix { sibling in
                    !sibling.blocks.contains { ChapterMarkup.isHeading($0.name) }
                }
            }
            let whole = wholeNote(in: nil, from: start)
            return whole.isEmpty ? [start] : whole
        }

        /// Whether `parent` is there for the sake of this one note: it opens
        /// with it, and is a box round it alone.
        private func isWrapper(_ parent: EPUBXMLNode, of note: EPUBXMLNode) -> Bool {
            let before = parent.textBefore(note)
            return (before.isBlank || NoteFinder.marker(in: before) != nil) && isBox(parent, round: note)
        }

        /// Whether `parent` holds no other note and no heading, and is not
        /// simply the box round everything in the file.
        private func isBox(_ parent: EPUBXMLNode, round note: EPUBXMLNode) -> Bool {
            let name = parent.name.lowercased()
            guard ["aside", "li", "dd", "div"].contains(name), !parent.holds(reference),
                  !parent.blocks.contains(where: { ChapterMarkup.isHeading($0.name) }),
                  !holdsAnotherNote(parent, besides: note)
            else { return false }
            if name == "div", let outside = parent.parent, outside.name.lowercased() == "body" {
                return outside.children.contains { $0 !== parent && $0.hasContent }
            }
            return true
        }

        private func holdsAnotherNote(_ container: EPUBXMLNode, besides note: EPUBXMLNode) -> Bool {
            container.blocks.contains { !note.holds($0) && !$0.holds(note) && beginsNote($0) }
        }

        /// Whether a block begins a note of its own, going by the number it
        /// opens with as well: where one note ends and the next begins.
        ///
        /// A file of notes for the whole book holds those of chapters the reader
        /// has not come to. Nothing in this one refers to them, and with no way
        /// back in them either, all that says they are notes is `13.` printed at
        /// the head of a block that has a name for a link to know it by. Not
        /// asked of a paragraph of the story, which may well open with a number.
        private func beginsNote(_ block: EPUBXMLNode) -> Bool {
            if startsNote(block) { return true }
            let marks = block.marksBefore
            if marks.contains(where: { numbered.contains(ObjectIdentifier($0)) }) { return true }
            guard marks.contains(where: \.isNamed) || block.firstInside(where: \.isNamed) != nil,
                  let opening = block.lines(first: 1).first
            else { return false }
            return NoteFinder.opensWithMarker(opening.slots)
        }

        /// Whether a block begins a note of its own.
        private func startsNote(_ block: EPUBXMLNode) -> Bool {
            if ChapterMarkup.isMarkedNote(block) { return true }
            if block.firstInside(where: { numbered.contains(ObjectIdentifier($0)) }) != nil { return true }
            let links = block.links
            // It opens with its number, which leads back to the text.
            if let first = links.first, NoteFinder.marker(in: first.allText) != nil,
               block.textBefore(first).isBlank { return true }
            // It holds ways back, and none to the text this link is in.
            let waysBack = links.filter { ChapterMarkup.isMarkedBackLink($0) || isArrow($0.allText) }
            return !waysBack.isEmpty
                && !waysBack.contains { destination(of: $0, in: target)?.block === home }
        }

        /// The rest of a note set as plain paragraphs one after another: up to
        /// the next note, a heading or a rule.
        ///
        /// Only paragraphs of the same class as the first. And none at all where
        /// the note is a paragraph like the one it is a note to, in the same
        /// file: nothing then says where the note ends and the story goes on.
        private func paragraphs(following note: EPUBXMLNode) -> [EPUBXMLNode] {
            if source === target, let home, home.name == note.name, home["class"] == note["class"] { return [] }
            var found: [EPUBXMLNode] = []
            for sibling in note.siblingsAfter {
                let name = sibling.name.lowercased()
                if !ChapterMarkup.isBlock(name), name != "pre", !sibling.hasContent { continue }
                guard !sibling.holds(reference), !sibling.blocks.contains(where: beginsNote) else { break }
                guard name == "p" ? sibling["class"] == note["class"]
                    : ["blockquote", "ul", "ol", "dl", "pre", "figure"].contains(name)
                else { break }
                found.append(sibling)
            }
            return found
        }

        /// The meanings after a term, for a book that sets its notes as a list
        /// of definitions with the number as the term.
        private func definitions(following term: EPUBXMLNode) -> [EPUBXMLNode] {
            Array(term.siblingsAfter.prefix { $0.name.lowercased() == "dd" })
        }

        // MARK: Lifting it out

        /// Copies of the note's elements without the ways back and without the
        /// number it opens with, or nil when that leaves nothing to read.
        private func lifted(_ shown: [EPUBXMLNode], marker: String?) -> [EPUBXMLNode]? {
            let links = shown.flatMap(\.links)
            func isWayBack(_ link: EPUBXMLNode) -> Bool {
                if ChapterMarkup.isMarkedBackLink(link) || isArrow(link.allText) { return true }
                let element = destination(of: link, in: target)
                if let block = element?.block { return block === home || isOtherReference(block, to: shown, by: link) }
                // The number of a note several chapters share leads back to one
                // of the others, which has not been read.
                return element == nil && NoteFinder.marker(in: link.allText) != nil
            }

            // From either end, past spaces and brackets: a way back is the first
            // thing in a note or the last. A link in the middle of a sentence is
            // part of the sentence, wherever it goes.
            var dropped = Set(links.filter { ChapterMarkup.isMarkedBackLink($0) || isArrow($0.allText) }
                .map(ObjectIdentifier.init))
            let runs = shown.flatMap { Self.runs(in: $0) }
            func drop(from end: some Sequence<Run>) -> Bool {
                var any = false
                for run in end {
                    if let link = run.link {
                        if dropped.contains(ObjectIdentifier(link)) { any = true; continue }
                        guard isWayBack(link) else { break }
                        dropped.insert(ObjectIdentifier(link))
                        any = true
                    } else if !run.text.allSatisfy({ $0.isWhitespace || "[]()".contains($0) }) {
                        break
                    }
                }
                return any
            }
            let opensWithLink = drop(from: runs)
            let endsWithLink = drop(from: runs.reversed())

            let ordinals = Dictionary(
                uniqueKeysWithValues: target.links.enumerated().map { (ObjectIdentifier($1), $0) })
            let copies = shown.map { $0.copy(without: dropped, ordinals: ordinals) }
            NoteFinder.trimOpening(copies, marker: opensWithLink ? nil : marker, brackets: opensWithLink)
            if endsWithLink { NoteFinder.trimEnd(copies) }
            let readable = copies.filter(\.hasContent)
            return readable.isEmpty ? nil : readable
        }

        /// Whether a paragraph refers to this note too, and the link is one of
        /// several ways back: `3 a b c`. Another note that mentions this one is
        /// not such a paragraph, and the link to it is part of what is said.
        private func isOtherReference(
            _ block: EPUBXMLNode, to shown: [EPUBXMLNode], by link: EPUBXMLNode,
        ) -> Bool {
            guard NoteFinder.marker(in: link.allText) != nil, !startsNote(block) else { return false }
            let document = block.root === source.root ? source : target
            return block.links.contains { other in
                guard let element = destination(of: other, in: document) else { return false }
                return shown.contains { $0.holds(element) || element.holds($0) }
            }
        }

        private func isArrow(_ label: String) -> Bool {
            let shown = label.unicodeScalars.filter {
                !$0.properties.isWhitespace && $0 != "\u{FE0E}" && $0 != "\u{FE0F}"
            }
            return !shown.isEmpty && shown.allSatisfy { "↩↑←↵⏎⤴⬆⇑^".unicodeScalars.contains($0) }
        }

        /// One stretch of a note's text, and the link it is in.
        struct Run {
            let text: String
            let link: EPUBXMLNode?
        }

        private static func runs(in element: EPUBXMLNode) -> [Run] {
            var found: [Run] = []
            func walk(_ node: EPUBXMLNode, link: EPUBXMLNode?) {
                let link = ChapterMarkup.linkHref(of: node) == nil ? link : node
                if !node.text.isEmpty { found.append(Run(text: node.text, link: link)) }
                // A picture is something to read, so it stops the search.
                if node.isPicture { found.append(Run(text: "\u{FFFC}", link: link)) }
                for child in node.children {
                    walk(child, link: link)
                    if !child.tail.isEmpty { found.append(Run(text: child.tail, link: link)) }
                }
            }
            walk(element, link: nil)
            return found
        }
    }

    // MARK: - Tidying a copy

    /// Takes the number a note opens with off a copy of it, and the space it
    /// leaves.
    ///
    /// - Parameters:
    ///   - marker: the reference's own number, when it is still there to be
    ///     taken off. A number that is only followed by a space is left: `1 May
    ///     1790` opens a note as well as `1 See above` does, and a number shown
    ///     twice is better than a date with its day gone.
    ///   - brackets: the number was a link and has been dropped, so what may be
    ///     left is what it was dressed in: `[]`, or the full stop after it.
    static func trimOpening(_ elements: [EPUBXMLNode], marker: String?, brackets: Bool) {
        var marker = marker
        var dressing = brackets
        for slot in elements.flatMap(\.textSlots) {
            var text = slot.text.drop(while: \.isWhitespace)
            if dressing, let first = text.first {
                if "[(".contains(first) {
                    let rest = text.dropFirst().drop(while: \.isWhitespace)
                    if rest.first == "]" || rest.first == ")" {
                        text = rest.dropFirst().drop(while: \.isWhitespace)
                    } else if rest.isEmpty {
                        text = rest
                    }
                }
                if let next = text.first, ".:)]".contains(next) {
                    text = text.dropFirst().drop(while: \.isWhitespace)
                }
            } else if let wanted = marker, !text.isEmpty {
                guard let rest = withoutMarker(String(text), wanted, isWhole: slot.isWholeElement) else {
                    slot.text = String(text)
                    return
                }
                text = rest[...]
                marker = nil
                dressing = true
            }
            slot.text = String(text)
            if !text.isEmpty { return }
        }
    }

    /// Whether words open with a note's number, whichever it is, set apart from
    /// what follows it as `withoutMarker` asks.
    private static func opensWithMarker(_ slots: [TextSlot]) -> Bool {
        guard let first = slots.first(where: { !$0.text.isBlank }) else { return false }
        if first.isWholeElement, marker(in: first.text) != nil { return true }
        let text = slots.map(\.text).joined().drop(while: \.isWhitespace)
        var rest = text
        if rest.first == "[" || rest.first == "(" { rest = rest.dropFirst().drop(while: \.isWhitespace) }
        guard let opening = rest.first else { return false }
        let number = String(rest.prefix { symbols.contains(opening) ? $0 == opening : $0.isLetter || $0.isNumber })
        guard marker(in: number) != nil else { return false }
        return withoutMarker(String(text), plainFigures(number), isWhole: false) != nil
    }

    /// What is left of a note's opening words without its number, or nil when
    /// they do not open with it.
    private static func withoutMarker(_ text: String, _ marker: String, isWhole: Bool) -> String? {
        var rest = Substring(text)
        let bracketed = rest.first == "[" || rest.first == "("
        if bracketed { rest = rest.dropFirst().drop(while: \.isWhitespace) }
        let opening = rest.prefix(marker.count)
        guard plainFigures(String(opening)).lowercased() == marker.lowercased() else { return nil }
        rest = rest.dropFirst(marker.count)
        if bracketed {
            rest = rest.drop(while: \.isWhitespace)
            guard rest.first == "]" || rest.first == ")" else { return nil }
            rest = rest.dropFirst()
            if rest.first == "." || rest.first == ":" { rest = rest.dropFirst() }
        } else if let next = rest.first {
            if ".:)]".contains(next) {
                rest = rest.dropFirst()
                // `1.5 miles` opens with a measurement.
                if let after = rest.first, after.isNumber { return nil }
            } else if !(marker.first.map(symbols.contains) ?? false),
                      !["\u{00A0}", "\u{2002}", "\u{2003}"].contains(next) {
                return nil
            }
        } else if !isWhole {
            return nil
        }
        return String(rest.drop(while: \.isWhitespace))
    }

    /// Takes the space, and the empty brackets, a dropped way back leaves at
    /// the end of a note.
    static func trimEnd(_ elements: [EPUBXMLNode]) {
        for slot in elements.flatMap(\.textSlots).reversed() {
            var text = Substring(slot.text)
            func trim() { while let last = text.last, last.isWhitespace { text.removeLast() } }
            trim()
            if let last = text.last, last == "]" || last == ")" {
                let opening: Character = last == "]" ? "[" : "("
                let inner = text.dropLast()
                if let start = inner.lastIndex(where: { !$0.isWhitespace }), inner[start] == opening {
                    text = inner[..<start]
                    trim()
                }
            }
            slot.text = String(text)
            if !text.isEmpty { return }
        }
    }

    /// Cuts a note at a length, between two words, and says whether it did.
    static func cut(_ elements: inout [EPUBXMLNode], to limit: Int) -> Bool {
        var left = limit
        for (index, element) in elements.enumerated() where cut(element, &left) {
            elements.removeSubrange((index + 1)...)
            return true
        }
        return false
    }

    private static func cut(_ node: EPUBXMLNode, _ left: inout Int) -> Bool {
        if cut(&node.text, &left) {
            node.removeChildren(from: 0)
            return true
        }
        for (index, child) in node.children.enumerated() {
            let inside = cut(child, &left)
            if inside { child.tail = "" }
            if inside || cut(&child.tail, &left) {
                node.removeChildren(from: index + 1)
                return true
            }
        }
        return false
    }

    /// A run of spaces counts as one, which is what it is drawn as.
    private static func cut(_ text: inout String, _ left: inout Int) -> Bool {
        var wasSpace = false
        var lastSpace: String.Index?
        for index in text.indices {
            let character = text[index]
            let isSpace = character.isWhitespace
            if isSpace, !wasSpace { lastSpace = index }
            left -= isSpace ? (wasSpace ? 0 : 1) : character.utf16.count
            wasSpace = isSpace
            if left < 0 {
                text = String(text[..<(lastSpace ?? index)]) + "\u{2026}"
                return true
            }
        }
        return false
    }
}

// MARK: - Reading the tree

private extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}

private extension [EPUBXMLNode] {
    /// How much there is to read, with runs of spaces counted once.
    var textLength: Int {
        reduce(0) { $0 + $1.allText.split(whereSeparator: \.isWhitespace).reduce(0) { $0 + $1.utf16.count + 1 } }
    }
}

/// One place in a tree that holds text, which is either an element's own words
/// or the words after it.
private struct TextSlot {
    let node: EPUBXMLNode
    let isTail: Bool

    var text: String {
        get { isTail ? node.tail : node.text }
        nonmutating set { if isTail { node.tail = newValue } else { node.text = newValue } }
    }

    /// Whether these words are the whole of an element: `<sup>3</sup>`, or the
    /// `<dt>3</dt>` of notes set as a list of definitions.
    var isWholeElement: Bool { !isTail && node.children.isEmpty }
}

/// What is read between one break and the next.
private struct Line {
    /// What begins on it, but for the element it is a line of.
    var elements: [EPUBXMLNode] = []
    /// Those of them with no words before them on the line.
    var head: [EPUBXMLNode] = []
    var slots: [TextSlot] = []
    var hasContent = false

    mutating func add(_ slot: TextSlot) {
        slots.append(slot)
        if !slot.text.isBlank { hasContent = true }
    }

    mutating func add(_ element: EPUBXMLNode) {
        elements.append(element)
        if !hasContent { head.append(element) }
        if element.isPicture { hasContent = true }
    }
}

private extension EPUBXMLNode {
    /// Whether `node` is this element or inside it.
    func holds(_ node: EPUBXMLNode) -> Bool {
        var candidate: EPUBXMLNode? = node
        while let current = candidate {
            if current === self { return true }
            candidate = current.parent
        }
        return false
    }

    var root: EPUBXMLNode {
        var top = self
        while let parent = top.parent { top = parent }
        return top
    }

    /// This element, or the nearest one round it, that makes a paragraph.
    var block: EPUBXMLNode? {
        var candidate: EPUBXMLNode? = self
        while let current = candidate {
            if ChapterMarkup.isBlock(current.name) { return current }
            candidate = current.parent
        }
        return nil
    }

    func firstInside(where matches: (EPUBXMLNode) -> Bool) -> EPUBXMLNode? {
        if matches(self) { return self }
        for child in children {
            if let hit = child.firstInside(where: matches) { return hit }
        }
        return nil
    }

    private func all(where matches: (EPUBXMLNode) -> Bool) -> [EPUBXMLNode] {
        (matches(self) ? [self] : []) + children.flatMap { $0.all(where: matches) }
    }

    /// The paragraph-making elements in this one, itself included.
    var blocks: [EPUBXMLNode] { all { ChapterMarkup.isBlock($0.name) } }

    var links: [EPUBXMLNode] { all { ChapterMarkup.linkHref(of: $0) != nil } }

    /// Whether a link could lead to this element.
    var isNamed: Bool { self["id"] != nil || ChapterMarkup.anchorName(of: self) != nil }

    /// This element divided wherever a line of it has to end: at a `<br/>`, and
    /// round each paragraph in it. What has nothing to read in it is part of the
    /// line after, so an anchor by itself is with the words it was put before.
    ///
    /// - Parameter limit: how many are wanted.
    func lines(first limit: Int = .max) -> [Line] {
        var lines = [Line()]
        /// False once there are enough.
        func divide() -> Bool {
            guard lines[lines.count - 1].hasContent else { return true }
            guard lines.count < limit else { return false }
            lines.append(Line())
            return true
        }
        func walk(_ node: EPUBXMLNode) -> Bool {
            let isDivided = node !== self && ChapterMarkup.isBlock(node.name)
            if isDivided || node.name.lowercased() == "br", !divide() { return false }
            if node !== self { lines[lines.count - 1].add(node) }
            lines[lines.count - 1].add(TextSlot(node: node, isTail: false))
            for child in node.children {
                guard walk(child) else { return false }
                lines[lines.count - 1].add(TextSlot(node: child, isTail: true))
            }
            return !isDivided || divide()
        }
        _ = walk(self)
        return lines
    }

    /// The first thing in this element that makes a paragraph and has something
    /// in it, after an empty `mark`. Nil when there are words before it.
    func block(after mark: EPUBXMLNode) -> EPUBXMLNode? {
        var isPast = false
        var found: EPUBXMLNode?
        /// False once there is an answer.
        func walk(_ node: EPUBXMLNode) -> Bool {
            if node === mark {
                isPast = true
                return true
            }
            if isPast {
                if ChapterMarkup.isBlock(node.name), node.hasContent {
                    found = node
                    return false
                }
                guard node.text.isBlank, !node.isPicture else { return false }
            }
            for child in node.children {
                guard walk(child), !isPast || child.tail.isBlank else { return false }
            }
            return true
        }
        _ = walk(self)
        return found
    }

    /// Everything empty that is printed between this element and what was last
    /// there to read before it, among the elements beside it.
    var marksBefore: [EPUBXMLNode] {
        guard let parent, let index = parent.children.firstIndex(where: { $0 === self }) else { return [] }
        return parent.children[..<index].reversed()
            .prefix { $0.tail.isBlank && !$0.hasContent }
            .flatMap { $0.all { _ in true } }
    }

    var isPicture: Bool { ["img", "image", "svg"].contains(name.lowercased()) }

    var hasContent: Bool { !allText.isBlank || firstInside(where: \.isPicture) != nil }

    var siblingsAfter: ArraySlice<EPUBXMLNode> {
        guard let parent, let index = parent.children.firstIndex(where: { $0 === self }) else { return [] }
        return parent.children[(index + 1)...]
    }

    /// The words in this element before `node`, which is somewhere inside it.
    /// A picture counts as one.
    func textBefore(_ node: EPUBXMLNode) -> String {
        var words = ""
        func walk(_ current: EPUBXMLNode) -> Bool {
            if current === node { return true }
            words += current.text
            if current.isPicture { words += "\u{FFFC}" }
            for child in current.children {
                if walk(child) { return true }
                words += child.tail
            }
            return false
        }
        _ = walk(self)
        return words
    }

    /// Every place in this element that holds text, in reading order. Its own
    /// tail is not one: that belongs to what it was in.
    var textSlots: [TextSlot] {
        [TextSlot(node: self, isTail: false)]
            + children.flatMap { $0.textSlots + [TextSlot(node: $0, isTail: true)] }
    }

    /// A copy that stands on its own, with the words after it left behind.
    func copy(without dropped: Set<ObjectIdentifier>, ordinals: [ObjectIdentifier: Int]) -> EPUBXMLNode {
        let copy = EPUBXMLNode(name: name, attributes: attributes)
        copy.text = text
        copy.linkOrdinal = ordinals[ObjectIdentifier(self)]
        for child in children {
            let inside = child.copy(without: dropped, ordinals: ordinals)
            inside.tail = child.tail
            copy.add(inside)
            if dropped.contains(ObjectIdentifier(child)) { copy.remove(inside) }
        }
        return copy
    }
}

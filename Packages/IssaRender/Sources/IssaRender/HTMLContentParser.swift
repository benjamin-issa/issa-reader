import Foundation
import IssaEPUB

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Turns an EPUB chapter's XHTML into styled text, keeping every element id so
/// media-overlay fragments can later be located exactly.
///
/// This is deliberately a scoped subset of HTML and CSS rather than a browser.
/// It covers what reflowable trade fiction actually uses — block and inline
/// flow, headings, emphasis, lists, blockquotes, breaks — and reports anything
/// beyond that so the caller can route the chapter to a web view instead.
///
/// The CSS half is `EPUBStyleSheet`, and it is why a book's italics appear at
/// all: emphasis in a real trade ebook is very often a class rather than an
/// `<em>`, and so are the first-line indent and the justification that make a
/// page look like a page. What that subset will and will not read — and why it
/// will never read anything that changes *which characters* are rendered — is
/// written there.
/// Not `Sendable`: it holds an image loader that vends artwork — `UIImage`,
/// `NSImage` or `ArchivePlate` — which is not. Parsing happens on one actor at
/// a time, so this costs nothing.
public struct HTMLContentParser {
    /// `NSAttributedString` is immutable but predates `Sendable`, and this
    /// struct only ever holds a finished, never-mutated instance.
    public struct Result: @unchecked Sendable {
        public let text: NSAttributedString
        /// Fragment id to its character range in `text`. This is what makes
        /// highlighting a shape draw rather than a DOM query.
        public let fragmentRanges: [String: NSRange]
        /// The links a tap can follow, in reading order. Empty unless the
        /// parser was given `isLiveLink`.
        public let links: [ChapterLink]
        /// Where each character of `text` is in the file it was drawn from, as
        /// Storyteller 3.0 counts one.
        public let offsets: TextOffsetMap
        /// Structure this parser could not represent faithfully.
        public let complexity: ChapterComplexity
    }

    private let style: ReaderStyle
    private let loadImage: ((String) -> (any ChapterArtwork)?)?
    private let loadStyleSheet: ((String) -> EPUBStyleSheet?)?
    private let isLiveLink: ((String) -> Bool)?
    private let maxImageWidth: CGFloat
    private let maxImageHeight: CGFloat
    private let columnWidth: CGFloat
    private let fonts = FontCache()

    /// One chapter's fonts, resolved once each.
    ///
    /// `attributes(for:)` runs per attribute run — hundreds of times on an
    /// ordinary chapter, thousands on a marked-up one — and `bodyFont` runs a
    /// CoreText descriptor match every time, plus a second one for `<strong>`,
    /// for one of about four distinct answers. Within a parse the style is
    /// fixed, so the only things that vary are these three.
    ///
    /// Owned by the parser and thrown away with it, rather than kept for the
    /// process. That is the part that matters: fonts are registered *while the
    /// app runs* — the bundled faces at launch, a reader's imported face
    /// whenever they add one, a book's own embedded face when it opens — so an
    /// answer cached before a registration is an answer to a different
    /// question, and a process-wide cache would serve the system fallback for
    /// the rest of the session. A parse begins and ends after whichever
    /// registration it depends on.
    private final class FontCache {
        private struct Key: Hashable {
            let italic: Bool
            let bold: Bool
            let scale: CGFloat
        }

        private var faces: [Key: PlatformFont] = [:]

        func face(
            italic: Bool, bold: Bool, scale: CGFloat, resolve: () -> PlatformFont,
        ) -> PlatformFont {
            let key = Key(italic: italic, bold: bold, scale: scale)
            if let hit = faces[key] { return hit }
            let face = resolve()
            faces[key] = face
            return face
        }
    }

    /// - Parameters:
    ///   - loadImage: given an archive path, the artwork: its size is read at
    ///     once, its pixels only when drawn (`ChapterArtwork`). Supplying it is
    ///     what lets illustrations occupy real space and actually draw; without
    ///     it, images are skipped and an illustrated chapter reads as empty.
    ///     Results are expected to be cached by the caller — a chapter asks once
    ///     per plate.
    ///   - maxImageWidth: the column width images are scaled to fit.
    ///   - maxImageHeight: the page height images are scaled to fit. Without
    ///     it a tall plate was scaled to the column and left taller than the
    ///     page: `computePages` gives that oversized line a page of its own
    ///     whose content extent exceeds the canvas, `draw` clips to the canvas,
    ///     and the rest of the picture is painted outside it — unreachable on
    ///     every page, with the page turn skipping straight past. A full-page
    ///     cover or map showed only its top.
    ///   - columnWidth: what a percentage length resolves against — a
    ///     `text-indent: 4.688%` is 4.688% of *this*. Named separately from
    ///     `maxImageWidth` even though the reader passes the same number for
    ///     both: they coincide because a picture is scaled to the column, not
    ///     because they are the same quantity, and the callers that parse for
    ///     search or for the Ask index pass neither.
    ///   - loadStyleSheet: given an archive path, that sheet already parsed.
    ///     Supplying it is what makes a book's own formatting appear; without
    ///     it the chapter renders exactly as it did before there was a CSS
    ///     reader. Expected to be cached by the caller — every chapter of a book
    ///     links the same two or three sheets.
    ///
    ///     Deliberately **not** supplied by the Ask indexer or the in-book
    ///     search, which parse the same chapters for their text. The rendered
    ///     *string* must not depend on styling — every passage offset and
    ///     spoiler boundary is measured in it — so the whitelist in
    ///     `EPUBStyleSheet` admits only properties that produce attributes, and
    ///     `IndexOffsetTests` holds that invariant down.
    ///   - isLiveLink: given an href as the book wrote it, whether tapping it
    ///     would do anything. The links it accepts are drawn as links and
    ///     listed in `Result.links`; `nil` marks none, for the television,
    ///     which has nothing to tap with, for the reader who switched links
    ///     off, and for Ask and the in-book search, which want only the words.
    ///
    ///     **It never changes a character.** A link is a colour, a line under
    ///     the words and a number, and the string, the fragment ranges and so
    ///     every saved place are the same with it as without it.
    public init(
        style: ReaderStyle,
        maxImageWidth: CGFloat = 320,
        maxImageHeight: CGFloat = .greatestFiniteMagnitude,
        columnWidth: CGFloat = 320,
        loadImage: ((String) -> (any ChapterArtwork)?)? = nil,
        loadStyleSheet: ((String) -> EPUBStyleSheet?)? = nil,
        isLiveLink: ((String) -> Bool)? = nil,
    ) {
        self.style = style
        self.maxImageWidth = maxImageWidth
        self.maxImageHeight = maxImageHeight
        self.columnWidth = columnWidth
        self.loadImage = loadImage
        self.loadStyleSheet = loadStyleSheet
        self.isLiveLink = isLiveLink
    }

    public func parse(xhtml data: Data, baseHref: String) throws -> Result {
        // A chapter is HTML its author wrote, and routinely says `&nbsp;` or
        // `&eacute;` — names XML does not define, which `XMLParser` treats as
        // fatal under the HTML5 DOCTYPE or none. IssaEPUB rewrites the whole
        // HTML 4.01 set to numeric references first; this renderer used to
        // keep a table of its own that stopped forty-eight names short, and a
        // chapter using any of those (`&asymp;`, `&sum;`, the double arrows)
        // would not open, and dropped out of search and the Ask index.
        let root = try EPUBXML.parse(data, substitutingHTMLEntities: true)
        return parse(elements: [root.firstDescendant(named: "body") ?? root], in: root, baseHref: baseHref)
    }

    /// Renders part of a document by itself, as the chapter around it would
    /// have been: a note, lifted out of the book by `NoteFinder` and shown on
    /// its own.
    ///
    /// - Parameters:
    ///   - elements: what to render, one after another.
    ///   - document: the document they were written in, whose stylesheets are
    ///     the ones that apply to them.
    ///   - baseHref: that document's archive path.
    public func parse(elements: [EPUBXMLNode], in document: EPUBXMLNode, baseHref: String) -> Result {
        let output = NSMutableAttributedString()
        var ranges: [String: NSRange] = [:]
        var complexity = ChapterComplexity()
        var links = LinkTally()
        var source = TextOffsetMap.Tally()
        var context = Context(
            style: style, baseHref: baseHref, sheet: Self.styleSheet(
                for: document, baseHref: baseHref, load: loadStyleSheet))
        for element in elements {
            render(
                node: element, into: output, ranges: &ranges, links: &links,
                source: &source, complexity: &complexity, context: &context)
        }

        // Trimming the ends shifts every recorded range, so they move with it;
        // an off-by-one here misplaces every highlight in the chapter.
        let originalLength = output.length
        let trimmed = Self.trimTrailingNewlines(output)
        let offset = Self.leadingTrimOffset(of: output)
        let adjusted = offset == 0 && trimmed.length == originalLength
            ? ranges
            : ranges.compactMapValues { range -> NSRange? in
                let location = range.location - offset
                // A place with no text: kept at the start when the trimmed
                // space before the text held it, dropped past the end.
                if range.length == 0 {
                    guard location < trimmed.length else { return nil }
                    return NSRange(location: max(location, 0), length: 0)
                }
                guard location >= 0, location < trimmed.length else { return nil }
                return NSRange(location: location, length: min(range.length, trimmed.length - location))
            }
        // Once, and not once for each link.
        let words = trimmed.string as NSString
        return Result(
            text: trimmed, fragmentRanges: adjusted,
            links: links.found.compactMap { Self.trimmed($0, by: offset, in: words) }
                .sorted { $0.ordinal < $1.ordinal },
            offsets: source.finished(trimming: offset, to: trimmed.length),
            complexity: complexity)
    }

    /// A link moved with the text when the ends were trimmed, and drawn in to
    /// its first and last characters that are not blank. Nil when that leaves
    /// none: a link round a space is nothing anyone could aim at.
    private static func trimmed(_ link: ChapterLink, by offset: Int, in text: NSString) -> ChapterLink? {
        func isBlank(_ index: Int) -> Bool {
            [9, 10, 13, 32, 0xA0].contains(text.character(at: index))
        }
        var start = max(link.range.location - offset, 0)
        var end = min(NSMaxRange(link.range) - offset, text.length)
        while start < end, isBlank(start) { start += 1 }
        while end > start, isBlank(end - 1) { end -= 1 }
        guard end > start else { return nil }
        return ChapterLink(
            range: NSRange(location: start, length: end - start), href: link.href,
            ordinal: link.ordinal, isMarkedNote: link.isMarkedNote)
    }

    // MARK: - Rendering

    /// The links met so far. Every one is counted and only the live ones kept,
    /// so that a link's number does not depend on which of the others lead
    /// anywhere: `ChapterMarkup.links(in:)` counts them the same way.
    private struct LinkTally {
        var count = 0
        var found: [ChapterLink] = []
    }

    /// Text set above the line or below it: a note's number, an ordinal, a
    /// chemical formula.
    private struct Script {
        let isRaised: Bool
        /// The size of the text it stands beside, which is what its own size
        /// and its shift are measured from.
        let bodyScale: CGFloat
    }

    private struct Context {
        var style: ReaderStyle
        /// Path of the document being parsed, so image srcs resolve correctly.
        var baseHref: String
        /// This document's cascade, empty when the caller supplied none.
        var sheet: EPUBStyleSheet
        var bold = false
        var italic = false
        var sizeScale: CGFloat = 1
        /// Set by `<h1>`–`<h6>` and by nothing else.
        ///
        /// The leading and paragraph-spacing rules below used to ask
        /// `sizeScale > 1.2` instead, which meant the same thing only while
        /// headings were the one thing that could change the size. A book's own
        /// `font-size: 1.3em` on an ordinary paragraph would otherwise have
        /// given it a heading's tight leading and a heading's gap beneath.
        var isHeading = false
        var blockquoteDepth = 0
        var listDepth = 0
        var isPreformatted = false
        var alignment: NSTextAlignment?
        /// How far the book asked for the first line of a paragraph to be
        /// pushed in, past whatever indent a blockquote or list already
        /// applies. The request rather than a number of points: a percentage
        /// is of the column, and the column changes when the window does — see
        /// `ChapterLayout.reindent(forColumnWidth:)`.
        var textIndent: EPUBStyleSheet.Length?
        var underlined = false
        /// Set by `<sup>`, `<sub>` and `vertical-align`.
        var script: Script?
        /// The number of the live link this text is in.
        var link: Int?
    }

    /// The rules in force for one document, in the order it links them.
    ///
    /// Document order, not manifest order: CSS breaks a tie between two equally
    /// specific rules by which came last, and the manifest is sorted by href.
    /// `<style>` in the document's own head comes after its links, as a browser
    /// would have it.
    static func styleSheet(
        for root: EPUBXMLNode, baseHref: String, load: ((String) -> EPUBStyleSheet?)?,
    ) -> EPUBStyleSheet {
        var sheet = EPUBStyleSheet()
        guard let head = root.firstDescendant(named: "head") else { return sheet }
        for link in head.children("link") {
            let relation = (link["rel"] ?? "").lowercased()
            let type = (link["type"] ?? "").lowercased()
            guard relation.contains("stylesheet") || type == "text/css",
                  let href = link["href"], !href.isEmpty,
                  let linked = load?(EPUBPackage.resolve(href, relativeTo: baseHref))
            else { continue }
            sheet.add(linked)
        }
        for block in head.children("style") where !block.allText.isEmpty {
            sheet.add(css: block.allText)
        }
        return sheet
    }

    private func render(
        node: EPUBXMLNode,
        into output: NSMutableAttributedString,
        ranges: inout [String: NSRange],
        links: inout LinkTally,
        source: inout TextOffsetMap.Tally,
        complexity: inout ChapterComplexity,
        context: inout Context,
    ) {
        let start = output.length
        var child = context
        var followed: (href: String, ordinal: Int)?

        switch node.name.lowercased() {
        case "script", "style", "head", "title":
            // Recorded before the return, not after it. The only assignment to
            // `hasScripting` sat forty lines below this early exit and was
            // therefore unreachable, so the flag was permanently false and
            // `requiresWebView` never fired: a chapter carrying <script> was
            // silently linearised by the native path instead of being routed to
            // a web view, and its interactive content dropped with no fallback.
            if node.name.lowercased() == "script" { complexity.hasScripting = true }
            source.pass(over: node)
            return

        case "b", "strong":
            child.bold = true
        case "i", "em", "cite", "dfn":
            child.italic = true
        case "h1": child.bold = true; child.sizeScale = 1.9; child.isHeading = true
        case "h2": child.bold = true; child.sizeScale = 1.6; child.isHeading = true
        case "h3": child.bold = true; child.sizeScale = 1.35; child.isHeading = true
        case "h4", "h5", "h6": child.bold = true; child.sizeScale = 1.15; child.isHeading = true
        case "blockquote":
            child.blockquoteDepth += 1
        case "ul", "ol":
            child.listDepth += 1
        case "pre", "code":
            child.isPreformatted = true
        case "sup", "sub":
            // One step, however deeply nested: a book that wraps a raised
            // class round a `<sup>` means one small number, not a tiny one
            // floating over it.
            child.script = context.script
                ?? Script(isRaised: node.name.lowercased() == "sup", bodyScale: context.sizeScale)
        case "a":
            if let href = ChapterMarkup.linkHref(of: node) {
                // A link copied into a note keeps the number it has in its own
                // document, which is the file it will be followed from.
                let ordinal = node.linkOrdinal ?? links.count
                links.count += 1
                if isLiveLink?(href) == true {
                    child.link = ordinal
                    followed = (href, ordinal)
                }
            }

        case "br":
            source.draw(at: output.length)
            source.pass(over: node)
            output.append(NSAttributedString(string: "\n", attributes: attributes(for: context)))
            return

        case "img", "image":
            complexity.imageCount += 1
            appendImage(node: node, to: output, context: child)
            if output.length > start { source.draw(at: start) }
            source.pass(over: node)
            // Not a bare `return`: an id on the image itself — a contents
            // entry's `#plate-3`, a hand-made overlay's `<par>` — is as much a
            // place in the chapter as one on a sentence, and returning before
            // the bookkeeping below left it pointing nowhere.
            recordFragment(of: node, from: start, in: output, ranges: &ranges)
            return

        case "svg":
            // The standard EPUB cover is an <svg> wrapping a raster <image>, so
            // this must descend rather than bail — bailing is what made every
            // Gutenberg book open on a blank page. Genuine vector drawing is
            // counted as complexity; a bare raster wrapper is not.
            if Self.containsVectorDrawing(node) {
                complexity.hasVectorArt = true
            }

        case "table":
            complexity.hasTables = true
        case "video", "audio", "iframe", "object", "embed":
            complexity.hasEmbeddedMedia = true
        default:
            break
        }

        // What the book's own stylesheet says about this element, applied over
        // the tag's meaning rather than under it: an author's rule beats the
        // browser's default for the same element, which is what `<em>` and
        // `<strong>` amount to here. An `<em>` *inside* a class-styled
        // paragraph is unaffected — the class is the paragraph's, and the
        // emphasis is inherited down to it through `child`.
        //
        // An inline `style=` counts on its own. Asking only whether the sheet
        // had rules made identical markup render styled in one book and plain
        // in another, depending on whether anything unrelated in its CSS
        // happened to parse — and the books formatted chiefly by `style=`
        // (word-processor conversions) are the ones whose sheets say least.
        if !context.sheet.isEmpty || node["style"] != nil {
            let asked = context.sheet.declarations(
                tag: node.name, classes: node["class"], identifier: node["id"],
                inlineStyle: node["style"])
            if let italic = asked.italic { child.italic = italic }
            if let bold = asked.bold { child.bold = bold }
            if let underlined = asked.underlined { child.underlined = underlined }
            if let scale = asked.fontScale {
                // Relative to the parent, replacing the tag's own size rather
                // than compounding with it: `h1 {font-size: 1.3em}` is a
                // smaller heading, not a 2.5x one.
                //
                // Bounded, because `em` does compound through nesting — two
                // nested `2em`s are already four — and a line taller than the
                // page cannot be paged through. That is the same reason
                // `maxImageHeight` bounds a plate: content drawn outside the
                // canvas is content the reader can never reach.
                child.sizeScale = min(context.sizeScale * CGFloat(scale), Self.maximumFontScale)
            }
            if let alignment = asked.alignment {
                child.alignment = Self.alignment(alignment, under: context.style.justification)
                    ?? child.alignment
            }
            if let indent = asked.textIndent {
                child.textIndent = indent
            }
            // Only for text within a line. On a block or a table's cell the
            // property is about where the box sits, not about small type.
            if context.script == nil, !ChapterMarkup.isBlock(node.name),
               !["td", "th"].contains(node.name.lowercased()) {
                switch asked.verticalAlign {
                case .superscript: child.script = Script(isRaised: true, bodyScale: context.sizeScale)
                case .subscript: child.script = Script(isRaised: false, bodyScale: context.sizeScale)
                // Says nothing about a `<sup>`. The stylesheet reset half the
                // web starts from sets `sup {vertical-align: baseline;
                // position: relative; top: -0.5em}`, which is a raised number
                // written in properties this reader does not read.
                case .baseline, nil: break
                }
            }
        }
        // Never larger than this, whatever the book asked: a raised mark is
        // lifted into the room its smaller size leaves on the line, and there
        // has to be some.
        if let script = child.script {
            child.sizeScale = min(child.sizeScale, script.bodyScale * Self.scriptScale)
        }

        // Text content of this element, before descending. `child`, not
        // `context`: a <pre>'s own preformatted flag was set on `child` just
        // above, and reading the incoming context collapsed the very text the
        // element exists to preserve — nested <pre><code> worked while a bare
        // <pre> (Gutenberg's poetry markup) lost every line break.
        if !node.text.isEmpty {
            append(node.text, to: output, source: &source, context: child)
        } else if node.children.isEmpty {
            source.pass(over: node)
        }

        for sub in node.children {
            render(
                node: sub, into: output, ranges: &ranges, links: &links,
                source: &source, complexity: &complexity, context: &child)
            // Text following a child element belongs to this element.
            if !sub.tail.isEmpty {
                append(sub.tail, to: output, source: &source, context: child)
            }
        }

        if Self.isBlock(node.name) {
            source.draw(at: output.length)
            appendParagraphBreak(to: output, context: child)
        }

        recordFragment(of: node, from: start, in: output, ranges: &ranges)
        if let followed, output.length > start {
            links.found.append(ChapterLink(
                range: NSRange(location: start, length: output.length - start),
                href: followed.href, ordinal: followed.ordinal,
                isMarkedNote: ChapterMarkup.isMarkedNoteReference(node)))
        }
    }

    /// Records the range an element occupies, so a SMIL fragment id maps to
    /// exact characters.
    ///
    /// The attribute is applied only where none is set yet. Children are
    /// rendered first, so this keeps the innermost id — which is the one the
    /// media overlay references. Overwriting blindly would let an outer
    /// wrapper's id replace every sentence span inside it, and the highlight
    /// would then cover a whole chapter instead of one sentence.
    private func recordFragment(
        of node: EPUBXMLNode, from start: Int, in output: NSMutableAttributedString,
        ranges: inout [String: NSRange],
    ) {
        // A place an older book gave a name and no id. A link can lead to it, and
        // that is all: it claims no characters, because no narration goes by one,
        // and an id of the same name takes its place, before it or after.
        if let name = ChapterMarkup.anchorName(of: node), ranges[name] == nil {
            ranges[name] = NSRange(location: start, length: output.length - start)
        }
        guard let id = node["id"] else { return }
        // An element that rendered no text — `<a id="chap02"/>`, the way most
        // books mark where a chapter begins — still has a place: where the text
        // after it starts. Recorded with no length, so a Contents row or a
        // CarPlay chapter that names it can land there, and nothing that asks
        // which characters carry an id finds any.
        guard output.length > start else {
            ranges[id] = NSRange(location: start, length: 0)
            return
        }
        let range = NSRange(location: start, length: output.length - start)
        ranges[id] = range
        // Collect first, then apply: mutating an attributed string while
        // enumerating it is undefined and silently skips ranges.
        var unclaimed: [NSRange] = []
        output.enumerateAttribute(.issaFragmentID, in: range) { existing, subrange, _ in
            if existing == nil { unclaimed.append(subrange) }
        }
        for subrange in unclaimed {
            output.addAttribute(.issaFragmentID, value: id, range: subrange)
        }
    }

    /// Reserves space for an illustration and records where to draw it.
    ///
    /// A U+FFFC object-replacement character carries an `ImageAttachment`
    /// whose bounds give the image its place in the flow and whose image is
    /// what TextKit draws there; `.issaImageHref` only names where it came
    /// from.
    private func appendImage(
        node: EPUBXMLNode, to output: NSMutableAttributedString, context: Context,
    ) {
        guard let src = node["src"] ?? node["href"], !src.isEmpty else { return }
        let href = EPUBPackage.resolve(src, relativeTo: context.baseHref)
        guard let image = loadImage?(href) else { return }
        let pixelSize = image.layoutSize
        guard pixelSize.width > 0, pixelSize.height > 0 else { return }

        // Both bounds, never up: an upscaled 60px decoration looks worse than a
        // small one, and a plate taller than the page cannot be paged through.
        let scale = min(
            1,
            min(maxImageWidth / pixelSize.width, maxImageHeight / pixelSize.height))
        let displaySize = CGSize(width: pixelSize.width * scale, height: pixelSize.height * scale)

        let attachment = ImageAttachment(displaySize: displaySize, artwork: image)

        var attributes = attributes(for: context)
        attributes[.attachment] = attachment
        // A plate is centred with no indent of its own (below), so it must not
        // be re-indented when the column changes either.
        attributes[.issaIndentFraction] = nil
        attributes[.issaIndentPoints] = nil
        // Nor ruled under for being a link, or lifted: those are ways of
        // setting a word. The link itself stays, so the picture can be pressed.
        if context.link != nil, !context.underlined { attributes[.underlineStyle] = nil }
        attributes[.baselineOffset] = nil
        attributes[.issaImageHref] = href
        // Alt text is the only thing a reader using VoiceOver gets from a
        // picture. Dropping it at parse time left an object-replacement
        // character that no screen reader can say, and a full-page plate became
        // a page with one unspeakable glyph on it.
        if let alt = (node["alt"] ?? node["title"])?
            .trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty {
            attributes[.issaImageAlt] = alt
        }
        // Centre the illustration in the column and give it room to breathe.
        if let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?
            .mutableCopy() as? NSMutableParagraphStyle {
            paragraph.alignment = .center
            paragraph.firstLineHeadIndent = 0
            paragraph.headIndent = 0
            paragraph.paragraphSpacing = style.fontSize
            paragraph.paragraphSpacingBefore = style.fontSize
            attributes[.paragraphStyle] = paragraph
        }

        output.append(NSAttributedString(string: "\u{FFFC}", attributes: attributes))
        output.append(NSAttributedString(string: "\n", attributes: attributes))
    }

    /// Appends character data, minus the whitespace that is only indentation.
    ///
    /// Source markup is pretty-printed, so `</p>\n<p>` puts a newline between
    /// two blocks. HTML collapses that to a space, and as inline content it is
    /// a space — but between two *blocks* it is nothing at all, and appending it
    /// opened every paragraph after the first with a stray space.
    ///
    /// Which was not merely untidy. TextKit takes a paragraph's whole
    /// `NSParagraphStyle` from its **first character**, and that character was
    /// this space, carrying the enclosing element's attributes rather than the
    /// paragraph's — so a `<p>`'s own alignment or first-line indent was
    /// computed correctly and then ignored, and a blockquote's first line lost
    /// its indent whenever the source had a newline before it.
    private func append(
        _ text: String, to output: NSMutableAttributedString,
        source: inout TextOffsetMap.Tally, context: Context,
    ) {
        if context.isPreformatted {
            source.draw(at: output.length)
            source.pass(text.utf16.count)
            output.append(NSAttributedString(string: text, attributes: attributes(for: context)))
            return
        }
        // Only at the start of a block. A lone space between two inline
        // elements is real, and dropping that one would run two words together.
        //
        // Ordinary spaces only: `collapseWhitespace` deliberately spares the
        // no-break space and its relatives, and a book that opens a line with
        // one is asking for it.
        let string = output.string as NSString
        var steps: [(drawn: Int, read: Int)] = []
        var collapsed = Self.collapseWhitespace(text) { steps.append(($0, $1)) }
        var dropped = 0
        if string.length == 0 || string.hasSuffix("\n") {
            let whole = collapsed.utf16.count
            collapsed = String(collapsed.drop(while: { $0 == " " }))
            dropped = whole - collapsed.utf16.count
        }
        if !collapsed.isEmpty {
            for step in steps {
                // What was dropped leaves the character after it first.
                let short = max(dropped - step.drawn, 0)
                source.draw(at: string.length + step.drawn + short - dropped, from: step.read + short)
            }
        }
        source.pass(text.utf16.count)
        guard !collapsed.isEmpty else { return }
        output.append(NSAttributedString(string: collapsed, attributes: attributes(for: context)))
    }

    private func appendParagraphBreak(to output: NSMutableAttributedString, context: Context) {
        guard output.length > 0 else { return }
        let existing = (output.string as NSString)
        // Never stack more than one blank line, however deeply nested.
        if existing.hasSuffix("\n\n") { return }
        output.append(NSAttributedString(string: "\n", attributes: attributes(for: context)))
    }

    private func attributes(for context: Context) -> [NSAttributedString.Key: Any] {
        let font = fonts.face(
            italic: context.italic, bold: context.bold, scale: context.sizeScale,
        ) {
            var resolved = context.style.bodyFont(italic: context.italic, scale: context.sizeScale)
            if context.bold { resolved = resolved.withBoldTrait() }
            return resolved
        }

        let paragraph = NSMutableParagraphStyle()
        // Large type needs proportionally less leading; applying the body
        // multiple to a 1.9x heading leaves it floating in whitespace.
        let leadingScale = context.isHeading ? 0.82 : 1.0
        paragraph.lineHeightMultiple = context.style.lineSpacing.multiple * leadingScale
        // The book's own alignment, where it asked for one and the reader has
        // not overruled it; see `Self.alignment(_:under:)`.
        paragraph.alignment = context.alignment
            ?? (context.style.justification == .always ? .justified : .natural)
        // Hyphenation matters far more in a justified column; without it,
        // justified text opens rivers of whitespace.
        paragraph.hyphenationFactor = paragraph.alignment == .justified ? 1.0 : 0.0
        paragraph.paragraphSpacing = context.style.fontSize * (context.isHeading ? 0.55 : 0.30)
        let indent = CGFloat(context.blockquoteDepth + context.listDepth) * context.style.fontSize * 1.2
        paragraph.headIndent = indent
        // `firstLineHeadIndent` is measured from the column's edge, not from
        // `headIndent`, so a book's own indent is added to the quoting indent
        // rather than replacing it. Until a book could ask for one these two
        // were always equal, which is why no book has ever had an indented
        // first line.
        let requested = context.textIndent?.points(
            columnWidth: columnWidth, fontSize: context.style.fontSize) ?? 0
        paragraph.firstLineHeadIndent = indent
            + Self.firstLineIndent(requested, columnWidth: columnWidth)

        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: context.style.textColor,
            .paragraphStyle: paragraph,
        ]
        // What the indent was asked as, so a new column width can be honoured
        // without parsing the chapter again. A percentage is resolved afresh
        // against the new column; an `em` indent keeps its size but is bounded
        // again by the new column's half.
        switch context.textIndent {
        case let .fraction(fraction)? where fraction > 0 && fraction.isFinite:
            attributes[.issaIndentFraction] = fraction
        case .ems? where requested > 0 && requested.isFinite:
            attributes[.issaIndentPoints] = Double(requested)
        default:
            break
        }
        if context.underlined {
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if let link = context.link {
            // Never `.link`: TextKit draws that in a colour of its own, and a
            // text view would open it without asking anyone.
            attributes[.issaLink] = link
            attributes[.foregroundColor] = context.style.linkColor
            // Always, whatever the book says about it. On the dark pages the
            // colour alone is hard to tell from the text's.
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if let script = context.script {
            let body = fonts.face(italic: context.italic, bold: context.bold, scale: script.bodyScale) {
                let resolved = context.style.bodyFont(italic: context.italic, scale: script.bodyScale)
                return context.bold ? resolved.withBoldTrait() : resolved
            }
            attributes[.baselineOffset] = Self.baselineOffset(
                raised: script.isRaised, mark: font, beside: body)
        }
        if context.blockquoteDepth > 0 {
            attributes[.issaBlockquoteDepth] = context.blockquoteDepth
        }
        return attributes
    }

    /// How far a raised or lowered mark is moved off the line, in points.
    ///
    /// **Never so far that it makes its line any taller.** A line is as tall as
    /// the tallest thing on it, so a number lifted freely pushes its line away
    /// from the one above, and a page with three notes on it is spaced in three
    /// places. A smaller mark leaves room inside the line, above it and below
    /// it, and the shift is held to that room.
    ///
    /// The room is measured both ways a line is. On the Mac TextKit rounds a
    /// face's ascent and descent to whole points before it stacks them, so the
    /// room between two faces is not the difference of their own numbers, and
    /// going by those made a line of Literata an eighth of a point taller.
    static func baselineOffset(raised: Bool, mark: PlatformFont, beside body: PlatformFont) -> CGFloat {
        func room(_ body: CGFloat, _ mark: CGFloat) -> CGFloat {
            max(0, min(body - mark, body.rounded() - mark.rounded()))
        }
        if raised { return min(body.pointSize * 0.34, room(body.ascender, mark.ascender)) }
        // `descender` is negative, below the baseline.
        return -min(body.pointSize * 0.16, room(-body.descender, -mark.descender))
    }

    /// What a book's `text-align` becomes, once the reader has had their say.
    ///
    /// Centring and ranging right are structure — an epigraph, a signature, a
    /// chapter number — and no reading setting is about them, so they are
    /// honoured whatever it says. Justification is the one the reader has an
    /// opinion on, and `.never` is that opinion: the paragraph falls back to the
    /// natural alignment rather than to the book's.
    static func alignment(
        _ asked: EPUBStyleSheet.Alignment, under justification: ReaderStyle.Justification,
    ) -> NSTextAlignment? {
        switch asked {
        case .center: .center
        case .right: .right
        case .left: justification == .always ? .justified : .left
        // `.natural`, not `nil`, under `.never`: `nil` means "nothing to say"
        // and lets the paragraph inherit its parent's alignment, so a justified
        // paragraph inside a centred title page came out centred line by line.
        case .justify: justification == .never ? .natural : .justified
        }
    }

    /// The first-line indent a paragraph is given, in points past any quoting
    /// indent, for the indent it asked for.
    ///
    /// The one place this is decided, for the parse and for
    /// `ChapterLayout.reindent(forColumnWidth:)` alike. Bounded at half the
    /// column because an indent as wide as the column pushes the paragraph's
    /// whole first line into a zero-width fragment at the right edge, where it
    /// is clipped — `text-indent: 100%`, `25em` on a phone, or `1e400em`,
    /// which parses to infinity. Never negative: a hanging indent draws
    /// outside the column and is clipped too.
    static func firstLineIndent(_ requested: CGFloat, columnWidth: CGFloat) -> CGFloat {
        guard requested.isFinite, requested > 0 else { return 0 }
        let half = columnWidth.isFinite ? max(columnWidth, 0) / 2 : 0
        return min(requested, half)
    }

    // MARK: - Text handling

    /// Whether an `<svg>` actually draws vectors, as opposed to merely wrapping
    /// a bitmap the way cover pages do.
    static func containsVectorDrawing(_ node: EPUBXMLNode) -> Bool {
        let drawing: Set<String> = [
            "path", "rect", "circle", "ellipse", "line", "polyline",
            "polygon", "text", "use",
        ]
        if drawing.contains(node.name.lowercased()) { return true }
        return node.children.contains { containsVectorDrawing($0) }
    }

    /// The largest a book may make its own text, as a multiple of the reader's
    /// chosen size. Above `<h1>`'s 1.9 with room to spare, and far below the
    /// point where one line fills a page.
    static let maximumFontScale: CGFloat = 3

    /// The largest a raised or lowered mark may be, beside the text it stands
    /// next to.
    static let scriptScale: CGFloat = 0.7

    static func isBlock(_ name: String) -> Bool { ChapterMarkup.isBlock(name) }

    /// HTML collapses runs of whitespace to a single space; preserving them
    /// verbatim produces visible gaps where the source was merely indented.
    ///
    /// Non-breaking spaces are deliberately exempt. `Character.isWhitespace` is
    /// true for U+00A0, so a naive collapse silently rewrites every `&nbsp;`
    /// into an ordinary space — losing exactly the line-breaking behaviour the
    /// author asked for, in places like "Chapter 1" or "10 km" where a break
    /// would read badly.
    ///
    /// - Parameter stepping: told where the result and `text` stop moving in
    ///   step: how many UTF-16 units came before the next character kept, in
    ///   each. Always told of the first.
    static func collapseWhitespace(
        _ text: String, stepping: (_ drawn: Int, _ read: Int) -> Void = { _, _ in },
    ) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var lastWasSpace = false
        var drawn = 0
        var read = 0
        var behind: Int?
        func keep() {
            guard behind != read - drawn else { return }
            behind = read - drawn
            stepping(drawn, read)
        }
        for character in text {
            let units = character.utf16.count
            if character.isWhitespace, !Self.nonCollapsing.contains(character) {
                if !lastWasSpace {
                    keep()
                    result.append(" ")
                    drawn += 1
                }
                lastWasSpace = true
            } else {
                keep()
                result.append(character)
                drawn += units
                lastWasSpace = false
            }
            read += units
        }
        return result
    }

    /// Whitespace that carries meaning and must survive collapsing.
    private static let nonCollapsing: Set<Character> = [
        "\u{00A0}", // no-break space
        "\u{202F}", // narrow no-break space
        "\u{2007}", // figure space
        "\u{2060}", // word joiner
    ]

    /// How many characters `trimTrailingNewlines` removes from the front.
    static func leadingTrimOffset(of text: NSAttributedString) -> Int {
        let string = text.string as NSString
        var begin = 0
        while begin < string.length {
            let character = string.character(at: begin)
            guard character == 10 || character == 32 || character == 9 || character == 13 else { break }
            begin += 1
        }
        return begin
    }

    /// Trims whitespace from both ends.
    ///
    /// Source markup routinely puts a newline between `<body>` and the first
    /// block, which would otherwise open every chapter on a stray space and
    /// shift every recorded fragment range by one.
    static func trimTrailingNewlines(_ text: NSAttributedString) -> NSAttributedString {
        let string = text.string as NSString
        func isTrimmable(_ character: unichar) -> Bool {
            character == 10 || character == 32 || character == 9 || character == 13
        }
        var end = string.length
        while end > 0, isTrimmable(string.character(at: end - 1)) { end -= 1 }
        var begin = 0
        while begin < end, isTrimmable(string.character(at: begin)) { begin += 1 }
        guard begin > 0 || end < string.length else { return text }
        return text.attributedSubstring(from: NSRange(location: begin, length: end - begin))
    }
}

/// What a chapter contains that the native renderer cannot represent faithfully.
///
/// The reader routes a chapter to a web view only when this says it must, so the
/// fast native path handles the overwhelming majority of pages and the slow path
/// exists for the tail. On tvOS there is no web view at all, so a complex
/// chapter simply renders linearised.
public struct ChapterComplexity: Sendable, Hashable {
    public var hasTables = false
    public var hasEmbeddedMedia = false
    public var hasScripting = false
    /// Genuine vector drawing, as opposed to an `<svg>` merely wrapping a bitmap.
    public var hasVectorArt = false
    public var imageCount = 0

    public init() {}

    /// Raster images are drawn natively now, so they no longer force a
    /// fallback; structure the layout engine cannot express does.
    public var requiresWebView: Bool {
        hasTables || hasEmbeddedMedia || hasScripting || hasVectorArt
    }
}

import CoreGraphics
import Foundation

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// One laid-out page: where it sits in the continuous layout, and what it covers.
public struct RenderedPage: Sendable, Hashable, Identifiable {
    public let index: Int
    /// Y offset of this page's top within the continuous layout. Drawing a page
    /// is a translation, never a re-layout.
    public let yOffset: CGFloat
    public let height: CGFloat
    /// Y offset where the NEXT page begins, or `.infinity` on the last page.
    ///
    /// Drawing uses this rather than `yOffset + height` to decide what belongs
    /// on the page. The two are not the same: pagination refuses to split a line
    /// across a boundary, so a page's content usually stops short of its height,
    /// and bounding the draw by height instead pulls in the following page's
    /// opening line and clips it mid-glyph.
    public let contentBottom: CGFloat
    /// Character range of the text on this page.
    public let characterRange: NSRange

    public var id: Int { index }
}

/// One line of the laid-out chapter: its vertical extent in the continuous
/// layout and the characters it holds. Read off TextKit's line fragments once
/// per layout, so a question about lines (which page, how tall, what is on
/// screen) does not walk the layout again.
public struct LineBox: Sendable, Hashable {
    /// Top of the line's typographic bounds, in the continuous layout.
    public let top: CGFloat
    public let bottom: CGFloat
    /// First character, inclusive.
    public let start: Int
    /// One past the last character.
    public let end: Int

    public init(top: CGFloat, bottom: CGFloat, start: Int, end: Int) {
        self.top = top
        self.bottom = bottom
        self.start = start
        self.end = end
    }
}

/// Lays out a chapter once and slices it into pages.
///
/// TextKit 2 gives one layout manager a single text container, so pagination is
/// done by laying the chapter out in an unbounded column and then grouping
/// layout fragments into page-height bands. That is deliberate rather than a
/// workaround: the chapter is laid out exactly once, so turning a page is a
/// translation of already-computed geometry, and the glyph rectangles needed to
/// highlight a narrated sentence are available without laying anything out
/// again.
@MainActor
public final class ChapterLayout {
    /// `private(set) var` rather than `let` because of `recolour(to:)` and
    /// `reindent(forColumnWidth:)`, the two things that change it — an ink and
    /// a first-line indent, never a character.
    public private(set) var attributedText: NSAttributedString
    /// How many times this layout has been paginated. It is a class,
    /// re-paginated in place, so this is what tells two paginations apart.
    public private(set) var pagination = 0
    public private(set) var pages: [RenderedPage] = []
    public private(set) var pageSize: CGSize = .zero
    /// Every line of the chapter, top to bottom.
    public private(set) var lineBoxes: [LineBox] = []

    let contentStorage = NSTextContentStorage()
    let layoutManager = NSTextLayoutManager()
    let container: NSTextContainer
    public let fragmentRanges: [String: NSRange]
    /// The links a tap can follow, in reading order. See
    /// `link(at:on:reach:)`.
    public let links: [ChapterLink]
    /// Where each character is in the chapter's own file. Knows nothing unless
    /// the text came from one.
    public let offsets: TextOffsetMap

    public init(
        text: NSAttributedString, fragmentRanges: [String: NSRange], links: [ChapterLink] = [],
        offsets: TextOffsetMap = .init(),
    ) {
        attributedText = text
        self.fragmentRanges = fragmentRanges
        self.links = links
        self.offsets = offsets

        container = NSTextContainer(size: CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.textContainer = container
        contentStorage.addTextLayoutManager(layoutManager)
        contentStorage.attributedString = text
    }

    /// Re-flows for a new page size. Cheap enough to call on rotation, and the
    /// only operation that costs a full layout pass.
    public func layout(pageSize size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        pageSize = size
        pagination &+= 1
        reindent(forColumnWidth: size.width)
        container.size = CGSize(width: size.width, height: CGFloat.greatestFiniteMagnitude)
        if limitPlates(toHeight: size.height) {
            // Attachment bounds are cached in the layout; a new limit on its
            // own changes neither the text nor the width, so say so.
            layoutManager.invalidateLayout(for: contentStorage.documentRange)
        }
        layoutManager.textViewportLayoutController.layoutViewport()
        // Force layout of the whole chapter; pagination needs total height, and
        // a chapter is small enough that laying it out once beats laying out
        // lazily and re-measuring on every page turn.
        layoutManager.ensureLayout(for: contentStorage.documentRange)
        pages = computePages(pageHeight: size.height)
    }

    /// Tells every plate how tall a page now is, so one fitted to another page
    /// shape — a portrait one, before a rotation — is scaled to this one.
    /// Whether any plate's limit changed.
    private func limitPlates(toHeight height: CGFloat) -> Bool {
        var changed = false
        attributedText.enumerateAttribute(
            .attachment, in: NSRange(location: 0, length: attributedText.length)
        ) { value, _, _ in
            guard let plate = value as? ImageAttachment, plate.heightLimit != height else { return }
            plate.heightLimit = height
            changed = true
        }
        return changed
    }

    private func computePages(pageHeight: CGFloat) -> [RenderedPage] {
        struct Boundary { let top: CGFloat; let startOffset: Int }
        var boundaries: [Boundary] = [Boundary(top: 0, startOffset: 0)]
        var boxes: [LineBox] = []

        layoutManager.enumerateTextLayoutFragments(
            from: contentStorage.documentRange.location,
            options: [.ensuresLayout, .ensuresExtraLineFragment],
        ) { fragment in
            let fragmentTop = fragment.layoutFragmentFrame.minY
            let fragmentOffset = self.offset(of: fragment.rangeInElement.location)

            // Per line, not per fragment. A fragment is a whole paragraph, and
            // pushing an entire long paragraph to the next page rather than
            // splitting its lines wasted up to a full page of blank space below
            // a short one — worse, a paragraph taller than one page could never
            // fit on any single page at all and had its tail silently clipped
            // by the fixed-size canvas, since nothing ever gave it a second
            // page to continue onto.
            //
            // A LINE that would cross the boundary starts the next page instead
            // of being split, so no line is ever cut in half — the same
            // guarantee the old fragment-level check made, just at the
            // granularity that actually matches what a reader sees. The
            // `lineTop > top` guard is the same anti-loop protection as before,
            // now sized to "a line taller than a page" rather than "a paragraph
            // taller than a page" — a full-height plate still trips it, since an
            // image rides in its own line fragment.
            for line in fragment.textLineFragments {
                let lineTop = fragmentTop + line.typographicBounds.minY
                let lineBottom = fragmentTop + line.typographicBounds.maxY
                boxes.append(LineBox(
                    top: lineTop, bottom: lineBottom,
                    start: fragmentOffset + line.characterRange.location,
                    end: fragmentOffset + NSMaxRange(line.characterRange)))
                if lineBottom > (boundaries.last?.top ?? 0) + pageHeight,
                   lineTop > (boundaries.last?.top ?? 0) {
                    let lineStart = fragmentOffset + line.characterRange.location
                    boundaries.append(Boundary(top: lineTop, startOffset: lineStart))
                }
            }
            return true
        }
        lineBoxes = boxes

        let totalLength = (attributedText.string as NSString).length
        return boundaries.enumerated().map { index, boundary in
            let nextTop = index + 1 < boundaries.count ? boundaries[index + 1].top : CGFloat.infinity
            let endOffset = index + 1 < boundaries.count ? boundaries[index + 1].startOffset : totalLength
            return RenderedPage(
                index: index,
                yOffset: boundary.top,
                height: pageHeight,
                contentBottom: nextTop,
                characterRange: NSRange(
                    location: boundary.startOffset,
                    length: max(0, endOffset - boundary.startOffset),
                ),
            )
        }
    }

    /// Repaints the chapter in a new ink, keeping the pagination it has.
    ///
    /// A theme change alters exactly one attribute — `.foregroundColor` — and
    /// no metric: the same glyphs sit in the same rectangles on sepia paper as
    /// on white. Treating it as a typography change meant a ZIP inflate, an XML
    /// parse and a decode of every plate in the chapter, on the main actor,
    /// every time the reader switched theme — or every time the system slid
    /// into dark mode on its own, which happens at sunset while someone is
    /// reading.
    ///
    /// `pages` is deliberately left alone. Recomputing it would produce the
    /// same boundaries from the same line metrics; keeping it means the reader
    /// does not move.
    ///
    /// - Parameter linkColour: the ink for the links, which have one of their
    ///   own (`ReaderStyle.linkColor`). Painting the whole chapter in one
    ///   colour wiped it. Left out, the links take the page's ink and keep the
    ///   line under them: legible on any page, where the old page's link ink
    ///   might not be.
    public func recolour(to colour: PlatformColor, linkColour: PlatformColor? = nil) {
        let repainted = NSMutableAttributedString(attributedString: attributedText)
        let whole = NSRange(location: 0, length: repainted.length)
        repainted.addAttribute(.foregroundColor, value: colour, range: whole)
        if let linkColour {
            // Read from the old string: enumerating the one being changed is
            // undefined.
            attributedText.enumerateAttribute(.issaLink, in: whole) { value, range, _ in
                guard value != nil else { return }
                repainted.addAttribute(.foregroundColor, value: linkColour, range: range)
            }
        }
        attributedText = repainted
        contentStorage.performEditingTransaction {
            contentStorage.attributedString = repainted
        }
        // The storage has been replaced, which throws the layout away. `draw`
        // and `paintedCharacterRange` would rebuild it themselves — they
        // enumerate with `.ensuresLayout` — but `highlightRects` enumerates
        // *segments*, with no such option, and it is the one thing here that
        // runs per audio tick. Paying for the layout once, now, is cheaper than
        // finding out which caller happens to come first.
        layoutManager.ensureLayout(for: contentStorage.documentRange)
    }

    /// The column width the first-line indents were last resolved against;
    /// `nil` until the first layout.
    private var indentedWidth: CGFloat?

    /// Resolves the book's first-line indents again for a new column width.
    ///
    /// A `text-indent: 4.688%` is a fraction of the column, and the parser can
    /// only resolve it against the column it was given. A resize — rotation, a
    /// split-view drag, a Mac window — only lays the chapter out again; it does
    /// not parse it again. So every paragraph kept an indent sized for the old
    /// column until the next chapter, when it jumped. The parser tags each run
    /// with what was asked (`.issaIndentFraction`, `.issaIndentPoints`), and
    /// this applies it in place, the way `recolour(to:)` applies a new ink:
    /// one attribute, the same characters, before the layout pass that
    /// follows. `HTMLContentParser.firstLineIndent` decides the number for
    /// both, so the bound on an over-wide indent holds at every width.
    ///
    /// Leaves the storage alone when nothing moves, which is every layout of a
    /// chapter at the width it was parsed for.
    private func reindent(forColumnWidth width: CGFloat) {
        guard width != indentedWidth else { return }
        indentedWidth = width
        let whole = NSRange(location: 0, length: attributedText.length)
        var edits: [(NSRange, NSParagraphStyle)] = []
        attributedText.enumerateAttributes(in: whole) { attributes, range, _ in
            let requested: CGFloat
            if let fraction = attributes[.issaIndentFraction] as? Double {
                requested = width * CGFloat(fraction)
            } else if let points = attributes[.issaIndentPoints] as? Double {
                requested = CGFloat(points)
            } else {
                return
            }
            guard let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle else { return }
            let first = paragraph.headIndent
                + HTMLContentParser.firstLineIndent(requested, columnWidth: width)
            guard first != paragraph.firstLineHeadIndent,
                  let edited = paragraph.mutableCopy() as? NSMutableParagraphStyle
            else { return }
            edited.firstLineHeadIndent = first
            edits.append((range, edited))
        }
        guard !edits.isEmpty else { return }
        let reindented = NSMutableAttributedString(attributedString: attributedText)
        for (range, paragraph) in edits {
            reindented.addAttribute(.paragraphStyle, value: paragraph, range: range)
        }
        attributedText = reindented
        contentStorage.performEditingTransaction {
            contentStorage.attributedString = reindented
        }
    }

    // MARK: - Highlighting

    /// Rectangles covering a media-overlay fragment, grouped by the line of
    /// type each one sits on, in the coordinate space of the page that
    /// contains it.
    ///
    /// This is the whole point of owning the layout: highlighting the narrated
    /// sentence is a rectangle lookup against geometry that already exists, so
    /// it costs nothing per audio tick and cannot fall behind the audio.
    ///
    /// Grouped rather than flat because the grouping is knowable *here* and
    /// nowhere downstream: `HighlightBlock` sees rectangles alone, and
    /// rectangles alone cannot tell a tall run on one line from two lines.
    public func highlightLines(forFragment fragmentID: String, on page: RenderedPage) -> [[CGRect]] {
        guard let range = fragmentRanges[fragmentID],
              let textRange = textRange(from: range)
        else { return [] }
        return segmentLines(in: textRange, type: .highlight, on: page)
    }

    /// The same rectangles with the line grouping thrown away, for callers that
    /// want geometry rather than a shape to fill — the tap-to-seek hit tests,
    /// and the tests that measure where a sentence landed.
    public func highlightRects(forFragment fragmentID: String, on page: RenderedPage) -> [CGRect] {
        highlightLines(forFragment: fragmentID, on: page).flatMap { $0 }
    }

    /// What the reader just tapped: the character index under a point on a page.
    ///
    /// Page coordinates, so the caller does not have to know about the scroll
    /// offset pagination is built on.
    public func characterIndex(at point: CGPoint, on page: RenderedPage) -> Int? {
        // Bounded to this page's own content, never the next one's. The canvas
        // clips drawing at `page.contentBottom` — nothing below it is ever
        // shown for this page — but this lookup used to convert straight to
        // absolute document coordinates with no such limit, so a point whose
        // local y fell in that clipped, undrawn margin could still resolve to
        // a fragment that is genuinely the *next* page's, in the continuous
        // layout underneath. A whole-paragraph page boundary usually left
        // enough of that margin to make the point moot; once a page could end
        // mid-paragraph, with its content running almost to `pageHeight`, a
        // tap near the bottom edge reached it far more easily.
        let upperBound = page.contentBottom.isFinite ? page.contentBottom - 1 : CGFloat.greatestFiniteMagnitude
        let inDocument = CGPoint(
            x: point.x, y: min(max(point.y + page.yOffset, page.yOffset), upperBound))
        guard let fragment = layoutManager.textLayoutFragment(for: inDocument) else { return nil }
        let frame = fragment.layoutFragmentFrame
        let inFragment = CGPoint(x: inDocument.x - frame.minX, y: inDocument.y - frame.minY)

        // A tap lands in a paragraph; the line inside it has to be found by
        // hand, because a fragment can hold many lines and only reports its own
        // origin.
        guard let line = fragment.textLineFragments.first(where: {
            $0.typographicBounds.minY <= inFragment.y && inFragment.y < $0.typographicBounds.maxY
        }) ?? fragment.textLineFragments.last else { return nil }

        let inLine = CGPoint(
            x: inFragment.x - line.typographicBounds.minX,
            y: inFragment.y - line.typographicBounds.minY,
        )
        // characterIndex(for:) reports an index into the *fragment's* string,
        // not the line's, so the line's own offset must not be added again —
        // doing so lands a tap on the sentence after the one that was tapped.
        let indexInFragment = line.characterIndex(for: inLine)
        // `>= 0` alone lets NSNotFound through, and adding it to the fragment's
        // offset yields a garbage index that matches no range — a silent miss
        // rather than an honest one.
        guard indexInFragment >= 0, indexInFragment != NSNotFound,
              indexInFragment <= attributedText.length
        else { return nil }
        return offset(of: fragment.rangeInElement.location) + indexInFragment
    }

    /// The narrated sentence under a point, for tap-to-play.
    ///
    /// Nearest-enclosing wins: fragment ranges nest when a sentence contains
    /// marked-up spans, and the reader means the innermost thing they tapped.
    ///
    /// - Parameter isUsable: which ids the caller can actually do something
    ///   with. **Not every element id is a sentence** — a chapter heading, a
    ///   page-break anchor and a publisher's own paragraph wrapper all carry
    ///   one, and which of those a book contains varies entirely by who made
    ///   it. Without this filter the nearest-enclosing answer can be an id the
    ///   caller has no use for, and the tap does nothing at all rather than
    ///   falling through to the sentence that is right there.
    ///
    /// Falls back to the nearest usable fragment *on the same page* when the
    /// point encloses none. A tap past the end of a short last line, or in the
    /// space between paragraphs, lands on characters that belong to no
    /// sentence — in some books a great many characters do — and answering
    /// "nothing" there is never what the reader meant by pointing at a page.
    public func fragmentID(
        at point: CGPoint, on page: RenderedPage,
        matching isUsable: (String) -> Bool = { _ in true },
    ) -> String? {
        guard let rawIndex = characterIndex(at: point, on: page) else { return nil }
        // Clamped into this page's own character range. A tap right at a page's
        // last line can compute an "end of line" index equal to the very first
        // character of the *next* fragment — genuinely ambiguous, since that
        // number is simultaneously "one past this page's last character" and
        // "the first of the next page's". Left unclamped, that ambiguity always
        // resolved in the next page's favour, because the enclosing search
        // matches a range's start inclusively. Symmetric at the top for the
        // same reason a tap at a page's very first pixel deserves.
        let index: Int
        if page.characterRange.length > 0 {
            index = min(
                max(rawIndex, page.characterRange.location),
                NSMaxRange(page.characterRange) - 1)
        } else {
            index = rawIndex
        }
        let enclosing = fragmentRanges
            .filter { isUsable($0.key) && NSLocationInRange(index, $0.value) }
            // Length first, then the id, because `Dictionary.filter` has no
            // defined iteration order and two equal-length ranges would
            // otherwise resolve differently from one run to the next.
            .min { ($0.value.length, $0.key) < ($1.value.length, $1.key) }?
            .key
        if let enclosing { return enclosing }
        return nearestFragment(toIndex: index, on: page, matching: isUsable)
    }

    /// The usable fragment whose characters come closest to an index, within
    /// the page the reader is looking at.
    ///
    /// Page-bounded on purpose: without it a tap on a blank half-page at the
    /// end of a chapter would reach back into the previous page's text.
    private func nearestFragment(
        toIndex index: Int, on page: RenderedPage, matching isUsable: (String) -> Bool,
    ) -> String? {
        var best: (id: String, distance: Int)?
        for (id, range) in fragmentRanges where isUsable(id) {
            guard range.length > 0, NSIntersectionRange(range, page.characterRange).length > 0
            else { continue }
            let distance = index < range.location
                ? range.location - index
                : (index >= range.location + range.length ? index - (range.location + range.length - 1) : 0)
            // Ties broken by id, again for determinism.
            if best == nil || distance < best!.distance
                || (distance == best!.distance && id < best!.id) {
                best = (id, distance)
            }
        }
        return best?.id
    }

    /// Rectangles covering an arbitrary character range on a page, grouped by
    /// line, for drawing a selection or a stored highlight.
    public func lines(forRange range: NSRange, on page: RenderedPage) -> [[CGRect]] {
        guard range.length > 0, let textRange = textRange(from: range) else { return [] }
        return segmentLines(in: textRange, type: .selection, on: page)
    }

    /// The same rectangles, flattened — see `highlightRects(forFragment:on:)`.
    public func rects(forRange range: NSRange, on page: RenderedPage) -> [CGRect] {
        lines(forRange: range, on: page).flatMap { $0 }
    }

    /// Text segments on one page, grouped into the lines of type they sit on.
    ///
    /// Two segments belong to the same line when their baselines land in the
    /// same place on the page **and** their frames overlap vertically. Both
    /// tests, because `baselinePosition` is undocumented as to what it is
    /// measured from, and each covers the other's blind spot.
    ///
    /// Measured, not assumed: TextKit reports it *relative to the segment's own
    /// frame* — 18.05 into a 22.05 pt frame at `LineSpacing.tight`, 21.2 into
    /// 25.2 at `.normal`, the same number on every line of the page — so
    /// `frame.minY + baselinePosition` is where the baseline actually falls,
    /// and every piece of one line agrees on it however tall the piece is. Were
    /// it ever handed back as a page position instead, that sum would still
    /// differ by more than a line height between neighbours; what it would stop
    /// doing is agreeing across a line split between two type sizes, and the
    /// cost of that is one line drawn as two rows rather than a mark spread
    /// over a line it does not cover.
    ///
    /// The overlap is required to clear `HighlightBlock.epsilon` rather than
    /// zero: Alice's justified page reports consecutive lines 1e-14 apart, and
    /// `> 0` calls that an overlap.
    ///
    /// The page-boundary guards run *before* the grouping, and only a kept
    /// segment opens or extends a line. A fragment running onto the next page
    /// would otherwise leave the line state pointing at a segment that is not
    /// in the result, and the first segment back on this page would be filed
    /// under it.
    func segmentLines(
        in textRange: NSTextRange, type: NSTextLayoutManager.SegmentType, on page: RenderedPage,
    ) -> [[CGRect]] {
        var lines: [[CGRect]] = []
        var opener: (frame: CGRect, baseline: CGFloat)?
        layoutManager.enumerateTextSegments(in: textRange, type: type, options: []) {
            _, frame, baseline, _ in
            let translated = frame.offsetBy(dx: 0, dy: -page.yOffset)
            // Segments from other pages are simply out of frame. Bounded by
            // `contentBottom`, not `height`: the page's drawn content stops at
            // the last whole line, and a fragment continuing onto the next page
            // would otherwise paint a bar in the blank band below it — the same
            // migration `draw` and `paintedCharacterRange` already made.
            guard translated.maxY > -1, frame.minY < page.contentBottom else { return true }

            if let opener {
                let overlap = min(opener.frame.maxY, translated.maxY)
                    - max(opener.frame.minY, translated.minY)
                let sameBaseline = abs((translated.minY + baseline)
                    - (opener.frame.minY + opener.baseline)) <= Self.baselineTolerance
                if sameBaseline, overlap > HighlightBlock.epsilon {
                    lines[lines.count - 1].append(translated)
                    return true
                }
            }
            lines.append([translated])
            opener = (translated, baseline)
            return true
        }
        return lines
    }

    /// How far two baselines may be apart and still be one line. Half a point:
    /// the gap between real neighbours is a whole line height — 22.05 pt at the
    /// smallest reading size and the tightest leading — and pieces of one line
    /// agree exactly, so anything between the two is noise.
    private static let baselineTolerance: CGFloat = 0.5

    /// The word around a character index, for a long press that should select
    /// something meaningful rather than a single letter.
    public func wordRange(at index: Int) -> NSRange? {
        let text = attributedText.string as NSString
        guard index >= 0, index < text.length else { return nil }
        let separators = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters).subtracting(CharacterSet(charactersIn: "'\u{2019}-"))

        var start = index
        while start > 0 {
            let previous = text.substring(with: NSRange(location: start - 1, length: 1))
            if previous.rangeOfCharacter(from: separators) != nil { break }
            start -= 1
        }
        var end = index
        while end < text.length {
            let next = text.substring(with: NSRange(location: end, length: 1))
            if next.rangeOfCharacter(from: separators) != nil { break }
            end += 1
        }
        guard end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    /// The sentence around a character index.
    ///
    /// Uses the narrated fragment when there is one — the aligner already split
    /// the text into sentences, and its idea of a sentence beats a second
    /// guess made from punctuation.
    public func sentenceRange(at index: Int, matching isUsable: (String) -> Bool = { _ in true }) -> NSRange? {
        if let range = fragmentRanges.filter({ isUsable($0.key) && NSLocationInRange(index, $0.value) })
            .values.min(by: { $0.length < $1.length }) {
            return range
        }
        let text = attributedText.string as NSString
        guard index >= 0, index < text.length else { return nil }
        var found: NSRange?
        text.enumerateSubstrings(
            in: NSRange(location: 0, length: text.length),
            options: [.bySentences, .substringNotRequired],
        ) { _, range, _, stop in
            if NSLocationInRange(index, range) {
                found = range
                stop.pointee = true
            }
        }
        return found
    }

    /// The character range a fragment occupies, for reading its text back.
    public func fragmentRange(for fragmentID: String) -> NSRange? {
        fragmentRanges[fragmentID]
    }

    /// The page a fragment appears on, for "follow the narration".
    public func page(containingFragment fragmentID: String) -> RenderedPage? {
        guard let range = fragmentRanges[fragmentID] else { return nil }
        return pages.first { page in
            NSLocationInRange(range.location, page.characterRange)
                || (range.location < page.characterRange.location
                    && range.location + range.length > page.characterRange.location)
        }
    }

    /// The first fragment that *begins* on a page — the one a saved position
    /// may anchor on.
    ///
    /// Not the one covering the page's first character. Pages break per line,
    /// so that fragment usually began on the page before, and a position
    /// anchored on it came back to that page's start; the close then saved the
    /// page it had landed on, and every open walked the reader back one more
    /// page. `nil` when no fragment starts here — one sentence spanning the
    /// whole page — and the position rests on its offset and quote instead.
    ///
    /// - Parameter matching: which ids count. The default takes any. A caller
    ///   that means "the first *narrated* sentence" must say so here rather
    ///   than reject the answer afterwards: element ids are not all sentences —
    ///   headings, page anchors and a publisher's own paragraph wrappers carry
    ///   them too — so a wrapper opening the page would otherwise shadow the
    ///   sentence inside it and the caller would be told there is nothing here.
    public func firstFragment(
        beginningOn page: RenderedPage, matching: (String) -> Bool = { _ in true },
    ) -> String? {
        let range = page.characterRange
        guard range.length > 0, NSMaxRange(range) <= attributedText.length else { return nil }
        var found: String?
        attributedText.enumerateAttribute(.issaFragmentID, in: range) { value, _, stop in
            guard let id = value as? String,
                  let whole = fragmentRanges[id], whole.location >= range.location,
                  matching(id)
            else { return }
            found = id
            stop.pointee = true
        }
        return found
    }

    /// The page holding a character index, for restoring a saved position.
    public func page(containingOffset offset: Int) -> RenderedPage? {
        pages.first { NSLocationInRange(offset, $0.characterRange) } ?? pages.last
    }

    /// Fraction of the chapter before this page, for progress reporting.
    public func progression(of page: RenderedPage) -> Double {
        let total = (attributedText.string as NSString).length
        guard total > 0 else { return 0 }
        return Double(page.characterRange.location) / Double(total)
    }

    // MARK: - Range conversion

    func textRange(from range: NSRange) -> NSTextRange? {
        guard let start = location(at: range.location),
              let end = location(at: range.location + range.length)
        else { return nil }
        return NSTextRange(location: start, end: end)
    }

    func location(at offset: Int) -> NSTextLocation? {
        contentStorage.location(contentStorage.documentRange.location, offsetBy: offset)
    }

    func offset(of location: NSTextLocation) -> Int {
        contentStorage.offset(from: contentStorage.documentRange.location, to: location)
    }

    // MARK: - Drawing

    /// The character range the draw pass would actually paint for a page.
    ///
    /// Exposed so tests can assert it matches the page's own range: when the two
    /// disagree, the page paints text that belongs to its neighbour — which is
    /// visible as a line sliced in half at the bottom of every page.
    public func paintedCharacterRange(for page: RenderedPage) -> NSRange {
        var lower = Int.max
        var upper = 0
        // Same start as `draw`, and for the same reason: this is what the
        // accessible page text is built from, so it runs on every page turn
        // too.
        layoutManager.enumerateTextLayoutFragments(
            from: location(at: page.characterRange.location) ?? contentStorage.documentRange.location,
            options: [.ensuresLayout],
        ) { fragment in
            let frame = fragment.layoutFragmentFrame
            // Overlap, not "starts here": a fragment can now straddle a page
            // boundary, so a fragment that began on the previous page may still
            // have lines painted on this one.
            if frame.maxY <= page.yOffset - 0.5 { return true }
            if frame.minY >= page.contentBottom { return false }

            let fragmentOffset = self.offset(of: fragment.rangeInElement.location)
            for line in fragment.textLineFragments {
                let lineTop = frame.minY + line.typographicBounds.minY
                let lineBottom = frame.minY + line.typographicBounds.maxY
                // Only the lines this page actually draws — a straddling
                // fragment's other lines belong to its neighbour, and counting
                // them here is what let a page's spoken text quietly repeat or
                // skip a sentence at the seam.
                //
                // No epsilon here, deliberately, unlike the coarse fragment
                // pre-filter above. `computePages` sets a new page's `yOffset`
                // to the exact `lineTop` of the line that starts it, and lines
                // within one paragraph sit flush with no gap between them — so
                // the preceding line's `lineBottom` and this line's `lineTop`
                // are the same value. A 0.5pt tolerance here included that
                // preceding line on both pages at once.
                guard lineBottom > page.yOffset, lineTop < page.contentBottom else { continue }
                lower = min(lower, fragmentOffset + line.characterRange.location)
                upper = max(upper, fragmentOffset + NSMaxRange(line.characterRange))
            }
            return true
        }
        guard lower != Int.max else { return NSRange(location: page.characterRange.location, length: 0) }
        return NSRange(location: lower, length: upper - lower)
    }

    /// The page as words, for reading it aloud.
    ///
    /// Built from the painted range rather than `characterRange`, because a
    /// fragment that began on an earlier page is not on this one — and every
    /// illustration is replaced by its alt text, since the object-replacement
    /// character it leaves behind is silent.
    public func spokenText(on page: RenderedPage) -> String {
        let range = paintedCharacterRange(for: page)
        guard range.length > 0,
              NSMaxRange(range) <= (attributedText.string as NSString).length
        else { return "" }

        let slice = attributedText.attributedSubstring(from: range)
        let result = NSMutableString(string: slice.string)
        // Back to front, so replacing one does not move the next.
        var replacements: [(NSRange, String)] = []
        slice.enumerateAttribute(.issaImageAlt, in: NSRange(location: 0, length: slice.length)) {
            value, subrange, _ in
            guard let alt = value as? String else { return }
            replacements.append((subrange, alt))
        }
        for (subrange, alt) in replacements.reversed() {
            result.replaceCharacters(in: subrange, with: "Image: \(alt). ")
        }
        // Anything still unlabelled is an illustration the book gave no alt
        // text for; saying so beats a silent gap in the middle of a sentence.
        result.replaceOccurrences(
            of: "\u{FFFC}", with: "Image. ", options: [],
            range: NSRange(location: 0, length: result.length))
        return (result as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Draws one page into the current graphics context.
    ///
    /// Illustrations ride along inside the layout fragments as text attachments
    /// carrying their own artwork, so there is no second drawing pass.
    public func draw(page: RenderedPage, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: 0, y: -page.yOffset)
        // Crops out whatever belongs to the neighbouring page. A fragment
        // (paragraph) that straddles the boundary is now visited on both pages
        // it touches — see `computePages` — and is drawn whole each time; the
        // clip is what leaves only this page's own lines visible, without
        // positioning each line by hand. `NSTextLayoutFragment.draw` already
        // places every line at its correct offset within the fragment; cropping
        // costs nothing extra and cannot desynchronise from that positioning
        // the way manually re-deriving each line's draw origin could.
        if page.contentBottom.isFinite {
            // In document coordinates, like `frame.origin` below — `fragment.draw`
            // is never handed a page-relative point, only its raw absolute
            // frame, and relies entirely on the translate above to land it on
            // screen. A page-relative clip (`y: 0 ..< height`) was therefore
            // being applied `page.yOffset` points above every visible page,
            // clipping every page down to nothing.
            context.clip(to: CGRect(
                x: -100_000, y: page.yOffset, width: 200_000, height: page.contentBottom - page.yOffset))
        }
        // From this page's own first character, not from the top of the
        // chapter. Enumeration begins at the fragment *containing* the given
        // location, so a paragraph straddling the boundary is still visited —
        // which is the whole reason the overlap test below exists — but the
        // pages before it are not. Walking from the document start meant page
        // forty of a chapter enumerated thirty-nine pages of fragments it had
        // already decided to skip, on every redraw: every page turn, every
        // narrated sentence, every tick of the highlight.
        layoutManager.enumerateTextLayoutFragments(
            from: location(at: page.characterRange.location) ?? contentStorage.documentRange.location,
            options: [.ensuresLayout],
        ) { fragment in
            let frame = fragment.layoutFragmentFrame
            // Overlap, not "starts here" — see `paintedCharacterRange(for:)`.
            // Bounding by "starts here" alone would skip a fragment's tail lines
            // entirely on the page they actually belong to, once a fragment can
            // straddle a boundary; bounding only by the page rectangle (rather
            // than by fragment start at all) draws the next page's opening
            // fragment early and relies purely on the clip to hide it, which is
            // correct but would visit — and lay out — far more fragments than
            // necessary on every page.
            if frame.maxY <= page.yOffset - 0.5 { return true }
            if frame.minY >= page.contentBottom { return false }
            fragment.draw(at: frame.origin, in: context)
            return true
        }
        context.restoreGState()
    }
}

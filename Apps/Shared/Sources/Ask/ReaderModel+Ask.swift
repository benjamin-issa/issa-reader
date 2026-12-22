#if !os(tvOS)
import Foundation
import IssaAsk
import IssaCore
import IssaEPUB

/// Where the reader has got to, and which file to answer from.
///
/// In its own file rather than in `ReaderModel` because the whole feature is
/// fenced off the television, and because these two are the only things the
/// Ask machinery ever asks the reader for — everything else it needs comes out
/// of the index.
extension ReaderModel {
    /// The line past which the model is never shown anything.
    ///
    /// Computed on the main actor at the moment of asking and then carried by
    /// value: an answer that takes twenty seconds must be bounded by where the
    /// reader was when they asked, and the footer under it has to name the same
    /// place the SQL used.
    ///
    /// The narrated sentence's end when the voice is running in the chapter on
    /// screen, because that is what the reader has actually heard; otherwise the
    /// end of what the page *paints*. Painted, not `characterRange`: a paragraph
    /// taller than the page stays whole on the page it begins on and the draw
    /// pass clips the overflow, so `characterRange` runs on past the last word
    /// the reader can see — which on a long paragraph is a page and a half of
    /// story they have not read.
    ///
    /// Of the reader's own place, which while they look at where a link led is
    /// not the page on screen. A note at the back of the book is further than
    /// they have read, and so is anything a cross-reference points on to: the
    /// line stays where they left off, and nothing selected there moves it.
    func readingBoundary(reaching highlight: AskHighlight? = nil) -> ReadingBoundary? {
        if pageIsAway {
            // To the end of the sentence being heard, and only of a voice the
            // page was going with. One reading further on somewhere else is no
            // more what they have read than it was before they tapped a link.
            let hears = voiceIsHeard && voiceWhenKept?.wasHere == true
            let place = hears ? voicesPlace() ?? readersPlace() : readersPlace()
            if let place, let readTo = place.readTo {
                let base = ReadingBoundary(
                    spineIndex: readTo.chapter, charOffset: readTo.offset,
                    chapterTitle: place.locator.title ?? "", pageNumber: readTo.pageNumber,
                    kind: readTo.isVoice ? .narratedSentence : .pageEnd)
                // Nor by words selected out ahead of it: those are what the
                // reader has not got to, and all between would come with them.
                return placeIsElsewhere ? base : lifting(base, to: highlight)
            }
            // Never the page a link led to, or one scrolled to ahead of the
            // voice, whatever else is not known.
            guard !placeIsElsewhere else { return nil }
        }

        // The last page on screen, not the first. The saved position stays on
        // the left page, but the right one of a spread has been read as much,
        // and bounding here left all of it out of every answer.
        guard let layout, let page = shownPages.last else { return nil }

        // The voice, when it is in this chapter. A narrated entry from another
        // spine document has no range in this layout, and taking its offset
        // would bound the answer at an arbitrary point in the wrong chapter.
        // Nor one the reader is reading without: the page is their place then.
        if voiceIsHeard, !readsWithoutVoice, let entry = readalong?.activeEntry,
           let href = loadedSpineHref,
           ReadiumLocator(href: entry.textHref, type: "application/xhtml+xml").matchesHref(href),
           let range = layout.fragmentRange(for: entry.fragmentID) {
            let base = ReadingBoundary(
                spineIndex: chapterIndex,
                charOffset: NSMaxRange(range),
                chapterTitle: chapterTitle,
                // The page the sentence ends on, as `charOffset` does: the
                // voice's own, which on a spread can be the right one.
                pageNumber: (layout.page(containingOffset: max(range.location, NSMaxRange(range) - 1))?.index
                    ?? pageIndex) + 1,
                kind: .narratedSentence,
            )
            return lifting(base, to: highlight)
        }

        // An empty painted range means nothing laid out on this page — a page
        // of a single image, or a layout pass that has not run. The page's own
        // range is the only answer left, and it is the conservative one only in
        // the sense that it is never *shorter*; there is nothing else to use.
        let painted = layout.paintedCharacterRange(for: page)
        let bounded = painted.length > 0 ? painted : page.characterRange
        let base = ReadingBoundary(
            spineIndex: chapterIndex,
            charOffset: NSMaxRange(bounded),
            chapterTitle: chapterTitle,
            pageNumber: pageIndex + shownPages.count,
            kind: .pageEnd,
        )
        return lifting(base, to: highlight)
    }

    /// A boundary taken on to the end of the words a question is about, for a
    /// voice still behind them on the page the reader is looking at.
    ///
    /// No further than that page. "Try again" sends a question's words again
    /// from wherever the reader is by then, and one who has turned back since
    /// is not to be told the pages between.
    private func lifting(_ base: ReadingBoundary, to highlight: AskHighlight?) -> ReadingBoundary {
        guard let highlight, let layout, let page = shownPages.last else { return base }
        let painted = layout.paintedCharacterRange(for: page)
        let shown = ReadingBoundary(
            spineIndex: chapterIndex,
            charOffset: NSMaxRange(painted.length > 0 ? painted : page.characterRange))
        return highlight.clamped(to: shown).map { base.reaching($0) } ?? base
    }

    /// Whether the voice is what the reader is following: it is speaking, or
    /// Ask by voice has it paused to listen. The reader has heard no further
    /// than the sentence it stopped on, and a question asked across that pause
    /// must not be bounded by the whole page instead.
    private var voiceIsHeard: Bool {
        isPlaying || readalong?.player.lastStopReason == .voiceInput
    }

    /// Whether the page on screen has left the reader's place: they are looking
    /// at where a link led, or have scrolled away from the voice.
    private var placeIsElsewhere: Bool { isVisiting || followSuspended }

    /// The text currently selected on screen, clamped to the visible painted
    /// range so a long-pressed sentence wrapping onto the next page can never
    /// include off-page words.
    ///
    /// None while the reader looks at where a link led. The words go with the
    /// question, and those are past the reader's place. Nor any past the
    /// sentence being read aloud, for a reader who has scrolled on ahead of it.
    func askHighlight(userInitiatedOnly: Bool = false) -> AskHighlight? {
        guard !isVisiting else { return nil }
        if userInitiatedOnly, !hasUserSelection { return nil }
        guard let selection, let layout, selectionChapter == chapterIndex,
              let page = shownPages.last else { return nil }
        let painted = layout.paintedCharacterRange(for: page)
        let bounded = painted.length > 0 ? painted : page.characterRange
        let text = layout.attributedText.string as NSString
        let start = max(0, selection.location)
        var end = min(NSMaxRange(selection), NSMaxRange(bounded), text.length)
        if followSuspended {
            guard let line = readingBoundary(), chapterIndex <= line.spineIndex else { return nil }
            if chapterIndex == line.spineIndex { end = min(end, line.charOffset) }
        }
        guard end > start else { return nil }
        let trimmed = text.substring(with: NSRange(location: start, length: end - start))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return AskHighlight(text: trimmed, spineIndex: chapterIndex, end: end)
    }

    /// The file the index is built from: the very edition the reader opened.
    ///
    /// Not "whichever edition the server prefers" — a reader who opened the
    /// plain ebook and an index built from the aligned one would have offsets
    /// that agree by luck rather than by construction, and the boundary above
    /// is a character offset into a *rendered* chapter.
    ///
    /// The package is handed over rather than re-opened: it is a value over an
    /// archive that is nothing but a central directory in memory, and re-opening
    /// costs a second read of the whole EPUB's directory for no gain.
    ///
    /// `fileURL` is the file `open` actually read — the download a server book
    /// came down as, the copy in a local book's folder — so the two kinds of
    /// book are indexed from the same answer to "which file is this".
    func askSource() -> BookSource? {
        guard let package, let fileURL else { return nil }
        return BookSource(bookUUID: book.uuid, fileURL: fileURL, package: package)
    }

    /// Opens the book at a cited excerpt, with the excerpt left selected.
    ///
    /// No conversion: `Passage.spineIndex` is the same coordinate
    /// `ReadingBoundary` and a search hit both use, and `start`/`end` are UTF-16
    /// offsets into the same rendered chapter string the page is laid out from —
    /// the index is built by parsing the EPUB with the reader's own parser
    /// precisely so this is true.
    ///
    /// Two consequences worth knowing before tapping one. Setting the selection
    /// puts the selection menu over the cited paragraph, exactly as a search-hit
    /// jump already does, which is a free "here is the evidence" — the reader
    /// sees the sentence marked rather than having to find it. And the sheet is
    /// dismissed to get here, which discards the answer: tapping a source is a
    /// **departure**, not a detour, and the question has to be asked again to
    /// come back to it.
    func go(to passage: Passage) async {
        await go(
            toChapter: passage.spineIndex,
            charOffset: passage.start,
            marking: max(passage.end - passage.start, 0),
        )
    }

    /// The href of the spine document currently laid out.
    ///
    /// Spelled here rather than reached for on the model: `ReaderModel` has its
    /// own private accessor for exactly this, and a `private` member is not
    /// visible from another file. The guard is the same one it states — the
    /// index and the package are set independently, so `spine[chapterIndex]` is
    /// not safe to write bare.
    private var loadedSpineHref: String? {
        guard let package, package.spine.indices.contains(chapterIndex) else { return nil }
        return package.spine[chapterIndex].href
    }
}
#endif

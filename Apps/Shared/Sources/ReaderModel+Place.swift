import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback
import IssaRender

/// The reader's own place, for the times when it is not the page on screen.
///
/// Nearly always the two are one: the page is where the reader has got to, and
/// it is what is saved. They part in two cases. A link in the text takes the
/// reader to look at something, and they mean to come back (`LinkVisit`); or
/// the voice reads on while the page stays where the reader has put it
/// (`ReaderModel.followSuspended`). A save of the page on screen would then
/// give the server the notes at the back of the book, or an hour-old page.
///
/// So everything that tells somebody where the reader is asks
/// `ReaderModel.readersPlace()` or something made of it: the save, the widget,
/// Handoff, the car, and the line Ask may not read past.
struct ReaderPlace {
    /// The place as a stored position. Its title is the chapter's name.
    var locator: ReadiumLocator
    /// The spine item it is in.
    var chapter: Int
    /// The character it begins at; nil for a sentence of a chapter that is not
    /// laid out, which is known by its id alone.
    var offset: Int?
    /// The characters it covers: a page's, or a sentence's.
    var characters: NSRange
    /// The first line of them alone, in a chapter that scrolls: a place already
    /// saved is still this one only from inside that. Half a screen back is a
    /// place of its own there, though the line saved before it is in view.
    var line: NSRange?
    /// How far through the whole book it is.
    var overall: Double
    /// Whether the voice is there, playing or paused, so that its sentence is
    /// written beside it.
    var hasVoice: Bool
    /// How far the reader has read there, for Ask. Nil for the page on screen,
    /// which is asked when it is wanted (`readingBoundary`).
    var readTo: ReadTo?

    /// The end of what has been read at a place, or heard.
    struct ReadTo: Equatable {
        var chapter: Int
        var offset: Int
        var pageNumber: Int?
        /// Whether it is the end of a spoken sentence and not of a page.
        var isVoice: Bool
    }
}

/// A link in the text that took the reader somewhere else in the book.
///
/// While it lasts, the page they left is still their place. It ends when they
/// go back, when they choose a place some other way, and when the book is
/// closed; and it stops being a visit once they have read on from where the
/// link led, though the way back stays.
struct LinkVisit {
    /// The page the first link was on, which Back returns to.
    let left: ReaderPlace
    /// That page's number, as the footer gave it; nil when it gave none.
    let pageLabel: String?
    /// What that number was counted under, when it is the page's in its
    /// chapter: with larger type or a wider window it is another page's.
    let labelKey: ReaderModel.NeighbourKey?
    /// Whether the link led to a note. Nobody reads on from a note: the pages
    /// after it are more notes, and near the end of the book.
    var isNote: Bool
    /// Pages turned since the last link landed: forward less back.
    var turns = 0
    /// Whether the reader has read on, so that the page on screen is their
    /// place again.
    var isAdopted = false

    /// How many pages from where a link led make it the reader's place.
    static let turnsToAdopt = 2
}

/// The voice as the page stopped going with it: under a note, while the reader
/// looks at where a link led, or in their hand.
///
/// It settles, from then on, whether the voice may take over as the reader's
/// place. See `ReaderModel.voiceHasGoneOn(since:)`, which is the rule.
struct VoiceAtPage: Equatable {
    /// The sentence it was on; nil when it was on none.
    var entry: SMILEntry?
    /// Whether the page was going with it, because it was in the chapter on
    /// screen. A voice the reader had walked away from is not theirs to be
    /// taken back to because they tapped a link.
    var wasHere: Bool
}

/// A chapter's words, kept when its page is left while the reader's place, or
/// the voice, is still in it. Offsets are measured in them, and they do not
/// change with the type or the window.
struct ChapterWords {
    let chapter: Int
    let text: String
    let length: Int
    let fragmentRanges: [String: NSRange]
    let offsets: TextOffsetMap

    @MainActor init(chapter: Int, layout: ChapterLayout) {
        self.chapter = chapter
        text = layout.attributedText.string
        length = layout.attributedText.length
        fragmentRanges = layout.fragmentRanges
        offsets = layout.offsets
    }
}

extension ReaderModel {
    // MARK: - Whose place it is

    /// Whether the reader is looking at where a link led, and their place is
    /// somewhere else.
    var isVisiting: Bool { visit.map { !$0.isAdopted } ?? false }

    /// Whether the voice may turn the page and load the chapter it crosses
    /// into. Not under a note either: the page is behind it, with the mark the
    /// reader is coming back to.
    var voiceMovesPage: Bool { !followSuspended && !isVisiting && openNote == nil }

    /// Whether the page on screen is not the reader's place, or need not be:
    /// see `readersPlace()`.
    ///
    /// Under an open note it is, unless the voice has read on and would have
    /// turned it.
    var pageIsAway: Bool { followSuspended || isVisiting || openNote != nil }

    /// Whether the voice has gone on by itself from a page that was going with
    /// it. Its sentence is then the reader's place: an hour of listening is an
    /// hour read, whatever is on screen.
    ///
    /// The one rule for that, asked wherever it matters: what is saved, where
    /// Back goes, where the book is left when it is closed, where a closed note
    /// leaves the page, and how far Ask may read. A voice that was in another
    /// chapter than the page has never moved the page, and does not begin to
    /// because the reader opened a note.
    ///
    /// With Follow narration off the page goes with the voice only into its
    /// next chapter, so only that counts.
    func voiceHasGoneOn(since then: VoiceAtPage?) -> Bool {
        guard let then, then.wasHere, let entry = readalong?.activeEntry, entry != then.entry else { return false }
        return style.followNarration || entry.textHref != then.entry?.textHref
    }

    /// Whether it has since the page stopped following it.
    var voiceHasCarriedOn: Bool { voiceHasGoneOn(since: voiceWhenKept) }

    /// The voice as it is now, for a page about to stop going with it.
    func voiceAtPage() -> VoiceAtPage {
        let entry = readalong?.activeEntry
        return VoiceAtPage(
            entry: entry, wasHere: entry != nil && !readsWithoutVoice && entry?.textHref == currentSpineHref)
    }

    /// Where the reader is in the book: what is saved, and what anything
    /// outside the page is told.
    ///
    /// The page on screen, except while that is not theirs. Then it is the
    /// voice's sentence if the voice has read on, and otherwise the page they
    /// left.
    func readersPlace() -> ReaderPlace? {
        if !pageIsAway {
            let shown = placeOnScreen()
            // A page still running from the reader's hand may have left the
            // voice behind since anything last asked, and asking finds it out.
            guard pageIsAway else { return shown }
        }
        if voiceHasCarriedOn, let place = voicesPlace() { return place }
        return placeKept ?? placeOnScreen()
    }

    /// The chapter the reader's place is in, by name, for the lock screen, the
    /// widget and the player.
    public var placeTitle: String {
        guard pageIsAway else { return chapterTitle }
        return readersPlace().map { $0.locator.title ?? book.title } ?? chapterTitle
    }

    /// How far through the book the reader's place is, for Handoff.
    public var placeProgress: Double {
        guard pageIsAway else { return bookProgress }
        return readersPlace()?.overall ?? bookProgress
    }

    /// The spine item the reader's place is in, and where in it: for the car's
    /// list of chapters, several of which can share one file.
    var placeInSpine: (chapter: Int, offset: Int, location: (String) -> Int?) {
        if pageIsAway, let place = readersPlace() {
            let words = words(ofChapter: place.chapter)
            return (place.chapter, place.offset ?? 0, { words?.fragmentRanges[$0]?.location })
        }
        let layout = layout
        return (chapterIndex, currentPage?.characterRange.location ?? 0,
                { layout?.fragmentRange(for: $0)?.location })
    }

    /// The sentence the voice is on, as a place.
    ///
    /// Exact while its chapter is on screen or was the one left. In a chapter
    /// the voice has crossed into since, only the sentence's id is known: that
    /// is the part of a position every device lands by, and the fraction beside
    /// it is worked out from the audio, as Play's own distance check has it.
    func voicesPlace() -> ReaderPlace? {
        guard let entry = readalong?.activeEntry, let package, let timeline,
              let index = package.spine.firstIndex(where: { $0.href == entry.textHref })
        else { return nil }
        if let words = words(ofChapter: index), let range = words.fragmentRanges[entry.fragmentID] {
            let within = words.length > 0 ? Double(range.location) / Double(words.length) : 0
            let overall = package.bookProgress(spineIndex: index, within: within)
            let last = max(range.location, NSMaxRange(range) - 1)
            return ReaderPlace(
                locator: ReadiumLocator(
                    href: entry.textHref, type: "application/xhtml+xml",
                    title: title(inSpineItem: index, atOffset: range.location, among: words.fragmentRanges),
                    locations: .init(
                        fragments: [entry.fragmentID], progression: within, totalProgression: overall,
                        charOffset: range.location, sourceOffset: words.offsets.source(at: range.location)),
                    text: LocatorAnchoring.quote(from: words.text, at: range.location)),
                chapter: index, offset: range.location, characters: range, overall: overall, hasVoice: true,
                readTo: .init(
                    chapter: index, offset: NSMaxRange(range),
                    pageNumber: index == chapterIndex
                        ? layout?.page(containingOffset: last).map { $0.index + 1 } : nil,
                    isVoice: true))
        }
        let within = Self.chapterProgress(of: entry, timeline: timeline)
        let overall = package.bookProgress(spineIndex: index, within: within)
        // The chapter's name only where the file has one to give: which of
        // several the sentence is under is not known without its words.
        let names = package.navigation.filter { $0.href == entry.textHref }
        return ReaderPlace(
            locator: ReadiumLocator(
                href: entry.textHref, type: "application/xhtml+xml",
                title: names.count == 1 ? names[0].title : nil,
                locations: .init(
                    fragments: [entry.fragmentID], progression: within, totalProgression: overall)),
            chapter: index, offset: nil, characters: NSRange(location: NSNotFound, length: 0),
            overall: overall, hasVoice: true,
            // Everything before this chapter has been heard, and how much of
            // it has not been worked out. Short of the voice, never past it.
            readTo: .init(chapter: index, offset: 0, pageNumber: nil, isVoice: true))
    }

    /// A chapter's words: the one on screen, or the one kept on leaving it.
    func words(ofChapter index: Int) -> ChapterWords? {
        if index == chapterIndex, let layout { return ChapterWords(chapter: index, layout: layout) }
        return wordsLeft?.chapter == index ? wordsLeft : nil
    }

    /// Keeps the words of a chapter being left, when the reader's place or the
    /// voice is still in it. Called as another chapter takes its place.
    func keepWords(of layout: ChapterLayout, chapter: Int) {
        guard pageIsAway else { return }
        let voices = readalong?.activeEntry?.textHref
        guard placeKept?.chapter == chapter
            || (voices != nil && package?.spine.indices.contains(chapter) == true
                && package?.spine[chapter].href == voices)
        else { return }
        wordsLeft = ChapterWords(chapter: chapter, layout: layout)
    }

    /// Whether a place begins on a page being shown.
    func isShown(_ place: ReaderPlace) -> Bool {
        guard place.chapter == chapterIndex, let offset = place.offset else { return false }
        return shownPages.contains {
            NSLocationInRange(offset, $0.characterRange) || $0.characterRange.location == offset
        }
    }

    // MARK: - A visit

    /// Goes to where a link in the text leads, and keeps the reader's place
    /// where it was.
    ///
    /// Nothing is saved, and `positionOrigin` is not touched: the reader has
    /// not moved, only looked. A link followed from where another led is part
    /// of the same visit, and Back still returns to the first.
    ///
    /// - Parameters:
    ///   - fragment: the element, as the link names it; nil for the chapter's
    ///     beginning.
    ///   - isNote: whether it is a note's own page; see `LinkVisit.isNote`.
    /// - Returns: whether the place is on screen now. False when the chapter
    ///   will not open, which has been said over the page, or this chapter has
    ///   no such element; nothing has moved then.
    @discardableResult
    func visit(chapter index: Int, fragment: String?, isNote: Bool = false) async -> Bool {
        guard package?.spine.indices.contains(index) == true, var left = placeOnScreen() else { return false }
        if index == chapterIndex, let layout {
            let page = fragment.map { idHere($0).flatMap(layout.page(containingFragment:)) } ?? layout.pages.first
            guard let page else { return false }
            // Already in front of the reader. On a spread it can be the right
            // page, and landing on that would shift both.
            guard !isInFront(fragment.flatMap(idHere), on: page) else { return true }
        }
        let before = (visit: visit, kept: placeKept, voice: voiceWhenKept, words: wordsLeft)
        let wasVisiting = isVisiting
        if wasVisiting {
            visit?.turns = 0
            visit?.isNote = isNote
        } else {
            left.readTo = endOfPage()
            // The voice's own place, where the page had already let go of it.
            var place = voiceMovesPage ? left : readersPlace() ?? left
            place.readTo = place.readTo ?? left.readTo
            if voiceMovesPage { voiceWhenKept = voiceAtPage() }
            placeKept = place
            visit = LinkVisit(
                left: left, pageLabel: pageNumberInFooter,
                labelKey: style.progressDisplay == .chapterPage ? neighbourKey : nil, isNote: isNote)
        }
        let landed: Bool
        if index == chapterIndex {
            if let fragment {
                landed = idHere(fragment).map { land(onFragment: $0, because: .link) } ?? false
            } else {
                land(on: 0, because: .link)
                landed = true
            }
        } else {
            landed = await loadChapter(index, because: .link)
            // An id the chapter does not have leaves the reader at its top,
            // as a browser would.
            if landed, let id = fragment.flatMap(idHere) { land(onFragment: id, because: .link) }
        }
        guard landed else {
            (visit, placeKept, voiceWhenKept, wordsLeft) = (before.visit, before.kept, before.voice, before.words)
            return false
        }
        // A note's own link back leads to its mark, which was somewhere on the
        // screen they left. A page that scrolls would put that at the top, and
        // the reader a little way down from where they were.
        if wasVisiting, isScrolling, let left = visit?.left, let offset = left.offset, let linkLanding,
           left.chapter == chapterIndex, NSLocationInRange(linkLanding.character, left.characters)
        {
            land(onOffset: offset, because: .link)
        }
        // By place only: neither the link nor its words.
        IssaLog.info("link followed", [
            "book": book.uuid, "chapter": String(chapterIndex), "page": String(pageIndex),
            "note": String(isNote),
        ])
        endVisitIfBack()
        return true
    }

    /// The id a link's fragment names in the chapter on screen, which the book
    /// may have written with escapes.
    private func idHere(_ fragment: String) -> String? {
        IssaEPUB.BookLink.identifier(for: fragment) { layout?.fragmentRange(for: $0) != nil }
    }

    /// Takes the reader back to the page the first link was on, exactly.
    ///
    /// Or to the voice, when the page was following it and it has read on
    /// since: that is where the reader would have been.
    func returnFromVisit() async {
        guard let visit else { return }
        let adopted = visit.isAdopted
        let readOnTo = placeReadOnTo, goesToVoice = voiceTakesBack
        if !goesToVoice || readOnTo.map(land(on:)) != true {
            // Its chapter may not open. The page they left was, a moment ago.
            guard land(on: visit.left) else { return }
        }
        endVisit()
        readerCameToChapter()
        IssaLog.info("back from a link", [
            "book": book.uuid, "chapter": String(chapterIndex), "page": String(pageIndex),
        ])
        // A place they had read on to is given up for this one, and that is
        // theirs to choose. Otherwise their place never moved.
        if adopted { positionOrigin = .chosen }
        if adopted || readOnTo != nil { scheduleSave() }
    }

    /// Where the voice has read on to since the link was followed, when that is
    /// not on the page left. Still so once it has been stopped: what it had read
    /// is kept (`keepVoicesPlaceBeforeClearing`).
    private var placeReadOnTo: ReaderPlace? {
        guard let visit, !visit.isAdopted else { return nil }
        let place = voiceHasCarriedOn ? voicesPlace() : readalong?.activeEntry == nil ? placeKept : nil
        return place.flatMap { Self.place($0, isOn: visit.left) ? nil : $0 }
    }

    /// Whether Back goes there, because the page would have.
    private var voiceTakesBack: Bool { style.followNarration && !followSuspended && placeReadOnTo != nil }

    /// Puts a place on screen, in this step and without a suspension.
    ///
    /// - Returns: whether it is there. False when its chapter will not open.
    @discardableResult
    func land(on place: ReaderPlace) -> Bool {
        if place.chapter != chapterIndex || layout == nil {
            guard loadChapterNow(place.chapter, restoring: place.locator, because: .linkBack) else { return false }
        }
        let offset = place.offset ?? layout.flatMap { Self.offset(restoring: place.locator, in: $0) }
        if let offset { land(onOffset: offset, because: .linkBack) }
        return true
    }

    private static func place(_ place: ReaderPlace, isOn page: ReaderPlace) -> Bool {
        guard place.chapter == page.chapter, let offset = place.offset else { return false }
        return NSLocationInRange(offset, page.characters)
    }

    /// The reader turned the page, or a page that scrolls went into another
    /// chapter: what that makes of a visit.
    ///
    /// - Parameters:
    ///   - turns: one for a page, more for a move that left nothing of the
    ///     screen behind; negative going back.
    ///   - before: the page they turned from.
    /// - Returns: whether the page on screen is their place, and so to be
    ///   saved.
    func readerTurned(_ turns: Int, from before: PageKey) -> Bool {
        defer { if chapterIndex != before.chapter { readerCameToChapter() } }
        guard isVisiting else { return pageIsReadersAgain() }
        // Past either end of the book, or into a chapter that will not open.
        guard pageKey != before else { return false }
        if endVisitIfBack() {
            // On their page, which is where it was. In a chapter that scrolls,
            // near their line, and then it is where they have put it.
            if isScrolling { positionOrigin = .chosen }
            return isScrolling
        }
        visit?.turns += turns
        guard let visit, abs(visit.turns) >= LinkVisit.turnsToAdopt else { return false }
        return adoptVisit()
    }

    /// The reader's finger has moved a page that scrolls, and it has come to
    /// rest. For the scrolling page, which has no turns to count.
    ///
    /// - Parameters:
    ///   - screens: how far that is from where the last link landed. A full
    ///     screen is what two turns are to a page.
    ///   - before: the height they took it from; see `isBack(at:from:)`.
    /// - Returns: as `readerTurned` does.
    func readerScrolled(screensFromLanding screens: Double, from before: CGFloat? = nil) -> Bool {
        guard isVisiting else { return pageIsReadersAgain() }
        if endVisitIfBack(from: before) { return isScrolling }
        guard abs(screens) >= 1 else { return false }
        return adoptVisit()
    }

    /// The reader has moved the page themselves, and not to look something up:
    /// it is their place, unless the voice is speaking.
    private func pageIsReadersAgain() -> Bool {
        if followSuspended, !isPlaying {
            // Both, always: a page still suspended with no place kept has no
            // place at all, for Ask to read to.
            placeKept = nil
            followSuspended = false
        }
        return true
    }

    /// Makes where a link led the reader's place, now that they have read on
    /// from it.
    ///
    /// Not from a note, and not while the voice speaks from the page they left:
    /// that is what the reader is reading, and this is only something they are
    /// looking at. With Follow narration off it is not, until it has gone on
    /// into another chapter: see `voiceHasGoneOn(since:)`.
    private func adoptVisit() -> Bool {
        let isHeard = isPlaying && voiceWhenKept?.wasHere == true
            && (style.followNarration || followSuspended || voiceHasCarriedOn)
        guard let visit, !visit.isNote, !isHeard else { return false }
        // A voice playing somewhere else is not to take them off it again.
        if isPlaying, let entry = readalong?.activeEntry,
           entry.textHref != currentSpineHref || voiceWhenKept?.wasHere == false
        { readsWithoutVoice = true }
        self.visit?.isAdopted = true
        // As for a page turned with no link followed.
        if followSuspended, !isPlaying { followSuspended = false }
        placeKept = nil
        wordsLeft = nil
        voiceWhenKept = followSuspended ? VoiceAtPage(entry: readalong?.activeEntry, wasHere: true) : nil
        positionOrigin = .chosen
        IssaLog.info("reading on from a link", [
            "book": book.uuid, "chapter": String(chapterIndex), "page": String(pageIndex),
        ])
        return true
    }

    /// Ends the visit if the reader's own place is on screen again, however
    /// they came by it: turned back to it, or followed a note's link back.
    @discardableResult
    private func endVisitIfBack(from before: CGFloat? = nil) -> Bool {
        guard isVisiting, let place = readersPlace(), isBack(at: place, from: before) else { return false }
        endVisit()
        return true
    }

    /// Forgets the visit. Moves nothing.
    private func endVisit() {
        if visit != nil { visit = nil }
        // The voice may still be reading on away from the page.
        guard voiceMovesPage else { return }
        forgetPlaceKept()
    }

    /// The page on screen is the reader's place, or is about to be: they have
    /// chosen one, or gone to the voice.
    func releasePage() {
        linkSerial &+= 1
        readsWithoutVoice = false
        if followSuspended { followSuspended = false }
        if openNote != nil { openNote = nil }
        endVisit()
    }

    /// `followSuspended` changed: holds the voice's place as the page lets go
    /// of it, and drops it once the page follows again.
    func followSuspensionChanged() {
        guard !isVisiting, openNote == nil else { return }
        guard followSuspended else { return forgetPlaceKept() }
        placeKept = isPlaying ? voicesPlace() : nil
        // It is let go of only by a page that was going with it.
        voiceWhenKept = VoiceAtPage(entry: readalong?.activeEntry, wasHere: true)
        // The voice's sentence is the place from here, and nobody chose that.
        if placeKept != nil { positionOrigin = .derived }
    }

    /// The reader has come into another chapter themselves: turned to it, or
    /// gone back from a link.
    ///
    /// With Follow narration off the page of a reader in the voice's chapter
    /// goes with it into the next. That is so again for one who comes back to
    /// where it is reading, or an hour of listening from there would be saved
    /// nowhere. With it on the voice would turn the page they have just come
    /// to, so it waits for them to be at its sentence.
    func readerCameToChapter() {
        guard readsWithoutVoice, !style.followNarration,
              readalong?.activeEntry?.textHref == currentSpineHref else { return }
        readsWithoutVoice = false
    }

    func forgetPlaceKept() {
        if placeKept != nil { placeKept = nil }
        voiceWhenKept = nil
        wordsLeft = nil
    }

    /// The narration is about to be forgotten: what it had read is not.
    func keepVoicesPlaceBeforeClearing() {
        guard pageIsAway else { return }
        if voiceHasCarriedOn, let place = voicesPlace() {
            placeKept = place
        }
        voiceWhenKept = nil
    }

    /// The reader has asked the voice to speak, or named a place to it, while
    /// the page was not following: the page goes to it, and the visit is over.
    ///
    /// Not the page of a reader who has turned Follow narration off, unless a
    /// link took them away or the voice is in another chapter. Those are the
    /// moves the voice makes whatever the setting.
    ///
    /// - Parameter named: whether the reader named the place, or only pressed
    ///   Play. A note stays open for that, as it does over a voice that never
    ///   stopped, and the page goes when it is closed.
    func bringPageToVoice(origin: PositionOrigin, named: Bool) async {
        let elsewhere = readalong?.activeEntry?.textHref != currentSpineHref
        guard !voiceMovesPage || readsWithoutVoice else {
            releasePage()
            // A chapter that scrolls is left by a pull, which a reader who has
            // paused may well do. Its page goes to the voice they ask for.
            if isScrolling, elsewhere { await turnToNarration(origin: origin) }
            return
        }
        guard named || followSuspended || readsWithoutVoice || isVisiting else {
            // Asked for under a note: the page goes with it from here.
            voiceWhenKept = VoiceAtPage(entry: nil, wasHere: true)
            return
        }
        let goes = isVisiting || style.followNarration || elsewhere
        releasePage()
        if goes { await turnToNarration(origin: origin) }
    }

    /// The reader screen is closing: the book is left at the reader's place.
    ///
    /// The model is kept while the voice reads on, and opening the book again
    /// must not find it where a link led.
    func closeOnReadersPlace() {
        if pageIsAway, let place = readersPlace(), !isAt(place), !land(on: place),
           // The voice's chapter will not open. What must not be left on screen
           // is where the link led: it would be saved as the reader's place.
           let left = visit?.left ?? placeKept
        { land(on: left) }
        releasePage()
    }

    // MARK: - What a visit says

    /// The words on the way back: the page by its number, or no number where
    /// the reader was shown none, or where Back goes to the voice and not to
    /// that page.
    var visitReturnTitle: String? {
        guard let visit else { return nil }
        let place = "Back to your place"
        guard let label = visit.pageLabel, !voiceTakesBack else { return place }
        if let key = visit.labelKey, key != neighbourKey { return place }
        return "Back to page \(label)"
    }

    /// The page's number as the footer has it. A percentage is not one, and
    /// then the book's own page is used, where it has them.
    private var pageNumberInFooter: String? {
        switch style.progressDisplay {
        case .chapterPage: pageCount > 0 ? String(pageIndex + 1) : nil
        case .book, .bookPage: currentBookPage?.label
        }
    }

    /// The end of what the pages on screen paint; `readingBoundary` says why
    /// painted.
    private func endOfPage() -> ReaderPlace.ReadTo? {
        guard let layout, let page = shownPages.last else { return nil }
        let painted = layout.paintedCharacterRange(for: page)
        let bounded = painted.length > 0 ? painted : page.characterRange
        return .init(
            chapter: chapterIndex, offset: NSMaxRange(bounded),
            pageNumber: pageIndex + shownPages.count, isVoice: false)
    }
}

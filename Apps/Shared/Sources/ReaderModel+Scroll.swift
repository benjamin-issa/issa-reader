import CoreGraphics
import Foundation
import IssaCore
import IssaPlayback
import IssaRender

/// What a chapter that scrolls is seen through, besides the size of a page.
struct ScrollSetting: Equatable, Sendable {
    /// The height of the footer after the last line. Known before the chapter
    /// is laid out, so how far it scrolls is settled in the same pass.
    var tail: CGFloat = 0
    /// How much more of the chapter is drawn above the reader's first line and
    /// below the last: behind the bars, and in the margins. Not read yet, or
    /// read already, and still something a finger can land on.
    var above: CGFloat = 0
    var below: CGFloat = 0
}

/// Where a reader is in a chapter that scrolls.
///
/// By character, never by height. A height is of one size of type on one width
/// of screen, and the reader's place outlives both.
struct ScrolledPlace: Equatable, Sendable {
    /// The character the place is held by: the first of the first whole line in
    /// view, or the one a landing was made at. They differ where the chapter
    /// ends before that line could reach the top, and the landing's is the one
    /// the reader asked for.
    let character: Int
    /// The height of the chapter at the top of the view.
    let top: CGFloat
    /// The whole lines in view.
    let page: RenderedPage

    /// The same lines counted from the place: what is saved, bookmarked and
    /// kept through a change of type.
    var place: RenderedPage { page.opening(at: character) }
}

/// Reading a chapter as one long page.
///
/// The chapter is laid out exactly as pages are, and `pages` still tile it: the
/// view draws them one under another, and "3 / 12" counts them. What differs is
/// where the reader is, which is a line and not a page. So `currentPage` is the
/// lines in view from that line on, and everything that asks a page where the
/// reader is (a save, a bookmark, Ask, Play, VoiceOver) asks this one the same
/// way.
extension ReaderModel {
    /// Whether the chapter on screen scrolls.
    var isScrolling: Bool { scroll != nil }

    /// How tall the chapter on screen is, and how far it goes.
    var scrollExtent: ScrollExtent {
        ScrollExtent(
            content: layout?.contentHeight ?? 0, tail: scroll?.tail ?? 0, viewport: pageSize.height)
    }

    // MARK: - Laying it out

    /// Lays the chapter out for a way of showing it and a size, keeping the
    /// reader on the words they were on: a turned phone, and a change between
    /// pages and scrolling, are the same thing to it.
    func show(_ setting: ScrollSetting?, size: CGSize) async {
        guard size.width > 0, size.height > 0 else { return }
        guard layout != nil else {
            scroll = setting
            pageSize = size
            return
        }
        let moves = (scroll == nil) != (setting == nil) || scroll?.tail != setting?.tail
        let character = heldCharacter
        // Where a link led is at the top of a page only by chance, and the page
        // is what is kept: how far they read on is counted from here now.
        if scroll == nil, setting != nil, isVisiting { linkLanding = (chapterIndex, character) }
        scroll = setting
        // Pages have no scrolling back to the voice, which is what brings it to
        // the page again here. So the page goes to it now; and a paused one's
        // place is kept until the reader turns a page, or asks for it.
        let goesToVoice = setting == nil && followSuspended && isPlaying
        if setting == nil {
            scrolled = nil
            forgetHold()
            if goesToVoice { followSuspended = false }
        }
        defer {
            if goesToVoice, voiceMovesPage { Task { await turnToNarration() } }
        }
        if size != pageSize {
            pageSize = size
            dropNeighbours()
            await relayoutCurrentChapter(holding: character)
        } else if moves, let layout {
            land(on: Self.pageIndex(holding: character, in: layout), at: character, because: .reflow)
            reflowPlace = (character, chapterIndex, pageIndex)
        }
    }

    // MARK: - Landing

    /// `land(on:at:because:)`, in a chapter that scrolls: puts the line there
    /// at the top, or as near it as the end of the chapter lets it go.
    ///
    /// The voice's sentence goes about a third of the way down instead, and the
    /// chapter before is come into at its end.
    func scrollToLanding(on page: Int, at offset: Int?, because reason: PageMove) {
        guard let layout, layout.pages.indices.contains(page) else {
            scrolled = nil
            return
        }
        let extent = scrollExtent
        let character = offset ?? layout.pages[page].characterRange.location
        switch reason {
        case .narration, .returnToVoice:
            let sentence = layout.fragment(at: character).flatMap(layout.fragmentRange)
                ?? layout.line(ofCharacter: character)
            scrollTop = layout.heights(of: sentence).map(extent.top(showing:)) ?? 0
            scrolled = place(at: scrollTop)
        case .previousChapter where offset == nil:
            scrollTop = extent.furthest
            scrolled = place(at: scrollTop)
        default:
            scrollTop = extent.clamped(layout.top(openingOn: character))
            scrolled = place(at: scrollTop, holding: character)
        }
        forgetHold()
        pageIndex = pageNumber(at: scrollTop)
        getNeighboursReady()
    }

    /// The page is not in the reader's hand any more, and what it was like when
    /// they took hold of it is of no more use.
    private func forgetHold() {
        scrollIsHeld = false
        scrollRest = nil
        voiceWhenHeld = nil
    }

    /// The voice as the reader takes hold of the page: from when a note that is
    /// open was opened, and nil when the page had let go of it already.
    private var voiceAsHoldBegins: VoiceAtPage? {
        if voiceMovesPage { return voiceAtPage() }
        return openNote != nil && !followSuspended && !isVisiting ? voiceWhenKept : nil
    }

    /// Where a height puts the reader: on the first whole line at or below it.
    private func place(at top: CGFloat, holding character: Int? = nil) -> ScrolledPlace? {
        guard let layout else { return nil }
        let page = layout.page(forViewport: top, height: pageSize.height)
        return ScrolledPlace(
            character: character ?? page.characterRange.location, top: top, page: page)
    }

    /// The page a height is on, of the pages the chapter would be cut into. The
    /// last at the end, which its first line can never be scrolled to the top
    /// of.
    private func pageNumber(at top: CGFloat) -> Int {
        guard let layout, !layout.pages.isEmpty else { return 0 }
        if scrollExtent.isAtEnd(top) { return layout.pages.count - 1 }
        return layout.pageIndex(at: top + ScrollExtent.edgeTolerance)
    }

    /// The character of a chapter a stored place restores to: to the line where
    /// it scrolls.
    func offset(restoring locator: ReadiumLocator?, in layout: ChapterLayout) -> Int? {
        guard scroll != nil else { return Self.offset(restoring: locator, in: layout) }
        return locator.flatMap {
            LocatorAnchoring.lineOffset(
                for: $0, in: layout.attributedText.string, fragmentRanges: layout.fragmentRanges,
                offsets: layout.offsets)
        }
    }

    /// Whether a stored place is one the reader can already see.
    func isShown(restoring locator: ReadiumLocator?, in layout: ChapterLayout) -> Bool {
        guard let scrolled else {
            return isShown(page: Self.pageIndex(restoring: locator, in: layout))
        }
        return NSLocationInRange(offset(restoring: locator, in: layout) ?? 0, scrolled.page.characterRange)
    }

    /// The text that is the reader's place, for asking whether one already
    /// saved is still it: the page, or the first line of one that scrolls. Half
    /// a screen back is a place of its own there, though the line saved before
    /// it is still in view.
    func rangeOfPlace(on page: RenderedPage) -> NSRange {
        guard scrolled != nil, let layout else { return page.characterRange }
        return layout.line(ofCharacter: page.characterRange.location)
    }

    /// What a finger can land on: everything drawn, the lines cut by an edge
    /// and the ones behind the bars included. `PagePlacement` has its corner.
    var pageUnderFinger: RenderedPage? {
        guard let scroll else { return nil }
        return layout?.page(
            touching: scrollTop - scroll.above, height: scroll.above + pageSize.height + scroll.below)
    }

    // MARK: - The reader's hand

    /// The page moved under the reader's finger, or is still running from it.
    func readerScrolled(to top: CGFloat) {
        guard scrolled != nil else { return }
        if !scrollIsHeld {
            scrollIsHeld = true
            scrollRest = scrolled
            voiceWhenHeld = voiceAsHoldBegins
            // A note stays with its mark, which is on its way somewhere. Put
            // away and not closed: closing it can send the page to the voice,
            // and the page is in the reader's hand.
            putNoteAway()
        }
        scrollTop = scrollExtent.clamped(top)
        // On every frame, so only what the screen shows of it: the number of
        // the page, in the bar at the bottom.
        let page = pageNumber(at: scrollTop)
        if page != pageIndex {
            scrolled = place(at: scrollTop)
            pageIndex = page
        }
    }

    /// The page came to rest where the reader left it, and that is their place.
    func readerScrollSettled() {
        guard scrollIsHeld else { return }
        let rest = scrollRest, voice = voiceWhenHeld
        forgetHold()
        guard scrolled != nil else { return }
        defer { getNeighboursReady() }
        let isBack = rest.map { abs($0.top - scrollTop) <= ScrollExtent.edgeTolerance } ?? false
        if let rest, isBack {
            // Back where it was, or never away: pulled past an end and let go.
            // The reader has not gone anywhere, whatever a save made meanwhile
            // had to make of it.
            scrolled = rest
            pageIndex = pageNumber(at: rest.top)
            guard voice != nil else { return voiceReachedScreen() }
            if followSuspended { followSuspended = false }
        } else if voiceHasFinishedHere(since: voice) {
            // They were moving the end of the chapter as the voice left it.
            scrolled = place(at: scrollTop)
            pageIndex = pageNumber(at: scrollTop)
            if followSuspended { followSuspended = false }
        } else {
            return readerMoved(from: rest?.top, voice: voice)
        }
        // The voice could move nothing meanwhile, and its crossing into another
        // chapter is said only once.
        if voiceMovesPage, voiceHasGoneOn(since: voice) { catchUpWithVoice() }
    }

    /// Whether the voice went on into another chapter while the page was held,
    /// from words that are still in view: the last it had to read in this one.
    private func voiceHasFinishedHere(since voice: VoiceAtPage?) -> Bool {
        guard isPlaying, voiceHasGoneOn(since: voice), let href = currentSpineHref,
              readalong?.activeEntry?.textHref != href, let layout,
              let last = timeline?.entries.last(where: { $0.textHref == href }),
              let lines = layout.fragmentRange(for: last.fragmentID).flatMap({ layout.heights(of: $0) })
        else { return false }
        return scrollExtent.isInView(lines, from: scrollTop)
    }

    /// A screen on or back, less a line: Page Down, the space bar, VoiceOver's
    /// three fingers. Stops at the end of the chapter, which is left by name.
    func scrollAScreen(forward: Bool) {
        guard scrolled != nil, let layout,
              let top = layout.top(steppingFrom: scrollTop, forward: forward, in: scrollExtent)
        else { return }
        let before = scrollTop
        // The page may be running still from a throw. This is a landing, and
        // ends that as any other does.
        let voice = scrollIsHeld ? voiceWhenHeld : voiceAsHoldBegins
        forgetHold()
        // As a finger's scroll puts it away.
        putNoteAway()
        scrollTop = top
        readerMoved(from: before, voice: voice)
        // The view is told of it as a landing: its own scrolling did not do it.
        noteLanding(because: .pageTurn)
        getNeighboursReady()
    }

    /// - Parameters:
    ///   - before: the height the reader took the page from.
    ///   - voice: the voice as they did.
    private func readerMoved(from before: CGFloat?, voice: VoiceAtPage?) {
        scrolled = place(at: scrollTop)
        pageIndex = pageNumber(at: scrollTop)
        // A place kept through a turned phone is not the reader's any more.
        reflowPlace = nil
        // Where a link led is only being looked at, until they have read on.
        guard readerScrolled(screensFromLanding: screensFromLink, from: before) else { return }
        suspendFollowingIfScrolledAway(from: voice)
        // Still the voice's sentence, which nothing has moved.
        guard voiceMovesPage else { return }
        positionOrigin = .chosen
        scheduleSave()
    }

    /// How far the page is from where the last link followed put it. In another
    /// chapter, further than any number of screens.
    private var screensFromLink: Double {
        guard let linkLanding, pageSize.height > 0 else { return 0 }
        guard let landed = top(of: linkLanding.character, inChapter: linkLanding.chapter) else { return .infinity }
        return Double(abs(scrollTop - landed) / pageSize.height)
    }

    /// Where the page stands when a character of the chapter on screen opens
    /// it, or nil for one in another chapter.
    private func top(of character: Int, inChapter chapter: Int) -> CGFloat? {
        guard chapter == chapterIndex, let layout else { return nil }
        return scrollExtent.clamped(layout.top(openingOn: character))
    }

    /// Whether the page is back at the reader's own place, after a link had it
    /// somewhere else.
    ///
    /// With pages, their page is on screen or it is not. Here a link half a
    /// screen up leaves their line in view, at the foot of a page that is not
    /// where they were; and a hand that scrolls back to it stops a line or two
    /// off. So it is near enough when it is much nearer than the link had it,
    /// or has gone past; and the voice's sentence, which nobody has to put
    /// anywhere, wherever it can be seen.
    ///
    /// - Parameter before: the height the page was at before the reader moved
    ///   it; nil when it was not their hand that did.
    func isBack(at place: ReaderPlace, from before: CGFloat? = nil) -> Bool {
        guard scrolled != nil, !voiceHasCarriedOn else { return isShown(place) }
        guard let offset = place.offset, let theirs = top(of: offset, inChapter: place.chapter) else { return false }
        let away = abs(scrollTop - theirs)
        if away <= ScrollExtent.edgeTolerance { return true }
        if let before, (before - theirs) * (scrollTop - theirs) <= 0 { return true }
        let led = linkLanding.flatMap { top(of: $0.character, inChapter: $0.chapter) }
            .map { abs($0 - theirs) } ?? .infinity
        return away <= min(pageSize.height / 2, led / 4)
    }

    /// Whether the page stands just where a place is: on its page, or with its
    /// line at the top.
    func isAt(_ place: ReaderPlace) -> Bool {
        guard let scrolled, !voiceHasCarriedOn else { return isShown(place) }
        return place.chapter == chapterIndex && place.offset == scrolled.character
    }

    /// Whether what a link leads to is already in front of the reader, so that
    /// following it moves nothing: on a page being shown, or whole on one that
    /// scrolls.
    ///
    /// - Parameters:
    ///   - fragment: the element, by the id it has in the chapter; nil for the
    ///     chapter's beginning.
    ///   - page: the page it begins on.
    func isInFront(_ fragment: String?, on page: RenderedPage) -> Bool {
        guard scrolled != nil, let layout else { return isShown(page: page.index) }
        guard let fragment, let range = layout.fragmentRange(for: fragment) else {
            return scrollExtent.isAtStart(scrollTop)
        }
        // A place between two words has no height of its own.
        guard let lines = layout.heights(of: range) ?? layout.heights(of: layout.line(ofCharacter: range.location))
        else { return false }
        return scrollExtent.isWhole(lines, from: scrollTop)
    }

    /// The ends of the chapter a finger going down now may pull the page past.
    ///
    /// Neither under an open note: there the first thing a touch on the page
    /// does is put the note away, and one that also changed the chapter would
    /// be two.
    var endsToPull: Set<ChapterPull.Edge> {
        guard scrolled != nil, openNote == nil else { return [] }
        let extent = scrollExtent
        var ends: Set<ChapterPull.Edge> = []
        if extent.isAtStart(scrollTop), hasChapter(forward: false) { ends.insert(.top) }
        if extent.isAtEnd(scrollTop), hasChapter(forward: true) { ends.insert(.bottom) }
        return ends
    }

    /// Takes the place from wherever the page has got to, when something needs
    /// it while a finger is still on it, or while it runs from one: a save that
    /// has come due, the app going to the background.
    ///
    /// Whose place that is is settled as it is when the page comes to rest. The
    /// voice's sentence may have been left behind, and is the place then.
    func catchUpWithScroll() {
        guard scrollIsHeld, let scrolled else { return }
        if let rest = scrollRest, abs(rest.top - scrollTop) <= ScrollExtent.edgeTolerance { return }
        if scrolled.top != scrollTop {
            self.scrolled = place(at: scrollTop)
            pageIndex = pageNumber(at: scrollTop)
        }
        guard !isVisiting else { return }
        suspendFollowingIfScrolledAway(from: voiceWhenHeld)
        if voiceMovesPage { positionOrigin = .chosen }
    }

    // MARK: - The voice

    /// Where the sentence the voice is on stands, when it is in this chapter.
    private var narratedLines: ClosedRange<CGFloat>? {
        activeFragmentID.flatMap { layout?.fragmentRange(for: $0) }.flatMap { layout?.heights(of: $0) }
    }

    /// Whether the voice's sentence can be read where it is, so that nothing
    /// has to move for it: on a page that is showing, or whole on one that
    /// scrolls. A page the reader has hold of is never moved.
    func isShown(fragment: String, on page: RenderedPage) -> Bool {
        guard scrolled != nil else { return isShown(page: page.index) }
        guard !scrollIsHeld else { return true }
        guard let layout, let range = layout.fragmentRange(for: fragment),
              let lines = layout.heights(of: range) else { return false }
        return scrollExtent.top(following: lines, from: scrollTop) == nil
    }

    /// The reader has moved the voice's sentence off the screen, or back on to
    /// it: whether the voice may move the page from here.
    ///
    /// - Parameter voice: the voice as they began. One in another chapter by
    ///   now was left behind only if the page was going with it then; a reader
    ///   who had gone to this chapter without it is reading this one.
    func suspendFollowingIfScrolledAway(from voice: VoiceAtPage?) {
        let isInView = narratedLines.map { scrollExtent.isInView($0, from: scrollTop) }
        let isElsewhere = isPlaying && isInView == nil && !followSuspended
            && voice.map { $0.entry != nil && !$0.wasHere } == true
        readsWithoutVoice = isElsewhere || (readsWithoutVoice && isPlaying && isInView != true)
        guard !readsWithoutVoice else { return }
        let isLeft = isInView.map { !$0 }
            ?? (followSuspended || voice?.wasHere == true)
        let away = isPlaying && style.followNarration && isLeft
        if followSuspended != away { followSuspended = away }
    }

    /// The voice went on to another sentence. When the reader is somewhere else
    /// and it has read its way to them, it takes the page with it again.
    func voiceReachedScreen() {
        guard followSuspended || readsWithoutVoice, !scrollIsHeld else { return }
        if scroll != nil {
            guard let lines = narratedLines else { return }
            let extent = scrollExtent
            let whole = lines.upperBound - lines.lowerBound > extent.viewport
                ? extent.isInView(lines, from: scrollTop) : extent.isWhole(lines, from: scrollTop)
            guard whole else { return }
        } else {
            guard let page = activeFragmentID.flatMap({ layout?.page(containingFragment: $0) }),
                  isShown(page: page.index) else { return }
        }
        readsWithoutVoice = false
        if followSuspended { followSuspended = false }
    }

    // MARK: - The chapters either side

    /// Gets both neighbours ready once the page has been still for a moment, so
    /// that the footer can name the next and a pull has somewhere to go.
    func getNeighboursReady() {
        scrollIdle?.cancel()
        scrollIdle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, !scrollIsHeld else { return }
            prefetchNeighbours()
        }
    }

    // MARK: - Drawing

    /// The pieces of the chapter to draw, each with everything tinted on it.
    func scrollTiles(_ indices: Range<Int>) -> [(tile: ScrollTile, snapshot: PageSnapshot)] {
        guard let layout else { return [] }
        return indices.compactMap { index in
            layout.tile(index).map { ($0, snapshot(layout, $0.page)) }
        }
    }
}

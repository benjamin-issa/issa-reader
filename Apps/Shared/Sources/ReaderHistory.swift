import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback

/// What an open book tells its sync history. Installed by `AppModel`, as the
/// reader's other hooks are.
@MainActor
protocol ReaderHistory: AnyObject {
    /// - Returns: to be told the place again once its page's number is known,
    ///   which can take a moment.
    func opened(_ place: HistoryPlace) -> (HistoryPlace) -> Void
    func closed(_ place: HistoryPlace)

    /// - Parameter destination: where to, to follow "Before going to".
    func moving(to destination: String, from place: HistoryPlace)

    /// A place just saved.
    func passing(_ place: HistoryPlace)
}

extension PageMove {
    /// Where a jump is going, for the line that says what the reader left. Nil
    /// for a move that is not a jump of theirs.
    func destination(chapter: String?) -> String? {
        switch self {
        case .contents: chapter ?? "another chapter"
        case .pageNumber: "a page you picked"
        case .search: "a search result"
        case .askSource: "a passage from Ask"
        case .mark: "one of your marks"
        case .latestPlace: "the newer place"
        // A link is looked at before it is moved to, and has a way back of its
        // own.
        case .link, .linkBack,
             .pageTurn, .nextChapter, .previousChapter, .opened, .reflow,
             .narration, .returnToVoice, .history: nil
        }
    }
}

private extension ReadalongCoordinator {
    /// How far into its chapter the voice is, in seconds, as the player counts
    /// it.
    var secondsIntoChapter: Double? {
        let now = bookProgress * totalDuration
        guard now.isFinite else { return nil }
        return max(0, now - (chapterSpan?.start ?? 0))
    }
}

extension ReaderModel {
    /// A place about to be saved, as the history keeps it: heard where the
    /// voice is part of it, and read otherwise.
    func historyPlace(_ place: ReaderPlace) -> HistoryPlace {
        let anchor = place.hasVoice ? readalong?.currentAnchor : nil
        return HistoryPlace(
            locator: place.locator,
            audioHref: anchor?.audioHref,
            audioOffset: anchor?.offset,
            chapter: place.locator.title.flatMap { $0 == book.title ? nil : $0 },
            clock: anchor == nil ? nil : readalong?.secondsIntoChapter,
            page: anchor == nil && !pageIsAway ? numberedPage : nil,
            progress: place.overall)
    }

    /// The number of the page on screen, where the book gives it one.
    private var numberedPage: String? {
        currentBookPage.flatMap { $0.isNumber ? $0.label : nil }
    }

    /// Where the voice is, for a start, a pause or a skip; the page, for a
    /// voice that is nowhere yet.
    func historyPlaceOfVoice() -> HistoryPlace? {
        (voicesPlace() ?? readersPlace()).map(historyPlace)
    }

    /// Where the book is now: the voice while it plays, and the page otherwise.
    func historyPlaceNow() -> HistoryPlace? {
        isPlaying ? historyPlaceOfVoice() : readersPlace().map(historyPlace)
    }

    /// Tells the history the place a jump is about to leave.
    func noteJump(because reason: PageMove, chapter: String?) {
        guard let history, let destination = reason.destination(chapter: chapter),
              let leaving = readersPlace()
        else { return }
        history.moving(to: destination, from: historyPlace(leaving))
    }

    /// The history's line for a book opened in front of the reader, and not for
    /// one the voice was already reading to them.
    func noteOpened() {
        guard let history, !isPlaying, let place = readersPlace().map(historyPlace) else { return }
        let exactly = history.opened(place)
        guard place.page == nil, place.clock == nil, let counting = bookPagesTask else { return }
        // The page's number is known once the book's pages have been counted,
        // which an open does not wait for.
        let here = pageKey
        Task { [weak self] in
            await counting.value
            guard let self, pageKey == here, let page = numberedPage else { return }
            var numbered = place
            numbered.page = page
            exactly(numbered)
        }
    }

    func noteClosed() {
        guard let history, !isPlaying, let place = readersPlace() else { return }
        history.closed(historyPlace(place))
    }

    /// Goes back to a place in the history.
    ///
    /// To the second, with the voice, where the place was heard and the
    /// narration is here to be heard again: it goes on playing if it was.
    /// Otherwise to the page, where the voice, if it was on, begins again.
    ///
    /// The reader named this place, so it is saved as theirs however far back
    /// it is.
    ///
    /// - Returns: false when nothing moved.
    func goBack(to place: HistoryPlace) async -> Bool {
        guard let package else { return false }
        withdrawLatestPlaceCheck(releasingHold: true)
        let now = ProgressService.now()
        let anchor = place.anchor(now: now / 1000)
        let timeline = timeline ?? SMILTimeline(entries: [])
        if let readalong, let anchor, readalong.totalDuration > 0,
           let sentence = timeline.entry(inFile: anchor.audioHref, at: anchor.offset) {
            let length = sentence.end - sentence.start
            let time = sentence.cumulativeEnd - length + min(max(anchor.offset - sentence.start, 0), length)
            guard let progress = (time / readalong.totalDuration).asProgression else { return false }
            await cueNarration(toBookProgress: progress)
            if readalong.activeEntry != nil {
                // The page as well, whatever the setting that has it follow
                // the voice: the reader named this place.
                await turnToNarration(origin: .chosen)
                return true
            }
        }
        let landing = Self.resolveLanding(
            stored: place.locator, storedAt: Date(timeIntervalSince1970: now / 1000), anchor: anchor,
            package: package, timeline: timeline)
        guard let index = landing.index else { return false }
        let wasPlaying = isPlaying
        // Its place is about to be left behind: the next Play is from this
        // page.
        if readalong?.activeEntry != nil { clearNarration() }
        guard await loadChapter(index, restoring: landing.restoring, because: .history) else { return false }
        positionOrigin = .chosen
        scheduleSave()
        if wasPlaying { await startNarration() }
        return true
    }
}

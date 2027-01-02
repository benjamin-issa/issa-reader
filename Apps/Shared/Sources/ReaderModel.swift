import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback
import IssaRender
import IssaUI
import Observation
import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Drives one open book: downloads it, lays out chapters, tracks position.
@Observable
@MainActor
public final class ReaderModel {
    public enum Phase: Equatable {
        case loading(String)
        /// Fetching the book itself, with real bytes to show. Distinct from
        /// `.loading` because this one can take minutes and must be cancellable.
        case downloading(received: Int64, total: Int64)
        case ready
        case failed(String)
    }

    public private(set) var phase: Phase = .loading("Opening…")
    public internal(set) var package: EPUBPackage? {
        didSet {
            bookPagesTask?.cancel()
            bookPagesTask = nil
            bookPages = nil
            guard let package else { return }
            let generation = openGeneration
            bookPagesTask = Task { [weak self] in
                let built = await Task.detached(priority: .utility) {
                    BookPages.build(for: package)
                }.value
                guard !Task.isCancelled, let self, self.openGeneration == generation else { return }
                self.bookPages = built
            }
        }
    }

    /// A chapter that would not open, once the book already had.
    ///
    /// Said over the page rather than instead of it: one corrupt spine item in
    /// a book that is open and reading is not a book that cannot be opened,
    /// and `.failed` — which replaces the whole reader with "Couldn't open this
    /// book" — is kept for `open`. Identified, so the same words a second time
    /// are a second notice rather than no change at all.
    public struct ChapterNotice: Equatable, Identifiable, Sendable {
        /// Something a notice offers to do, as a button beside its words.
        public enum Action: Equatable, Sendable {
            /// "Listen": reopen this place in the read-along that has just
            /// finished downloading, and start its narration.
            case listenToReadAlong
        }

        public let id = UUID()
        public let message: String
        /// Stays until it is tapped or narration next plays, rather than going
        /// after a few seconds. For narration that stopped or would not start:
        /// a reader who looked away from the page — or who had the phone in a
        /// pocket when the audio died — must still find out why it is silent.
        public let persists: Bool
        /// What the notice offers, if anything. Left alone, the notice goes
        /// as any other does and nothing is done.
        public let action: Action?

        public init(message: String, persists: Bool = false, action: Action? = nil) {
            self.message = message
            self.persists = persists
            self.action = action
        }
    }

    /// The notice on screen, if any. The view takes it down after a while, or
    /// when it is tapped, through `dismissChapterNotice(_:)`; one that
    /// `persists` waits for the tap, or for narration to play again.
    public private(set) var chapterNotice: ChapterNotice?

    /// Takes a notice down — that one only, so a later notice that replaced it
    /// is not cleared by the timer the earlier one started.
    public func dismissChapterNotice(_ notice: ChapterNotice) {
        guard chapterNotice?.id == notice.id else { return }
        chapterNotice = nil
    }

    // MARK: - A newer place on another device

    /// The question put to the reader when the server holds a newer place than
    /// this reader knows: go there, or stay here.
    public struct LatestPlaceOffer: Identifiable, Equatable, Sendable {
        public let id: UUID
        /// The server's place.
        public let position: StoredPosition
        /// The alert's message, already worded.
        public let message: String

        public init(id: UUID = UUID(), position: StoredPosition, message: String) {
            self.id = id
            self.position = position
            self.message = message
        }
    }

    /// The offer on screen, if any. The reader's views draw it as an alert and
    /// answer through `answerLatestPlace(_:goThere:)`.
    public private(set) var latestPlaceOffer: LatestPlaceOffer?

    /// The alert's wording, in one place for every view and every test.
    public static let latestPlaceTitle = "Go to your latest place?"
    public static let latestPlaceGoThere = "Go There"
    public static let latestPlaceStayHere = "Stay Here"

    /// The newest position timestamp (epoch milliseconds) this reader has
    /// landed on, written, been told about or turned down.
    ///
    /// What a check compares the server's place with. Not `book.position`:
    /// `book` is the copy this model was made with and never changes, so a
    /// reader kept open for an hour would take its own writes for news.
    @ObservationIgnored var knownPlaceStamp: Double?

    /// Asks the server for this book's newest place, within a bound; nil when
    /// it could not be had in time. Installed by `AppModel.reader(for:)`.
    var fetchLatestPosition: (() async -> StoredPosition?)?

    /// Whether the place just written is being kept on the device until the
    /// server says what it holds. Installed by the app; see
    /// `AppModel.placeIsUnchecked`.
    @ObservationIgnored var placeIsUnchecked: (() -> Bool)?
    /// Tells the app what the server said it holds for this book as it
    /// opened, nil for nothing.
    @ObservationIgnored var onServerPlace: ((StoredPosition?) -> Void)?
    /// When this reader's last accepted write was stamped, sent or kept.
    @ObservationIgnored private var lastWrittenStamp: Double?
    /// False when the last open could not ask the server where the reader was.
    @ObservationIgnored private var storedPlaceIsKnown = true

    /// The check under way, so a test can wait for it — or, once the reader
    /// has said Go There, the move to the newer place, so that the television
    /// starts its narration from the page it lands on rather than the one it
    /// leaves.
    @ObservationIgnored var latestPlaceTask: Task<Void, Never>?

    /// The least time between two checks for this reader, in seconds.
    var latestPlaceRecheckInterval: TimeInterval = 30

    /// Whether the reader screen is showing this model.
    var isOnScreen: Bool { isReaderVisible }

    /// Whether this reader's saves wait for a check's answer.
    ///
    /// Set before the check goes out, so no page turn can be written in the
    /// time it takes: a reader open on a phone that was in a drawer while
    /// another device read on would otherwise save its old page, stamped now,
    /// over the newer place before the server had been asked. Page turns are
    /// never refused; only the writing of them waits.
    @ObservationIgnored private var holdsSavesForLatestPlace = false
    /// A place the server is known to hold that this reader has not been asked
    /// about yet. Not to be passed over as a routine check is: a voice that
    /// was already reading goes on, with its saves held, and the question is
    /// asked when it stops.
    @ObservationIgnored private var owedPlace: StoredPosition?
    /// Whether a save arrived while they were held, and so is owed once the
    /// hold lifts.
    @ObservationIgnored private var saveWaitingOnLatestPlace = false
    /// Which check is the current one. Bumped by every check and every
    /// withdrawal, and read after every suspension, so a late answer to a
    /// question nobody is asking any more changes nothing.
    @ObservationIgnored private var latestPlaceGeneration = 0
    /// When the last check came to a decision, for `latestPlaceRecheckInterval`.
    @ObservationIgnored private var lastLatestPlaceCheck: Date?
    /// Whether a check, or the move Go There asked for, is under way.
    @ObservationIgnored private var latestPlaceBusy = false
    /// When the offer on screen was put up, for `latestPlaceUnseenAfter`.
    @ObservationIgnored private var latestPlaceOfferedAt: Date?
    /// The page on screen when the offer was put up. The page can only move
    /// from it if the alert never came up.
    @ObservationIgnored private var latestPlaceOfferedOn: SettledPlace?
    /// How long an offer may be up before a page turned underneath it is taken
    /// to mean the question was never seen, in seconds.
    ///
    /// The question is an alert, and nothing can be turned while an alert is
    /// on screen. A page that moved under an offer this old moved because the
    /// alert never came up — refused by a presentation it could not reach, or
    /// lost as a sheet went down — and holding the reader's saves for a
    /// question they cannot see would lose the whole session's reading.
    var latestPlaceUnseenAfter: TimeInterval = 3
    /// Where the offer on screen would land, worked out when it was made, so
    /// that Go There goes where the message said — with the anchor the
    /// decision read — and has nothing left to wait for.
    @ObservationIgnored private var latestPlaceLanding: (offer: UUID, landing: Landing)?

    /// Asks the server whether another device has saved a newer place, and
    /// holds this reader's saves until the answer.
    ///
    /// Synchronous: the hold is in place before this returns, and the question
    /// goes out in `latestPlaceTask`. Returns without asking when there is
    /// nothing to protect or nobody to ask: a book still opening, one from the
    /// reader's own files, no hook, narration playing here (the voice is the
    /// live place), a check or an offer already out — and a check that came to
    /// a decision less than `latestPlaceRecheckInterval` ago, unless saves are
    /// held, which only a new answer can lift.
    ///
    /// - Parameter place: one the server is known to hold that this reader has
    ///   not been shown: asked about however recent the last check, and, while
    ///   narration plays, once it has stopped.
    func checkLatestPlace(owing place: StoredPosition? = nil) {
        guard phase == .ready, !isLocal, fetchLatestPosition != nil else { return }
        if let place { owedPlace = place }
        let force = owedPlace != nil
        guard !isPlaying else {
            if force { holdsSavesForLatestPlace = true }
            return
        }
        guard !latestPlaceBusy, latestPlaceOffer == nil else { return }
        if !force, !holdsSavesForLatestPlace, let last = lastLatestPlaceCheck,
           Date().timeIntervalSince(last) < latestPlaceRecheckInterval
        {
            return
        }
        holdsSavesForLatestPlace = true
        latestPlaceBusy = true
        latestPlaceGeneration &+= 1
        let generation = latestPlaceGeneration
        latestPlaceTask = Task { [weak self] in
            let fetched = await self?.fetchLatestPosition?()
            guard let self, generation == latestPlaceGeneration else { return }
            await decideLatestPlace(fetched ?? owedPlace, generation: generation)
        }
    }

    /// The voice has started. It is the live place, and a routine check is
    /// withdrawn for it, its held save let go. A question that is owed is not:
    /// Play is no answer to it.
    func voiceStarted() {
        withdrawLatestPlaceCheck(releasingHold: owedPlace == nil)
    }

    /// The voice has stopped: the moment for a question it was not to be
    /// interrupted for.
    func voiceStopped() {
        if owedPlace != nil { checkLatestPlace() }
    }

    /// What the server's answer means for this reader.
    ///
    /// No answer, or nothing newer than this reader knows: carry on, and write
    /// what was held. Newer and already on the page on screen: take its stamp,
    /// so the page is not written again over it. Newer and somewhere this book
    /// cannot place: the same, and said in the log. Newer and somewhere else:
    /// ask, and keep holding until the reader answers.
    private func decideLatestPlace(_ fetched: StoredPosition?, generation: Int) async {
        lastLatestPlaceCheck = Date()
        guard let fetched, fetched.timestamp > (knownPlaceStamp ?? -.infinity),
              fetched.timestamp != lastWrittenStamp
        else {
            finishLatestPlaceCheck(fetched == nil ? "noAnswer" : "notNewer")
            return
        }
        // The anchor matters only to a place on the audio clock, as on
        // opening; and the same age rule applies to it (`resolveLanding`).
        var anchor: AudioAnchor?
        if fetched.locator.isAudioScaled, timeline != nil {
            anchor = await loadAudioAnchor?()
            guard generation == latestPlaceGeneration else { return }
        }
        guard let package else {
            finishLatestPlaceCheck("noBook")
            return
        }
        let landing = Self.resolveLanding(
            stored: fetched.locator, storedAt: fetched.writtenAt, anchor: anchor,
            package: package, timeline: timeline ?? SMILTimeline(entries: []))
        guard let index = landing.index else {
            adoptPlaceStamp(fetched.timestamp)
            finishLatestPlaceCheck("nowhereToLand")
            return
        }
        if isWhereTheReaderIs(landing, chapter: index) {
            adoptPlaceStamp(fetched.timestamp)
            settleReadersPlace()
            finishLatestPlaceCheck("onThisPage")
            return
        }
        let offer = LatestPlaceOffer(
            position: fetched,
            message: Self.latestPlaceMessage(
                for: fetched.locator, contentsTitle: title(inSpineItem: index, atOffset: 0)))
        latestPlaceLanding = (offer.id, landing)
        latestPlaceBusy = false
        latestPlaceOffer = offer
        latestPlaceOfferedAt = Date()
        latestPlaceOfferedOn = currentPage.map {
            SettledPlace(chapter: chapterIndex, offset: $0.characterRange.location)
        }
        IssaLog.info("latest place checked", [
            "book": book.uuid, "outcome": "offered", "landing": landing.how.rawValue,
            "chapter": String(index),
        ])
    }

    /// Whether another device's place is the one this reader is at already.
    ///
    /// On screen, except while the page on screen is only being looked at:
    /// agreeing with that page would mark the reader's own place, somewhere
    /// else, as the one the server has.
    private func isWhereTheReaderIs(_ landing: Landing, chapter index: Int) -> Bool {
        guard pageIsAway else {
            guard index == chapterIndex, let layout else { return false }
            return isShown(restoring: landing.restoring, in: layout)
        }
        guard let place = readersPlace(), place.chapter == index, let words = words(ofChapter: index)
        else { return false }
        let offset = landing.restoring.flatMap {
            LocatorAnchoring.characterOffset(
                for: $0, in: words.text, fragmentRanges: words.fragmentRanges, offsets: words.offsets)
        } ?? 0
        return NSLocationInRange(offset, place.characters)
    }

    /// A check that ends without a question: said once in the log, and the
    /// hold lifted.
    private func finishLatestPlaceCheck(_ outcome: String) {
        IssaLog.info("latest place checked", ["book": book.uuid, "outcome": outcome])
        latestPlaceBusy = false
        releaseLatestPlaceHold()
    }

    /// The reader's answer to the offer.
    ///
    /// Synchronous, and the offer is taken down first, so the alert cannot
    /// come back for it. Go There moves the page in a task kept in
    /// `latestPlaceTask`, for anything that has to act once it has landed.
    /// Stay Here writes nothing: it lifts the hold, and the next page turn is
    /// saved as the reader's choice. Either way this place is not asked about
    /// again, because its stamp is now one this reader knows.
    public func answerLatestPlace(_ offer: LatestPlaceOffer, goThere: Bool) {
        guard latestPlaceOffer?.id == offer.id else { return }
        latestPlaceOffer = nil
        latestPlaceOfferedAt = nil
        latestPlaceOfferedOn = nil
        let landing = latestPlaceLanding?.offer == offer.id ? latestPlaceLanding?.landing : nil
        latestPlaceLanding = nil
        guard goThere else {
            IssaLog.info("latest place answered", ["book": book.uuid, "answer": "stayHere"])
            adoptPlaceStamp(offer.position.timestamp)
            releaseLatestPlaceHold()
            return
        }
        latestPlaceBusy = true
        let generation = latestPlaceGeneration
        latestPlaceTask = Task { [weak self] in
            guard let self, generation == latestPlaceGeneration else { return }
            goToLatestPlace(offer, landing: landing)
        }
    }

    /// Moves the page to the newer place, with the calls `open` lands with,
    /// and writes nothing: the server already holds the place.
    ///
    /// In place, not by opening the book again. A second open builds a second
    /// narration coordinator while the lock screen stays attached to the
    /// first, and shows a spinner to get somewhere the chapter load alone can
    /// reach.
    private func goToLatestPlace(_ offer: LatestPlaceOffer, landing: Landing?) {
        // Pages turned while the question was out are given up: the reader
        // has chosen the newer place over them.
        saveTask?.cancel()
        saveTask = nil
        firstUnsavedChangeAt = nil
        saveWaitingOnLatestPlace = false
        adoptPlaceStamp(offer.position.timestamp)
        let landing = landing ?? package.map {
            Self.resolveLanding(
                stored: offer.position.locator, storedAt: offer.position.writtenAt, anchor: nil,
                package: $0, timeline: timeline ?? SMILTimeline(entries: []))
        }
        // A chapter that will not open says so over the page
        // (`reportUnloadable`), and the reader stays where they were.
        guard let index = landing?.index,
              loadChapterNow(index, restoring: landing?.restoring, because: .latestPlace)
        else {
            IssaLog.info("latest place answered", ["book": book.uuid, "answer": "goThereFailed"])
            latestPlaceBusy = false
            releaseLatestPlaceHold()
            return
        }
        restoredSentenceID = offer.position.locator.sentenceID
        // A paused voice is forgotten, so the next Play starts from this page.
        // Left in place, a paused sentence that happens to sit on the page
        // landed on adds its anchor to the place, the settled place no longer
        // covers it, and closing the reader writes.
        if let readalong, !readalong.player.isPlaying { clearNarration() }
        settleReadersPlace()
        positionOrigin = .chosen
        publishSnapshot(progress: bookProgress)
        IssaLog.info("latest place answered", [
            "book": book.uuid, "answer": "goThere", "chapter": String(chapterIndex),
            "page": String(pageIndex),
        ])
        latestPlaceBusy = false
        releaseLatestPlaceHold()
    }

    /// Drops a check or an offer that no longer applies.
    ///
    /// The reader closing keeps the hold (`setReaderVisible(false)`): the save
    /// on closing must not write the old page over a place nobody has looked
    /// at yet, and the next appearance asks again. Narration starting here
    /// (`voiceStarted`), and a new open, release it: the voice is then the
    /// live place, and the open resolves the place for itself.
    func withdrawLatestPlaceCheck(releasingHold: Bool) {
        let withdrew = latestPlaceBusy || latestPlaceOffer != nil
        latestPlaceGeneration &+= 1
        latestPlaceTask?.cancel()
        latestPlaceBusy = false
        latestPlaceOffer = nil
        latestPlaceOfferedAt = nil
        latestPlaceOfferedOn = nil
        latestPlaceLanding = nil
        if withdrew {
            IssaLog.info("latest place check withdrawn", [
                "book": book.uuid, "hold": releasingHold ? "released" : "kept",
            ])
        }
        if releasingHold { releaseLatestPlaceHold() }
    }

    /// Whether the offer up now was never seen: up for a while, with the page
    /// moved since it was put up — which an alert on screen does not allow. A
    /// page turned while the server was being asked, before the offer, does
    /// not count. See `latestPlaceUnseenAfter`.
    private func latestPlaceQuestionWentUnseen() -> Bool {
        guard latestPlaceOffer != nil, let offeredAt = latestPlaceOfferedAt,
              let offeredOn = latestPlaceOfferedOn,
              Date().timeIntervalSince(offeredAt) >= latestPlaceUnseenAfter,
              let page = currentPage
        else { return false }
        let here = SettledPlace(chapter: chapterIndex, offset: page.characterRange.location)
        return !offeredOn.covers(here, page: rangeOfPlace(on: page))
    }

    /// Lifts the hold, and writes what waited on it.
    ///
    /// The write is an ordinary save of the page now on screen: a page that
    /// has not moved since it was last written or restored is still not
    /// written again.
    private func releaseLatestPlaceHold() {
        owedPlace = nil
        guard holdsSavesForLatestPlace else { return }
        holdsSavesForLatestPlace = false
        guard saveWaitingOnLatestPlace else { return }
        saveWaitingOnLatestPlace = false
        beginSave()
    }

    /// Records a place's stamp as known, keeping the newer of the two.
    private func adoptPlaceStamp(_ timestamp: Double) {
        knownPlaceStamp = max(knownPlaceStamp ?? timestamp, timestamp)
    }

    /// Marks the reader's place as the one the server holds, judged as
    /// `saveProgress` would judge it, so that saving it writes nothing. Takes
    /// a write's number, so the rollback of a refused write already in flight
    /// cannot put back the place before.
    private func settleReadersPlace() {
        guard let shown = readersPlace() else { return }
        placeWrites += 1
        settledPlace = SettledPlace(
            shown, anchor: isPlaying || shown.hasVoice ? readalong?.currentAnchor : nil)
    }

    /// The alert's message: where the other device got to, as far as it can
    /// be said.
    ///
    /// The chapter is the place's own title for a reading place, which this
    /// app writes from the page; for a place on the audio clock it is the
    /// contents entry it lands in, because an audiobook's chapter is a track.
    /// Either is used only when it is a name somebody wrote rather than a
    /// file's path. The percent is left out when the place has none.
    static func latestPlaceMessage(for locator: ReadiumLocator, contentsTitle: String?) -> String {
        func named(_ title: String?) -> String? {
            guard let title, ChapterNaming.isDisplayable(title) else { return nil }
            return title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let chapter = locator.isAudioScaled
            ? named(contentsTitle) ?? named(locator.title)
            : named(locator.title) ?? named(contentsTitle)
        let percent = locator.totalProgression.flatMap {
            $0.isFinite ? ReadingProgress.percentText($0) : nil
        }
        let lead = "You read this book on another device more recently"
        switch (chapter, percent) {
        case let (chapter?, percent?): return "\(lead), up to \(chapter) (\(percent))."
        case let (chapter?, nil): return "\(lead), up to \(chapter)."
        case let (nil, percent?): return "\(lead), up to \(percent)."
        case (nil, nil): return "\(lead)."
        }
    }

    /// The book's stylesheets, parsed once each.
    ///
    /// Every chapter of a book links the same two or three sheets, so this is
    /// read once per book and consulted once per chapter. Held beside `package`
    /// rather than on `ReaderStyle`, because it belongs to the book and not to
    /// the reader's preferences — and so it must stay out of the `style`
    /// observer above, which would otherwise reparse the chapter whenever
    /// nothing about it had changed.
    private(set) var styleSheets: [String: EPUBStyleSheet] = [:]
    public private(set) var timeline: SMILTimeline?
    public private(set) var layout: ChapterLayout?
    public private(set) var chapterIndex = 0
    /// The page on screen; in a two-page spread, the left one.
    ///
    /// The left page is the position: it is what is saved, anchored and
    /// re-found after a re-pagination, exactly as the one page is everywhere
    /// else. A spread is any two pages side by side, not only an even and an
    /// odd one, so opening the phone never moves the reader to make a pair.
    ///
    /// Moved by `land(on:at:because:)` and by nothing else in the app, so that
    /// every move says why it was made. Settable because a test stands the
    /// reader on a page by setting it.
    public var pageIndex = 0
    /// The last landing: which page, why, and the character it was found from.
    private(set) var landing: PageLanding?
    /// How many pages stand side by side: two in a spread on iPhone Duo's inner
    /// display held wide (`ReaderLayout`), one everywhere else. Set by the view
    /// before it lays the chapter out, and every turn steps by it.
    public var pagesShown = 1
    /// Bumped whenever the chapter on screen is replaced or re-paginated.
    ///
    /// A chapter and page number alone cannot say whether the page changed: a
    /// jump to the contents entry the reader is already in reloads the chapter
    /// onto the same numbers, and a rotation re-paginates the same layout in
    /// place. The page turner needs to know that something other than its own
    /// turn moved the page, so that it lets go rather than sliding the wrong
    /// page out.
    public private(set) var layoutRevision = 0
    /// Where the last reflow left the reader, in characters, and the page that
    /// landed on: see `relayoutCurrentChapter`. Not observed: nothing draws it.
    @ObservationIgnored var reflowPlace: (offset: Int, chapter: Int, page: Int)?

    /// Whether each chapter is one long page that scrolls, and what that takes.
    /// Set by the view before it lays the chapter out, as `pagesShown` is; see
    /// `ReaderModel+Scroll.swift`, which is where all of it is.
    var scroll: ScrollSetting?
    /// Where the reader is in a chapter that scrolls. Nil while chapters are
    /// pages, and until one is on screen.
    var scrolled: ScrolledPlace?
    /// The height at the top of the view as it is this moment. `scrolled` is
    /// what is drawn from and follows at the reader's own pace; this moves with
    /// the finger, on every frame, and so nothing observes it.
    @ObservationIgnored var scrollTop: CGFloat = 0
    /// Whether the page is moving by the reader's hand: a finger on it, or one
    /// that has just thrown it. Nothing else moves it meanwhile.
    @ObservationIgnored var scrollIsHeld = false
    /// Where the page was before the reader took hold of it.
    @ObservationIgnored var scrollRest: ScrolledPlace?
    /// Where the last link followed led, which is what scrolling on from there
    /// is measured from. Kept for pages too: the reader can choose Scroll while
    /// they are looking.
    @ObservationIgnored var linkLanding: (chapter: Int, character: Int)?
    /// The voice as the reader took hold of the page, or as the note that was
    /// open then was opened. Nil when it had been let go of already.
    @ObservationIgnored var voiceWhenHeld: VoiceAtPage?
    @ObservationIgnored var scrollIdle: Task<Void, Never>?

    /// Exactly which page is on screen.
    public struct PageKey: Hashable, Sendable {
        public let chapter: Int
        public let page: Int
        public let revision: Int
        /// The character that opens the screen, in a chapter that scrolls: a
        /// page number there does not say what is on it.
        var character: Int?
    }

    public var pageKey: PageKey {
        PageKey(
            chapter: chapterIndex, page: pageIndex, revision: layoutRevision,
            character: scrolled?.character)
    }

    /// Puts the reader on a page of the chapter on screen, and says why.
    ///
    /// The one door every move of the page comes through: a turn, a jump, the
    /// voice, a reflow. It decides one thing, which follows from the reason
    /// alone: whether a visit is over (`PageMove.makesPageTheReaders`). Whether
    /// the page should move, what the move makes of the saved position
    /// (`positionOrigin`) and whether it is saved are the caller's, because
    /// they differ between moves that land the same way.
    ///
    /// - Parameters:
    ///   - page: the page, or in a spread the left one.
    ///   - offset: the character the page was found from, when there was one;
    ///     see `PageLanding.offset`.
    func land(on page: Int, at offset: Int? = nil, because reason: PageMove) {
        // First, while the reader is still where they were.
        if !jumpIsNoted {
            noteJump(because: reason, chapter: title(inSpineItem: chapterIndex, atOffset: offset ?? 0))
        }
        pageIndex = page
        if reason == .link {
            let start = layout.flatMap { $0.pages.indices.contains(page) ? $0.pages[page].characterRange.location : nil }
            linkLanding = (chapterIndex, offset ?? start ?? 0)
        }
        if scroll != nil { scrollToLanding(on: page, at: offset, because: reason) }
        noteLanding(at: offset, because: reason)
    }

    /// Counts a landing, once the reader is where it put them.
    func noteLanding(at offset: Int? = nil, because reason: PageMove) {
        landing = PageLanding(
            reason: reason, key: pageKey, offset: offset, serial: (landing?.serial ?? 0) &+ 1)
        // By the reason and not by counting landings: a jump into another
        // chapter lands twice, at its top and then at what it was for.
        if reason.makesPageTheReaders {
            releasePage()
        } else if reason != .reflow, putNoteAway() {
            // A note belongs to the page its mark is on.
            catchUpWithVoice()
        }
    }

    /// Lands on the page an element of this chapter is on.
    ///
    /// - Returns: whether it is in this chapter. Nothing moves when it is not.
    @discardableResult
    func land(onFragment fragment: String, because reason: PageMove) -> Bool {
        guard let layout, let page = layout.page(containingFragment: fragment) else { return false }
        land(on: page.index, at: layout.fragmentRange(for: fragment)?.location, because: reason)
        return true
    }

    /// Lands on the page a character of this chapter is on.
    ///
    /// - Returns: whether there was a page to land on. Nothing moves when not.
    @discardableResult
    func land(onOffset offset: Int, because reason: PageMove) -> Bool {
        guard let page = layout?.page(containingOffset: offset) else { return false }
        land(on: page.index, at: offset, because: reason)
        return true
    }

    /// The chapters either side of this one, laid out before anyone turns to
    /// them — `true` is the one after, `false` the one before. See
    /// `prefetchNeighbours()`.
    ///
    /// Not observed: nothing draws from it directly. The page turner asks for
    /// a neighbour's page as a finger moves, so one that arrives while a drag
    /// is showing a blank page in its place is drawn at the finger's next
    /// movement.
    @ObservationIgnored private(set) var neighbours: [Bool: Neighbour] = [:]
    /// Counts the neighbours got ready, for the end of a chapter that scrolls,
    /// which is on screen while they are and names the one it leads to.
    private(set) var neighboursReady = 0
    /// Whether the chapters either side are wanted at all: only while pages
    /// slide or cover, which is when there is a page to drag in. With None
    /// nothing beyond the chapter on screen is kept, as before 1.5.0. Set by
    /// the page turner.
    @ObservationIgnored var keepsNeighbours = false {
        didSet { if !wantsNeighbours { dropNeighbours() } }
    }
    /// And in a chapter that scrolls, whatever the page turn is set to: its end
    /// is a place to go on from, by name.
    private var wantsNeighbours: Bool { keepsNeighbours || scroll != nil }
    @ObservationIgnored private var neighbourTasks: [Bool: Task<Void, Never>] = [:]
    /// The key the chapter on screen was laid out under, so that it can become
    /// the neighbour on the other side of a turn only if it still matches.
    @ObservationIgnored private var layoutKey: NeighbourKey?
    /// Called between a neighbour's parse and its layout. A test seam, nil on
    /// every path a reader can reach, and spent when it fires.
    @ObservationIgnored var whilePreparingNeighbour: (@MainActor () async -> Void)?
    /// The narrated sentence to light on the page: the one the voice is on,
    /// when it is in the chapter on screen, and nil otherwise.
    ///
    /// Scoped by document because ids are unique per chapter, not per book —
    /// only Storyteller's aligner happens to prefix them. Read bare, the voice
    /// in chapter one lit the same-numbered sentence of chapter two whenever
    /// the reader had paged on ahead of it.
    public var activeFragmentID: String? {
        activeFragment(inDocument: currentSpineHref)
    }

    /// The narrated sentence to light in one document — this chapter's, or a
    /// neighbour's sliding in.
    func activeFragment(inDocument href: String?) -> String? {
        guard let narratedFragment, narratedDocument == href else { return nil }
        return narratedFragment
    }
    /// Whether the voice has stopped moving the page, for now: the reader has
    /// gone to look at something else while it reads on.
    ///
    /// Not the setting. `style.followNarration` is the reader's choice for
    /// every book, and it lets the voice into the next chapter even when it is
    /// off; while this is true the voice moves nothing on screen, neither
    /// within the chapter nor across its end.
    ///
    /// Cleared here when the reader names a place to the voice or asks it to
    /// speak: Play, a cue, a tapped sentence, a skip (`bringPageToVoice`). So
    /// is it when they choose a page some other way, and when the book is
    /// closed. Clearing it moves nothing by itself; `turnToNarration` is what
    /// brings the page back.
    ///
    /// Only the screen stops. The sentence is still lit where it can be seen,
    /// and every sentence still asks for a save, which is then of the voice's
    /// sentence and not of the page: see `readersPlace()`. A hand scroll sets
    /// it, in a chapter that scrolls (`suspendFollowingIfScrolledAway`).
    @ObservationIgnored var followSuspended = false {
        didSet { if followSuspended != oldValue { followSuspensionChanged() } }
    }

    /// Whether the reader is reading a chapter they went to without the voice,
    /// which plays on in another: scrolling through it, or reading on from
    /// where a link led. It is theirs, and their place: the voice may not take
    /// them off it by coming to the end of its own, or by arriving in this one,
    /// until they are at its sentence or ask for it.
    @ObservationIgnored var readsWithoutVoice = false

    /// The link the reader followed out of their page, until they are back or
    /// have chosen another place; see `LinkVisit`.
    var visit: LinkVisit?
    /// The reader's place while the page on screen is not it; see
    /// `readersPlace()`, which is what to ask.
    var placeKept: ReaderPlace?
    /// The voice as it was when the page stopped following it. Nil while the
    /// page follows, and once the voice has been forgotten.
    @ObservationIgnored var voiceWhenKept: VoiceAtPage?
    /// The words of the chapter the reader's place, or the voice, was left in.
    @ObservationIgnored var wordsLeft: ChapterWords?

    /// Whether the links in the book's text are marked, and can be followed.
    ///
    /// The reader's "Links and footnotes" (`PlaybackSettings.followsLinks`),
    /// handed on by the screen. Not part of `ReaderStyle`, which each book can
    /// depart from: this is one choice for all of them. Never on the
    /// television, which has nothing to press a link with.
    var followsLinks: Bool = {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }() {
        didSet { if followsLinks != oldValue { linksSettingChanged() } }
    }

    /// The note open over the page; see `ReaderModel+Links.swift`.
    var openNote: OpenNote? {
        didSet { if (openNote == nil) != (oldValue == nil) { noteOpennessChanged() } }
    }
    /// The open note's text as it was last set, so that drawing it again does
    /// not set it again.
    @ObservationIgnored var noteLayout: NoteLayout?
    /// Counts links followed, and pages chosen some other way: an answer about
    /// a link that is no longer the last thing the reader did is dropped.
    @ObservationIgnored var linkSerial = 0

    /// The sentence the voice is on, by id, and the document that id is in.
    private var narratedFragment: String?
    private var narratedDocument: String?
    /// Present only when the book has usable media overlays.
    public private(set) var readalong: ReadalongCoordinator?

    /// How the current position came about.
    ///
    /// Stored on the model rather than passed per save, so the `.onDisappear`
    /// flush inherits the classification of the move that produced the position
    /// rather than being freshly — and wrongly — labelled at the moment it runs.
    var positionOrigin: PositionOrigin = .chosen

    /// The page a save last wrote, or the one `open` restored from the stored
    /// position: where the server, as far as this model knows, already has the
    /// reader.
    ///
    /// A save of that same page is skipped. Every save stamps the position with
    /// the time it is made, so a reader left open and untouched while another
    /// device read on re-stamped its old page as the newest on the way to the
    /// background, on quitting, or on being closed, and took the place back.
    ///
    /// Set when a write is issued, not when it returns: a write can wait a
    /// long while behind a drain, and a save made in the meantime has to be
    /// judged against the place most recently asked for, not the one before.
    private var settledPlace: SettledPlace?
    /// Which write `settledPlace` belongs to, so a failure only takes back its
    /// own claim and not a newer one's.
    private var placeWrites = 0

    /// A place, and the narrated sentence saved beside it. The anchor is
    /// compared by what it points at — the file and the offset in it — and
    /// never by the time it was stamped, which differs on every read.
    private struct SettledPlace: Equatable {
        var chapter: Int
        var offset: Int
        var audioHref: String?
        var audioOffset: TimeInterval?

        init(chapter: Int, offset: Int, anchor: AudioAnchor? = nil) {
            self.chapter = chapter
            self.offset = offset
            audioHref = anchor?.audioHref
            audioOffset = anchor?.offset
        }

        /// A sentence in a chapter that is not laid out has no character to
        /// give. Two of those are told apart by their anchors, which each has.
        init(_ place: ReaderPlace, anchor: AudioAnchor?) {
            self.init(chapter: place.chapter, offset: place.offset ?? -1, anchor: anchor)
        }

        /// Whether writing `other` would tell the server nothing this place
        /// has not already told it. A voice that is no longer anywhere has no
        /// anchor to write, and that is not a move: stopping the narration and
        /// closing the reader leaves the place as it was.
        ///
        /// The place is judged by the page now shown, not by where that page
        /// starts: a rotation, a resized window, a fold or a change of type
        /// lays the same words out on a page that begins somewhere else, and
        /// the place written or restored is still on it.
        func covers(_ other: SettledPlace, page: NSRange) -> Bool {
            chapter == other.chapter
                && (offset == other.offset || NSLocationInRange(offset, page))
                && (other.audioHref == nil
                    || (audioHref == other.audioHref && audioOffset == other.audioOffset))
        }
    }

    /// The narrated sentence the server said we were on.
    ///
    /// `loadChapter(_:restoring:)` uses the locator to work out a character
    /// offset and then drops the id, but the id is the one anchor the audio
    /// clock can use directly — and the only one that still resolves when a
    /// chapter's overlay ids never reached the rendered text.
    private var restoredSentenceID: String?

    /// Where the voice was when this book was last put down: the anchor the
    /// last save wrote while narration was part of the reader's place.
    ///
    /// The saved position is a page, and it should be — a page is what a
    /// reader returns to. But the anchor beside it is the sentence, and it was
    /// read back only for a position the audiobook wrote, so a book quit
    /// mid-narration reopened on the right page and then started the voice at
    /// the page's first sentence rather than the one it had been on. Consulted
    /// by `narrationStart` only while that sentence is on the page on screen.
    @ObservationIgnored private var quitAnchor: AudioAnchor?

    /// How many times narration has been put back to the just-opened state by
    /// `clearNarration()`.
    ///
    /// Read by `startNarration` before it awaits and again when it comes back,
    /// to tell a stop that overtook it from a file that would not play. The
    /// coordinator already declines to finish a move a stop overtook, so the
    /// start comes back refused either way, and only this says which: a stop
    /// is the reader's own request and has nothing to report, where a refusal
    /// is a notice. Counted rather than flagged, so a start made after the stop
    /// is not taken for the one it overtook.
    @ObservationIgnored private var narrationGeneration = 0

    /// The answer `pendingNarrationStart` gave for one page, so that asking
    /// again — and the player sheet asks on every redraw, a drag on its
    /// scrubber included — is a comparison and not a walk of the chapter.
    ///
    /// Valid for the page it was worked out on and the generation it was worked
    /// out under: the page is everything `narrationStart()` reads that can
    /// change under a coordinator, apart from the stop, which empties
    /// `quitAnchor` and so counts as a generation.
    @ObservationIgnored private var pendingNarrationMemo:
        (page: PageKey, generation: Int, start: PendingNarrationStart?)?

    /// Which `open` is the current one. Bumped by every open, read after every
    /// suspension in it: an open that something newer has replaced — Try
    /// Again pressed while it was still preparing narration — stands down
    /// rather than install a second coordinator over the first.
    @ObservationIgnored private var openGeneration = 0

    /// Called at the start of narration's preparation, once the chapter is on
    /// screen and before anything is extracted. A test seam, nil on every
    /// path a reader can reach, and spent when it fires.
    @ObservationIgnored var whilePreparingNarration: (@MainActor () async -> Void)?

    /// What this book offers by way of its own face, once opened.
    public internal(set) var publisherFont: EPUBFontResolver.Resolution?

    public var hasNarration: Bool { readalong != nil }
    public var isPlaying: Bool { readalong?.player.isPlaying ?? false }

    /// Whether narration has left a place on the book: a sentence the voice is
    /// on, or one lit on the page — playing or paused.
    ///
    /// What there is to put back with `clearNarration()`, and so whether the
    /// reader is offered it.
    public var hasNarrationMarker: Bool {
        readalong?.activeEntry != nil || activeFragmentID != nil
    }

    /// How long a burst of style changes is allowed to run together.
    ///
    /// Held down, the size stepper fires this several times a second, and a
    /// reparse of a long chapter outlives the gap between taps — so the old
    /// unstructured `Task` left several reparses in flight at once, each
    /// having captured its own anchor and each committing `layout` and
    /// `pageIndex` in whatever order it happened to finish. The reader landed
    /// wherever the last one to return had been aiming.
    private static let styleCoalesce = Duration.milliseconds(60)

    /// Real print-page list or text-calibrated simulated pages for the open book.
    /// Built off the main actor at open so opening large EPUBs never stalls.
    public private(set) var bookPages: BookPages?
    @ObservationIgnored private(set) var bookPagesTask: Task<Void, Never>?

    /// The one in-flight response to a style change. Superseded, not stacked.
    private var styleTask: Task<Void, Never>?

    /// The narration extraction, held so a removal can revoke it.
    ///
    /// It has to be held by name, for two reasons that compound. `Task.detached`
    /// does not inherit cancellation, so cancelling whatever is awaiting it
    /// leaves it running; and `AudioExtraction` now serialises extraction
    /// against removal on one lock, so a removal arriving mid-extraction *waits*
    /// where it used to race. Both were improvements on their own and together
    /// they were a hang: `releaseDerivedFiles` runs on the main actor, and a
    /// cold open of a long read-along holds that lock for a hundred and
    /// seventy-six files. Cancelling first bounds the wait to one chunk, which
    /// is what `startListening`'s own extraction already does.
    ///
    /// A slot rather than a bare optional — see `ExtractionSlot` for the open
    /// that overwrote it, and the one that then cleared it out from under the
    /// extraction actually running.
    @ObservationIgnored private var narrationExtraction = ExtractionSlot()
    /// Whether any change in the current burst needs a reparse.
    ///
    /// Accumulated, not recomputed per change: the task is cancelled and
    /// replaced on every mutation, so a margin change landing within the
    /// coalesce window of a size change used to replace a task that would
    /// have reparsed with one that only re-flowed, and the size change was
    /// lost until the next reparse for some other reason.
    private var pendingReparse = false

    public var style: ReaderStyle {
        didSet {
            guard style != oldValue else { return }

            // Turned on, it asks for the voice wherever the reader is.
            if style.followNarration, !oldValue.followNarration { readsWithoutVoice = false }

            // A neighbour laid out in the old type, or the old ink, is of no
            // use — everything but display-only chrome is in its text.
            if style.layoutProjection != oldValue.layoutProjection { dropNeighbours() }

            // Synchronously, inside the mutation: the canvas re-renders because
            // `style` changed, and it has to find the repainted text when it
            // does. Doing this from the task below would repaint after the
            // redraw that was meant to show it, and nothing observable would
            // ask for another.
            if style.theme != oldValue.theme {
                layout?.recolour(to: style.textColor, linkColour: style.linkColor)
            }
            // A change of colour or footer display mode is now finished: the
            // page repaints because `style` changed, and neither the glyphs nor
            // where they sit have moved. The highlighter joins the theme here
            // because the Mac's colour panel streams a new value on every drag
            // of the eyedropper — re-flowing the chapter, let alone reparsing
            // it, on each of those would make picking a colour stutter.
            //
            // Everything else falls through — including anything added to
            // `ReaderStyle` later, which is why this compares the whole value
            // rather than listing fields.
            var withoutDisplayOnly = style.layoutProjection
            withoutDisplayOnly.theme = oldValue.theme
            guard withoutDisplayOnly != oldValue.layoutProjection else { return }

            // Typography lives in the attributed text, which is immutable once
            // built, so a font or spacing change needs the chapter parsed again
            // — re-flowing alone would keep the old face at the old size. Page
            // size, and only page size, can be handled by re-flowing.
            let needsReparse = style.typeface != oldValue.typeface
                || style.publisherFamily != oldValue.publisherFamily
                || style.fontSize != oldValue.fontSize
                || style.lineSpacing != oldValue.lineSpacing
                || style.justification != oldValue.justification

            setAgain(reparsing: needsReparse)
        }
    }

    /// Sets the chapter on screen again, on the words it is on, once the
    /// changes that ask for it have stopped coming.
    func setAgain(reparsing: Bool) {
        pendingReparse = pendingReparse || reparsing
        styleTask?.cancel()
        styleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.styleCoalesce)
            guard !Task.isCancelled, let self else { return }
            let reparse = pendingReparse
            pendingReparse = false
            await reparse ? reloadCurrentChapter() : relayoutCurrentChapter()
        }
    }

    public let book: Book

    /// Where the book comes from, and so where what the reader writes goes.
    ///
    /// Not "Origin": `PositionOrigin` is the other kind of where-from, about a
    /// position rather than a book, and the two meet in `saveProgress`.
    public enum Source {
        /// A book from the signed-in server: downloaded through
        /// `BookContentService`, its place fetched from and written to the
        /// server through the app's queue.
        case server(Session)
        /// A book the reader added from their own files: read from its folder,
        /// its place kept on this device by a `ReaderPersistence`, and nothing
        /// about it sent anywhere.
        case local(LocalBookFiles)
    }

    public let source: Source

    /// The server's session for a server book; nil for a book from the
    /// reader's own files, which has no server to ask anything of. Exposed so
    /// the player sheet can load cover art through the same client.
    public var readerSession: Session? {
        if case let .server(session) = source { session } else { nil }
    }

    /// Whether this is a book the reader added from their own files.
    public var isLocal: Bool {
        if case .local = source { true } else { false }
    }

    /// Whether this book may appear outside the app: the widget's snapshot
    /// and Handoff. A book from the reader's files never does — PRIVACY.md
    /// promises they reach neither, and Handoff is a send. (A question the
    /// reader sends to a cloud answerer about one is the one thing that
    /// carries its text off the device, and the policy says so.)
    public var publishesToSystem: Bool { !isLocal }

    /// The EPUB this model opened, once `open` has found it: the download for a
    /// server book, the copy in its folder for a local one. What Ask indexes.
    public private(set) var fileURL: URL?

    /// The edition this model has open: the ebook or the read-along of a
    /// server book. Nil before the book has opened, and for a book from the
    /// reader's own files, which has the one file.
    ///
    /// Remembered because the rule that chose it is asked again on every open
    /// and can answer differently once a download lands; what is on screen is
    /// whatever this says.
    public private(set) var openedFormat: BookContentService.Format?
    /// The same, as the server names one: which of the book's files a place here
    /// is in.
    var openedEdition: BookFormat? { openedFormat.flatMap { BookFormat(rawValue: $0.rawValue) } }

    /// Whether the reader has anything to say about this book's read-along
    /// while its ebook is open: a row in the menu, and on the Mac a toolbar
    /// item.
    ///
    /// Stored, and written only when it turns, so that the reader's screen can
    /// read it. `readAlongOffer` itself changes with every chunk of a download
    /// that arrives, and read by the screen it would redraw the whole reader
    /// several times a second; the row and the ring read it in small views of
    /// their own, as `StopNarrationMenuItem` reads the narration's mark.
    public private(set) var offersReadAlong = false

    /// The offer as the watch last found it, to tell what a download came to
    /// from one more tick of it. Nil until the first look, which announces
    /// nothing: a failure left over from last week is not news on opening.
    @ObservationIgnored private var lastReadAlongOffer: ReadAlongOffer?
    /// Which watch on the offer is the current one; every open starts another.
    @ObservationIgnored private var offerWatch = 0
    /// The edition the last `open` set out to read, which is the one its
    /// download screen's Cancel has to stop.
    @ObservationIgnored private var openingFormat: BookContentService.Format?

    /// Where a change of edition lands, in place of the stored position: the
    /// place on screen when the reader asked for it.
    ///
    /// The stored position would be asked of the server, and the save made a
    /// moment ago may still be in the queue — or the device offline, where
    /// the answer is the copy this model was created with. The reader is
    /// looking at the place; it does not need looking up. Kept until an open
    /// arrives there, so a Try Again after a failure lands on it too.
    @ObservationIgnored private var switchLanding: StoredPosition?
    /// Whether the open in progress was asked for by Listen, and so starts
    /// narration when it arrives. On the model and not in the caller, because
    /// a layout pass can replace the open that was asked with another.
    @ObservationIgnored private var listensWhenOpened = false

    /// Stands in for the offer when set.
    ///
    /// A seam for the layout sweep and for tests, nil on every path a reader
    /// can reach: a download in flight cannot be had from a stub server, and
    /// the ring and the row that show one still have to be photographed.
    var stagedReadAlongOffer: ReadAlongOffer? {
        didSet { watchReadAlongOffer() }
    }

    /// Where a book from the reader's files keeps its place. A server book's
    /// is fetched from the server instead, so this is nil for one.
    public var loadStoredPosition: (() async -> StoredPosition?)?

    /// The highlights and bookmarks made in earlier sessions, from whichever
    /// store this book's marks are kept in. Installed by `AppModel` with the
    /// other hooks.
    public var loadStoredAnnotations: (() async -> [Annotation])?
    /// One page's text, inside its margins. Set by `open`, `resize` and
    /// `show(_:size:)`.
    var pageSize: CGSize = .zero
    /// The debounce timer. Cancelled freely on every change: it is only a wait.
    private var saveTask: Task<Void, Never>?
    /// The write itself, once it has begun. Never cancelled by the debounce
    /// -- see beginSave() for the day of cancelled requests that caused.
    private var saveInFlight: Task<Void, Never>?

    /// Playback rate to start narration at, supplied by the app's preferences.
    public var preferredRate: Double = 1.0

    /// This book's level, in decibels either side of the recording, supplied by
    /// the app's preferences.
    ///
    /// Applied live rather than only at open: the slider in the player sheet
    /// writes it while the voice is running, and the whole point of the control
    /// is that the change is audible while the reader is still holding it.
    public var preferredVolumeTrim: Int = 0 {
        didSet { readalong?.player.gain = VolumeTrim.gain(preferredVolumeTrim) }
    }
    /// Records a position durably before it is sent. Supplied by the app so the
    /// reader does not need to know about the store.
    /// Persisting annotations is the app's job, not the reader's: this model
    /// knows the geometry, the store knows the disk.
    /// Whether the reader's own chrome is showing: the top bar, and everything
    /// in the footer including the progress readout.
    ///
    /// The readout used to be exempt, on the theory that it is the one thing
    /// worth keeping. Hiding the controls is a request for a bare page, and a
    /// percentage in the corner is not that.
    public private(set) var chromeVisible = true

    public func toggleChrome() {
        chromeVisible.toggle()
    }

    /// Brings the chrome back if it was away, for something that points at it:
    /// the read-along tip hangs from the menu button.
    public func showChrome() {
        if !chromeVisible { chromeVisible = true }
    }

    /// Where the reader gets its downloads from. Set by the view, so the model
    /// does not have to know about AppModel to use the one download engine.
    public weak var downloadHost: AppModel?

    /// Where `open` looks for the book's file, when not the app's own download
    /// directory.
    ///
    /// Nil in the app, where every edition is wherever `BookContentService`
    /// put it. A test sets it, so that opening a book it built does not mean
    /// writing into the directory the whole app reads its downloads from — a
    /// suite running alongside would count the file as a download, and a
    /// removal or a sweep could take it mid-open.
    var booksDirectory: URL?

    public var onSaveAnnotation: ((Annotation) -> Void)?
    public var onDeleteAnnotation: ((Annotation) -> Void)?

    /// Told once the book turns out to have usable narration.
    ///
    /// The app takes ownership from here: it is what decides that narration and
    /// an audiobook cannot both be audible, what claims the lock screen, and
    /// what keeps this model — and so this book's position writes — alive after
    /// the screen showing it has gone.
    public var onNarrationReady: ((ReadalongCoordinator) -> Void)?

    /// Returns whether the write was accepted: the app's guard may refuse a
    /// derived one, and a refused position must not reach the widget either.
    public var enqueuePosition: ((ReadiumLocator, Double, PositionOrigin) async -> Bool)?

    /// The book's sync history, told where the reader was and is. Nil for a
    /// model nobody installed hooks on.
    @ObservationIgnored var history: (any ReaderHistory)?

    /// Whether the place the jump under way leaves has been told to `history`
    /// already, by the chapter load that is part of it.
    @ObservationIgnored private var jumpIsNoted = false

    /// Records where the narration is, in terms the audiobook engine can act on.
    ///
    /// Injected the same way `enqueuePosition` is, and for the same reason: the
    /// store belongs to `AppModel`. See `AudioAnchor` — without this, a book
    /// read on the phone and then resumed in the car had nothing on the audio
    /// clock to resume from, and the fraction that got used instead was a
    /// fraction of the *text*.
    public var recordAudioAnchor: ((AudioAnchor) async -> Void)?

    /// Reads back the anchor written by whichever engine last played.
    ///
    /// The other direction of `recordAudioAnchor`: it is how the reader lands
    /// on the right sentence after the audiobook — in the car, say — has moved
    /// the position onto the audio clock.
    public var loadAudioAnchor: (() async -> AudioAnchor?)?

    /// What the widget and Siri are told about this book, handed to the app's
    /// one publisher.
    ///
    /// Installed by `AppModel` with the other hooks, and fenced like them to
    /// the account the reader was opened under: a reader an account has left
    /// is still on screen until its cover goes, and a re-open — a rotation
    /// mid-open runs `open` again — published the departed account's book
    /// over the arriving account's widget once its publisher was resumed. Nil
    /// for a model nobody installed hooks on, which publishes straight to the
    /// shared publisher as it always did.
    var publishReading: ((ReadingSnapshot) -> Void)?

    /// The account fence this reader was opened under, stamped by
    /// `AppModel.reader(for:session:)`; nil for a book from the reader's own
    /// files, which no account owns. `AppModel.hasLeft(_:)` compares it with
    /// the current one, and that is what the reader's screen closes on.
    var accountGeneration: Int?

    /// When the oldest unwritten change happened, for the debounce ceiling.
    private var firstUnsavedChangeAt: Date?

    public init(book: Book, source: Source, style: ReaderStyle = ReaderStyle()) {
        self.book = book
        self.source = source
        self.style = style
    }

    public convenience init(book: Book, session: Session, style: ReaderStyle = ReaderStyle()) {
        self.init(book: book, source: .server(session), style: style)
    }

    /// The href of the spine item currently loaded, when there is one.
    ///
    /// `chapterIndex` and `package` are set independently, so `spine[chapterIndex]`
    /// is not safe to write bare — `saveProgress` says so in as many words and
    /// guards with `spine.indices`, while `bookmarkOnCurrentPage` and
    /// `locator(forRange:)` were still subscripting directly behind a `?? ""`
    /// that only defends against a nil package. One accessor, so the next
    /// reader of the pair cannot get it wrong either.
    var currentSpineHref: String? {
        guard let package, package.spine.indices.contains(chapterIndex) else { return nil }
        return package.spine[chapterIndex].href
    }

    public var chapterTitle: String {
        guard let package, chapterIndex < package.spine.count else { return book.title }
        return title(inSpineItem: chapterIndex, atOffset: currentPage?.characterRange.location ?? 0)
            ?? book.title
    }

    /// The chapter name for a place inside a spine document.
    ///
    /// Gutenberg's EPUBs pack a whole book into a handful of files and
    /// distinguish chapters only by fragment id, so matching on href alone
    /// labels every page of a book "Peter and Wendy". This finds the last
    /// navigation entry whose anchor appears at or before the offset — which is
    /// the chapter the reader is actually in.
    func title(inSpineItem index: Int, atOffset offset: Int) -> String? {
        // Only the loaded chapter has ranges to compare against; for any other
        // spine item the first entry is the best available answer.
        title(inSpineItem: index, atOffset: offset, among: index == chapterIndex ? layout?.fragmentRanges : nil)
    }

    /// The same, for a chapter whose elements the caller knows the places of.
    func title(inSpineItem index: Int, atOffset offset: Int, among ranges: [String: NSRange]?) -> String? {
        guard let package, package.spine.indices.contains(index) else { return nil }
        let href = package.spine[index].href
        let entries = package.navigation.filter { $0.href == href }
        guard !entries.isEmpty else { return nil }
        guard let ranges else { return entries.first?.title }

        var best: (title: String, location: Int)?
        for entry in entries {
            guard let fragment = entry.fragment, let range = ranges[fragment] else { continue }
            if range.location <= offset, range.location >= (best?.location ?? -1) {
                best = (entry.title, range.location)
            }
        }
        return best?.title ?? entries.first?.title
    }

    /// How far through the whole book the reader is, for Handoff and the
    /// widget snapshot.
    public var bookProgress: Double {
        guard let package, !package.spine.isEmpty, let layout, let page = currentPage else {
            return book.progress ?? 0
        }
        // Weighted by each spine item's size, not by its index: counting them
        // equally made a two-page wrapper worth as much as a forty-page chapter,
        // which is not good enough for a percentage the reader can see.
        return package.bookProgress(
            spineIndex: chapterIndex, within: layout.progression(of: page))
    }

    /// The words actually on the current page.
    ///
    /// Painted range, not `characterRange`: a paragraph taller than the page
    /// stays whole on the page it begins on and the draw pass clips the
    /// overflow, so the two differ — and reading a sighted reader's clipped
    /// text aloud describes a page they are not looking at.
    public var currentPageText: String {
        guard let layout else { return "" }
        return shownPages.map { layout.spokenText(on: $0) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The label VoiceOver reads for the page, never empty: a focusable element
    /// that says nothing is worse than one that admits there is nothing.
    public var spokenPageText: String {
        let text = currentPageText
        if !text.isEmpty { return text }
        switch phase {
        case let .failed(reason): return reason
        case .loading: return "Opening the book"
        case let .downloading(received, total):
            return total > 0
                ? "Downloading, \(Int(Double(received) / Double(total) * 100)) percent"
                : "Downloading"
        case .ready: return "This page has no text on it."
        }
    }

    /// The single real or simulated book page on screen, or `nil` on unnumbered
    /// sections (cover, unpaginated back matter) or before pages finish loading.
    public var currentBookPage: BookPages.Display? {
        guard let bookPages, let layout,
              let first = shownPages.first, let last = shownPages.last
        else { return nil }
        let paintedLast = layout.paintedCharacterRange(for: last)
        let lastRange = paintedLast.length > 0 ? paintedLast : last.characterRange
        let screenStart = first.characterRange.location
        let screenEnd = max(screenStart, NSMaxRange(lastRange))
        let chapterLength = (layout.attributedText.string as NSString).length
        return bookPages.display(
            spineIndex: chapterIndex,
            screenStart: screenStart,
            screenEnd: screenEnd,
            chapterLength: chapterLength,
            fragmentOffset: { layout.fragmentRange(for: $0)?.location },
        )
    }

    /// The footer's progress readout, in whichever form the reader chose.
    public var progressText: String {
        switch style.progressDisplay {
        case .book:
            return ReadingProgress.percentText(bookProgress)
        case .bookPage:
            return currentBookPage?.footerText ?? ReadingProgress.percentText(bookProgress)
        case .chapterPage:
            guard pageCount > 0 else { return "" }
            return PageNumbering.text(first: pageIndex + 1, shown: shownPages.count, count: pageCount)
        }
    }

    /// VoiceOver label for the tappable footer progress readout.
    public var spokenProgressToggle: String {
        switch style.progressDisplay {
        case .book:
            return ReadingProgress.percentText(bookProgress)
        case .bookPage:
            return currentBookPage?.spokenText ?? ReadingProgress.percentText(bookProgress)
        case .chapterPage:
            guard pageCount > 0 else { return "" }
            return "Page \(pageIndex + 1) of \(pageCount)"
        }
    }

    /// Where the reader is, said the way the footer shows it: the page number
    /// is per chapter, so quoting it alone reads as though the book were twelve
    /// pages long.
    public var spokenPagePosition: String {
        if style.progressDisplay == .bookPage, let page = currentBookPage {
            let title = chapterTitle
            return title.isEmpty ? page.spokenText : "\(page.spokenText) in \(title)"
        }
        guard pageCount > 0 else { return chapterTitle }
        let place = facingPage == nil
            ? "Page \(pageIndex + 1) of \(pageCount)"
            : "Pages \(pageIndex + 1) and \(pageIndex + 2) of \(pageCount)"
        let title = chapterTitle
        return title.isEmpty ? place : "\(place) in \(title)"
    }

    public var pageCount: Int { layout?.pages.count ?? 0 }
    public var currentPage: RenderedPage? {
        if let scrolled { return scrolled.place }
        guard let layout, layout.pages.indices.contains(pageIndex) else { return nil }
        return layout.pages[pageIndex]
    }

    /// The right page of a spread, when there is one: nil with one page shown,
    /// and on a chapter's last page when it falls on the left.
    public var facingPage: RenderedPage? {
        guard pagesShown > 1, let layout, layout.pages.indices.contains(pageIndex + 1) else { return nil }
        return layout.pages[pageIndex + 1]
    }

    /// The paragraph the voice is in, and where its sentence sits in it: what
    /// iPhone Duo's inner display shows above the fold when it is propped open
    /// like a laptop, large enough to follow from across a desk. Nil when no
    /// sentence is lit, or the lit one is in a chapter whose words are not at
    /// hand: neither the one on screen nor the one it was left in.
    public var narratedPassage: (text: String, sentence: NSRange)? {
        guard let id = narratedFragment, let href = narratedDocument ?? currentSpineHref else { return nil }
        let string: NSString, range: NSRange
        if href == currentSpineHref {
            guard let layout, let here = layout.fragmentRange(for: id) else { return nil }
            (string, range) = (layout.attributedText.string as NSString, here)
        } else {
            guard let index = package?.spine.firstIndex(where: { $0.href == href }),
                  let words = words(ofChapter: index), let there = words.fragmentRanges[id] else { return nil }
            (string, range) = (words.text as NSString, there)
        }
        let paragraph = string.paragraphRange(for: range)
        var text = string.substring(with: paragraph)
        while text.last?.isNewline == true { text.removeLast() }
        let sentence = NSRange(location: range.location - paragraph.location, length: range.length)
        return (text, NSIntersectionRange(sentence, NSRange(location: 0, length: (text as NSString).length)))
    }

    /// Every page on screen, left to right.
    var shownPages: [RenderedPage] {
        if let scrolled { return [scrolled.page] }
        return [currentPage, facingPage].compactMap { $0 }
    }

    /// Whether a page of the chapter on screen is one the reader can see.
    func isShown(page index: Int) -> Bool {
        index >= pageIndex && index < pageIndex + max(pagesShown, 1)
    }

    /// The page a point was made on: the facing page when `facing`.
    func page(facing: Bool) -> RenderedPage? {
        if scrolled != nil { return pageUnderFinger }
        return facing ? facingPage : currentPage
    }

    /// What opening says when the chapter of the stored place would not open
    /// and the book opened at the front instead.
    static let placeKeptNotice =
        "The chapter you were on couldn't be opened here. Your place is kept."

    /// What a book from the reader's files says when its copy has gone — a
    /// device restored from a backup brings back the record and not the file.
    static let localFileMissing =
        "This book's file is no longer on this device. Add it again to keep reading — your place and highlights are kept."

    /// What `open` reads the book from: the server's edition, or the reader's
    /// own copy.
    ///
    /// `Source` with the edition resolved. The edition used to travel beside
    /// the source as an optional that was nil exactly when the book was local,
    /// so two places had to guard against a combination that cannot happen —
    /// one returned leaving the phase unchanged, the other threw a
    /// cancellation that the catch below swallowed, a spinner for ever with no
    /// line in the log, had either ever been reached.
    private enum Opening {
        case server(Session, BookContentService.Format)
        case local(LocalBookFiles)
    }

    public func open(pageSize: CGSize) async {
        // A question about a newer place is answered by the open itself,
        // which asks for the stored place again. And whatever the page was
        // away looking at belongs to the book as it was open before.
        withdrawLatestPlaceCheck(releasingHold: true)
        releasePage()
        self.pageSize = pageSize
        openGeneration &+= 1
        bookPagesTask?.cancel()
        bookPagesTask = nil
        bookPages = nil
        dropNeighbours()
        let generation = openGeneration
        // Which edition, for a server book; a local book has the one file.
        let opening: Opening
        switch source {
        case let .server(session):
            guard let preferred = readingFormat(in: session) else {
                // Listen was for this attempt, on every way out of it that
                // is not the book opening: see the `catch` at the end.
                listensWhenOpened = false
                phase = .failed("This book has no readable edition on the server.")
                return
            }
            openingFormat = preferred
            opening = .server(session, preferred)
        case let .local(files):
            guard FileManager.default.fileExists(atPath: files.epub.path) else {
                IssaLog.warning("local book file missing", ["book": book.uuid])
                listensWhenOpened = false
                phase = .failed(Self.localFileMissing)
                return
            }
            opening = .local(files)
        }
        do {
            let (url, edition) = try await resolveFile(opening)
            try checkStillOpening(generation)
            let package = try EPUBPackage.open(url: url)
            self.package = package
            fileURL = url
            openedFormat = edition
            watchReadAlongOffer()
            // A book the server calls ALIGNED can still carry no overlays, so
            // narration is offered only when the timeline actually has entries.
            // And a book from the reader's files narrates only when its import
            // found every file of its audio playable here (`hasReadalong`): one
            // added as text, whose overlay names Opus, say, reads as text.
            //
            // With whatever file lengths an earlier open measured: a clip whose
            // overlay states no end runs to the end of its file, and the cache
            // beside the narration is the only place that length is known
            // before the audio is extracted. Empty for every book a server
            // aligned — they state every end — and for a first open.
            let timeline = SMILParser.timeline(
                for: package, fileDurations: ChunkDurations.load(fromDirectory: narrationDirectory))
            let narrates = !isLocal || book.hasReadalong
            self.timeline = timeline.isEmpty || !narrates ? nil : timeline

            // Before the first parse, so a book set in its own face is set in
            // it from the first page rather than re-flowing into it.
            styleSheets = Self.styleSheets(in: package)
            resolvePublisherFont(in: package)
            // And the reparse that resolving it asked for, revoked: the parse
            // below is made under the style as it now stands, so there is
            // nothing for it to do. Left alone it was a sixty-millisecond timer
            // on a chapter load of its own — `package` is already set, so its
            // guard passed — and with the position fetch below still out it
            // laid out the front of the book under the spinner. Backing out or
            // backgrounding in that window then saved the cover as a place the
            // reader had chosen.
            styleTask?.cancel()
            styleTask = nil
            pendingReparse = false

            // Resume where the server says we were, before the first render, so
            // the reader never flashes page one and then jumps.
            //
            // With a local fallback, because `try?` swallows a dropped
            // connection as readily as a real absence, and the consequence was
            // silently landing at the front of the book — over the reader's
            // real position, which the very next page turn then saved. The app
            // already holds this book's last locator in memory and on disk;
            // needing the network to find your own place is not a contract
            // worth keeping.
            //
            // Reconciled by timestamp even when the fetch succeeds, the same
            // way `Book.reconciled(with:)` merges a catalogue refetch: a newer
            // position can still be sitting undrained in the mutation queue —
            // a chapter read offline, force-quit before the queue ran — and
            // the server's answer then predates the one held locally. Adopting
            // the server's copy verbatim landed the reader back there, and the
            // first page turn saved that older place over the real one.
            //
            // Unless this open is a change of edition, which lands where the
            // reader was looking when they asked for it: see `switchLanding`.
            let stored: StoredPosition?
            if let switchLanding {
                stored = switchLanding
            } else {
                stored = await resolveStoredPosition()
            }
            // The catch above is deliberately broad, and a cancelled fetch
            // throws `URLError.cancelled`, which the `CancellationError` catch
            // below would not match anyway. Checked explicitly, here and
            // before narration: a layout pass that replaced this task while
            // the fetch was in flight otherwise saw the open run to the end —
            // a second package, a second layout, a second coordinator with its
            // own player — while the replacement did it all again.
            try checkStillOpening(generation)
            restoredSentenceID = stored?.locator.sentenceID
            // Fetched up front rather than inside the branch that wants it, so
            // the decision below is a pure function of what is known. Only an
            // audio-scaled position has anything to gain from an anchor for
            // the *landing*: a reading position already names its own chapter.
            // But every narrated book keeps it as the place the voice was —
            // see `quitAnchor`.
            let storedAnchor = timeline.isEmpty ? nil : await loadAudioAnchor?()
            try checkStillOpening(generation)
            quitAnchor = storedAnchor
            let anchor = (stored?.locator.isAudioScaled ?? false) ? storedAnchor : nil
            let landing = Self.resolveLanding(
                stored: stored?.locator, storedAt: stored?.writtenAt, anchor: anchor,
                package: package, timeline: timeline)
            let resumed = landing.index
            // The anchor the chapter load restores from. Usually the stored
            // locator itself; replaced when that locator names no chapter.
            var restoring = landing.restoring
            if let position = stored {
                // Said before the fallback it explains. An anchor that names a
                // file the overlay does not narrate means this book's audio
                // reached the device under a different set of names — the case
                // that dropped a listener at chapter one — and the progression
                // landing below is a guess where the anchor would have been
                // exact. Only for an anchor that would have been used: one
                // older than the position is set aside whatever it names.
                if position.locator.isAudioScaled, let anchor {
                    if !Self.anchorOutranks(anchor, storedAt: position.writtenAt) {
                        IssaLog.info("audio anchor older than stored position", [
                            "book": book.title, "anchorHref": anchor.audioHref,
                        ])
                    } else if landing.how != .audioAnchor {
                        IssaLog.warning("audio anchor names no file in the overlay", [
                            "book": book.title,
                            "anchorHref": anchor.audioHref,
                            "narratedFiles": String(Set(timeline.entries.map(\.audioHref)).count),
                        ])
                    }
                }
                switch landing.how {
                case .storedHref:
                    break
                case .audioAnchor:
                    IssaLog.info("stored position resolved by audio anchor", [
                        "book": book.title,
                        "fragment": landing.restoring?.sentenceID ?? "none",
                        "chapter": String(landing.index ?? -1),
                    ])
                case .olderAudioAnchor:
                    IssaLog.info("stored position resolved by an older audio anchor", [
                        "book": book.title,
                        "fragment": landing.restoring?.sentenceID ?? "none",
                        "chapter": String(landing.index ?? -1),
                    ])
                case .progression:
                    IssaLog.info("stored position resolved by progression", [
                        "book": book.title,
                        "href": position.locator.href,
                        "progress": String(format: "%.4f", position.locator.totalProgression ?? -1),
                        "chapter": String(landing.index ?? -1),
                    ])
                case .none:
                    // Nothing left to resolve from: the reader is about to
                    // land at the front of the book, and the first page turn
                    // will save that over their real position.
                    IssaLog.warning("stored position matched no chapter", [
                        "book": book.title,
                        "href": position.locator.href,
                        "spineItems": String(package.spine.count),
                    ])
                }
            }
            chapterIndex = resumed ?? Self.firstReadableChapter(in: package, style: style)

            // A chapter that failed to parse already set `.failed`; overwriting
            // it with `.ready` showed a blank page and no explanation at all.
            var loaded = await loadChapter(chapterIndex, restoring: restoring, because: .opened)

            // A resolved landing chapter can still be unreadable — a resume by
            // progression names the byte-weighted spine item without checking
            // its ZIP entry is intact. If that one chapter is corrupt, opening
            // the book at the front still beats refusing to open it at all, so
            // retry once from `firstReadableChapter` (which `try?`-skips
            // throwing items) rather than drop the reader into `.failed`.
            //
            // The front of the book is somewhere to read, not the reader's
            // place, and they are told so once the book is open: their place
            // stays where the server has it (the settled page below).
            var keptPlace = false
            if !loaded, resumed != nil {
                let fallback = Self.firstReadableChapter(in: package, style: style)
                if fallback != chapterIndex {
                    IssaLog.warning("resume landing chapter unreadable, opening at start", [
                        "book": book.title, "landing": String(chapterIndex),
                    ])
                    chapterIndex = fallback
                    restoring = nil
                    loaded = await loadChapter(chapterIndex, restoring: restoring, because: .opened)
                    // The landing chapter's failure set `.failed`, and the book
                    // has now opened after all: still opening, not failed.
                    // Left alone, the reader showed "Couldn't open this book"
                    // and Try Again over a book that had opened, for as long as
                    // its narration took to extract — and a Try Again there
                    // started a second open beside this one.
                    if loaded {
                        phase = .loading("Opening…")
                        keptPlace = true
                    }
                }
            }

            guard loaded else {
                listensWhenOpened = false
                // The other way out of `loadChapter` is its bounds guard — an
                // empty spine, every itemref naming a missing manifest id —
                // which sets nothing, and used to leave the reader on the
                // opening spinner forever with not a line in the log.
                if case .failed = phase { return }
                IssaLog.warning("book has no loadable chapter", [
                    "book": book.title, "chapter": String(chapterIndex),
                    "spineItems": String(package.spine.count),
                ])
                phase = .failed("This book's file doesn't contain any readable chapters.")
                return
            }
            try checkStillOpening(generation)
            // The place the reader came back to is the one the server holds;
            // a book with nothing stored has none, and is saved where it opens.
            //
            // Whenever something was stored, the page opened on is settled —
            // the front of the book too, when the stored chapter would not
            // open. That page was never the reader's choice, and saving it on
            // closing or on going to the background wrote it, stamped as the
            // newest, over the place the server still had. A page turn from
            // it is a move, and is saved.
            //
            // And when the server could not be asked, the front of the book is
            // where this open landed for want of an answer, not a place the
            // reader chose: saved on closing, it replaced the real one on
            // every device (IR-11).
            settledPlace = stored == nil && storedPlaceIsKnown ? nil : currentPage.map {
                SettledPlace(chapter: chapterIndex, offset: $0.characterRange.location)
            }
            // What a later check for a newer place compares against: the
            // place landed on, or whatever this reader has written since, if
            // this is a second open. Not one written without knowing the
            // server's, which is no answer to whatever the server holds.
            if let stored, stored.unchecked != true { adoptPlaceStamp(stored.timestamp) }
            if self.timeline == nil, !timeline.isEmpty {
                // A local book whose import found narration this device cannot
                // play, and added it as text.
                IssaLog.info("narration unavailable", [
                    "book": book.title, "reason": "notPlayableHere",
                ])
            } else {
                try await prepareNarration(package: package, generation: generation)
            }
            phase = .ready
            if isReaderVisible { noteOpened() }
            // The landing asked for them, and nothing is got ready for a book
            // still opening: unpacking its audio can outlast that.
            if scroll != nil { getNeighboursReady() }
            // Over the page, once there is one: `reportUnloadable` said
            // nothing while the book was still opening.
            if keptPlace { postNotice(ChapterNotice(message: Self.placeKeptNotice)) }
            // Spelled out rather than inline: enough of these and the type
            // checker gives up on the literal.
            var opened: [String: String] = [:]
            opened["book"] = book.title
            opened["chapter"] = String(chapterIndex)
            opened["narration"] = String(!timeline.isEmpty)
            opened["resumed"] = String(stored != nil)
            // The fields that say *why* a resume went wrong, rather than only
            // that it did: whether the stored position named a sentence, and
            // whether this book is aligned everywhere or only in places.
            opened["storedFragment"] = restoredSentenceID ?? "none"
            let storedProgress: Double = stored?.locator.totalProgression ?? -1
            opened["storedProgress"] = String(format: "%.4f", storedProgress)
            opened["entries"] = String(timeline.entries.count)
            let narratedDocuments: Set<String> = Set(timeline.entries.map(\.textHref))
            opened["narratedDocuments"] = String(narratedDocuments.count)
            opened["spineItems"] = String(package.spine.count)
            IssaLog.info("book opened", opened)
            // Seed the anchor from wherever this open landed, if nothing has
            // written one yet.
            //
            // Without this, a book read before this build has no anchor at all,
            // so the first drive after updating would find nothing on the audio
            // clock and start the book from the beginning -- which is the same
            // complaint ("too early") with a different cause. Opening the book
            // once on the phone is enough to fix that, and opening it is what
            // a reader does anyway.
            //
            // Only when there is none: an anchor written by actual playback
            // knows more than one inferred from a restored page.
            // Only for a book that narrates here: a local book added as text has
            // an overlay this device will never play, and an anchor into it
            // would be a place on a clock nothing runs.
            // And not when the stored chapter would not open: the page on
            // screen is not the place, and an anchor from it would start the
            // car at the front of the book.
            if !keptPlace, let fragment = restoredSentenceID, self.timeline != nil,
               let entry = timeline.entry(
                   forFragment: fragment, inDocument: package.spine[chapterIndex].href),
               storedAnchor == nil
            {
                await recordAudioAnchor?(AudioAnchor(
                    audioHref: entry.audioHref,
                    offset: entry.start,
                    writtenAt: Date().timeIntervalSince1970,
                ))
            }
            // The widget reads a file that was written only by `saveProgress`,
            // and nothing saves on open — so a reader who opened a book and put
            // the phone down left the widget showing the previous session, or
            // the previous book.
            publishSnapshot(progress: bookProgress)
            // A change of edition has arrived. Last, so that Listen starts
            // the voice on a book that is open in every other respect.
            //
            // From the page, as `playFromVisiblePage` has it: the first
            // sentence that begins on it. The play button's own start
            // (`startNarration`) takes the sentence carried over from the page
            // before when there is one, and following the voice then turns
            // back to where that sentence began, which is not the place the
            // reader asked to hear.
            //
            // Only while the reader is still open: closing it while this ran,
            // with Back during a long extraction, withdraws Listen
            // (`setReaderVisible`). The voice used to start regardless, with
            // the library on screen.
            switchLanding = nil
            if listensWhenOpened {
                listensWhenOpened = false
                await playFromVisiblePage()
            }
        } catch is CancellationError {
            // The view task was replaced, not the reader's intent. The transfer
            // is still running in the background session and the next pass
            // picks the wait back up, so leave the phase exactly as it is.
            //
            // Listen too (`listensWhenOpened`): the open that replaced this
            // one answers it. Nothing replaces an open whose reader has
            // closed, and closing has already withdrawn it.
            return
        } catch {
            let edition: String = if case let .server(_, format) = opening {
                String(describing: format)
            } else {
                "local"
            }
            IssaLog.failure("open book", error, ["book": book.title, "format": edition])
            // Listen was for this attempt. A Try Again that then succeeds
            // opens the book, and does not start talking unasked.
            listensWhenOpened = false
            switch opening {
            case let .server(session, format):
                // Distinguish "the file never arrived" from "the server is down".
                // Both used to render as "Couldn't reach your server", which sent
                // people looking at their network for a book that simply had not
                // finished downloading.
                let onDisk = BookContentService(client: session.client, cacheDirectory: booksDirectory)
                    .isDownloaded(book, format: format)
                phase = .failed(onDisk
                    ? "Couldn't open this book. " + AppModel.message(for: error)
                    : "This book hasn't finished downloading. " + AppModel.message(for: error))
            case .local:
                // No server and no download in the story: the copy is here and
                // would not open, and a hint about the network would mislead.
                phase = .failed("Couldn't open this book. Its file may be damaged.")
            }
        }
    }

    /// Throws when this open is no longer the one that counts: its task was
    /// cancelled — a layout pass replaced it — or a newer open has begun.
    private func checkStillOpening(_ generation: Int) throws {
        try Task.checkCancellation()
        guard generation == openGeneration else { throw CancellationError() }
    }

    /// Where this book's narration is extracted to, and its file lengths
    /// cached: its own folder for a book from the reader's files, `Audio/` for
    /// a server book.
    private var narrationDirectory: URL {
        if case let .local(files) = source {
            files.narration
        } else {
            AudioExtraction.defaultDirectory(for: book.uuid)
        }
    }

    /// The EPUB to open: for a server book the download — fetched first when it
    /// is not on the device — and for a local book its copy.
    ///
    /// With the edition the file is, which is not always the one asked for:
    /// a read-along that would not arrive falls back to an ebook on disk. Nil
    /// for a local book, which has the one file.
    private func resolveFile(
        _ opening: Opening,
    ) async throws -> (url: URL, edition: BookContentService.Format?) {
        switch opening {
        case let .local(files):
            return (files.epub, nil)
        case let .server(session, format):
            let content = BookContentService(client: session.client, cacheDirectory: booksDirectory)
            // Through the model where there is one, so opening a book whose
            // edition is inside its undo window goes down the download path —
            // which takes the removal back — rather than reading a file about
            // to go.
            let alreadyOnDisk = downloadHost?.isDownloaded(book, format: format)
                ?? content.isDownloaded(book, format: format)
            phase = alreadyOnDisk ? .loading("Opening…") : .downloading(received: 0, total: 0)
            if alreadyOnDisk {
                return (content.localURL(for: book, format: format), format)
            }
            do {
                if let app = downloadHost {
                    let url = try await app.downloadAndWait(book, format: format) { [weak self] written, total in
                        self?.phase = .downloading(received: written, total: total)
                    }
                    return (url, format)
                } else {
                    return (try await content.ensureDownloaded(book, format: format), format)
                }
            } catch {
                // Offline fallback: if a lightweight `.ebook` is already on disk
                // (for example from Series Ask earlier-book download) and fetching
                // the preferred `.readaloud` fails for a non-cancellation reason,
                // open the local `.ebook` instead of stranding the reader offline.
                let wasCancelled = Task.isCancelled
                    || error is CancellationError
                    || (error as? StorytellerError == .download("Download cancelled."))
                if !wasCancelled, format == .readaloud {
                    let ebookOnDisk = downloadHost?.isDownloaded(book, format: .ebook)
                        ?? content.isDownloaded(book, format: .ebook)
                    if ebookOnDisk {
                        return (content.localURL(for: book, format: .ebook), .ebook)
                    }
                    // An ebook fetched on its own for "Ask across a series" is
                    // asked for by name: `isDownloaded` does not count it, as
                    // nothing that offers the reader a book does. Opened here,
                    // it is the reader's from now on, taken on with no
                    // transfer of its own.
                    if let app = downloadHost, app.seriesHiddenEbooks.contains(book.uuid),
                       app.adoptSeriesEbook(book), app.isDownloaded(book, format: .ebook)
                    {
                        IssaLog.info("opened a series ebook when the read-along would not come", [
                            "book": book.uuid,
                        ])
                        return (content.localURL(for: book, format: .ebook), .ebook)
                    }
                }
                throw error
            }
        }
    }

    /// Where the reader was, for the open to land on.
    ///
    /// A server book asks the server, reconciled against the copy held here; a
    /// book from the reader's files asks the device store that keeps its
    /// place, and has no server to ask.
    ///
    /// Nil when there is none. `storedPlaceIsKnown` then says whether the
    /// server said so, or could not be asked.
    private func resolveStoredPosition() async -> StoredPosition? {
        switch source {
        case .local:
            return await loadStoredPosition?() ?? book.position
        case let .server(session):
            // With a local fallback, because `try?` swallows a dropped
            // connection as readily as a real absence, and the consequence was
            // silently landing at the front of the book — over the reader's
            // real position, which the very next page turn then saved. The app
            // already holds this book's last locator in memory and on disk;
            // needing the network to find your own place is not a contract
            // worth keeping.
            //
            // Reconciled by timestamp even when the fetch succeeds, the same
            // way `Book.reconciled(with:)` merges a catalogue refetch: a newer
            // position can still be sitting undrained in the mutation queue —
            // a chapter read offline, force-quit before the queue ran — and
            // the server's answer then predates the one held locally. Adopting
            // the server's copy verbatim landed the reader back there, and the
            // first page turn saved that older place over the real one.
            do {
                storedPlaceIsKnown = true
                let held = try await ProgressService(client: session.client)
                    .held(for: book.uuid, format: openedEdition)
                let server = held.place
                onServerPlace?(server)
                let mine = book.settling(server).position
                // Somebody was listening, and an ebook has no audio to find the
                // second in. Not for a read-along, which has, and whose words
                // can be an older place's where the server matched the audio to
                // none.
                if openedEdition == .ebook, let words = held.words,
                   mine.map({ $0.locator.isAudioScaled && $0.timestamp == words.timestamp }) ?? true {
                    return words
                }
                // The same place counts as this device's, which says more of it:
                // the words there, and where on the page they are.
                if let mine, server.map({ mine.timestamp >= $0.timestamp }) ?? true {
                    return mine
                }
                return server
            } catch {
                IssaLog.failure("stored position fetch", error, [
                    "book": book.title,
                    "fallback": book.position == nil ? "none" : "local",
                ])
                storedPlaceIsKnown = false
                return book.position
            }
        }
    }

    /// Starts the whole open again after a failure.
    ///
    /// An open still running stands down at its next step — see
    /// `openGeneration` — so this never runs beside it to the end.
    public func retryOpen(pageSize: CGSize) async {
        phase = .loading("Opening…")
        await open(pageSize: pageSize)
    }

    /// Stops an in-progress download and closes the book.
    public func cancelDownload() {
        // A local book has nothing to download.
        //
        // The edition the open is waiting on, where there is one. The rule is
        // asked of the device, and the device can change under a download: an
        // ebook fetched meanwhile for Series Ask would turn the answer to the
        // ebook, and Cancel would stop nothing while the read-along it was
        // pressed for went on arriving.
        guard case let .server(session) = source,
              let format = openingFormat ?? readingFormat(in: session) else { return }
        downloadHost?.downloads?.cancel(.init(bookUUID: book.uuid, format: format))
        phase = .failed("Download cancelled.")
    }

    /// The edition `open` reads for a server book: the app's answer where
    /// there is an app, which counts an edition inside its undo window as
    /// gone, and otherwise the disk's. Either way an ebook that is on the
    /// device is opened without a download.
    private func readingFormat(in session: Session) -> BookContentService.Format? {
        downloadHost?.readingFormat(for: book)
            ?? BookContentService(client: session.client, cacheDirectory: booksDirectory)
                .preferredReadingFormat(for: book)
    }

    // MARK: - The read-along, from the ebook

    private var readAlongJob: DownloadManager.Job {
        DownloadManager.Job(bookUUID: book.uuid, format: .readaloud)
    }

    /// What this reader can offer about the book's read-along, now.
    ///
    /// Computed from the app's own account of the download, so it cannot go
    /// stale: reading it registers the transfer's state, the Wi-Fi rule's
    /// refusals and a removal in its undo window with whoever is observing.
    /// For exactly that reason it is read by small views and not by the
    /// reader's screen; see `offersReadAlong`.
    public var readAlongOffer: ReadAlongOffer {
        #if os(tvOS)
        // The television opens the read-along by the rule it always had and
        // has nowhere to draw an offer; it is told nothing new.
        return .none
        #else
        if let stagedReadAlongOffer { return stagedReadAlongOffer }
        // Asked first, and of this model alone: with the read-along open, or
        // nothing open yet, there is no offer whatever the app would say.
        guard openedFormat == .ebook, !isLocal, let app = downloadHost else { return .none }
        let job = readAlongJob
        return ReadAlongOffer.resolve(
            book: book,
            isLocal: isLocal,
            opened: openedFormat,
            readaloudOnDevice: app.isDownloaded(book, format: .readaloud),
            state: app.downloads?.state(for: job),
            refusal: app.downloadRefusals[job],
        )
        #endif
    }

    /// Follows the offer for as long as this model lives, starting again from
    /// whatever it is now.
    ///
    /// The watch is the model's and not a view's because what it has to catch
    /// happens once: a download finishing or failing while the ebook is open.
    /// A view that happened not to be drawn at that moment — the reader's
    /// screen redrawn for a fold, a menu open over it — would miss it.
    private func watchReadAlongOffer() {
        offerWatch &+= 1
        lookAtReadAlongOffer(offerWatch)
    }

    private func lookAtReadAlongOffer(_ watch: Int) {
        guard watch == offerWatch else { return }
        let offer = withObservationTracking {
            readAlongOffer
        } onChange: { [weak self] in
            // Called before the change is made; the hop reads it after.
            Task { @MainActor [weak self] in self?.lookAtReadAlongOffer(watch) }
        }
        readAlongOfferTurned(to: offer)
    }

    /// Records the offer, and says over the page what a download came to.
    private func readAlongOfferTurned(to offer: ReadAlongOffer) {
        let previous = lastReadAlongOffer
        lastReadAlongOffer = offer
        if offersReadAlong != (offer != .none) { offersReadAlong = offer != .none }
        // Said to a reader who is here to be told. One who closed the book
        // finds the read-along open the next time, or the row as it stands.
        guard let previous, previous != offer, isReaderVisible else { return }
        switch offer {
        case .ready:
            // Only for a download seen arriving. The read-along turning up by
            // any other route — a removal taken back in Downloads — is not
            // the answer to something asked for here.
            guard case .downloading = previous else { return }
            IssaLog.info("read-along ready in reader", ["book": book.uuid])
            postNotice(ChapterNotice(
                message: ReadAlongOffer.readyNotice, action: .listenToReadAlong))
        case .failed, .waitingForWiFi:
            announceReadAlongSetback(offer)
        case .none, .available, .downloading, .paused:
            break
        }
    }

    /// Says why the read-along is not arriving: the transfer's own reason, or
    /// the Wi-Fi rule's sentence.
    private func announceReadAlongSetback(_ offer: ReadAlongOffer) {
        switch offer {
        case let .waitingForWiFi(sentence, _):
            postNotice(ChapterNotice(message: sentence))
        case .failed:
            IssaLog.warning("read-along download failed in reader", ["book": book.uuid])
            if let words = offer.failureNotice { postNotice(ChapterNotice(message: words)) }
        case .none, .available, .downloading, .paused, .ready:
            break
        }
    }

    /// Does what the read-along's row said it would when it was drawn.
    ///
    /// The row's own intent, not the offer's at the moment of the tap: a
    /// system menu does not redraw while it is open, so a row reading "Cancel
    /// Download" can be chosen after the download has finished. Each action
    /// then declines for itself, since the offer no longer matches it, and a
    /// read-along that has just arrived is not thrown away by a stale row.
    public func performReadAlong(_ intent: ReadAlongOffer.Intent) async {
        switch intent {
        case .download: await downloadReadAlong()
        case .cancel: cancelReadAlongDownload()
        case .switchToReadAlong: await switchToReadAlong()
        }
    }

    /// Asks for the read-along, through the app's one download engine, so the
    /// Wi-Fi rule, the free-space check and the Downloads screen all apply.
    ///
    /// The transfer is the app's from here: it carries on if this book is
    /// closed, and nothing in the reader cancels it but its own row.
    public func downloadReadAlong() async {
        guard let app = downloadHost else { return }
        let before = readAlongOffer
        guard before.intent == .download else { return }
        IssaLog.info("read-along asked for in reader", ["book": book.uuid])
        await app.download(book, format: .readaloud)
        // Refused or failed in exactly the words it was before, the ask
        // changed nothing the watch can see, and a tap that is heard has to
        // say so: the same thing again, over the page.
        let after = readAlongOffer
        if after == before {
            lastReadAlongOffer = after
            announceReadAlongSetback(after)
        }
    }

    /// Stops the read-along's download and discards what had arrived.
    public func cancelReadAlongDownload() {
        guard let app = downloadHost, readAlongOffer.intent == .cancel else { return }
        IssaLog.info("read-along download cancelled in reader", ["book": book.uuid])
        app.cancelDownload(readAlongJob)
    }

    /// Reopens this place in the read-along, once it is on the device, and
    /// starts its narration from the page: what Listen does, and the menu's
    /// "Switch to Read-Along".
    ///
    /// The open is `open` itself, which asks the edition rule again and is
    /// now answered with the read-along; nothing here chooses a file. The
    /// place is saved first, for every other device, and handed to the open
    /// directly, for this one (`switchLanding`).
    ///
    /// Narration starts from the page on screen, by the reader's own
    /// `playFromVisiblePage`. A read-along that turns out to have no
    /// narration to play is still the edition left open.
    public func switchToReadAlong() async {
        guard readAlongOffer.intent == .switchToReadAlong, phase == .ready,
              pageSize != .zero, readersPlace() != nil
        else { return }
        IssaLog.info("switching to read-along", ["book": book.uuid])
        // The reader has asked to listen from this page, and the open below
        // lands on it: a question about a newer place is withdrawn now rather
        // than at the open, so that the save just below is not held and lost.
        withdrawLatestPlaceCheck(releasingHold: true)
        await saveProgress()
        // Asked again after the save, which waits on the queue: the reader
        // can have turned a page meanwhile, and a second press of Listen can
        // have got here first.
        guard phase == .ready, let place = readersPlace() else { return }
        switchLanding = StoredPosition(locator: place.locator, timestamp: ProgressService.now())
        listensWhenOpened = true
        // The ebook's chapter is let go of before the read-along's package
        // replaces its own: a save or a reflow arriving between the two would
        // pair one edition's spine with the other's laid-out text.
        saveTask?.cancel()
        saveTask = nil
        firstUnsavedChangeAt = nil
        clearSelection()
        dropNeighbours()
        layout = nil
        phase = .loading("Opening…")
        await open(pageSize: pageSize)
    }

    /// The first spine item with actual prose.
    ///
    /// Real books routinely open on a cover wrapper that holds a single image
    /// and no text — Gutenberg EPUBs all do. Opening on spine item zero would
    /// therefore show a blank page, and the reader would look broken before it
    /// had rendered a word.
    static func firstReadableChapter(in package: EPUBPackage, style: ReaderStyle = ReaderStyle()) -> Int {
        for (index, item) in package.spine.enumerated() {
            guard let data = try? package.archive.read(item.href),
                  let parsed = try? HTMLContentParser(style: style).parse(xhtml: data, baseHref: item.href)
            else { continue }
            if parsed.text.string.trimmingCharacters(in: .whitespacesAndNewlines).count > 40 {
                return index
            }
        }
        return 0
    }

    /// Where opening a book lands, and how that was decided.
    ///
    /// `index` is nil when nothing resolved — the caller falls back to the
    /// first readable chapter — and `restoring` is the locator the chapter load
    /// anchors on, which is the stored one only when it named a chapter of
    /// this book.
    struct Landing: Equatable {
        enum How: String {
            /// The stored locator named a spine item outright.
            case storedHref
            /// An audio position, placed through the media overlay by an
            /// anchor written after it.
            case audioAnchor
            /// The whole-book fraction, which is a guess but a bounded one.
            case progression
            /// An audio position with no fraction to land by, placed through
            /// the overlay by an anchor older than it: the last resort.
            case olderAudioAnchor
            /// Nothing this package can resolve.
            case none
        }

        let index: Int?
        let restoring: ReadiumLocator?
        let how: How
    }

    /// How much older than the stored position an anchor may be and still
    /// count as written with it, in seconds.
    ///
    /// The audiobook engine writes an audio position and its anchor together,
    /// each stamped with its own reading of the clock, and the anchor's can
    /// fall a millisecond or two before the position's. Judged strictly, this
    /// device's own listening then opened the book by the audio fraction, a
    /// few points out, rather than on the sentence the anchor names. A
    /// position written by another device since is minutes or days newer, not
    /// seconds.
    static let anchorSameMoment: TimeInterval = 5

    /// Whether an anchor should place the book rather than the stored
    /// position's own fraction: written after the position, or with it.
    static func anchorOutranks(_ anchor: AudioAnchor, storedAt: Date?) -> Bool {
        anchor.isNewerThan(storedAt.map { $0.addingTimeInterval(-anchorSameMoment) })
    }

    /// Turns a stored position into a chapter to open at.
    ///
    /// A pure function of what is known, so the reverse of the listening
    /// ladder can be tested against the same fixtures — an audio position and
    /// an anchor written by the car, a text position that must be untouched by
    /// either. It used to be forty lines inline in `open()`, reachable only by
    /// downloading a book over a network.
    ///
    /// - Parameter storedAt: when the stored position was written
    ///   (`StoredPosition.writtenAt`). An anchor is trusted over the position's
    ///   own fraction only when it was written after it, the rule
    ///   `ListeningResume` already starts the car by: the anchor is this
    ///   device's last record of the voice, and a position another device
    ///   saved since is where the reader is now.
    static func resolveLanding(
        stored: ReadiumLocator?,
        storedAt: Date?,
        anchor: AudioAnchor?,
        package: EPUBPackage,
        timeline: SMILTimeline,
    ) -> Landing {
        guard let stored else { return Landing(index: nil, restoring: nil, how: .none) }
        if let index = stored.bestMatch(in: package.spine.map(\.href)) {
            return Landing(index: index, restoring: stored, how: .storedHref)
        }
        // An audiobook wrote this position, so its `totalProgression` is a
        // fraction of the *audio* clock — a different timeline entirely.
        // Reading it as a fraction of the text is the mirror image of the bug
        // that resumed the car tens of minutes early, and it is what produced
        // the `storedFragment=kobo.1.1 storedProgress=0.7284` pairs in the
        // logs: a fragment at the front of a chapter beside a progress
        // three-quarters through the book, because the fragment was
        // synthesised by the branch below after the number had already been
        // misread.
        //
        // The media overlay is the bridge. The anchor names an audio file and
        // an offset; the timeline says which sentence that is. See
        // `AudioAnchor`, and `ListeningHandoff.place`, which is that mapping —
        // shared rather than copied, because the hand-off back from the car
        // does the same thing while the book is already open and two copies of
        // one bridge would eventually disagree about which chapter a track is.
        //
        // Only an anchor newer than the position, though. The anchor is this
        // device's record of where a voice last was; a position written after
        // it — by the audiobook on another device, say — is where the listener
        // has got to since, and the old anchor opened the book back where the
        // voice had been.
        let placed: Landing? = stored.isAudioScaled ? anchor.flatMap { anchor in
            ListeningHandoff.place(anchor, in: package, timeline: timeline).map { placed in
                Landing(
                    index: placed.spineIndex,
                    restoring: ReadiumLocator(
                        href: package.spine[placed.spineIndex].href,
                        type: "application/xhtml+xml",
                        locations: .init(fragments: [placed.entry.fragmentID]),
                    ),
                    how: Self.anchorOutranks(anchor, storedAt: storedAt) ? .audioAnchor : .olderAudioAnchor)
            }
        } : nil
        if let placed, placed.how == .audioAnchor { return placed }
        // An href no spine entry can match — an audiobook position, whose href
        // is an audio track's path, or a chapter file a revision renamed. The
        // whole-book progression still says roughly where the reader was, so
        // land there: falling back to the front of the book put the first page
        // turn's save over their real position.
        //
        // Last resort, and approximate when the position came from the
        // audiobook: the two clocks do not convert by arithmetic. Said in the
        // caller's log rather than left to be inferred.
        if let progress = stored.totalProgression, progress.isFinite,
           let landing = Self.spinePosition(atTotalProgression: progress, in: package) {
            return Landing(
                index: landing.index,
                // A synthetic anchor rather than the stored locator: its
                // `progression` is within the original resource — for an
                // audiobook, the track — not within this chapter, and
                // `LocatorAnchoring` would otherwise anchor on it.
                restoring: ReadiumLocator(
                    href: package.spine[landing.index].href,
                    type: "application/xhtml+xml",
                    locations: .init(progression: landing.within),
                ),
                how: .progression)
        }
        // An older anchor is still a sentence of this book, which beats the
        // front of it when the position has no fraction to go by.
        if let placed { return placed }
        return Landing(index: nil, restoring: stored, how: .none)
    }

    /// The spine location a whole-book progression names — the inverse of
    /// `EPUBPackage.bookProgress(spineIndex:within:)`, sharing its weighting
    /// and its equal-count fallback so the two round-trip.
    static func spinePosition(
        atTotalProgression progression: Double, in package: EPUBPackage,
    ) -> (index: Int, within: Double)? {
        guard !package.spine.isEmpty else { return nil }
        let clamped = (progression.asProgression ?? 0)
        let weights = package.spineWeights
        let total = weights.reduce(0, +)
        guard total > 0 else {
            // No sizes available: count items equally, as `bookProgress` does.
            let scaled = clamped * Double(package.spine.count)
            let index = min(Int(scaled), package.spine.count - 1)
            return (index, min(max(scaled - Double(index), 0), 1))
        }
        let target = clamped * total
        var before = 0.0
        for (index, weight) in weights.enumerated() {
            if weight > 0, target < before + weight {
                return (index, (target - before) / weight)
            }
            before += weight
        }
        // A progression of exactly 1 walks past every item; the last one with
        // any size is the end of the book.
        let last = weights.lastIndex { $0 > 0 } ?? package.spine.count - 1
        return (last, 1)
    }

    /// Extracts the embedded narration and hooks the audio clock to the page.
    ///
    /// Only runs when the timeline is non-empty, so a book the server reports as
    /// ALIGNED but which carries no overlays simply reads as a plain ebook
    /// rather than showing a player that can never play anything.
    private func prepareNarration(package: EPUBPackage, generation: Int) async throws {
        guard let timeline, !timeline.isEmpty else {
            IssaLog.info("narration unavailable", [
                "book": book.title, "reason": "emptyTimeline",
            ])
            return
        }
        if let hook = whilePreparingNarration {
            whilePreparingNarration = nil
            await hook()
        }
        try checkStillOpening(generation)
        // Off the main actor: this inflates every audio track in the book and
        // writes it to disk, which for a long readaloud is hundreds of
        // megabytes through the deflater — and it ran on the main actor, so
        // the whole app froze for the duration on every open. Checked for
        // cancellation on the way back, since a layout pass may have replaced
        // this open while the extraction ran.
        let bookID = book.uuid
        // Held rather than awaited anonymously: see `narrationExtraction`. The
        // extraction reads its *own* task's cancellation between chunks — the
        // default `AudioExtraction.extractAudio` documents — so cancelling this
        // handle is what stops it, and nothing else can.
        // A local book's narration goes in its own folder, so removing the
        // book — one folder — takes it, and no sweep of `Audio/` can.
        let directory: URL? = if case let .local(files) = source { files.narration } else { nil }
        let extraction = Task.detached(priority: .userInitiated) {
            try? AudioExtraction.extractAudio(
                from: package, timeline: timeline, bookID: bookID, into: directory)
        }
        narrationExtraction.hold(extraction)
        let files = await extraction.value
        narrationExtraction.release(extraction)
        try checkStillOpening(generation)
        guard let files, !files.isEmpty else {
            // A book whose play button never appears, with no reason given, is
            // indistinguishable from one that was never aligned.
            IssaLog.warning("narration unavailable", [
                "book": book.title, "reason": "audioExtractionFailed",
                "entries": String(timeline.entries.count),
            ])
            return
        }
        let resolved = timeline.filesNeedingLength.isEmpty
            ? timeline
            : try await measuredTimeline(timeline, package: package, files: files, generation: generation)

        attachNarration(timeline: resolved, audioFiles: files)
    }

    /// The timeline again, with the real length of every file whose last
    /// clip states no end.
    ///
    /// Such a clip runs "to the end of the media", and nothing in the book says
    /// where that is. Left at its placeholder, a local read-along aligned one
    /// clip per chapter file had a book clock of a few milliseconds a file: the
    /// scrubber and the lock screen meaningless, a thirty-second skip landing
    /// in the last chapter and saving it as a place the reader had chosen.
    ///
    /// Each file is measured once, off the main actor, and the answers are
    /// kept beside the narration — `Local/<uuid>/Audio/` for a book from the
    /// reader's files — where `open` reads them back next time and where
    /// removing the book takes them. Only the files that need it: a book a
    /// server aligned states every end and never gets here.
    private func measuredTimeline(
        _ timeline: SMILTimeline, package: EPUBPackage, files: [String: URL], generation: Int,
    ) async throws -> SMILTimeline {
        let directory = narrationDirectory
        let cached = ChunkDurations.load(fromDirectory: directory)
        let wanted = files.filter { timeline.filesNeedingLength.contains($0.key) }
        let measured = await ChunkDurations.measure(wanted, cached: cached)
        try checkStillOpening(generation)
        if measured.count > cached.count {
            do {
                try ChunkDurations.save(measured, toDirectory: directory)
            } catch {
                IssaLog.failure("save narration lengths", error, ["book": book.title])
            }
        }
        let resolved = await Task.detached(priority: .userInitiated) {
            SMILParser.timeline(for: package, fileDurations: measured)
        }.value
        try checkStillOpening(generation)
        IssaLog.info("narration lengths measured", [
            "book": book.title, "files": String(wanted.count),
            "before": String(format: "%.3f", timeline.totalDuration),
            "after": String(format: "%.3f", resolved.totalDuration),
        ])
        return resolved
    }

    /// Revokes an extraction that is still writing this book's narration.
    ///
    /// Called by whatever is about to delete those files. Without it the
    /// deletion blocks the main actor until the extraction finishes — see
    /// `narrationExtraction` — and then the extraction puts back what was
    /// deleted, because it re-creates the directory on its way through.
    ///
    /// Safe to call when nothing is extracting, which is almost always: a
    /// cancelled `nil` task is a no-op, and the extraction only exists for the
    /// few seconds of a cold open.
    func cancelNarrationExtraction() {
        narrationExtraction.cancel()
    }

    /// Builds the narration engine over an already-extracted set of audio files
    /// and wires it to the page.
    ///
    /// Split out of `prepareNarration` at the one seam that matters: everything
    /// above it needs a downloaded book and hundreds of megabytes through the
    /// deflater, and everything below it is the wiring the reader's behaviour
    /// actually depends on. A test that wants a model whose narration is hooked
    /// up hands over the fixture's files and gets exactly the coordinator
    /// production builds, rather than a second, kinder one that proves nothing.
    func attachNarration(timeline: SMILTimeline, audioFiles: [String: URL]) {
        // Set here rather than left to the caller: this is the timeline the
        // coordinator is built over, and the two disagreeing is how a highlight
        // ends up pointing at a sentence the page cannot find.
        self.timeline = timeline
        // Whatever this replaces is silenced and cut loose first. Two opens
        // racing used to leave two coordinators alive for one book, the first
        // still talking — Now Playing kept it, and stopping narration reached
        // only the second.
        if let previous = readalong {
            previous.player.pause()
            previous.player.removeRateObservers()
            previous.onFragmentChange = nil
            previous.onChapterChange = nil
            previous.onSeek = nil
        }
        let coordinator = ReadalongCoordinator(timeline: timeline, audioFiles: audioFiles)
        pendingNarrationMemo = nil
        // The saved rate is otherwise written to preferences and never applied,
        // so every book starts at 1x however the reader left it.
        coordinator.player.rate = Float(preferredRate)
        // And this book's level, for the same reason: the coordinator is built
        // here and nothing else would tell it, so a trimmed book would open at
        // the recorded level until the reader touched the slider again.
        coordinator.player.gain = VolumeTrim.gain(preferredVolumeTrim)
        coordinator.onFragmentChange = { [weak self, weak coordinator] fragment in
            guard let self else { return }
            // The document the id belongs to, which the hook does not carry:
            // the coordinator has already moved `activeEntry` onto it.
            let document = coordinator?.activeEntry?.textHref
            narratedFragment = fragment
            narratedDocument = document
            voiceReachedScreen()
            // Keep the narrated sentence on screen. If it is already visible,
            // do not fight the reader by turning the page underneath them.
            //
            // Only in its own chapter. Ids are unique per document, and looked
            // up bare, a sentence in chapter one turned chapter two's page to
            // the sentence of the same number — and at every chapter boundary
            // the new chapter's first sentence turned the old one's page before
            // the new chapter had loaded.
            //
            // And only while the page is following at all: see `voiceMovesPage`.
            var moved = false
            if style.followNarration, voiceMovesPage, !readsWithoutVoice, let layout, document == currentSpineHref,
               let page = layout.page(containingFragment: fragment),
               !isShown(fragment: fragment, on: page) {
                land(on: page.index, at: layout.fragmentRange(for: fragment)?.location, because: .narration)
                moved = true
            }
            // Narration arriving somewhere is not the reader choosing to be
            // there, so a write derived from it may not overwrite a good
            // position with a wildly different one.
            //
            // But only when it actually arrived somewhere. This used to be
            // unconditional, so a sentence boundary that merely repainted the
            // highlight — the common case, and every case with "follow
            // narration" off — relabelled the reader's *own* page `.derived`.
            // The debounced save then wrote their page turn under a
            // classification the guard is entitled to refuse.
            //
            // A seek lands here too, and is then relabelled by `onSeek`, which
            // the coordinator fires *after* the move it announces. The save is
            // debounced and reads the label when it runs, so the later word
            // wins. There used to be a one-shot latch armed by `onSeek` and
            // consumed here; a seek that moved nothing left it armed, and it
            // then laundered the next genuine drift into a chosen position.
            //
            // The same while the voice's sentence is the reader's place and the
            // page is not: that is what is saved then, and it has just moved.
            if moved || (pageIsAway && voiceHasCarriedOn) {
                positionOrigin = .derived
            }
            // Listening moves the position as surely as turning pages does;
            // without this an hour of narration is lost on every other device.
            scheduleSave()
        }
        coordinator.onChapterChange = { [weak self] href in
            guard let self else { return }
            // `onFragmentChange` fires first, so this is already the sentence
            // that crossed the boundary. Loading without it took `pageIndex = 0`
            // and saved the top of the chapter over the line being spoken — on
            // every chapter boundary, every session.
            let fragment = narratedFragment
            Task { [weak self] in
                // Asked here and not as the hook fires, because the reader can
                // look away in between. `followNarration` itself does not ask:
                // Play and a cue go through it too, and those are the reader's.
                // A page in the reader's hand is taken there when it is let go
                // of: see `readerScrollSettled`.
                guard let self, voiceMovesPage, !readsWithoutVoice, !scrollIsHeld else { return }
                await followNarration(toDocument: href, fragment: fragment)
            }
        }
        coordinator.onSeek = { [weak self] in
            guard let self else { return }
            positionOrigin = .chosen
            // Announced once the voice has moved, so if the page was not
            // following it then, it has yet to go there. Every way of naming a
            // place to the voice comes through here: a skip in the footer or on
            // the lock screen, the player's bar, a sentence tapped.
            guard !voiceMovesPage || readsWithoutVoice else { return releasePage() }
            Task { [weak self] in await self?.bringPageToVoice(origin: .chosen, named: true) }
        }
        // Failures nobody is waiting on: the audio stopping a second after a
        // press had already returned, the watchdog giving up, a file dying
        // mid-play. They used to be silent; the button went back to Play, or
        // worse stayed on Pause, and nothing said why.
        coordinator.player.onStartFailure = { [weak self, weak coordinator] failure in
            guard let self, let coordinator, readalong === coordinator else { return }
            narrationStartFailureChanged(failure)
        }
        readalong = coordinator
        // The screen reports visibility as it appears, which is before the
        // book has opened and this coordinator exists; the clock it asked for
        // is applied now that there is a player to run it on.
        coordinator.player.setHighFrequencyUpdates(isReaderVisible)
        onNarrationReady?(coordinator)
    }

    /// Starts narration at the sentence under a point on the page.
    ///
    /// Returns whether it found one, so the caller can fall back to turning the
    /// page: a tap in the margin, on a heading, or on an illustration has to
    /// keep doing what a tap always did.
    @discardableResult
    ///
    /// - Parameter facing: the point is on the right page of a spread.
    public func playSentence(at point: CGPoint, facing: Bool = false) async -> Bool {
        if !isVisiting { positionOrigin = .chosen }
        guard let readalong, let layout, let page = page(facing: facing) else {
            IssaLog.warning("tap to play refused", ["why": "noReadalongOrPage"])
            return false
        }
        // Ask only for ids the narration actually knows. Element ids are not
        // all sentences — headings, page anchors and a publisher's own
        // paragraph wrappers carry them too, and which of those exist depends
        // entirely on who made the book. Filtering here rather than rejecting
        // afterwards means a wrapper can never shadow the sentence inside it,
        // and a tap in the space a sentence does not own still finds the
        // nearest one on the page.
        guard let fragment = layout.fragmentID(at: point, on: page, matching: { id in
            narratedEntry(forFragment: id) != nil
        }) else {
            IssaLog.warning("tap to play found nothing", [
                "book": book.uuid, "chapter": String(chapterIndex), "page": String(pageIndex),
                "x": String(format: "%.1f", point.x), "y": String(format: "%.1f", point.y),
            ])
            return false
        }
        // By id only: no title and no words from the book.
        IssaLog.info("sentence tapped", [
            "book": book.uuid, "chapter": String(chapterIndex), "page": String(pageIndex),
            "fragment": fragment,
        ])
        // seek(toFragment:) starts playback, which is the point: tapping a
        // sentence in a paused book should begin reading it aloud, not merely
        // move the playhead somewhere the reader cannot hear.
        await seekNarration(readalong, toFragment: fragment)
        return true
    }

    /// The narration of an element id in the chapter on screen — that
    /// chapter's own, never another chapter's that happens to use the id.
    ///
    /// Every route from the page into narration resolves through here or
    /// `seekNarration`. Ids are unique per document, not per book: only
    /// Storyteller's aligner happens to prefix them with the chapter, and a
    /// book that numbers its sentences afresh in every chapter had a tap in
    /// chapter twelve play chapter one — and turn the page there — while the
    /// play button, asking about the visible page, measured chapter one's
    /// sentence as most of a book away and refused to start at all.
    private func narratedEntry(forFragment fragmentID: String) -> SMILEntry? {
        guard let timeline, let href = currentSpineHref else { return nil }
        return timeline.exactEntry(forFragment: fragmentID, inDocument: href)
    }

    /// Plays from an element id in the chapter on screen; see `narratedEntry`.
    private func seekNarration(_ readalong: ReadalongCoordinator, toFragment fragmentID: String) async {
        guard let href = currentSpineHref else { return }
        await readalong.seek(toFragment: fragmentID, inDocument: href)
    }

    /// Highlights the whole of the current page.
    ///
    /// A selection is made by holding and dragging, which VoiceOver consumes,
    /// so without this the highlight feature does not exist for anyone using
    /// it. The page is the unit that a reader there can actually refer to.
    @discardableResult
    public func annotatePage(tint: Annotation.Tint) -> Annotation? {
        guard let page = currentPage else { return nil }
        selection = page.characterRange
        defer { clearSelection() }
        return annotate(kind: .highlight, tint: tint)
    }

    /// Starts narration at the first narrated sentence on this page.
    public func playFirstSentenceOnPage() async {
        guard let readalong, let fragment = firstFragmentOnCurrentPage() else { return }
        await seekNarration(readalong, toFragment: fragment)
    }

    /// Plays the narration for whatever is selected.
    public func playSelection() async {
        if !isVisiting { positionOrigin = .chosen }
        guard let selection, let layout, let readalong else { return }
        // The bound `selectedText` and `annotate` both carry, and this one did
        // not. `attribute(at:)` raises NSRangeException — an Objective-C
        // exception Swift cannot catch, so the process goes down — and the
        // index is reachable: `annotatePage` assigns `page.characterRange`
        // verbatim, `computePages` can emit a synthetic trailing page at
        // {totalLength, 0}, and narration crossing into a shorter chapter swaps
        // the layout synchronously while `clearSelectionIfStale` only runs on
        // the next view update.
        let text = layout.attributedText
        guard selection.location >= 0, selection.location < text.length else { return }
        let fragment = text
            .attribute(.issaFragmentID, at: selection.location, effectiveRange: nil) as? String
        guard let fragment, narratedEntry(forFragment: fragment) != nil else { return }
        await seekNarration(readalong, toFragment: fragment)
    }

    /// Starts narration from whatever the reader is currently looking at.
    ///
    /// Scans forward for the first narrated fragment on the page rather than
    /// reading only the first character: a page often opens mid-paragraph, or on
    /// a heading that carries no media overlay at all.
    /// How far narration may begin from where the reader actually is.
    ///
    /// The fallback this replaced was the first sentence of the whole
    /// audiobook, which on a part-read novel is most of the book away. Every
    /// legitimate resolution is a page or two out; nothing honest is a tenth of
    /// a book out.
    static let narrationProximityLimit = 0.10

    /// Where a narration entry sits, in the same byte-weighted spine
    /// coordinates as `bookProgress`, so the proximity check compares like
    /// with like. Audio time within the entry's own document stands in for
    /// text position within it — approximate, but well inside a threshold of
    /// a tenth of the book.
    private static func spineProgress(
        of entry: SMILEntry, in package: EPUBPackage, timeline: SMILTimeline,
    ) -> Double? {
        guard let index = package.spine.firstIndex(where: { $0.href == entry.textHref })
        else { return nil }
        return package.bookProgress(
            spineIndex: index, within: chapterProgress(of: entry, timeline: timeline))
    }

    /// How far through its own document an entry is, by the audio.
    static func chapterProgress(of entry: SMILEntry, timeline: SMILTimeline) -> Double {
        guard let span = timeline.span(ofDocumentContaining: entry),
              let time = timeline.bookTime(forFragment: entry.fragmentID, inDocument: entry.textHref),
              span.duration > 0
        else { return 0 }
        return ((time - span.start) / span.duration).asProgression ?? 0
    }

    /// Where narration should begin for a reader who is here.
    ///
    /// Every rung is anchored to the chapter the reader is in, and the last one
    /// still only looks *forward* through the spine. There is deliberately no
    /// rung that can reach the start of the book from the middle of it.
    ///
    /// Internal so a test can ask it where play would begin without playing.
    func narrationStart() -> (entry: SMILEntry, via: String)? {
        guard let timeline, let package, package.spine.indices.contains(chapterIndex) else { return nil }
        let href = package.spine[chapterIndex].href

        // 0. Where the voice was when the book was last put down, while that
        //    sentence is on the page on screen — a book quit mid-narration,
        //    reopened on the page it was saved on. Off this page it is a place
        //    the reader has read on from, and the rungs below decide.
        if let entry = quitSentenceOnVisiblePage {
            return (entry, "quitPoint")
        }
        // 1. What the reader can see, or the next narrated sentence after it in
        //    this chapter: a page often opens on a heading or a plate carrying
        //    no overlay of its own while the prose beneath it is narrated. The
        //    rest of the chapter, not two pages of it: the proximity check
        //    below is this rung's bound, and it is the better one here because
        //    it is measured in the book's own progress rather than in
        //    characters.
        if let layout, let page = currentPage,
           let rest = NarrationReach.restOfChapter(
               fromPageTop: page.characterRange.location,
               inTextOfLength: layout.attributedText.length,
           ),
           let fragment = firstNarratedFragment(in: rest, carriedOver: true),
           let entry = timeline.exactEntry(forFragment: fragment, inDocument: href) {
            return (entry, "page")
        }
        // 2. The sentence the stored position named. An exact audio anchor, and
        //    the only rung that resolves when a chapter's ids never reached
        //    `fragmentRanges` — the case rung 1 structurally cannot see. Held to
        //    this chapter so a stale locator cannot move the reader out of it.
        if let sentence = restoredSentenceID,
           let entry = timeline.exactEntry(forFragment: sentence, inDocument: href) {
            return (entry, "restored")
        }
        // 3. The nearest narration at or after this chapter. On a fully aligned
        //    book that is the top of this chapter; on a partly aligned one, the
        //    first chapter ahead that has any. Never behind.
        if let entry = timeline.firstEntry(inAnyOf: package.spine[chapterIndex...].map(\.href)) {
            return (entry, entry.textHref == href ? "chapter" : "ahead")
        }
        return nil
    }

    /// What `narrationStart()` found and how far it is from the reader, before
    /// anyone has decided whether that is near enough.
    ///
    /// The decision and the logging used to be one function, which is how the
    /// player sheet — asking where Play would begin, with nobody having pressed
    /// it — came to write Play's refusals into the diagnostics log. This is the
    /// decision alone: pure, and the same one for both askers.
    struct NarrationStartCandidate {
        let entry: SMILEntry
        /// The rung of `narrationStart()` that found it.
        let via: String
        /// How far it is from the reader, in `bookProgress`'s coordinates; nil
        /// when the sentence's chapter is not in the spine, so there is
        /// nothing to measure against.
        let distance: Double?
        /// Where the entry sits in those coordinates, for the log.
        let at: Double?

        /// Whether Play may begin here. A sentence with no distance is
        /// allowed, as it always was: there is nothing to refuse it by.
        let isNear: Bool
    }

    /// Where narration would begin and how far that is from the reader,
    /// whether or not it is near enough: `narrationStart()` measured against
    /// `narrationProximityLimit`, and nothing logged.
    ///
    /// - Returns: nil when there is no start at all.
    func narrationStartCandidate() -> NarrationStartCandidate? {
        guard let timeline, let package, let (entry, via) = narrationStart() else { return nil }
        // The proximity check, which is the actual fix. Refusing is right:
        // the alternative on the way in was a position, which plays, and which
        // is written to the server within two seconds.
        //
        // Measured in the same coordinates as `bookProgress` — byte-weighted
        // spine progress — not as a fraction of narrated audio time. On a
        // partly aligned book the two denominators disagree by exactly the
        // unaligned part, so a candidate on the reader's own page measured as
        // most of a book away and the play button was permanently dead.
        let at = Self.spineProgress(of: entry, in: package, timeline: timeline)
        let distance = at.map { abs($0 - bookProgress) }
        return NarrationStartCandidate(
            entry: entry, via: via, distance: distance, at: at,
            isNear: distance.map { $0 <= Self.narrationProximityLimit } ?? true,
        )
    }

    /// Where narration would begin, if it is near enough to the reader to be
    /// allowed to: `narrationStartCandidate()` held to `narrationProximityLimit`.
    ///
    /// One decision, because it is asked two ways. Pressing play asks it to
    /// begin there, and the player sheet asks it before anything has played, to
    /// draw the place Play would begin rather than the start of the book. They
    /// must not disagree: a sheet showing a position Play then refuses, or
    /// starts somewhere else, would be wrong in the one way it exists to avoid.
    ///
    /// Logs its refusals, as it always has, so a play that does nothing says
    /// why. The sheet does not ask this: it asks `narrationStartCandidate()`,
    /// which is the same decision without the log, because nobody pressed Play
    /// and a refusal that never happened does not belong in the diagnostics a
    /// reader exports.
    ///
    /// - Returns: the sentence, the rung of `narrationStart()` that found it,
    ///   and how far it is from the reader (nil when the sentence's chapter is
    ///   not in the spine, so there is nothing to measure against). Nil when
    ///   there is no start, or the only one is too far away.
    func narrationStartIfNear() -> (entry: SMILEntry, via: String, distance: Double?)? {
        guard let timeline, package != nil else { return nil }
        guard let candidate = narrationStartCandidate() else {
            IssaLog.warning("narration has nowhere to start", [
                "book": book.title, "chapter": String(chapterIndex),
                "page": String(pageIndex), "entries": String(timeline.entries.count),
            ])
            return nil
        }
        guard candidate.isNear else {
            IssaLog.warning("narration would start too far away", [
                "book": book.title, "via": candidate.via, "chapter": String(chapterIndex),
                "distance": String(format: "%.4f", candidate.distance ?? -1),
                "reader": String(format: "%.4f", bookProgress),
                "candidate": String(format: "%.4f", candidate.at ?? -1),
            ])
            return nil
        }
        return (candidate.entry, candidate.via, candidate.distance)
    }

    /// Where the player sheet should draw a read-along nobody has started, so
    /// that it shows the place Play would begin and not the start of the book.
    ///
    /// Nil once the narration has a sentence of its own — the coordinator's
    /// numbers are the truth from then on — for a book with no narration, and
    /// when there is no narration at or ahead of the reader at all. Until then
    /// it is the sentence `narrationStartCandidate()` picks, read through
    /// `ReadalongCoordinator.readout(at:)` so that it is the position and
    /// chapter span the coordinator publishes the moment Play puts the voice
    /// there.
    ///
    /// When that sentence is too far away for Play to begin from, it is still
    /// what is drawn — on the narrated audio's clock, which is the only clock
    /// the sheet's bar has — but `playable` is false, so the sheet can say Play
    /// will not go there. The reader's own `bookProgress` used to stand in, and
    /// it is byte-weighted spine progress: drawn on the audio's bar it put the
    /// thumb, both times and the percentage in the wrong place, for a Play that
    /// then did nothing.
    ///
    /// Display only. Nothing is loaded, cued, highlighted or saved: cueing the
    /// player to read these numbers off it left a sentence behind, so a reader
    /// who closed the sheet and read on found Play resuming pages back. And
    /// nothing is logged, for the reason `narrationStartCandidate()` is not
    /// `narrationStartIfNear()`.
    ///
    /// Computed, so it cannot go stale behind a page turn or a stop, and
    /// memoised per page, because working out where narration starts walks the
    /// chapter's fragments and the sheet reads this on every redraw. Reading it
    /// registers the page, the layout and the coordinator's sentence with
    /// whoever is observing, which is what lets the sheet follow a Play press
    /// from this state to the coordinator's.
    public var pendingNarrationStart: PendingNarrationStart? {
        guard let readalong, readalong.activeEntry == nil else { return nil }
        let page = pageKey
        if let memo = pendingNarrationMemo, memo.page == page, memo.generation == narrationGeneration {
            return memo.start
        }
        let start = narrationStartCandidate().map { candidate in
            let readout = readalong.readout(at: candidate.entry)
            return PendingNarrationStart(
                bookProgress: readout.bookProgress, chapterSpan: readout.chapterSpan,
                entry: candidate.entry, playable: candidate.isNear,
            )
        }
        pendingNarrationMemo = (page, narrationGeneration, start)
        return start
    }

    public func startNarration() async {
        guard let readalong else { return }
        let generation = narrationGeneration
        guard let (entry, via, distance) = narrationStartIfNear() else { return }
        IssaLog.info("narration start", [
            "book": book.title, "via": via, "chapter": String(chapterIndex),
            "page": String(pageIndex), "fragment": entry.fragmentID,
            "distance": String(format: "%.4f", distance ?? -1),
        ])
        // The reader has asked to hear this page, so it is their place now,
        // and the voice turns it: a visit to it is over. Before the voice
        // starts, which announces its first sentence as it does; and undone if
        // it will not, since then nothing has been chosen.
        let away = (suspended: followSuspended, visit: visit, kept: placeKept,
                    voice: voiceWhenKept, words: wordsLeft)
        releasePage()
        // `play(from:)`, not `seek(toFragment:)`: a seek is the reader naming a
        // place, and pressing play is not. Keeping this on the derived side of
        // the line is what leaves the position guard armed.
        guard await readalong.play(from: entry) else {
            if away.visit != nil || away.suspended {
                followSuspended = away.suspended
                (visit, placeKept, voiceWhenKept, wordsLeft) = (away.visit, away.kept, away.voice, away.words)
                // It announced its first sentence before the file would not
                // open. Left on it, the next Play would go to this page again,
                // from wherever the reader had gone back to.
                readalong.clearPosition()
                narratedFragment = nil
                narratedDocument = nil
            }
            // Not a file that would not play when a stop landed while it was
            // opening: the coordinator declined to finish the move the stop
            // overtook, and the reader has just asked for that. Nothing to say,
            // and — by returning — nowhere to turn the page to.
            if generation == narrationGeneration { narrationWouldNotPlay(entry.audioHref, .wouldNotOpen) }
            return
        }
        // Belt and braces, and idempotent: `followNarration` returns
        // immediately when the chapter is already loaded. `move(to:)` now
        // announces the boundary itself, so this no longer carries the case
        // alone — it used to be the only compensation for a coordinator that
        // could not see a document change it had caused, and that was true for
        // the play path only, leaving every seek uncovered.
        await followNarration(toDocument: entry.textHref, fragment: entry.fragmentID)
    }

    /// Puts the voice on the sentence at a chosen book position, without
    /// playing, and turns the page to it.
    ///
    /// For the player sheet before narration has started, whose slider and skip
    /// buttons name a place while the coordinator holds none. The coordinator
    /// announces a chapter change only when it is moving *from* a sentence in
    /// another document, and from nothing it announces none — so a cue into
    /// another chapter moved the voice and left the page where it was, the gap
    /// `startNarration` closes for Play by following explicitly. This does the
    /// same, after a seek of the kind the scrubber makes: the reader naming a
    /// place, which `onSeek` records.
    ///
    /// Within the chapter it is on, the page is turned by the fragment change
    /// the seek announces, under the reader's follow setting. `followNarration`
    /// is the chapter-crossing half, and — as for `startNarration` and the
    /// coordinator's own chapter hook — it does not consult that setting: a
    /// sheet that has moved the voice into another chapter has to show the
    /// reader where it went.
    ///
    /// The chapter it loads is the reader's choice, as the seek was. `onSeek`
    /// marks the position `.chosen` when the seek lands, and the follow used to
    /// relabel it `.derived` straight after, as for a chapter the voice crossed
    /// into. A move back past `PositionGuard`'s tolerance was then refused on
    /// save, and the place the reader had scrubbed away from stayed stored.
    ///
    /// - Parameter progress: a fraction of the whole narrated book, as
    ///   `ReadalongCoordinator.seek(toBookProgress:)` takes it.
    public func cueNarration(toBookProgress progress: Double) async {
        guard let readalong else { return }
        await readalong.seek(toBookProgress: progress)
        guard let entry = readalong.activeEntry else { return }
        await followNarration(toDocument: entry.textHref, fragment: entry.fragmentID, origin: .chosen)
    }

    /// Puts narration back to the state of a book just opened: no sentence lit,
    /// none the voice is on, nothing playing.
    ///
    /// After listening, the last sentence stays lit and the coordinator stays on
    /// it while the reader reads on, so Play resumes pages back there — and,
    /// following the narration, turns the page back to it. This forgets that
    /// place, so the next Play begins from the page, as it does on a book nobody
    /// has played, and the sheet draws that.
    ///
    /// The reader's place is not part of what is forgotten, and nothing here
    /// writes: not `positionOrigin`, not the saved position, not the stored audio
    /// anchor. The position is the page the reader is on and is exactly what it
    /// was; the anchor is where the voice last was and stays a record of it
    /// until narration moves it. `restoredSentenceID` stays too — it is the
    /// stored position's sentence and only a rung `narrationStart()` falls to
    /// after the page has none.
    ///
    /// `quitAnchor` goes. It is where the voice was when the book was last put
    /// down, and it outranks the page: left in place, the first Play after a
    /// stop would start there again.
    ///
    /// Bumps the generation first, so a start still opening its audio is
    /// already overtaken by the time the coordinator is emptied beneath it.
    public func clearNarration() {
        narrationGeneration += 1
        keepVoicesPlaceBeforeClearing()
        readalong?.clearPosition()
        narratedFragment = nil
        narratedDocument = nil
        quitAnchor = nil
    }

    /// Turns the book to the page a narrated fragment is on, loading its chapter.
    ///
    /// - Parameters:
    ///   - origin: `.derived` for a chapter the voice crossed into; `.chosen`
    ///     when the reader named the place, as a cue does.
    ///   - reason: `.returnToVoice` when it is the reader who has come back to
    ///     the voice, and not the voice that has gone on.
    private func followNarration(
        toDocument href: String, fragment: String?, origin: PositionOrigin = .derived,
        because reason: PageMove = .narration,
    ) async {
        guard let package,
              let index = package.spine.firstIndex(where: { $0.href == href }),
              index != chapterIndex else { return }
        let anchor = fragment.map {
            ReadiumLocator(
                href: href, type: "application/xhtml+xml",
                locations: .init(fragments: [$0]),
            )
        }
        guard await loadChapter(index, restoring: anchor, because: reason) else { return }
        // By default a chapter the voice crossed into, not one the reader
        // picked. The fragment change that precedes this cannot classify it —
        // the sentence belongs to the *next* document, so it never resolves in
        // the layout still on screen and the move looked like nobody's.
        positionOrigin = origin
        IssaLog.info("narration crossed chapter", [
            "book": book.title, "to": String(index),
            "fragment": fragment ?? "none", "page": String(pageIndex),
        ])
    }

    /// Turns the book to the page being spoken, wherever that has got to.
    ///
    /// Called when a reader comes back to a book that carried on playing while
    /// they were somewhere else in the app. Unconditional about the setting,
    /// unlike the page-following in `onFragmentChange`: `followNarration`
    /// governs whether the page turns *under someone who is reading it*, and
    /// this is a fresh open. Landing on the page they left, an hour behind the
    /// voice, with nothing to say why, is the same lost place by a different
    /// route.
    ///
    /// But only when the voice did carry on: it is playing now, or the sentence
    /// it is on is not the one it was on when the reader left. A pause keeps
    /// its sentence, and the model of a paused book is kept while the reader
    /// is away — so a reader who paused, read on silently, went to the library
    /// and came back was turned back to the paused sentence with nothing said,
    /// and their next page turn saved that older place over the one they had
    /// reached.
    public func syncToNarration() async {
        guard let readalong, let entry = readalong.activeEntry,
              readalong.player.isPlaying || entry != entryWhenHidden,
              // The screen drew itself again while the reader was looking at
              // where a link led. They have not come back to the book: closing
              // it would have ended the visit.
              !isVisiting
        else { return }
        releasePage()
        await turnToNarration()
    }

    /// The sentence the voice was on when the reader screen last went away.
    ///
    /// Recorded by `setReaderVisible(false)` and read by `syncToNarration`,
    /// which is the question it answers: did the voice move while nobody was
    /// looking? Nothing draws it, so nothing observes it.
    @ObservationIgnored private var entryWhenHidden: SMILEntry?

    /// Puts the page on the sentence the voice is on.
    ///
    /// - Parameter origin: `.chosen` when the reader named that sentence.
    func turnToNarration(origin: PositionOrigin = .derived) async {
        guard let entry = readalong?.activeEntry else { return }
        await followNarration(
            toDocument: entry.textHref, fragment: entry.fragmentID, origin: origin, because: .returnToVoice)
        // `followNarration` returns early when the chapter is already loaded,
        // which is the common case — the page still has to move.
        //
        // In the voice's own chapter only: when that chapter would not load,
        // the one on screen is another, and the voice's id names a different
        // sentence there.
        guard entry.textHref == currentSpineHref, let layout,
              let page = layout.page(containingFragment: entry.fragmentID),
              !isShown(fragment: entry.fragmentID, on: page)
        else { return }
        land(on: page.index, at: layout.fragmentRange(for: entry.fragmentID)?.location,
             because: .returnToVoice)
        // Catching up with the voice is the textbook derived move, and it was
        // being written under whatever label the reader's last deliberate one
        // left behind — with the guard disarmed. It also has to be saved: an
        // hour of playing while the reader was elsewhere in the app moved the
        // position and told no one.
        positionOrigin = origin
        scheduleSave()
        IssaLog.info("returned to narration", [
            "book": book.title, "chapter": String(chapterIndex),
            "page": String(pageIndex), "fragment": entry.fragmentID,
        ])
    }

    /// Picks the book up at a sentence the other engine was on.
    ///
    /// The reader's half of the hand-off back from the car: `ListeningHandoff`
    /// has already turned the audiobook's anchor into a sentence, and this puts
    /// the narration and the page on it. `playing` carries the car's own state
    /// across, because a driver who parked mid-sentence expects the phone to
    /// carry on and one who pressed pause at the door expects a quiet room.
    ///
    /// Derived at every step, and never `seek(toFragment:)`. A seek means the
    /// reader named a place, which relabels the position `.chosen` and disarms
    /// the high-water guard — and this place was named by an audio clock, not
    /// by a person. `play(from:)` and `prepare(at:)` announce nothing, which is
    /// exactly the contract wanted here.
    ///
    /// `positionOrigin` is set explicitly rather than left to the page turn:
    /// that only labels the move when the page actually turned, and a hand-off
    /// that lands on the page already on screen would otherwise be saved under
    /// whatever the reader's last deliberate move left behind.
    ///
    /// The page is turned whether or not the voice is playing, and whether or
    /// not the sentence is the one the reader left it on: this is not the
    /// reader coming back to a voice that may have moved, which is what
    /// `syncToNarration` asks about, but a place handed over to be shown.
    ///
    /// - Returns: whether the narration reached the sentence. False when its
    ///   audio file is not on disk, in which case nothing moved and the caller
    ///   still has a car engine that knows where it is — or when the reader
    ///   stopped narration while the file was opening, which put it back.
    @discardableResult
    public func resumeNarration(at entry: SMILEntry, playing: Bool) async -> Bool {
        guard let readalong else { return false }
        let reached = playing
            ? await readalong.play(from: entry, because: .handOff)
            : await readalong.prepare(at: entry)
        guard reached else { return false }
        releasePage()
        positionOrigin = .derived
        await turnToNarration()
        return true
    }

    /// The sentence `quitAnchor` names, when it is on the page on screen.
    private var quitSentenceOnVisiblePage: SMILEntry? {
        guard let anchor = quitAnchor, let timeline, let package, let href = currentSpineHref,
              let layout, let page = currentPage,
              let placed = ListeningHandoff.place(anchor, in: package, timeline: timeline),
              placed.entry.textHref == href,
              layout.isFragment(placed.entry.fragmentID, on: page)
        else { return nil }
        return placed.entry
    }

    /// The first narrated fragment inside a stretch of the chapter's text.
    ///
    /// One scanner. There were three, alike but for the range they walked and
    /// whether a sentence carried over from before it counted — and the range
    /// was what was wrong with one of them, so it is now the caller's to name
    /// out loud at each site rather than a flag buried in here.
    ///
    /// The range is checked against the text it is walked over. `page`
    /// character ranges reach this from several directions, `enumerateAttribute`
    /// raises `NSRangeException` — an Objective-C exception Swift cannot catch,
    /// so the process goes down — and `computePages` can emit a synthetic
    /// trailing page at `{totalLength, 0}`. `playSelection` guards the same way,
    /// for the same reason.
    ///
    /// - Parameter carriedOver: whether a fragment that *began* before `range`
    ///   counts. `false` is what a page turn wants: the sentence a page opens
    ///   with is usually one carried over from the page before, and seeking to
    ///   it would turn the page straight back. A fragment whose own extent
    ///   cannot be resolved is skipped rather than assumed to begin here.
    private func firstNarratedFragment(in range: NSRange, carriedOver: Bool) -> String? {
        guard let layout, timeline != nil else { return nil }
        let text = layout.attributedText
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= text.length
        else { return nil }
        var found: String?
        text.enumerateAttribute(.issaFragmentID, in: range) { value, _, stop in
            guard let id = value as? String, narratedEntry(forFragment: id) != nil
            else { return }
            if !carriedOver {
                guard let whole = layout.fragmentRange(for: id), whole.location >= range.location
                else { return }
            }
            found = id
            stop.pointee = true
        }
        return found
    }

    /// The first media-overlay fragment appearing on the current page.
    func firstFragmentOnCurrentPage() -> String? {
        guard let page = currentPage else { return nil }
        return firstNarratedFragment(in: page.characterRange, carriedOver: true)
    }

    /// The first narrated sentence that *begins* on a page.
    ///
    /// Not the first one the page shows: that is usually a sentence carried
    /// over from the page before, and seeking to it would turn the page
    /// straight back. The television has no scrubber, so a page turn is the
    /// only way to move the voice, and it has to land forwards.
    ///
    /// Falls back to the next narrated sentence starting anywhere *after* the
    /// page's top when nothing begins on the page itself — one long sentence
    /// covering the whole page, or a page of heading and plate — and stops at
    /// `NarrationReach`, which is where the fallback's honesty runs out. It used
    /// to run to the end of the chapter.
    func firstNarratedFragment(beginningOn page: RenderedPage) -> String? {
        guard let layout, timeline != nil else { return nil }
        if let id = layout.firstFragment(
            beginningOn: page, matching: { narratedEntry(forFragment: $0) != nil },
        ) { return id }

        guard let reach = NarrationReach.range(
            fromPageTop: page.characterRange.location,
            pageLength: page.characterRange.length,
            inTextOfLength: layout.attributedText.length,
        ) else { return nil }
        return firstNarratedFragment(in: reach, carriedOver: false)
    }

    /// Whether the voice is speaking a sentence on a page being shown: either
    /// page of a spread.
    private var narrationIsOnVisiblePage: Bool {
        guard let layout, let href = currentSpineHref else { return false }
        return shownPages.contains { narrationIsOn(page: $0, of: layout, inDocument: href) }
    }

    /// Whether the sentence the voice is on — playing or paused — is on a given
    /// page of a given chapter.
    ///
    /// Taking the page rather than reading `pageIndex`, because `saveProgress`
    /// asks about the page it captured before it suspends, and the reader may
    /// have turned it since.
    private func narrationIsOn(page: RenderedPage, of layout: ChapterLayout, inDocument href: String) -> Bool {
        guard let entry = readalong?.activeEntry, entry.textHref == href else { return false }
        return layout.isFragment(entry.fragmentID, on: page)
    }

    /// The sentence a playing voice moves to after a turn: the first that
    /// begins on the page now on screen, or nil when nothing is playing or the
    /// page has no narration.
    ///
    /// The television's page turn, and VoiceOver's, take the voice with them;
    /// the phone's tap does not. A phone can afford to let narration carry on
    /// where it was and snap the page back at the next sentence, because a
    /// reader who wanted the audio moved has a scrubber and a sentence to tap.
    /// A remote has neither, so there the page *is* the scrubber — and a
    /// reader using VoiceOver has neither either, since selection is a long
    /// press and a drag, which VoiceOver consumes.
    ///
    /// A paused book turns silently: pressing right on a paused book is
    /// reading ahead, not asking to be read to. And so do the pages where a
    /// link led, which the reader is looking at while the voice reads them
    /// their own.
    func narrationTargetOnVisiblePage() -> String? {
        guard isPlaying, !isVisiting, let page = currentPage else { return nil }
        return firstNarratedFragment(beginningOn: page)
    }

    /// Moves the voice to a sentence chosen by `narrationTargetOnVisiblePage()`.
    func carryNarration(to fragment: String) async {
        guard let readalong else { return }
        await seekNarration(readalong, toFragment: fragment)
    }

    /// Play/pause for a page the reader may have turned away from the voice.
    ///
    /// Pressing play should read what is on screen. After a few silent page
    /// turns the voice is somewhere else entirely, and resuming it would start
    /// talking about a page nobody is looking at — so a paused book whose voice
    /// is off-page begins at the first sentence on the visible page instead.
    /// Everything else is the ordinary toggle.
    public func playFromVisiblePage() async {
        guard let readalong else { return }
        // A first press on a book reopened where its voice stopped starts
        // there, as the play button does — see `quitAnchor`.
        if readalong.activeEntry == nil, quitSentenceOnVisiblePage != nil {
            await startNarration()
            return
        }
        guard !readalong.player.isPlaying, !narrationIsOnVisiblePage,
              let page = currentPage,
              let fragment = firstNarratedFragment(beginningOn: page)
        else {
            await togglePlayback()
            return
        }
        // `seek(toFragment:)` starts playback, which is what was asked for.
        await seekNarration(readalong, toFragment: fragment)
    }

    public func togglePlayback() async {
        guard let readalong else { return }
        if readalong.player.isPlaying {
            IssaLog.info("narration paused", [
                "book": book.title, "chapter": String(chapterIndex),
                "fragment": narratedFragment ?? "none",
            ])
            readalong.player.pause()
        } else if readalong.activeEntry == nil {
            await startNarration()
        } else {
            let failuresBefore = readalong.player.startFailureSerial
            guard await !readalong.resume() else {
                // Heard from where the voice stopped, and shown there, if the
                // reader was looking at something else.
                await bringPageToVoice(origin: .derived, named: false)
                return
            }
            // `resume` reopens a file that would not play rather than pressing
            // play over it, and says when it still will not. A failure the
            // player recorded during this press has already been said, through
            // `onStartFailure`; one left over from an earlier press is not this
            // press's, and a press that was simply declined says nothing.
            guard readalong.player.startFailureSerial == failuresBefore else { return }
            if readalong.player.itemHasFailed {
                narrationWouldNotPlay(readalong.activeEntry?.audioHref, .wouldNotOpen)
            }
        }
    }

    /// What the reader is told when narration would not play: its file is
    /// there by name and will not open.
    static let narrationUnplayable =
        "The narration here couldn't be played. Its audio file may be damaged."
    /// The audio system stopped under the narration, and a fresh start did
    /// not bring it back.
    static let narrationAudioStopped =
        "Narration stopped because this device's audio stopped responding. Press play to try again."
    /// The system would not hand over the audio.
    static let narrationAudioBusy =
        "Narration can't play while a call or another app is using the audio. Press play when it's finished."

    /// The words for a start that failed, wherever they are shown: over the
    /// page, and under the player's own play button.
    static func narrationFailureText(_ failure: AudioPlayer.StartFailure) -> String {
        switch failure {
        case .wouldNotOpen: narrationUnplayable
        case .audioBusy: narrationAudioBusy
        case .audioStopped: narrationAudioStopped
        }
    }

    /// Says so, over the page, rather than leaving a play button that does
    /// nothing. The player has already stood down; this is the words, and
    /// they stay until narration plays again or the reader taps them away.
    private func narrationWouldNotPlay(_ audioHref: String?, _ failure: AudioPlayer.StartFailure) {
        IssaLog.warning("narration would not play", [
            "book": book.uuid, "audio": AudioPlayer.fileTag(audioHref), "why": failure.rawValue,
        ])
        showNarrationFailure(failure)
    }

    /// A notice over the page, through the one rule: a notice that persists —
    /// narration that is silent, and why — is replaced only by another that
    /// persists, or taken down by a tap or by narration playing. An ordinary
    /// notice that arrived meanwhile used to put it out of sight while the
    /// silence went on.
    func postNotice(_ notice: ChapterNotice) {
        if chapterNotice?.persists == true, !notice.persists { return }
        chapterNotice = notice
    }

    /// Says why narration is silent, unless it already says exactly that: a
    /// second notice with the same words was announced by VoiceOver again.
    private func showNarrationFailure(_ failure: AudioPlayer.StartFailure) {
        let message = Self.narrationFailureText(failure)
        if let current = chapterNotice, current.persists, current.message == message { return }
        postNotice(ChapterNotice(message: message, persists: true))
    }

    /// The read-along's player reporting a start that failed — or, with nil,
    /// one that went through, which takes down a notice still saying the last
    /// one did not.
    private func narrationStartFailureChanged(_ failure: AudioPlayer.StartFailure?) {
        guard let failure else {
            narrationPlayed()
            return
        }
        IssaLog.warning("narration stopped", ["book": book.uuid, "why": failure.rawValue])
        showNarrationFailure(failure)
    }

    /// Listens to the audiobook engine's player while it holds this book, as
    /// `attachNarration` listens to the read-along's: its failures — a give-up
    /// seconds after the press — and its confirmed plays reach this page too.
    /// Called by the reader screen whenever the listening engine changes.
    public func watchAudiobookFailures(of player: AudioPlayer) {
        player.onStartFailure = { [weak self, weak player] failure in
            guard let self, let player else { return }
            self.audiobookStartFailureChanged(failure, player: player)
        }
    }

    private func audiobookStartFailureChanged(_ failure: AudioPlayer.StartFailure?, player: AudioPlayer) {
        guard let failure else {
            narrationPlayed()
            return
        }
        audiobookWouldNotPlay(failure)
    }

    /// Says a start of the audiobook engine failed. That engine's player is
    /// not this model's, so its failures reach the page through here.
    public func audiobookWouldNotPlay(_ failure: AudioPlayer.StartFailure) {
        IssaLog.warning("narration stopped", ["book": book.uuid, "why": failure.rawValue, "engine": "audiobook"])
        showNarrationFailure(failure)
    }

    /// What a press on the audiobook engine came to. Only a place that would
    /// not reopen is this press's to say: everything else the player found
    /// arrives through `watchAudiobookFailures`, and a press that was merely
    /// declined — a pause, a call — says nothing, whatever an earlier press
    /// left recorded.
    public func audiobookResumeFinished(_ outcome: AudiobookCoordinator.MoveOutcome?) {
        if outcome == .unplayable { audiobookWouldNotPlay(.wouldNotOpen) }
    }

    /// Narration is playing: a notice that it would not is out of date.
    /// Ordinary notices are left to their own few seconds.
    public func narrationPlayed() {
        guard chapterNotice?.persists == true else { return }
        chapterNotice = nil
    }

    /// Notified as the reader view appears (true) and goes away (false), so the
    /// app can tell which book is on screen. Installed by
    /// `AppModel.reader(for:session:)` alongside the other hooks.
    public var onVisibilityChanged: ((Bool) -> Void)?

    /// Whether the reader screen is on screen, as last reported.
    private var isReaderVisible = false

    /// The fine-grained clock is only worth running while the page is visible.
    ///
    /// Leaving also notes the sentence the voice is on, so that coming back
    /// can tell a voice that carried on from one that stayed paused — see
    /// `syncToNarration`.
    ///
    /// And leaving withdraws a Listen whose open has not yet arrived. That
    /// open runs on past the screen, and ended by starting the voice with the
    /// library in front of the reader.
    ///
    /// Leaving withdraws a question about a newer place and keeps its hold,
    /// so the save made on closing does not write the old page over a place
    /// nobody has looked at; coming back asks again. If nothing asks — the
    /// app did not check, being offline, or the audiobook having the book —
    /// the hold lifts here, rather than keep every later page turn unsaved.
    public func setReaderVisible(_ visible: Bool) {
        let changed = isReaderVisible != visible
        isReaderVisible = visible
        // First, while the voice's sentence and the page can still be told
        // apart: what is noted below is about the page the book is left on.
        if !visible { closeOnReadersPlace() }
        if !visible { dropNeighbours() }
        if !visible { entryWhenHidden = readalong?.activeEntry }
        if !visible { listensWhenOpened = false }
        if !visible { withdrawLatestPlaceCheck(releasingHold: false) }
        readalong?.player.setHighFrequencyUpdates(visible)
        onVisibilityChanged?(visible)
        // A book still opening says so once it has.
        if changed, phase == .ready {
            if visible { noteOpened() } else { noteClosed() }
        }
        // They were let go of as it was left, and coming back lands nowhere.
        if visible, scroll != nil { getNeighboursReady() }
        // After the app has been told, which is where the check is started.
        // A question that is owed can be asked without the server's help.
        if visible, owedPlace != nil { checkLatestPlace() }
        if visible, holdsSavesForLatestPlace, owedPlace == nil, !latestPlaceBusy, latestPlaceOffer == nil {
            IssaLog.info("latest place hold lifted", ["book": book.uuid, "reason": "noCheck"])
            releaseLatestPlaceHold()
        }
    }

    public func resize(to size: CGSize) async {
        guard size != pageSize, size.width > 0, size.height > 0 else { return }
        pageSize = size
        dropNeighbours()
        await relayoutCurrentChapter()
    }

    /// Re-parses the current chapter under the current style, holding position.
    ///
    /// The anchor is the narrated fragment when there is one, and the character
    /// offset otherwise — a page number would move the reader arbitrarily, since
    /// a larger font means more pages.
    private func reloadCurrentChapter() async {
        // A style change can land before the book is open — the publisher's
        // face is resolved during `open`, and assigning it fires this; on the
        // television the screen's own style is applied just before `open`
        // runs. There is no chapter to reload yet, and `open` is about to parse
        // one anyway.
        //
        // The layout, not the package. `open` sets `package` long before it
        // knows which chapter to land on — the stored position is fetched in
        // between, over a network that can take its time — so a guard on the
        // package let this load chapter zero underneath the opening spinner,
        // and a reader who backed out then had the front of the book saved
        // over their place. A chapter on screen is the only thing there is to
        // reload.
        guard package != nil, layout != nil else { return }
        // `firstFragment(beginningOn:)`, not `firstFragmentOnCurrentPage()`.
        // The latter returns the first id it finds from the page's start, which
        // is normally the sentence straddling the break — one that *began on
        // the previous page* — while `page(containingFragment:)` resolves by
        // where a fragment starts. So every typography change walked a narrated
        // book one page backwards, and each further tap of the size stepper
        // repeated it. `saveProgress` already uses the right helper.
        let fragment = currentPage.flatMap { layout?.firstFragment(beginningOn: $0) }
            ?? firstFragmentOnCurrentPage()
        let anchor = currentPage?.characterRange.location ?? 0
        let scrolls = scroll != nil
        guard await loadChapter(chapterIndex, because: .reflow), let layout else { return }
        // Not the sentence where the chapter scrolls: it begins some lines
        // below the one the reader is on, and would take its place at the top.
        if !scrolls, let fragment, land(onFragment: fragment, because: .reflow) { return }
        land(on: Self.pageIndex(holding: anchor, in: layout), at: anchor, because: .reflow)
    }

    /// The page an anchor is on.
    ///
    /// `NSLocationInRange` is false for a zero-length range, and `computePages`
    /// can emit a synthetic trailing page at {totalLength, 0}, so an anchor at
    /// the very end matched no page and `?? 0` sent the reader to the top of
    /// the chapter. Past the last page's start it falls back to that last page,
    /// which is where the anchor actually is.
    static func pageIndex(holding anchor: Int, in layout: ChapterLayout) -> Int {
        layout.pages.firstIndex { NSLocationInRange(anchor, $0.characterRange) }
            ?? (anchor >= (layout.pages.last?.characterRange.location ?? 0)
                ? max(layout.pages.count - 1, 0) : 0)
    }

    /// - Parameter character: the words to keep, for a caller that has just
    ///   changed what they are found from.
    func relayoutCurrentChapter(holding character: Int? = nil) async {
        guard let layout, pageSize != .zero else { return }
        // Keep the reader on the same words across a reflow rather than the same
        // page number, which would move the reader arbitrarily.
        //
        // The same words through a run of reflows too. Each one lands on the
        // page holding the anchor, whose start is earlier than the anchor, and
        // taking the next anchor from that start walked the reader backwards:
        // closing iPhone Duo reflows half a dozen times in a second, while the
        // window, the insets and the pages shown arrive one at a time, and
        // that was enough to reach the top of the chapter. So the anchor stands
        // until the page number says the reader has moved.
        let anchor = character ?? heldCharacter
        layout.layout(pageSize: pageSize)
        layoutRevision &+= 1
        // Re-flowed, not re-parsed: a plate's size and a percentage margin
        // were fixed by the parse at the old page size, so this layout is not
        // what a fresh one at the new size would be, and must not be kept as a
        // neighbour once the reader turns away from it.
        layoutKey = nil
        land(on: Self.pageIndex(holding: anchor, in: layout), at: anchor, because: .reflow)
        reflowPlace = (anchor, chapterIndex, pageIndex)
    }

    /// The character the reader's place is held by through a reflow.
    var heldCharacter: Int {
        // A chapter that scrolls keeps its place by the character already.
        if let scrolled { return scrolled.character }
        if let held = reflowPlace, held.chapter == chapterIndex, held.page == pageIndex {
            return held.offset
        }
        guard let layout, layout.pages.indices.contains(pageIndex) else { return 0 }
        return layout.pages[pageIndex].characterRange.location
    }

    /// Loads a chapter, leaving the model untouched if it cannot be read.
    ///
    /// - Returns: whether it loaded.
    ///
    /// Nothing is assigned until the whole chapter has parsed and laid out.
    /// Advancing `chapterIndex` first and then failing left the index pointing
    /// at the new chapter while `layout` still held the old one, and every
    /// caller carried on: the next position write named the new chapter's href
    /// and quoted the old chapter's text, then persisted it. Turning back a page
    /// from that state moved the reader forwards.
    @discardableResult
    func loadChapter(
        _ index: Int, restoring locator: ReadiumLocator? = nil, because reason: PageMove,
    ) async -> Bool {
        loadChapterNow(index, restoring: locator, because: reason)
    }

    /// `loadChapter`, without a suspension: for Go There, which has to land
    /// in one step so that nothing a closing screen does can come between the
    /// chapter loading and the page being settled.
    @discardableResult
    func loadChapterNow(
        _ index: Int, restoring locator: ReadiumLocator? = nil, because reason: PageMove,
    ) -> Bool {
        guard let package, package.spine.indices.contains(index) else { return false }
        let key = neighbourKey
        guard let layout = prepareOrReport(index) else { return false }
        // Before anything is committed, and once: the landings inside happen
        // with the chapter half changed.
        noteJump(because: reason, chapter: title(inSpineItem: index, atOffset: 0))
        jumpIsNoted = true
        defer { jumpIsNoted = false }
        commit(layout, chapter: index, key: key, restoring: locator, because: reason)
        return true
    }

    /// Parses and lays out one chapter, assigning nothing.
    ///
    /// Split from the commit so that a turn across a chapter boundary can try
    /// several chapters and commit only the one it lands on, and so that the
    /// neighbouring chapter can be got ready before anyone turns to it.
    private func prepareChapter(_ index: Int) throws -> ChapterLayout {
        guard let package, package.spine.indices.contains(index) else { throw CocoaError(.fileNoSuchFile) }
        let item = package.spine[index]
        let data = try package.archive.read(item.href)
        let images = ArchiveImageSource(archive: package.archive)
        let sheets = styleSheets
        let parsed = try HTMLContentParser(
            style: style,
            maxImageWidth: max(pageSize.width, 1),
            maxImageHeight: max(pageSize.height, 1),
            columnWidth: max(pageSize.width, 1),
            loadImage: { images.image(for: $0) },
            loadStyleSheet: { sheets[$0] },
            isLiveLink: followsLinks ? { package.link($0, from: item.href) != nil } : nil,
        ).parse(xhtml: data, baseHref: item.href)
        let layout = ChapterLayout(
            text: parsed.text, fragmentRanges: parsed.fragmentRanges, links: parsed.links, offsets: parsed.offsets)
        layout.layout(pageSize: pageSize)
        return layout
    }

    /// `prepareChapter`, saying so when the chapter will not open.
    private func prepareOrReport(_ index: Int) -> ChapterLayout? {
        do {
            return try prepareChapter(index)
        } catch {
            reportUnloadable(index, error)
            return nil
        }
    }

    /// Makes a laid-out chapter the one on screen. Everything committed
    /// together, once nothing can still throw.
    private func commit(
        _ layout: ChapterLayout, chapter index: Int, key: NeighbourKey?,
        restoring locator: ReadiumLocator? = nil, because reason: PageMove,
    ) {
        let left = self.layout.map {
            LeftChapter(layout: $0, chapter: chapterIndex, key: layoutKey, ranges: anchoredRanges)
        }
        if let left { keepWords(of: left.layout, chapter: left.chapter) }
        self.layout = layout
        chapterIndex = index
        layoutRevision &+= 1
        reflowPlace = nil
        layoutKey = key
        // Here rather than before the parse: the parse can throw, and a chapter
        // that failed to load must leave the one on screen — and its anchors —
        // alone.
        anchorAnnotations()
        if let offset = offset(restoring: locator, in: layout) {
            land(on: layout.page(containingOffset: offset)?.index ?? 0, at: offset, because: reason)
        } else {
            land(on: 0, because: reason)
        }
        keepNeighbours(leaving: left)
    }

    /// The page of a laid-out chapter a locator restores to, or its first page
    /// when the locator cannot be placed in it. One rule for the chapter load
    /// and for a check asking whether a newer place is already on screen.
    static func pageIndex(restoring locator: ReadiumLocator?, in layout: ChapterLayout) -> Int {
        guard let offset = offset(restoring: locator, in: layout),
              let page = layout.page(containingOffset: offset) else { return 0 }
        return page.index
    }

    /// The character of a laid-out chapter a locator restores to, or nil when
    /// it cannot be placed in it.
    static func offset(restoring locator: ReadiumLocator?, in layout: ChapterLayout) -> Int? {
        locator.flatMap {
            LocatorAnchoring.characterOffset(
                for: $0, in: layout.attributedText.string, fragmentRanges: layout.fragmentRanges,
                offsets: layout.offsets)
        }
    }

    /// Says that a chapter would not open.
    private func reportUnloadable(_ index: Int, _ error: Error) {
        IssaLog.failure("load chapter", error,
                        ["book": book.title, "chapter": String(index)])
        let reason = AppModel.message(for: error)
        if phase == .ready {
            // The book is open and its chapter is still on screen, intact —
            // nothing above committed. Replacing the reader with "Couldn't
            // open this book" for it made the rest of the book unreachable:
            // Try Again reopened at the saved place in front of the bad
            // chapter, and the next page turn failed the same way.
            postNotice(ChapterNotice(
                message: Self.unreadable(title(inSpineItem: index, atOffset: 0)) + " " + reason))
        } else {
            // Still opening: there is no page to keep, and `open` decides
            // what to do about it — it retries from the first readable
            // chapter before it gives up.
            phase = .failed("Couldn't open this chapter. " + reason)
        }
    }

    /// The first words of a notice about a chapter that would not open.
    private static func unreadable(_ title: String?) -> String {
        title.map { "Couldn't open “\($0)”." } ?? "Couldn't open a chapter of this book."
    }

    // MARK: - Navigation

    // Every deliberate move labels the position only once it has happened.
    // Labelling first and then returning early left the model saying "chosen"
    // about a place the reader never went, and the next unrelated save — the
    // flush on closing the screen, a narration tick — carried that label.
    public func nextPage() async {
        if scroll != nil { return scrollAScreen(forward: true) }
        guard let layout else { return }
        let before = pageKey
        if !isVisiting { positionOrigin = .chosen }
        if pageIndex + max(pagesShown, 1) < layout.pages.count {
            land(on: pageIndex + max(pagesShown, 1), because: .pageTurn)
        } else if hasChapter(forward: true) {
            await move(toChapter: chapterIndex + 1, landingOnLastPage: false)
        }
        logPageTurn("next")
        if readerTurned(1, from: before) { scheduleSave() }
    }

    public func previousPage() async {
        if scroll != nil { return scrollAScreen(forward: false) }
        guard layout != nil else { return }
        let before = pageKey
        if !isVisiting { positionOrigin = .chosen }
        if pageIndex > 0 {
            land(on: max(pageIndex - max(pagesShown, 1), 0), because: .pageTurn)
        } else if hasChapter(forward: false) {
            await move(toChapter: chapterIndex - 1, landingOnLastPage: true)
        }
        logPageTurn("previous")
        if readerTurned(-1, from: before) { scheduleSave() }
    }

    /// Whether the book has a chapter on that side of this one.
    func hasChapter(forward: Bool) -> Bool {
        package?.spine.indices.contains(chapterIndex + (forward ? 1 : -1)) ?? false
    }

    /// Goes to the next chapter's first page, or to the last page of the
    /// chapter before, from wherever in this chapter the reader is.
    ///
    /// What `nextPage` and `previousPage` do at a chapter's edge, for a caller
    /// that is already past it whatever the page number says: a page that
    /// scrolls stands across several pages at once, and `nextPage` from the
    /// foot of the chapter would step to the next of them instead.
    ///
    /// Waits for the chapter if it is being got ready, as the page turner does
    /// before a turn, rather than reading it a second time on the main actor.
    ///
    /// - Returns: whether the reader is in another chapter for it. False at
    ///   either end of the book, when no chapter that way will open — which has
    ///   been said over the page — and when something else changed the chapter
    ///   during the wait.
    @discardableResult
    func turnChapter(forward: Bool) async -> Bool {
        guard layout != nil, hasChapter(forward: forward) else { return false }
        let origin = chapterIndex
        let before = pageKey
        await neighbourSettled(forward: forward)
        guard chapterIndex == origin else { return false }
        // Where it scrolls this takes the voice's sentence off the screen as a
        // scroll does, and is held to the same rule. Its chapter's words are
        // what say exactly where the sentence is, once the chapter is left.
        let voice = scroll != nil && voiceMovesPage ? voiceAtPage() : nil
        if voice?.wasHere == true, isPlaying, let layout {
            wordsLeft = ChapterWords(chapter: origin, layout: layout)
        }
        await move(toChapter: origin + (forward ? 1 : -1), landingOnLastPage: !forward)
        guard chapterIndex != origin else { return false }
        if scroll != nil, !isVisiting { suspendFollowingIfScrolledAway(from: voice) }
        // Labelled now it has happened, as every deliberate move is.
        if !isVisiting, scroll == nil || voiceMovesPage { positionOrigin = .chosen }
        logPageTurn(forward ? "nextChapter" : "previousChapter")
        // Nothing that was on screen still is, so after a link it counts as
        // reading on from there by itself.
        let turns = LinkVisit.turnsToAdopt
        if readerTurned(forward ? turns : -turns, from: before) { scheduleSave() }
        return true
    }

    /// Where a turn landed, so a log of narration that went wrong also says
    /// what the reader was doing with the page. By id only: no title.
    func logPageTurn(_ direction: String) {
        IssaLog.info("page turned", [
            "book": book.uuid, "direction": direction,
            "chapter": String(chapterIndex), "page": String(pageIndex),
        ])
    }

    /// Moves to a chapter, stepping over ones with nothing on them.
    ///
    /// Both directions skip. Only forward did before, which meant paging back
    /// into a wrapper item stranded the reader on a blank page — and for a
    /// VoiceOver reader, on a silent one.
    ///
    /// A chapter that will not load is stepped over the same way, and said so.
    /// It used to end the move, and the failure took the whole reader with it,
    /// so a book with one corrupt spine item could not be read past it by
    /// turning pages at all.
    ///
    /// The walk is `ChapterWalk`'s, and only the chapter it lands on is
    /// committed. When the neighbouring chapter was got ready ahead of the turn
    /// — so that it could slide in — that is where the turn lands, without
    /// opening anything again: the prefetch walked the same rule from the same
    /// chapter.
    private func move(toChapter index: Int, landingOnLastPage: Bool) async {
        guard let package else { return }
        // A prepared neighbour is the next chapter or the one before, which is
        // all `nextPage` and `previousPage` ever ask for.
        assert(index == chapterIndex + (landingOnLastPage ? -1 : 1))
        let reason: PageMove = landingOnLastPage ? .previousChapter : .nextChapter
        if let neighbour = usableNeighbour(forward: !landingOnLastPage) {
            switch neighbour.state {
            case let .ready(prepared, skipped):
                commit(prepared.layout, chapter: prepared.index, key: neighbour.key, because: reason)
                arrive(onLastPage: landingOnLastPage, skipped: skipped, because: reason)
                return
            case let .nowhere(skipped):
                cannotLand(skipped: skipped)
                return
            case .pending:
                // Not there yet. Walked here instead, and the prefetch still in
                // flight goes stale the moment this commits.
                break
            }
        }
        let key = neighbourKey
        var landing: (index: Int, layout: ChapterLayout)?
        let walk = await ChapterWalk.walk(
            from: index, step: landingOnLastPage ? -1 : 1, spineCount: package.spine.count,
        ) { target in
            guard let layout = prepareOrReport(target) else { return .unreadable }
            landing = (target, layout)
            return ChapterWalk.isEmpty(layout.attributedText.string) ? .empty : .content
        }
        guard let landing, walk.chapter == landing.index else {
            cannotLand(skipped: walk.skipped)
            return
        }
        commit(landing.layout, chapter: landing.index, key: key, because: reason)
        arrive(onLastPage: landingOnLastPage, skipped: walk.skipped, because: reason)
    }

    /// The page a turn across a chapter boundary arrives on, and what it says
    /// about any chapter it had to step over.
    private func arrive(onLastPage: Bool, skipped: [Int], because reason: PageMove) {
        land(on: onLastPage ? max((layout?.pages.count ?? 1) - max(pagesShown, 1), 0) : 0, because: reason)
        if let first = skipped.first {
            let title = title(inSpineItem: first, atOffset: 0)
            postNotice(ChapterNotice(message: title.map {
                "“\($0)” couldn't be opened, so it was skipped."
            } ?? "A chapter of this book couldn't be opened, so it was skipped."))
        }
    }

    /// Nowhere to land. Each failed load put up its own notice, so the one
    /// left on screen named the *last* chapter tried — up to seven past the one
    /// that stopped the turn. Said for that one.
    private func cannotLand(skipped: [Int]) {
        if let first = skipped.first {
            postNotice(ChapterNotice(
                message: Self.unreadable(title(inSpineItem: first, atOffset: 0))))
        }
    }

    // MARK: - The chapters either side

    /// A chapter laid out ahead of a turn: where the turn would land.
    struct PreparedChapter {
        let index: Int
        let layout: ChapterLayout
    }

    /// What the far side of a chapter boundary holds.
    enum NeighbourState {
        /// Being got ready.
        case pending
        /// Where a turn across the boundary lands, and the chapters it steps
        /// over on the way because they would not open.
        case ready(PreparedChapter, skipped: [Int])
        /// Nowhere: every chapter the walk tried would not open.
        case nowhere(skipped: [Int])
    }

    /// Everything a laid-out chapter depends on. A neighbour prepared under one
    /// key is of no use under another.
    struct NeighbourKey: Equatable {
        let pageSize: CGSize
        /// Without the highlighters, which colour the read-along block at draw
        /// time and are never laid out.
        let style: ReaderStyle
        /// Whether its links are marked, which is not part of its style.
        let links: Bool
        let open: Int
    }

    struct Neighbour {
        /// The chapter it neighbours. Turned away from that, it is stale.
        let origin: Int
        let key: NeighbourKey
        var state: NeighbourState
        /// Its marks, resolved as `anchorAnnotations` resolves the chapter on
        /// screen, so a highlight is there on the page sliding in.
        var anchoredRanges: [String: NSRange] = [:]
    }

    /// The chapter a commit replaced, and what it was laid out under.
    private struct LeftChapter {
        let layout: ChapterLayout
        let chapter: Int
        let key: NeighbourKey?
        let ranges: [String: NSRange]
    }

    var neighbourKey: NeighbourKey {
        NeighbourKey(
            pageSize: pageSize, style: style.layoutProjection, links: followsLinks, open: openGeneration)
    }

    /// The neighbour on one side, when it still belongs to the chapter on
    /// screen and to the way it is set.
    func usableNeighbour(forward: Bool) -> Neighbour? {
        guard let neighbour = neighbours[forward], neighbour.origin == chapterIndex,
              neighbour.key == neighbourKey
        else { return nil }
        return neighbour
    }

    /// Gets the chapter on the far side of a boundary ready, when the reader is
    /// within a page of one.
    ///
    /// So that turning past the end of a chapter slides the next chapter's
    /// first page in like any other page, rather than stopping to read and lay
    /// it out — and so that a finger dragging across the boundary has a page to
    /// drag in. It walks `ChapterWalk`'s rule exactly as `move` will, so it
    /// lands where the turn would, and commits nothing: not the chapter, not
    /// the page, not a notice, not a save. `move` takes what it prepared.
    ///
    /// Parsed away from the main actor, as search parses; laid out on it,
    /// which TextKit requires — normally once the page turner has been idle a
    /// moment, and at once when a finger reaches the edge before that.
    ///
    /// Only while the reader is on screen and pages slide or cover; and a
    /// neighbour the reader has moved away from is let go, so at most the
    /// chapter on screen and one other are held for long.
    func prefetchNeighbours() {
        guard wantsNeighbours, isReaderVisible, phase == .ready, let package, let layout,
              pageSize.width > 0, pageSize.height > 0
        else { return }
        let key = neighbourKey
        let origin = chapterIndex
        for forward in [true, false] {
            let nearEdge = scroll != nil
                || (forward ? pageIndex >= layout.pages.count - 2 : pageIndex <= 1)
            guard nearEdge else {
                neighbourTasks[forward]?.cancel()
                neighbourTasks[forward] = nil
                neighbours[forward] = nil
                continue
            }
            guard package.spine.indices.contains(origin + (forward ? 1 : -1)) else { continue }
            if let existing = neighbours[forward], existing.origin == origin, existing.key == key { continue }
            neighbourTasks[forward]?.cancel()
            neighbours[forward] = Neighbour(origin: origin, key: key, state: .pending)
            neighbourTasks[forward] = Task { [weak self] in
                await self?.prepareNeighbour(forward: forward, origin: origin, key: key)
            }
        }
    }

    /// Waits for the neighbour on one side to finish being prepared, if it is
    /// being prepared. A tap at a chapter's last page that arrives while the
    /// next chapter is still being read waits for it rather than reading it a
    /// second time.
    func neighbourSettled(forward: Bool) async {
        await neighbourTasks[forward]?.value
    }

    /// Forgets every neighbour, and stops any being prepared. A neighbour that
    /// no longer matches is never used anyway — `usableNeighbour` checks — so
    /// this is for the memory, and for the work.
    func dropNeighbours() {
        for task in neighbourTasks.values { task.cancel() }
        neighbourTasks = [:]
        if !neighbours.isEmpty { neighbours = [:] }
    }

    private func neighbourIsWanted(_ forward: Bool, origin: Int, key: NeighbourKey) -> Bool {
        !Task.isCancelled && chapterIndex == origin && neighbourKey == key
            && neighbours[forward]?.origin == origin && neighbours[forward]?.key == key
    }

    private func prepareNeighbour(forward: Bool, origin: Int, key: NeighbourKey) async {
        guard let package else { return }
        let archive = package.archive
        let spine = package.spine
        let sheets = styleSheets
        let size = pageSize
        let style = style
        let linked = followsLinks ? package : nil
        var landing: PreparedChapter?
        let walk = await ChapterWalk.walk(
            from: origin + (forward ? 1 : -1), step: forward ? 1 : -1, spineCount: spine.count,
        ) { index in
            let parsed = await Self.parseChapter(
                spine[index], in: archive, linksIn: linked, style: style, pageSize: size,
                styleSheets: sheets)
            if let seam = whilePreparingNeighbour {
                whilePreparingNeighbour = nil
                await seam()
            }
            guard neighbourIsWanted(forward, origin: origin, key: key) else { return .abandoned }
            switch parsed {
            case let .failure(error):
                IssaLog.failure("prepare chapter", error,
                                ["book": book.title, "chapter": String(index)])
                return .unreadable
            case let .success(result):
                let layout = ChapterLayout(
                    text: result.text, fragmentRanges: result.fragmentRanges, links: result.links,
                    offsets: result.offsets)
                layout.layout(pageSize: size)
                landing = PreparedChapter(index: index, layout: layout)
                return ChapterWalk.isEmpty(layout.attributedText.string) ? .empty : .content
            }
        }
        guard !walk.abandoned, neighbourIsWanted(forward, origin: origin, key: key) else { return }
        var neighbour = Neighbour(origin: origin, key: key, state: .nowhere(skipped: walk.skipped))
        if let landing, walk.chapter == landing.index {
            neighbour.state = .ready(landing, skipped: walk.skipped)
            neighbour.anchoredRanges = anchoredRanges(in: landing.layout, href: spine[landing.index].href)
        }
        neighbours[forward] = neighbour
        neighbourTasks[forward] = nil
        if scroll != nil { neighboursReady &+= 1 }
    }

    /// One chapter's text, read and parsed off the main actor — the same parse
    /// `prepareChapter` does, with the same limits on its plates.
    ///
    /// - Parameter package: the book, to say which of the chapter's links lead
    ///   anywhere; nil when none are to be marked.
    private nonisolated static func parseChapter(
        _ item: EPUBPackage.SpineItem,
        in archive: EPUBArchive,
        linksIn package: EPUBPackage?,
        style: ReaderStyle,
        pageSize: CGSize,
        styleSheets: [String: EPUBStyleSheet],
    ) async -> Result<HTMLContentParser.Result, Error> {
        Result {
            let data = try archive.read(item.href)
            let images = ArchiveImageSource(archive: archive)
            return try HTMLContentParser(
                style: style,
                maxImageWidth: max(pageSize.width, 1),
                maxImageHeight: max(pageSize.height, 1),
                columnWidth: max(pageSize.width, 1),
                loadImage: { images.image(for: $0) },
                loadStyleSheet: { styleSheets[$0] },
                isLiveLink: package.map { book in { book.link($0, from: item.href) != nil } },
            ).parse(xhtml: data, baseHref: item.href)
        }
    }

    /// Keeps what is still worth keeping after a commit.
    ///
    /// A neighbour of the chapter left behind is of no use. But the chapter
    /// left behind is itself the neighbour of the one arrived at, when the two
    /// are next to each other and it has something on it — which is exactly
    /// where a walk back from the new chapter would land — so turning straight
    /// back slides it in at once rather than reading it again.
    private func keepNeighbours(leaving left: LeftChapter?) {
        guard wantsNeighbours, isReaderVisible else {
            dropNeighbours()
            return
        }
        var kept: [Bool: Neighbour] = [:]
        if let left, let key = left.key, key == neighbourKey, abs(left.chapter - chapterIndex) == 1,
           !ChapterWalk.isEmpty(left.layout.attributedText.string)
        {
            let forward = left.chapter > chapterIndex
            kept[forward] = Neighbour(
                origin: chapterIndex, key: key,
                state: .ready(PreparedChapter(index: left.chapter, layout: left.layout), skipped: []),
                anchoredRanges: left.ranges)
        }
        for (forward, task) in neighbourTasks where kept[forward] != nil || neighbours[forward]?.origin != chapterIndex {
            task.cancel()
            neighbourTasks[forward] = nil
        }
        for (forward, neighbour) in neighbours where neighbour.origin == chapterIndex && kept[forward] == nil {
            kept[forward] = neighbour
        }
        neighbours = kept
    }

    /// Re-resolves the neighbours' marks after the book's marks changed.
    private func reanchorNeighbours() {
        guard let package else { return }
        for (forward, neighbour) in neighbours {
            guard case let .ready(prepared, _) = neighbour.state,
                  package.spine.indices.contains(prepared.index) else { continue }
            neighbours[forward]?.anchoredRanges = anchoredRanges(
                in: prepared.layout, href: package.spine[prepared.index].href)
        }
    }

    // MARK: - Pages, as the page turner draws them

    /// The page on screen, as plain values.
    func currentSnapshot() -> PageSnapshot? {
        guard let layout, let page = currentPage else { return nil }
        return snapshot(layout, page)
    }

    /// The right page of a spread, drawn as the left one is.
    func facingSnapshot() -> PageSnapshot? {
        guard let layout, let page = facingPage else { return nil }
        return snapshot(layout, page)
    }

    /// What a turn one page that way would show.
    ///
    /// Inside the chapter it is simply the next page of the same layout. Across
    /// a boundary it is the prepared neighbour's first page — or its last,
    /// turning back — or `.pending` while that is still being got ready, or
    /// `.none` where no turn can go.
    func neighbourPreview(forward: Bool) -> NeighbourPreview {
        guard let layout, let package else { return .none }
        let next = pageIndex + (forward ? 1 : -1)
        if layout.pages.indices.contains(next) {
            return .page(snapshot(layout, layout.pages[next]))
        }
        guard package.spine.indices.contains(chapterIndex + (forward ? 1 : -1)) else { return .none }
        guard let neighbour = usableNeighbour(forward: forward) else { return .pending }
        switch neighbour.state {
        case .pending:
            return .pending
        case .nowhere:
            // Not the end of the book: chapters that will not open. The page
            // is let go of onto a blank one, and the turn then fails as it
            // always did — with the notice that names the chapter — and the
            // page settles back.
            return .pending
        case let .ready(prepared, _):
            let pages = prepared.layout.pages
            guard let page = forward ? pages.first : pages.last,
                  package.spine.indices.contains(prepared.index)
            else { return .pending }
            let href = package.spine[prepared.index].href
            return .page(snapshot(
                prepared.layout, page, activeFragment: activeFragment(inDocument: href),
                annotations: highlightBlocks(on: page, in: prepared.layout, href: href,
                                             ranges: neighbour.anchoredRanges),
                selection: nil))
        }
    }

    /// Whether a turn that way would have to wait for a chapter still being
    /// laid out — asked on every tap at a chapter's edge, so it builds no page.
    func neighbourIsPending(forward: Bool) -> Bool {
        guard let layout, let package else { return false }
        guard !layout.pages.indices.contains(pageIndex + (forward ? 1 : -1)),
              package.spine.indices.contains(chapterIndex + (forward ? 1 : -1))
        else { return false }
        guard let neighbour = usableNeighbour(forward: forward) else { return true }
        if case .pending = neighbour.state { return true }
        return false
    }

    /// A page of the chapter on screen, as `PageTrackView` draws it — the same
    /// narrated sentence and marks the page has always been drawn with.
    func snapshot(_ layout: ChapterLayout, _ page: RenderedPage) -> PageSnapshot {
        snapshot(layout, page, activeFragment: activeFragmentID, annotations: highlightBlocks(on: page),
                 selection: selection)
    }

    private func snapshot(
        _ layout: ChapterLayout, _ page: RenderedPage, activeFragment: String?,
        annotations: [PageSurface.AnnotationBlock], selection: NSRange?,
    ) -> PageSnapshot {
        // Read so that a view taking a snapshot draws again after any reflow,
        // even one that keeps the page number. The revision it carries is the
        // layout's own, so a prepared neighbour's page is the same page once a
        // turn has committed it.
        _ = layoutRevision
        return PageSnapshot(
            layout: layout,
            revision: layout.pagination,
            page: page,
            activeFragment: activeFragment,
            annotations: annotations,
            selection: selection,
            theme: style.theme,
            highlight: style.highlightColor,
            highlightStyle: HighlightBlock.Style(fontSize: style.fontSize),
        )
    }

    public func go(toChapter index: Int, fragment: String? = nil) async {
        await go(toChapter: index, fragment: fragment, because: .contents)
    }

    /// The same jump, for a caller that is not the contents list.
    func go(toChapter index: Int, fragment: String?, because reason: PageMove) async {
        // On failure `layout` still holds the previous chapter, and every
        // offset below would resolve against it — and then be saved as the
        // reader's own choice, which is the one write the guard may not
        // refuse. Same for the other two jumps below.
        guard await loadChapter(index, because: reason) else { return }
        positionOrigin = .chosen
        // Books that pack many chapters into one spine file need the fragment to
        // land anywhere useful; without it every entry opens page one.
        if let fragment { land(onFragment: fragment, because: reason) }
        scheduleSave()
    }

    /// Jumps to a real print page (`"50"`, `"iv"`) or simulated page (`"50"`).
    /// Returns `false` if the input does not match any page in this book.
    @discardableResult
    public func go(toPage query: String) async -> Bool {
        guard let target = bookPages?.target(for: query), let package else { return false }
        switch target {
        case let .fragment(spineIndex, fragment):
            if spineIndex == chapterIndex, layout != nil {
                positionOrigin = .chosen
                let found = fragment.map { land(onFragment: $0, because: .pageNumber) } ?? false
                if !found { land(on: 0, because: .pageNumber) }
                scheduleSave()
                return true
            }
            await go(toChapter: spineIndex, fragment: fragment, because: .pageNumber)
            return true
        case let .progression(spineIndex, progression):
            guard package.spine.indices.contains(spineIndex) else { return false }
            let locator = ReadiumLocator(
                href: package.spine[spineIndex].href,
                type: "application/xhtml+xml",
                locations: .init(progression: progression),
            )
            if spineIndex == chapterIndex, let layout {
                let found = Self.offset(restoring: locator, in: layout)
                    .map { land(onOffset: $0, because: .pageNumber) } ?? false
                if !found { land(on: 0, because: .pageNumber) }
            } else {
                guard await loadChapter(spineIndex, restoring: locator, because: .pageNumber)
                else { return false }
            }
            positionOrigin = .chosen
            scheduleSave()
            return true
        }
    }

    /// Element ids appearing on the current page, for marking the contents list.
    public func visibleFragments() -> Set<String> {
        guard let layout else { return [] }
        var found: Set<String> = []
        for page in shownPages {
            layout.attributedText.enumerateAttribute(.issaFragmentID, in: page.characterRange) { value, _, _ in
                if let id = value as? String { found.insert(id) }
            }
        }
        return found
    }

    // MARK: - Searching inside the book

    public typealias SearchHit = BookSearch.Hit

    public private(set) var searchHits: [SearchHit] = []
    public private(set) var isSearching = false
    private var searchTask: Task<Void, Never>?

    /// How long the typist gets between keystrokes before a search starts.
    ///
    /// Every keystroke used to start a whole-book search and cancel the
    /// previous one — but cancellation is only checked between spine items, so
    /// typing "whale" at any normal speed left five searches each committed to
    /// finishing the chapter they were in. The debounce is what makes the
    /// cancel cheap: a superseded search that has not begun reading yet does no
    /// work at all.
    private static let searchDebounce = Duration.milliseconds(250)

    /// Searches the whole book, chapter by chapter, publishing as it goes.
    ///
    /// Every chapter has to be parsed to be searched, which for a long book is
    /// too slow to block on — so results appear progressively and the reader can
    /// act on the first hit before the last chapter is read.
    public func search(_ query: String) {
        searchTask?.cancel()
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 2, let package else {
            searchHits = []
            isSearching = false
            return
        }

        searchHits = []
        isSearching = true
        let style = style
        let archive = package.archive
        let spine = package.spine
        let navigation = package.navigation
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: Self.searchDebounce)
            if Task.isCancelled { return }
            for (index, item) in spine.enumerated() {
                if Task.isCancelled { break }
                // The read, the parse and the plate decodes happen off the main
                // actor; only the hits come back to it.
                let hits = await Self.hits(
                    for: needle, in: archive, item: item, at: index,
                    navigation: navigation, style: style,
                )
                if Task.isCancelled { break }
                guard let self else { return }
                searchHits.append(contentsOf: hits)
            }
            // Only when this task is still the live one: a superseded search
            // resumes from that yield already cancelled, and the flag by then
            // belongs to the search that replaced it — clearing it here hid
            // the spinner and showed "No matches." for a search still running.
            if !Task.isCancelled { self?.isSearching = false }
        }
    }

    /// Reads, parses and searches one spine item, away from the drawing thread.
    ///
    /// `nonisolated` *and* `async`, which is the whole point of the change. An
    /// unstructured `Task` created inside a `@MainActor` type inherits that
    /// isolation, so the ZIP inflate, the XML parse and every plate decode ran
    /// on the thread that draws — for every spine item in the book, on every
    /// keystroke. A `nonisolated async` function does not adopt its caller's
    /// executor, so the same work runs on the global one and the main actor is
    /// free between chapters.
    ///
    /// Parsed with the images loaded, though search has no use for the
    /// pictures: each plate contributes characters — the object replacement
    /// character and its line break — to the rendered text, and a parse without
    /// them computes offsets that drift ahead of the laid-out chapter's, far
    /// enough on an illustrated book to land `go(to:)` on the wrong page.
    /// Decoded per chapter and released with it, as `loadChapter` does.
    private nonisolated static func hits(
        for needle: String,
        in archive: EPUBArchive,
        item: EPUBPackage.SpineItem,
        at index: Int,
        navigation: [EPUBPackage.NavPoint],
        style: ReaderStyle,
    ) async -> [SearchHit] {
        let images = ArchiveImageSource(archive: archive)
        guard let data = try? archive.read(item.href),
              let parsed = try? HTMLContentParser(
                  style: style, loadImage: { images.image(for: $0) },
              ).parse(xhtml: data, baseHref: item.href)
        else { return [] }

        return BookSearch.hits(
            for: needle, in: parsed.text.string,
            chapterIndex: index,
            chapterTitle: navigation.first { $0.href == item.href }?.title
                ?? "Chapter \(index + 1)",
            navigation: navigation.filter { $0.href == item.href },
            fragmentRanges: parsed.fragmentRanges,
        )
    }

    public func cancelSearch() {
        searchTask?.cancel()
        searchHits = []
        isSearching = false
    }

    /// Jumps to a hit and leaves the matched text selected, so the reader can
    /// see what was found without hunting for it.
    public func go(to hit: SearchHit, matching query: String) async {
        guard await loadChapter(hit.chapterIndex, because: .search),
              land(onOffset: hit.charOffset, because: .search) else { return }
        positionOrigin = .chosen
        selection = NSRange(location: hit.charOffset, length: (query as NSString).length)
        selectionAnchor = nil
        selectionChapter = chapterIndex
        scheduleSave()
    }

    /// The same jump for somewhere that is not a search hit: a chapter, an
    /// offset into its rendered text, and how much of it to leave marked.
    ///
    /// Plain integers rather than a type, because the one caller is Ask and
    /// `ReaderModel.swift` must not import IssaAsk — the whole feature is fenced
    /// off the television, and this file is compiled there. `ReaderModel+Ask`
    /// spells the Ask-shaped version over this one; what the jump leaves marked
    /// (`selection`, `selectionChapter`) can be set only in this file, which is
    /// why it cannot live there.
    ///
    /// - Parameters:
    ///   - index: a spine index — the same coordinate a search hit and a reading
    ///     boundary both use.
    ///   - charOffset: UTF-16 units into the *rendered* chapter string, which is
    ///     the coordinate every offset in this app is in.
    ///   - length: how much to select. Leaving the passage selected shows the
    ///     selection menu over it, which is the same thing a search jump does
    ///     and is a free "here is the sentence" for nothing.
    public func go(toChapter index: Int, charOffset: Int, marking length: Int) async {
        guard await loadChapter(index, because: .askSource),
              land(onOffset: charOffset, because: .askSource) else { return }
        positionOrigin = .chosen
        selection = NSRange(location: charOffset, length: length)
        selectionAnchor = nil
        selectionChapter = chapterIndex
        scheduleSave()
    }

    // MARK: - Selection and annotations

    /// The characters the reader has selected on this page, if any.
    public private(set) var selection: NSRange?
    /// The chapter the current selection was made in. A selection's offsets are
    /// rebased per chapter, so after a chapter jump the same integers address
    /// unrelated text — this lets the view drop a selection it has navigated
    /// away from instead of drawing a highlight (or, worse, saving a bookmark)
    /// over whatever now sits at those offsets in the new chapter.
    private(set) var selectionChapter: Int?
    /// Annotations for this book, drawn under the text and listed on demand.
    public private(set) var annotations: [Annotation] = [] {
        didSet {
            anchorAnnotations()
            reanchorNeighbours()
        }
    }

    /// Where each of this chapter's annotations actually is, resolved once.
    ///
    /// Whole-book `annotations` holds every chapter's marks; this holds only
    /// the ones the loaded chapter claims, by annotation id — highlights and
    /// notes by their own words, bookmarks by the place they mark (a range of
    /// no length). Everything that asks where a mark is asks this: the paint,
    /// the jump from the marks list, and whether this page is bookmarked. The
    /// last two used to read the stored offset, which the renderer change made
    /// stale, so a mark painted on one page opened the page after it, and a
    /// bookmark showed on the page after its own.
    ///
    /// `@ObservationIgnored` because `highlightBlocks(on:)` is read from inside
    /// a view's `body` — `PageTrackView` reads it directly — and a plain stored
    /// property on an `@Observable` class publishes its mutations, which from
    /// inside view evaluation is how a redraw loop starts. Nothing observes
    /// this; it is derived from two things that are observed.
    ///
    /// Ranges and never rectangles: `relayoutCurrentChapter` re-paginates the
    /// same `ChapterLayout` in place on a rotation or a margin change, so
    /// cached geometry would be drawn at stale positions, while a range in the
    /// text survives both that and `recolour`. And ranges rather than offsets,
    /// because words found again may not be the excerpt's length: a mark made
    /// under the old renderer has two spaces at a paragraph break where the
    /// chapter now has one newline.
    @ObservationIgnored private var anchoredRanges: [String: NSRange] = [:]
    /// The character the selection was begun on: the one under the finger, not
    /// where the sentence it chose begins. Nil when a jump left the words
    /// marked and nobody pressed them.
    private(set) var selectionAnchor: Int?
    /// Whether the reader drew the selection, rather than pressed and had the
    /// sentence selected for them. Look Up shows a phrase they drew whole.
    private(set) var selectionIsDrawn = false

    /// Whether the active selection came from a direct user selection gesture
    /// rather than a Find-in-Book or cited-passage jump.
    var hasUserSelection: Bool { selection != nil && selectionAnchor != nil }

    public var selectedText: String? {
        guard let selection, let layout else { return nil }
        let text = layout.attributedText.string as NSString
        guard selection.location >= 0, NSMaxRange(selection) <= text.length else { return nil }
        return text.substring(with: selection).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Draws the selection in to a part of itself; see `lookUp(where:)`. The
    /// place that was pressed is still the place that was pressed.
    func narrowSelection(to range: NSRange) {
        guard let selection, range.length > 0,
              NSEqualRanges(NSIntersectionRange(selection, range), range) else { return }
        self.selection = range
    }

    /// Starts a selection at a point, selecting the sentence there.
    ///
    /// A long press that selected one character would be useless, and a word is
    /// usually too little to quote — the aligner has already split this text
    /// into sentences, so that is the unit offered first. Dragging then adjusts
    /// it a character at a time.
    public func beginSelection(at point: CGPoint, facing: Bool = false) {
        guard let layout, let page = page(facing: facing),
              let index = layout.characterIndex(at: point, on: page) else { return }
        // Only the narration's own ids count as sentences. A wrapper that
        // carries an id — a section, a division, the body — is the whole
        // chapter, and in a book with no sentence spans it was the answer.
        let range = layout.sentenceRange(at: index, matching: { narratedEntry(forFragment: $0) != nil })
            ?? layout.wordRange(at: index)
        selectionAnchor = index
        selection = range
        selectionChapter = chapterIndex
        selectionIsDrawn = false
    }

    public func extendSelection(to point: CGPoint, facing: Bool = false) {
        guard let layout, let page = page(facing: facing), let anchor = selectionAnchor,
              let index = layout.characterIndex(at: point, on: page) else { return }
        let lower = min(anchor, index)
        let upper = max(anchor, index)
        // Snap the ends outward to whole words: a selection that stops
        // mid-word looks like a bug, and quoting half a word is never wanted.
        let start = layout.wordRange(at: lower)?.location ?? lower
        let end = layout.wordRange(at: upper).map { NSMaxRange($0) } ?? upper
        selection = NSRange(location: start, length: max(end - start, 1))
        selectionIsDrawn = true
    }

    public func clearSelection() {
        selection = nil
        selectionAnchor = nil
        selectionChapter = nil
    }

    /// Drops a selection the reader has navigated away from.
    ///
    /// A selection is kept only while it is still on the visible page of the
    /// chapter it was made in. A same-offset range in a different chapter can
    /// intersect the current page purely by coincidence, so the page-range test
    /// alone would keep a stale highlight after a chapter jump — the chapter
    /// check is what stops a bookmark landing on text the reader never touched.
    /// A search jump re-stamps `selectionChapter`, so its landing highlight,
    /// the one the jump exists to leave, survives.
    public func clearSelectionIfStale() {
        guard let selection else { return }
        if selectionChapter == chapterIndex,
           shownPages.contains(where: { NSIntersectionRange(selection, $0.characterRange).length > 0 }) { return }
        clearSelection()
    }

    /// Turns the current selection into a highlight, or drops a bookmark at the
    /// top of the page when nothing is selected.
    @discardableResult
    public func annotate(kind: Annotation.Kind, tint: Annotation.Tint = .tangerine) -> Annotation? {
        guard let layout, let page = currentPage else { return nil }
        let range = kind == .bookmark
            ? NSRange(location: page.characterRange.location, length: min(80, page.characterRange.length))
            : (selection ?? NSRange(location: page.characterRange.location, length: 0))
        // A bookmark is a place, so it is legal on a page with no text — a
        // full-page plate, or a chapter whose cover image failed to decode.
        // A highlight is a piece of text, and there is none, so it is not.
        guard kind == .bookmark || range.length > 0 else { return nil }

        let text = layout.attributedText.string as NSString
        guard NSMaxRange(range) <= text.length else { return nil }
        let excerpt = range.length > 0
            ? text.substring(with: range)
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            : chapterTitle

        // `highlightBlocks(on:)` later rebuilds this highlight's rectangles from
        // (charOffset, excerpt.length) — so charOffset has to name the
        // excerpt's own first character. A selection that began at a paragraph
        // break or with leading whitespace trims to a shorter excerpt without
        // this adjustment, and the rebuilt range — same start, shorter length —
        // always begins right and clips its own tail by exactly how much was
        // trimmed off the front. Replacing "\n" with " " above never changes
        // character count, so trimming's boundary is the same whichever side of
        // that replace it is measured on.
        let storedRange: NSRange
        if range.length > 0 {
            let raw = text.substring(with: range)
            let leadingTrimmed = raw.prefix(while: \.isWhitespace).utf16.count
            storedRange = NSRange(
                location: range.location + leadingTrimmed, length: (excerpt as NSString).length)
        } else {
            storedRange = range
        }

        let annotation = Annotation(
            bookUUID: book.uuid,
            kind: kind,
            tint: tint,
            locator: locator(forRange: storedRange),
            excerpt: excerpt,
            chapterTitle: chapterTitle,
        )
        annotations.append(annotation)
        annotations.sort(by: Annotation.readingOrder)
        onSaveAnnotation?(annotation)
        clearSelection()
        return annotation
    }

    /// Resolves this chapter's annotations to where they are in its text, once.
    ///
    /// Re-run whenever the chapter changes or `annotations` does — the reader
    /// can make a mark, delete one, or have a session's worth loaded from the
    /// database after the page is already on screen.
    ///
    /// The work this replaces was being done per annotation *per draw*. A mark
    /// made before the renderer stopped keeping the space between two blocks no
    /// longer matches its stored offset, so it took the scanning path; and
    /// `highlightBlocks(on:)` is called from a view body that re-evaluates on
    /// every narrated sentence. That is a whole-chapter search per sentence,
    /// for ever, because the corrected offset was never kept.
    ///
    /// Bookmarks included. They were left out and matched on their raw offset
    /// instead, which the same renderer change made stale — so a bookmark
    /// showed on the page after its own, and the button on its own page added
    /// a second one.
    private func anchorAnnotations() {
        guard let layout, let href = currentSpineHref else {
            anchoredRanges = [:]
            return
        }
        anchoredRanges = anchoredRanges(in: layout, href: href)
    }

    /// Where each of one chapter's marks is in that chapter's text.
    private func anchoredRanges(in layout: ChapterLayout, href: String) -> [String: NSRange] {
        let text = layout.attributedText.string
        var resolved: [String: NSRange] = [:]
        for annotation in annotations where annotation.locator.matchesHref(href) {
            if let range = Self.anchoredRange(
                of: annotation, in: text, fragmentRanges: layout.fragmentRanges)
            {
                resolved[annotation.id] = range
            }
        }
        return resolved
    }

    /// Opens the page an annotation is on.
    public func go(to annotation: Annotation) async {
        guard let package else { return }
        // The annotation has to belong to a chapter this book still has. When
        // it does not — the publisher renamed a file between downloads, so
        // `matchesHref` no longer matches — the old code fell through to the
        // `else` and applied the stored offset to whatever chapter happened to
        // be loaded. `page(containingOffset:)` falls back to `pages.last`, so
        // the reader landed on an arbitrary page of an unrelated chapter, and
        // the two lines below then marked it `.chosen` and saved it: the one
        // origin PositionGuard may not refuse, over their real place.
        guard let index = annotation.locator.bestMatch(in: package.spine.map(\.href))
        else {
            IssaLog.warning("annotation names no chapter in this book", [
                "book": book.uuid, "href": annotation.locator.href,
            ])
            return
        }
        if index != chapterIndex {
            guard await loadChapter(index, restoring: annotation.locator, because: .mark) else { return }
        }
        // The page the mark is anchored on — the page a highlight is painted
        // on — and not the one its stored offset names. A mark made under the
        // previous renderer has an offset a character late for every paragraph
        // above it, so a highlight near the foot of a page opened the page
        // after the one it was drawn on, with nothing marked on it, and that
        // page was then saved as the reader's own choice. The chapter load
        // above has already anchored this chapter's marks.
        if let anchored = anchoredRanges[annotation.id] {
            land(onOffset: anchored.location, because: .mark)
        }
        positionOrigin = .chosen
        scheduleSave()
    }

    /// Seeds the marks made in earlier sessions.
    public func loadAnnotations(_ stored: [Annotation]) {
        annotations = stored.sorted(by: Annotation.readingOrder)
    }

    public func remove(_ annotation: Annotation) {
        annotations.removeAll { $0.id == annotation.id }
        onDeleteAnnotation?(annotation)
    }

    /// True when this page already carries a bookmark, so the control can be a
    /// toggle rather than a way to accumulate duplicates.
    public var isPageBookmarked: Bool {
        bookmarkOnCurrentPage != nil
    }

    /// The bookmark on the page being shown, by where it is anchored — see
    /// `anchoredRanges` — and by its stored offset only when it has not been.
    public var bookmarkOnCurrentPage: Annotation? {
        guard let page = currentPage, let href = currentSpineHref else { return nil }
        return annotations.first { annotation in
            guard annotation.kind == .bookmark, annotation.locator.matchesHref(href),
                  let place = anchoredRanges[annotation.id]?.location
                      ?? annotation.locator.locations?.charOffset
            else { return false }
            return NSLocationInRange(place, page.characterRange)
        }
    }

    public func toggleBookmark() {
        if let existing = bookmarkOnCurrentPage {
            remove(existing)
        } else {
            annotate(kind: .bookmark)
        }
    }

    /// Where an annotation on this chapter lives, in the same terms as a
    /// reading position so the two restore through the same code.
    private func locator(forRange range: NSRange) -> ReadiumLocator {
        let href = currentSpineHref ?? ""
        let length = (layout?.attributedText.string as NSString?)?.length ?? 0
        let total = max(length, 1)
        let chapterProgress = Double(range.location) / Double(total)
        let overall = (package?.spine.count ?? 0) > 0
            ? (Double(chapterIndex) + chapterProgress) / Double(package?.spine.count ?? 1)
            : chapterProgress
        // Guarded on the length, not merely clamped: a bookmark is legal on a
        // page with no text at all, and `attribute(at:)` raises on any index
        // into an empty string — clamping to `total - 1` still passed it 0.
        let fragment = length > 0
            ? layout?.attributedText
                .attribute(.issaFragmentID, at: min(range.location, length - 1), effectiveRange: nil) as? String
            : nil
        return ReadiumLocator(
            href: href,
            type: "application/xhtml+xml",
            title: chapterTitle,
            locations: .init(
                fragments: fragment.map { [$0] },
                progression: chapterProgress,
                totalProgression: overall,
                charOffset: range.location,
                sourceOffset: layout?.offsets.source(at: range.location),
            ),
            text: layout.flatMap {
                LocatorAnchoring.quote(from: $0.attributedText.string, at: range.location,
                                       length: min(range.length, 200))
            },
        )
    }

    /// Stored highlights that fall on the current page, one block per mark.
    ///
    /// Grouped rather than flattened into a list of rectangles, because each
    /// mark is now painted as a single shape: the flat list lost the boundary
    /// between one highlight and the next, and filling its rectangles one by
    /// one composited the tint over itself wherever two lines met — a darker
    /// band at every seam of every wrapped highlight.
    func highlightBlocks(on page: RenderedPage) -> [PageSurface.AnnotationBlock] {
        guard let layout, let href = currentSpineHref else { return [] }
        return highlightBlocks(on: page, in: layout, href: href, ranges: anchoredRanges)
    }

    private func highlightBlocks(
        on page: RenderedPage, in layout: ChapterLayout, href: String, ranges anchoredRanges: [String: NSRange],
    ) -> [PageSurface.AnnotationBlock] {
        var result: [PageSurface.AnnotationBlock] = []
        for annotation in annotations where annotation.kind != .bookmark {
            guard annotation.locator.matchesHref(href) else { continue }
            // Resolved when the chapter loaded, not here: this runs inside a
            // view's body, once per narrated sentence. The range found, not the
            // excerpt's length from its start: the words can be shorter now
            // than when they were stored.
            guard let range = anchoredRanges[annotation.id] else { continue }
            let lines = layout.lines(forRange: range, on: page)
            guard !lines.isEmpty else { continue }
            result.append(PageSurface.AnnotationBlock(lines: lines, tint: annotation.tint))
        }
        return result
    }

    /// Where a stored mark is in the chapter as it reads now.
    ///
    /// A highlight by its own words, and by the recorded offset only when they
    /// cannot be found. This used to be the offset alone, which made every
    /// highlight in a book hostage to the chapter rendering to exactly the same
    /// length for ever — and the day the renderer stopped keeping the stray
    /// space at the start of every paragraph, every highlight in every book
    /// would have been painted a character further along for each paragraph
    /// above it.
    ///
    /// The words are looked for by `LocatorAnchoring.nearestOccurrence`, the
    /// search a reading position's quote goes through too:
    ///
    /// - every copy in the chapter is found, and the one nearest the recorded
    ///   offset wins, so a phrase highlighted twice resolves to the copy the
    ///   reader marked rather than the first one in the chapter;
    /// - whitespace is matched by the run, so a mark across a paragraph break —
    ///   stored with a space where the chapter has a newline, or with two if it
    ///   was made under the old renderer — is found at all;
    /// - a short mark is matched by whole words, and placed by the words stored
    ///   before it, so a one-word highlight lands neither inside "then" nor on
    ///   the next "the" along.
    ///
    /// A bookmark marks a place rather than words — its excerpt is the top of
    /// its page, or the chapter's title on a page with no text at all — so it
    /// is resolved the way a reading position is, by
    /// `LocatorAnchoring.characterOffset`: the sentence it was made in, the
    /// words at the top of its page, then its offset. It comes back as a range
    /// of no length.
    static func anchoredRange(
        of annotation: Annotation, in text: String, fragmentRanges: [String: NSRange] = [:],
    ) -> NSRange? {
        if annotation.kind == .bookmark {
            return LocatorAnchoring.characterOffset(
                for: annotation.locator, in: text, fragmentRanges: fragmentRanges,
            ).map { NSRange(location: $0, length: 0) }
        }
        let recorded = annotation.locator.locations?.charOffset
        if let found = LocatorAnchoring.nearestOccurrence(
            of: annotation.excerpt, in: text, near: recorded,
            before: annotation.locator.text?.before)
        {
            return found
        }
        // The words are not in the chapter any more — another edition, or a
        // publisher's re-export. The recorded offset is a better guess than
        // painting the mark somewhere arbitrary.
        guard let recorded, recorded >= 0 else { return nil }
        return NSRange(location: recorded, length: (annotation.excerpt as NSString).length)
    }

    // MARK: - Progress

    /// Position writes are debounced: a reader turning pages quickly should not
    /// generate a request per page, and the server treats rapid equal-timestamp
    /// writes as conflicts.
    ///
    /// With a ceiling, though. A pure trailing-edge debounce is starved by
    /// anything that keeps resetting it, and narration does exactly that —
    /// dialogue-heavy passages cross a sentence boundary faster than every two
    /// seconds, so an hour of listening would have written nothing at all,
    /// which is the loss the debounce exists to prevent.
    private static let saveDebounce: Duration = .seconds(2)
    private static let saveMaximumWait: TimeInterval = 20

    func scheduleSave() {
        let now = Date()
        if let first = firstUnsavedChangeAt, now.timeIntervalSince(first) >= Self.saveMaximumWait {
            saveTask?.cancel()
            firstUnsavedChangeAt = nil
            beginSave()
            return
        }
        if firstUnsavedChangeAt == nil { firstUnsavedChangeAt = now }

        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDebounce)
            guard !Task.isCancelled, let self else { return }
            self.firstUnsavedChangeAt = nil
            self.beginSave()
        }
    }

    /// Starts the write, in a task the debounce does not own.
    ///
    /// This separation is the whole point. `saveTask` used to both wait *and*
    /// write, and `scheduleSave` cancels it on every page turn and every
    /// narrated sentence — so a change arriving while the previous save was
    /// already inside `POST /positions` cancelled the request. A full day of
    /// logs shows the result: hundreds of
    /// `request failed code=-999 … NSLocalizedDescription=cancelled` on
    /// `/positions`, each followed by `sync mutation failed … retryable=true`.
    /// Nothing was lost — the mutation queue is written before the send — but
    /// no position reached the server until some later drain happened to
    /// survive, and the log was unreadable.
    ///
    /// So the debounce now cancels only the *wait*. Once a write has begun it
    /// runs to completion.
    ///
    /// Chained on the previous write rather than run beside it: two position
    /// POSTs for one book race, and the server treats rapid writes with equal
    /// timestamps as conflicts. The debounce collapses bursts, so the chain is
    /// at most a link or two deep.
    private func beginSave() {
        let previous = saveInFlight
        saveInFlight = Task { [weak self] in
            await previous?.value
            await self?.saveProgress()
        }
    }

    /// Drops a save that has not run yet.
    ///
    /// Sign-out calls it: the screen holds this model beyond the account, and
    /// a debounced write two seconds out otherwise fired for an account that
    /// had already left.
    public func cancelPendingSave() {
        saveTask?.cancel()
        saveTask = nil
        // The in-flight write too, and only here. Sign-out is the one caller,
        // and a POST already on the wire is being sent with a token that has
        // just been revoked -- which is the one case where cancelling a request
        // mid-flight is the correct thing to do rather than the bug above.
        saveInFlight?.cancel()
        saveInFlight = nil
        firstUnsavedChangeAt = nil
    }

    /// The page on screen as a position. The reader's place, except while the
    /// page is showing them something else: anything that says where the
    /// reader is asks `readersPlace()`.
    func placeOnScreen() -> ReaderPlace? {
        catchUpWithScroll()
        // `spine.indices` alongside the rest, like every other reader of this
        // pair: `chapterIndex` and `package` are set independently, and a bare
        // subscript here is the one place that would trap rather than log.
        guard let package, let layout, let page = currentPage,
              package.spine.indices.contains(chapterIndex)
        else { return nil }
        let href = package.spine[chapterIndex].href

        // Anchor on the first fragment that begins on this page when there is
        // one: it survives a font or margin change, which a page number does
        // not. Beginning on it, not merely covering its first character — the
        // fragment across the page break began on the page before, and a
        // position anchored there came back a page early on every open.
        // Bounds-checked inside: `.ensuresExtraLineFragment` can append a
        // synthetic zero-length trailing page at the chapter's length.
        //
        // A chapter that scrolls names the one its first line is in instead,
        // and the offset says where in it: the next to begin can be most of a
        // screen further down.
        let fragment = scroll == nil
            ? layout.firstFragment(beginningOn: page) : layout.fragment(at: page.characterRange.location)

        let chapterProgress = layout.progression(of: page)
        let overall = package.bookProgress(spineIndex: chapterIndex, within: chapterProgress)

        // Two anchors beyond the fragment: the character offset, and the words
        // that were on screen. Between them a position survives a font change,
        // a different device, and a chapter the publisher has since revised.
        let offset = page.characterRange.location
        let locator = ReadiumLocator(
            href: href,
            type: "application/xhtml+xml",
            title: chapterTitle,
            locations: .init(
                fragments: fragment.map { [$0] },
                progression: chapterProgress,
                totalProgression: overall,
                charOffset: offset,
                sourceOffset: layout.offsets.source(at: offset),
            ),
            text: LocatorAnchoring.quote(from: layout.attributedText.string, at: offset),
        )
        return ReaderPlace(
            locator: locator, chapter: chapterIndex, offset: offset, characters: page.characterRange,
            line: scroll == nil ? nil : layout.line(ofCharacter: offset),
            overall: overall, hasVoice: narrationIsOn(page: page, of: layout, inDocument: href))
    }

    public func saveProgress() async {
        // The one door every save comes through — the debounce, the flush on
        // going to the background, the save on closing, the release of a
        // reader kept for its narration — so the one place a check for a
        // newer place can hold them. Nothing is claimed: the save is owed,
        // and made when the hold lifts (`releaseLatestPlaceHold`).
        if holdsSavesForLatestPlace {
            guard latestPlaceQuestionWentUnseen() else {
                saveWaitingOnLatestPlace = true
                IssaLog.info("position not saved", ["book": book.title, "reason": "awaitingLatestPlace"])
                return
            }
            // Never seen, so never answered: the reader read on as before
            // there was a question, and this save is theirs. The place is not
            // taken as known, and the gap is cleared, so the next time the
            // reader is on screen or the app comes to the front, it is asked
            // again (and this save, newer, is what it is compared with).
            IssaLog.warning("latest place question unseen", ["book": book.uuid])
            latestPlaceOffer = nil
            latestPlaceOfferedAt = nil
            latestPlaceOfferedOn = nil
            owedPlace = nil
            latestPlaceLanding = nil
            lastLatestPlaceCheck = nil
            holdsSavesForLatestPlace = false
            saveWaitingOnLatestPlace = false
        }
        guard let shown = readersPlace() else {
            IssaLog.info("position not saved", ["book": book.title, "reason": "noPage"])
            return
        }
        let (locator, overall) = (shown.locator, shown.overall)
        // Decided now, against the page being saved, rather than after the
        // write below: the reader can turn the page while it is in flight, and
        // the anchor has to be judged against the place this save is about.
        let narrationBelongsToSave = isPlaying || shown.hasVoice
        // The page that was last written or restored, with the narration where
        // it was left, is not news: writing it again would only give it a newer
        // stamp than whatever another device has read since. A page the voice
        // is moving through goes on being saved, for the anchor that moves
        // within it; one the voice is paused on is saved once.
        let place = SettledPlace(shown, anchor: narrationBelongsToSave ? readalong?.currentAnchor : nil)
        if settledPlace?.covers(place, page: shown.line ?? shown.characters) == true {
            IssaLog.info("position not saved", ["book": book.title, "reason": "unmoved"])
            // The widget still learns what changed besides the place, such as
            // the voice having stopped, which nothing else tells it for a
            // reader that stays open.
            publishSnapshot(progress: overall)
            return
        }
        // Claimed now, so a save made while this write waits compares against
        // it rather than against the place before.
        let previousPlace = settledPlace
        placeWrites += 1
        let write = placeWrites
        settledPlace = place
        // Recorded locally first: a chapter read with no signal must not be
        // lost, and the drain collapses a run of page turns to one write.
        let timestamp = ProgressService.now()
        let accepted: Bool
        if let enqueuePosition {
            accepted = await enqueuePosition(locator, timestamp, positionOrigin)
        } else if case let .server(session) = source {
            accepted = (try? await ProgressService(client: session.client)
                .save(locator, for: book.uuid, timestamp: timestamp, format: openedEdition)) != nil
        } else {
            // A local book with nowhere to keep its place: refused, so nothing
            // below records an anchor for a position that went nowhere.
            accepted = false
        }
        // Only a position that was actually taken reaches the widget. A
        // refused one — or one with no account left to take it, which is what
        // the flush on closing the screen finds after a sign-out — used to be
        // published regardless, so the Home Screen showed a place the book
        // was never at, or the book of an account that had left.
        if accepted {
            // This reader's own write is not news when a check next asks. One
            // kept on the device until the server is asked is no answer to
            // whatever the server turns out to hold.
            lastWrittenStamp = timestamp
            if placeIsUnchecked?() != true { adoptPlaceStamp(timestamp) }
            publishSnapshot(progress: overall)
            history?.passing(historyPlace(shown))
        } else if placeWrites == write {
            // Nothing newer has claimed the place since: it was never taken.
            settledPlace = previousPlace
        }

        // The anchor, while the narration is part of where the reader is. The
        // locator above is a fraction of the *text*; this is a file and an
        // offset, which is the only thing the audiobook engine can act on — and
        // the whole reason switching to the car mid-book can now land on the
        // same sentence.
        //
        // Only when the position was accepted, exactly as the audiobook's
        // fifteen-second writer has it. The anchor is the *more* durable half —
        // `ListeningResume`'s first rung starts the car from it, and
        // `resolveLanding` opens the book from it — so writing one for a page
        // the guard has just refused lands the place anyway, and the next car
        // start resolves to precisely where the refusal was protecting against,
        // reports success, and releases the hold on the way past. This half of
        // the rule was written for the listening writer and never given to the
        // reader's twin.
        //
        // And only while the voice is playing, or paused on this very page.
        // `currentAnchor` is the sentence the voice last reached, and a pause
        // keeps it — so a reader who paused at a fifth of the way through and
        // read on silently to seven tenths re-stamped that fifth with the
        // current time on every page turn. The anchor was always a beat newer
        // than the position, `ListeningResume`'s age rung could never set it
        // aside, and the car started at the paused sentence and then wrote the
        // reader's place over with it.
        if accepted, narrationBelongsToSave, let anchor = readalong?.currentAnchor {
            await recordAudioAnchor?(anchor)
        }
    }

    /// Publishes the small record the widget reads.
    ///
    /// The publisher decides whether anything moved enough to be worth the
    /// widget's reload budget; this just hands it the current state.
    ///
    /// Internal rather than private so `DepartedReaderTests` can make the
    /// publish an open makes without a server to open from.
    func publishSnapshot(progress: Double) {
        // The widget is outside the app, and a book from the reader's files
        // never leaves it. `CurrentBookPublisher` refuses one as well.
        guard publishesToSystem else { return }
        let snapshot = ReadingSnapshot(
            progress: progress,
            chapter: placeTitle,
            remaining: book.narrationDuration.map { $0 * (1 - progress) },
            isPlaying: isPlaying,
        )
        // Through the app, which knows whose reader this is.
        if let publishReading {
            publishReading(snapshot)
            return
        }
        // One publisher for the whole app: the cover latch, the ownership rule
        // and the reload all live there, because two surfaces writing one file
        // is what made the widget flip between books.
        snapshot.publish(book: book, session: readerSession, to: .shared)
    }
}

/// What one reader publish says about its book.
struct ReadingSnapshot {
    var progress: Double
    var chapter: String?
    var remaining: TimeInterval?
    var isPlaying: Bool

    @MainActor
    func publish(book: Book, session: Session?, to publisher: CurrentBookPublisher) {
        publisher.publish(
            book: book,
            session: session,
            progress: progress,
            chapter: chapter,
            remaining: remaining,
            isPlaying: isPlaying,
            as: .reading(book.uuid),
        )
    }
}

// MARK: - The narration extraction

/// The one narration extraction a reader can revoke.
///
/// `open` runs again when a rotation changes the page size mid-open, and the
/// second run starts its own extraction while the first is still writing —
/// `Task.detached` does not inherit the cancellation that replaced its opener,
/// and the awaiting open only wakes when the work is done. The handle was a
/// bare optional: the second open overwrote it, so a removal then revoked the
/// extraction that was merely queued behind the lock and waited, on the main
/// actor, for the one actually writing; and when that one finished, the first
/// open cleared the handle unconditionally, leaving the second's extraction
/// beyond reach.
///
/// So the slot revokes whatever it held when it is taken — the open that
/// started it has been superseded, and an extraction skips the files that
/// already exist, so the newer one loses nothing — and gives itself up only
/// for the extraction that still holds it.
struct ExtractionSlot {
    private var extraction: Task<[String: URL]?, Never>?

    /// Takes the slot, revoking the extraction that held it.
    mutating func hold(_ task: Task<[String: URL]?, Never>) {
        extraction?.cancel()
        extraction = task
    }

    /// Gives the slot up, if `task` still holds it. A superseded extraction
    /// finishing late has nothing to give up.
    mutating func release(_ task: Task<[String: URL]?, Never>) {
        if extraction == task { extraction = nil }
    }

    /// Revokes whichever extraction holds the slot. A no-op when none does,
    /// which is almost always.
    func cancel() {
        extraction?.cancel()
    }

    /// Whether an extraction holds the slot.
    var isHeld: Bool { extraction != nil }
}

// MARK: - The publisher's font

extension ReaderModel {
    /// Every stylesheet the book declares, parsed, keyed by archive path.
    ///
    /// Read whole rather than lazily: a book has two or three sheets and they
    /// are small, and doing it here means a chapter parse never touches the
    /// archive for anything but its own text and pictures.
    static func styleSheets(in package: EPUBPackage) -> [String: EPUBStyleSheet] {
        var sheets: [String: EPUBStyleSheet] = [:]
        for href in EPUBFontResolver.stylesheets(in: package) {
            guard let data = try? package.archive.read(href),
                  let css = String(data: data, encoding: .utf8)
                      ?? String(data: data, encoding: .isoLatin1)
            else { continue }
            var sheet = EPUBStyleSheet()
            sheet.add(css: css)
            if !sheet.isEmpty { sheets[href] = sheet }
        }
        return sheets
    }

    /// Finds the face this book asks to be set in, and makes it usable.
    ///
    /// Extracted rather than read in place: `CTFontManagerRegisterFontsForURL`
    /// wants a file, and the font is a member of a zip. It lands in the app's
    /// own font directory under the book's uuid, so two books shipping
    /// different files both called "Minion Pro" cannot collide — registration
    /// is process-wide, and the second would otherwise render in the first's
    /// face.
    func resolvePublisherFont(in package: EPUBPackage) {
        let resolution = EPUBFontResolver.resolve(in: package)
        publisherFont = resolution
        guard case let .found(face) = resolution else {
            style.publisherFamily = nil
            if case let .unavailable(reason) = resolution, reason != .noEmbeddedFont {
                IssaLog.info("publisher font unusable", [
                    "book": book.title, "reason": String(describing: reason),
                ])
            }
            return
        }
        // A local book's face goes in its own folder, for the reason its
        // narration does; a server book's in `Fonts/<uuid>/`.
        let prepared = switch source {
        case .server: CustomFonts.prepareExtractedDirectory(bookUUID: book.uuid)
        case let .local(files): CustomFonts.prepareExtractedDirectory(at: files.fonts)
        }
        guard let directory = prepared else { style.publisherFamily = nil; return }

        // Every member of the family, not only the one the page is set in.
        // CoreText never synthesises an oblique — `withItalicTrait()` returns
        // the upright face when the family has no italic member — so a book
        // registered one file at a time is a book with no emphasis anywhere in
        // it, which is the fault this release is about.
        var registered: [String] = []
        var chosen: String?
        for member in EPUBFontResolver.members(of: face.family, in: package) {
            guard let data = try? package.archive.read(member.path) else { continue }
            // Named by the whole archive path, flattened: two members of one
            // family can be `regular/Body.otf` and `italic/Body.otf`, and by
            // last path component alone the second would overwrite the first.
            let name = member.path.replacingOccurrences(of: "/", with: "_")
            let url = directory.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) {
                try? data.write(to: url, options: .atomic)
            }
            // The family CoreText files it under, which is not always the one
            // the stylesheet called it: a foundry that ships its italic as its
            // own family puts it out of reach of the upright's italic trait,
            // and this log line is how that is diagnosed rather than guessed.
            guard let family = CustomFonts.register(url) else { continue }
            registered.append(family)
            // The page is set in the member `resolve` picked — the upright one
            // — and not merely in whichever member was declared first.
            if member.path == face.path { chosen = family }
        }

        guard let family = chosen ?? registered.first else {
            style.publisherFamily = nil
            return
        }
        style.publisherFamily = family
        IssaLog.info("publisher font", [
            "book": book.title,
            "declared": face.family,
            "family": family,
            "members": registered.joined(separator: ", "),
        ])
    }

    /// What to tell the reader about this book's own face.
    public var publisherFontDescription: String {
        switch publisherFont {
        case let .found(face):
            style.publisherFamily.map { _ in face.family } ?? "This book's font couldn't be read."
        case .unavailable(.noEmbeddedFont), .none:
            "This book doesn't include a font."
        case let .unavailable(.unreadableFormat(format)):
            "This book's font is \(format.uppercased()), which iOS can't display."
        case .unavailable(.obfuscated):
            "This book's font is locked by its publisher."
        }
    }

    /// Whether choosing the publisher's font would actually change anything.
    public var hasPublisherFont: Bool { style.publisherFamily != nil }
}

import Foundation
import IssaCore
import IssaEPUB
import IssaRender
import Testing

@testable import IssaReader_iOS

/// A reader asking the server for a newer place before it writes its own.
///
/// A reader left open on one device while the book is read on another used to
/// write its old page, stamped as the newest, over the place the other device
/// had reached — on the next page turn, on going to the background, or on
/// closing. The check holds this reader's saves while it asks; every way the
/// hold can end has to let the reader's next move be written, once, or the
/// reader silently stops saving.
///
/// The app's half — when the check is asked for, and the hook that fetches the
/// place — is `AppModel`'s; these tests install the hook themselves.
@Suite("Asking for a newer place")
@MainActor
struct LatestPlaceTests {
    static let pageSize = CGSize(width: 340, height: 560)

    /// Three chapters long enough to run to many pages each, every paragraph
    /// with an id a place can name.
    static func book(breakingChapterTwo: Bool = false) -> Data {
        let sentence = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 12)
        func body(_ chapter: Int) -> String {
            (0 ..< 40).map { "<p id=\"c\(chapter)p\($0)\">\($0) \(sentence)</p>" }.joined()
        }
        return TestEPUB.data(chapters: [
            .init(id: "ch1", title: "Chapter One", body: body(1)),
            .init(id: "ch2", title: "Chapter Two",
                  body: breakingChapterTwo ? "<p>A <b>broken chapter</p>" : body(2)),
            .init(id: "ch3", title: "Chapter Three", body: body(3)),
        ])
    }

    /// When the place this reader opens on was written: an hour ago, in epoch
    /// milliseconds, as the server keeps it.
    static let openedStamp = (ProgressService.now() - 3_600_000).rounded()
    /// When another device wrote a newer place: half an hour later.
    static let newerStamp = openedStamp + 1_800_000

    static func place(
        _ href: String, fragment: String?, total: Double?, at timestamp: Double,
    ) -> StoredPosition {
        StoredPosition(
            locator: ReadiumLocator(
                href: href, type: "application/xhtml+xml",
                locations: .init(fragments: fragment.map { [$0] }, totalProgression: total)),
            timestamp: timestamp)
    }

    /// Where the reader was when this device opened the book: part way
    /// through the first chapter.
    static let openedPlace = place("OEBPS/ch1.xhtml", fragment: "c1p20", total: 0.17, at: openedStamp)
    /// Where another device has since got to: the second chapter.
    static let newerElsewhere = place("OEBPS/ch2.xhtml", fragment: "c2p20", total: 0.63, at: newerStamp)

    /// The book opened on `openedPlace`, its writes recorded, and the hook
    /// answering from `answers`.
    private func opened(
        _ answers: LatestPlaceAnswers, epub: Data = Self.book(),
    ) async throws -> (model: ReaderModel, opening: ReaderOpening, writes: Writes) {
        let opening = try ReaderOpening(epub: epub, position: Self.openedPlace)
        let model = opening.model()
        let writes = Writes()
        model.enqueuePosition = { locator, _, origin in
            writes.record(locator, origin)
            return true
        }
        model.fetchLatestPosition = { await answers.answer() }
        await model.open(pageSize: Self.pageSize)
        try #require(model.phase == .ready)
        try #require(model.chapterIndex == 0)
        try #require(model.pageCount > 5, "the chapter has to run to several pages")
        return (model, opening, writes)
    }

    /// The end every way out of the hold has to reach: the reader turns a
    /// page, and it is written — once.
    private func expectTheNextMoveIsWrittenOnce(
        _ model: ReaderModel, _ writes: Writes, sourceLocation: SourceLocation = #_sourceLocation,
    ) async {
        let before = writes.count
        await model.nextPage()
        await model.saveProgress()
        await model.saveProgress()
        #expect(writes.count == before + 1, "a move after the hold was not written exactly once",
                sourceLocation: sourceLocation)
        #expect(writes.last?.origin == .chosen, sourceLocation: sourceLocation)
    }

    // MARK: - Not newer, or no answer

    @Test("a page turned during the check is held, then written once when the server has nothing newer")
    func aTurnDuringTheCheckIsWrittenOnceWhenNothingIsNewer() async throws {
        let answers = LatestPlaceAnswers(Self.openedPlace, holding: true)
        defer { answers.release() }
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }

        model.checkLatestPlace()
        try #require(await answers.waitUntilAsked())
        await model.nextPage()
        let turned = try #require(model.currentPage).characterRange.location
        await model.saveProgress()
        #expect(writes.count == 0, "a save went out while the server was being asked")

        answers.release()
        await model.latestPlaceTask?.value
        #expect(await waitUntil { writes.count == 1 }, "the held turn was never written")
        #expect(writes.last?.locator.locations?.charOffset == turned)
        #expect(writes.last?.origin == .chosen)
        await model.saveProgress()
        #expect(writes.count == 1, "the held turn was written twice")
        #expect(model.latestPlaceOffer == nil)

        await expectTheNextMoveIsWrittenOnce(model, writes)
    }

    /// A timeout and a failed request both reach the reader as no answer.
    @Test("no answer from the server lifts the hold, and the held turn is written once")
    func noAnswerLiftsTheHold() async throws {
        let answers = LatestPlaceAnswers(nil, holding: true)
        defer { answers.release() }
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }

        model.checkLatestPlace()
        try #require(await answers.waitUntilAsked())
        await model.nextPage()
        await model.saveProgress()
        answers.release()
        await model.latestPlaceTask?.value

        #expect(await waitUntil { writes.count == 1 })
        await model.saveProgress()
        #expect(writes.count == 1)
        #expect(model.latestPlaceOffer == nil)
        await expectTheNextMoveIsWrittenOnce(model, writes)
    }

    // MARK: - Newer

    @Test("a newer place in another chapter is asked about in plain words, and nothing is saved meanwhile")
    func aNewerPlaceElsewhereIsOffered() async throws {
        let answers = LatestPlaceAnswers(Self.newerElsewhere, holding: true)
        defer { answers.release() }
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }

        model.checkLatestPlace()
        try #require(await answers.waitUntilAsked())
        await model.nextPage()
        await model.saveProgress()
        answers.release()
        await model.latestPlaceTask?.value

        let offer = try #require(model.latestPlaceOffer)
        #expect(offer.message
            == "You read this book on another device more recently, up to Chapter Two (63%).")
        #expect(offer.position == Self.newerElsewhere)
        #expect(ReaderModel.latestPlaceTitle == "Go to your latest place?")
        #expect(ReaderModel.latestPlaceGoThere == "Go There")
        #expect(ReaderModel.latestPlaceStayHere == "Stay Here")

        // The flush on going to the background, with the question still up.
        await model.saveProgress()
        try await Task.sleep(for: .milliseconds(200))
        #expect(writes.count == 0, "the old page was written over the newer place")
        // And the question is not asked again over itself.
        model.checkLatestPlace()
        #expect(answers.asked == 1)
        #expect(model.latestPlaceOffer == offer)
    }

    @Test("Go There lands on the server's place, writes nothing, and the next move is written")
    func goThereLandsAndWritesNothing() async throws {
        let answers = LatestPlaceAnswers(Self.newerElsewhere, holding: true)
        defer { answers.release() }
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }
        model.checkLatestPlace()
        try #require(await answers.waitUntilAsked())
        await model.nextPage()
        await model.saveProgress()
        answers.release()
        await model.latestPlaceTask?.value
        let offer = try #require(model.latestPlaceOffer)

        model.answerLatestPlace(offer, goThere: true)
        #expect(model.latestPlaceOffer == nil, "the offer is taken down before anything else")
        // The television waits on this task before it starts narration, so
        // the page has to be on the server's place by the time it finishes.
        await model.latestPlaceTask?.value
        #expect(model.chapterIndex == 1)
        let layout = try #require(model.layout)
        #expect(layout.page(containingFragment: "c2p20")?.index == model.pageIndex,
                "the page is not the one the server's place names")
        #expect(model.knownPlaceStamp == Self.newerStamp)

        await model.saveProgress()
        await model.saveProgress()
        try await Task.sleep(for: .milliseconds(200))
        #expect(writes.count == 0, "Go There wrote the place the server already has, or the turn it gave up")

        await expectTheNextMoveIsWrittenOnce(model, writes)
        #expect(writes.last?.locator.href == "OEBPS/ch2.xhtml")
    }

    @Test("Go There on a paused read-along forgets the paused sentence, and closing writes nothing")
    func goThereOnAPausedReadAlongForgetsTheVoice() async throws {
        let stored = StoredPosition(
            locator: ReadiumLocator(
                href: "OEBPS/ch01.xhtml", type: "application/xhtml+xml",
                locations: .init(progression: 0, totalProgression: 0)),
            timestamp: Self.openedStamp)
        let opening = try ReaderOpening(epub: ReaderOpening.readalongFixture(), position: stored)
        defer { opening.tearDown() }
        let model = opening.model()
        let writes = Writes()
        model.enqueuePosition = { locator, _, origin in
            writes.record(locator, origin)
            return true
        }
        await model.open(pageSize: Self.pageSize)
        try #require(model.phase == .ready)
        try #require(model.chapterIndex == 0)
        let timeline = try #require(model.timeline)
        let paused = try #require(timeline.firstEntry(inDocument: "OEBPS/ch02.xhtml"))

        // The voice paused in chapter two, and the reader read back to one
        // in silence: the paused sentence is where the other device's place
        // is about to land.
        try #require(await model.resumeNarration(at: paused, playing: false))
        await model.go(toChapter: 0)
        model.cancelPendingSave()
        try #require(model.readalong?.activeEntry == paused)
        try #require(model.readalong?.player.isPlaying == false)
        let before = writes.count

        // Stamped after anything this reader can have written so far.
        let answers = LatestPlaceAnswers(StoredPosition(
            locator: ReadiumLocator(
                href: "OEBPS/ch02.xhtml", type: "application/xhtml+xml",
                locations: .init(fragments: [paused.fragmentID], totalProgression: 0.7)),
            timestamp: ProgressService.now() + 1_000))
        model.fetchLatestPosition = { await answers.answer() }
        model.checkLatestPlace()
        await model.latestPlaceTask?.value
        let offer = try #require(model.latestPlaceOffer)
        model.answerLatestPlace(offer, goThere: true)
        await model.latestPlaceTask?.value

        #expect(model.chapterIndex == 1)
        #expect(model.readalong?.activeEntry == nil, "the paused sentence outranks the page landed on")
        #expect(!model.hasNarrationMarker)
        await model.saveProgress()
        #expect(writes.count == before, "closing on the place landed on wrote it again")
    }

    @Test("Go There to a chapter that will not open keeps the page and lifts the hold")
    func goThereToAChapterThatWillNotOpen() async throws {
        let answers = LatestPlaceAnswers(Self.newerElsewhere)
        let (model, opening, writes) = try await opened(answers, epub: Self.book(breakingChapterTwo: true))
        defer { opening.tearDown() }
        let before = (model.chapterIndex, model.pageIndex)
        model.checkLatestPlace()
        await model.latestPlaceTask?.value
        let offer = try #require(model.latestPlaceOffer)

        model.answerLatestPlace(offer, goThere: true)
        await model.latestPlaceTask?.value

        #expect(model.phase == .ready)
        #expect(model.chapterIndex == before.0)
        #expect(model.pageIndex == before.1)
        #expect(model.chapterNotice?.message.contains("Chapter Two") == true,
                "the reader is not told why the page did not move")
        #expect(model.knownPlaceStamp == Self.newerStamp, "the same place would be asked about again")
        await model.saveProgress()
        #expect(writes.count == 0)
        await expectTheNextMoveIsWrittenOnce(model, writes)
    }

    @Test("Stay Here writes nothing by itself, and the next page turn is written as the reader's choice")
    func stayHereWritesNothingUntilTheNextTurn() async throws {
        let answers = LatestPlaceAnswers(Self.newerElsewhere)
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }
        let here = (model.chapterIndex, model.pageIndex)
        model.checkLatestPlace()
        await model.latestPlaceTask?.value
        let offer = try #require(model.latestPlaceOffer)

        model.answerLatestPlace(offer, goThere: false)

        #expect(model.latestPlaceOffer == nil)
        #expect(model.chapterIndex == here.0)
        #expect(model.pageIndex == here.1)
        #expect(model.knownPlaceStamp == Self.newerStamp)
        await model.saveProgress()
        try await Task.sleep(for: .milliseconds(200))
        #expect(writes.count == 0, "Stay Here wrote the page without a move")
        await expectTheNextMoveIsWrittenOnce(model, writes)
    }

    @Test("Stay Here after a page turned during the check writes that turn, once")
    func stayHereWritesTheTurnThatWaited() async throws {
        let answers = LatestPlaceAnswers(Self.newerElsewhere, holding: true)
        defer { answers.release() }
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }
        model.checkLatestPlace()
        try #require(await answers.waitUntilAsked())
        await model.nextPage()
        let turned = try #require(model.currentPage).characterRange.location
        await model.saveProgress()
        answers.release()
        await model.latestPlaceTask?.value
        let offer = try #require(model.latestPlaceOffer)

        model.answerLatestPlace(offer, goThere: false)

        #expect(await waitUntil { writes.count == 1 }, "the turn made while asking was lost")
        #expect(writes.last?.locator.href == "OEBPS/ch1.xhtml")
        #expect(writes.last?.locator.locations?.charOffset == turned)
        await model.saveProgress()
        #expect(writes.count == 1)
        await expectTheNextMoveIsWrittenOnce(model, writes)
    }

    /// Turned down once, a place is known; only a newer one is asked about.
    @Test("the same server place is not asked about twice")
    func theSamePlaceIsNotAskedAboutTwice() async throws {
        let answers = LatestPlaceAnswers(Self.newerElsewhere)
        let (model, opening, _) = try await opened(answers)
        defer { opening.tearDown() }
        // So that the gap between checks is not what stops the second question.
        model.latestPlaceRecheckInterval = 0
        model.checkLatestPlace()
        await model.latestPlaceTask?.value
        let first = try #require(model.latestPlaceOffer)
        model.answerLatestPlace(first, goThere: false)

        model.checkLatestPlace()
        await model.latestPlaceTask?.value
        #expect(answers.asked == 2, "the second check has to have asked")
        #expect(model.latestPlaceOffer == nil, "the place turned down was offered again")

        // A place newer still is news.
        answers.place = Self.place(
            "OEBPS/ch3.xhtml", fragment: "c3p5", total: 0.7, at: Self.newerStamp + 60_000)
        model.checkLatestPlace()
        await model.latestPlaceTask?.value
        #expect(model.latestPlaceOffer?.position == answers.place)
    }

    /// Another device saved the page this one has just turned to: the server
    /// already has it, and writing it again would only re-stamp it.
    @Test("a newer place on the page on screen is taken without asking, and not written again")
    func aNewerPlaceOnThePageOnScreenIsTaken() async throws {
        let answers = LatestPlaceAnswers(nil, holding: true)
        defer { answers.release() }
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }
        var published = 0
        model.publishReading = { _ in published += 1 }
        model.checkLatestPlace()
        try #require(await answers.waitUntilAsked())
        await model.nextPage()
        let layout = try #require(model.layout)
        let page = try #require(model.currentPage)
        let fragment = try #require(layout.firstFragment(beginningOn: page))
        answers.place = Self.place("OEBPS/ch1.xhtml", fragment: fragment, total: 0.2, at: Self.newerStamp)
        await model.saveProgress()
        let publishedBefore = published

        answers.release()
        await model.latestPlaceTask?.value

        #expect(model.latestPlaceOffer == nil, "a place already on screen was asked about")
        #expect(model.knownPlaceStamp == Self.newerStamp)
        // The held save runs and finds nothing to write: an unmoved page
        // still refreshes the widget, which is how its running shows.
        #expect(await waitUntil { published > publishedBefore }, "the held save never ran")
        #expect(writes.count == 0, "the page the server already has was written again")
        await expectTheNextMoveIsWrittenOnce(model, writes)
    }

    /// The stamp is taken without a page turn in the way, whose own write
    /// would stamp it later still; the turns held while asking are covered
    /// by the tests above.
    @Test("a newer place this book cannot place is noted, and the hold lifts")
    func aNewerPlaceThisBookCannotPlace() async throws {
        let answers = LatestPlaceAnswers(
            Self.place("OEBPS/a-chapter-this-edition-lacks.xhtml", fragment: nil, total: nil, at: Self.newerStamp),
            holding: true)
        defer { answers.release() }
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }
        model.checkLatestPlace()
        try #require(await answers.waitUntilAsked())

        answers.release()
        await model.latestPlaceTask?.value

        #expect(model.latestPlaceOffer == nil, "there is nowhere to go, so nothing to ask")
        #expect(model.knownPlaceStamp == Self.newerStamp, "the same place would be looked at again")
        await model.saveProgress()
        #expect(writes.count == 0)
        await expectTheNextMoveIsWrittenOnce(model, writes)
    }

    // MARK: - A question never seen

    /// An alert lets nothing be turned under it. A page that moved after the
    /// offer was put up moved because the alert never came up (a presentation
    /// it could not reach), and holding saves for it would lose the session.
    @Test("a page turned under a question that never came up is saved, and the question is dropped")
    func aPageTurnedUnderAnUnseenQuestionIsSaved() async throws {
        let answers = LatestPlaceAnswers(Self.newerElsewhere)
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }
        model.latestPlaceUnseenAfter = 0
        model.checkLatestPlace()
        await model.latestPlaceTask?.value
        try #require(model.latestPlaceOffer != nil)

        // The flush on going to the background, the page where it was when
        // the question went up: the alert may well be on screen.
        await model.saveProgress()
        #expect(writes.count == 0, "an unmoved page under the question was taken for an unseen one")
        #expect(model.latestPlaceOffer != nil)

        await model.nextPage()
        await model.saveProgress()

        #expect(writes.count == 1, "the reader's page was held behind a question nobody could see")
        #expect(model.latestPlaceOffer == nil)
        await expectTheNextMoveIsWrittenOnce(model, writes)
    }

    /// A page turned while the server was being asked comes before the
    /// question, and is no sign that the question went unseen.
    @Test("a page turned before the question went up does not count as one turned under it")
    func aTurnBeforeTheQuestionIsNotTakenForAnUnseenOne() async throws {
        let answers = LatestPlaceAnswers(Self.newerElsewhere, holding: true)
        defer { answers.release() }
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }
        model.latestPlaceUnseenAfter = 0
        model.checkLatestPlace()
        try #require(await answers.waitUntilAsked())
        await model.nextPage()
        await model.saveProgress()
        answers.release()
        await model.latestPlaceTask?.value
        try #require(model.latestPlaceOffer != nil)

        await model.saveProgress()

        #expect(writes.count == 0, "the old page was written over the newer place")
        #expect(model.latestPlaceOffer != nil)
    }

    // MARK: - Withdrawn

    /// The save on closing comes after the screen has gone. A retained model —
    /// a paused read-along — is shown again later, and asks again then; the
    /// gap between checks does not apply while saves are held.
    @Test("closing keeps the hold, and coming back asks again")
    func closingKeepsTheHoldAndComingBackAsksAgain() async throws {
        let answers = LatestPlaceAnswers(Self.newerElsewhere, holding: true)
        defer { answers.release() }
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }
        // What `AppModel.setReaderVisible` does for a reader on screen.
        model.onVisibilityChanged = { [weak model] visible in
            if visible { model?.checkLatestPlace() }
        }
        model.setReaderVisible(true)
        try #require(await answers.waitUntilAsked())
        await model.nextPage()
        let turned = try #require(model.currentPage).characterRange.location

        model.setReaderVisible(false)
        await model.saveProgress()
        answers.release()
        await model.latestPlaceTask?.value
        #expect(model.latestPlaceOffer == nil, "a reader that has closed was asked")
        #expect(writes.count == 0, "the save on closing wrote the old page over the newer place")

        model.setReaderVisible(true)
        #expect(await answers.waitUntilAsked(2), "coming back did not ask again")
        await model.latestPlaceTask?.value
        let offer = try #require(model.latestPlaceOffer)
        model.answerLatestPlace(offer, goThere: false)
        #expect(await waitUntil { writes.count == 1 }, "the turn held on closing was lost")
        #expect(writes.last?.locator.locations?.charOffset == turned)
        await expectTheNextMoveIsWrittenOnce(model, writes)
    }

    /// Offline, say, the app does not ask; a hold left over from closing must
    /// not keep the reader's turns unsaved for the rest of the session.
    @Test("a hold left by closing lifts when the reader comes back and nothing asks")
    func aHoldNothingAnswersLiftsWhenTheReaderIsBack() async throws {
        let answers = LatestPlaceAnswers(Self.newerElsewhere, holding: true)
        defer { answers.release() }
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }
        model.setReaderVisible(true)
        model.checkLatestPlace()
        try #require(await answers.waitUntilAsked())
        await model.nextPage()
        model.setReaderVisible(false)
        await model.saveProgress()
        #expect(writes.count == 0)

        model.setReaderVisible(true)

        #expect(await waitUntil { writes.count == 1 }, "the hold outlived the check it was for")
        #expect(answers.asked == 1)
        await expectTheNextMoveIsWrittenOnce(model, writes)
    }

    /// The voice playing here is the live place: an hour of listening must
    /// not go unsaved behind a question nobody has answered. `AppModel`'s rate
    /// observer withdraws the check this way when narration starts.
    @Test("narration starting withdraws the check, and the held turn is written")
    func narrationStartingWithdrawsTheCheck() async throws {
        let answers = LatestPlaceAnswers(Self.newerElsewhere, holding: true)
        defer { answers.release() }
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }
        model.checkLatestPlace()
        try #require(await answers.waitUntilAsked())
        await model.nextPage()
        await model.saveProgress()

        model.withdrawLatestPlaceCheck(releasingHold: true)

        #expect(await waitUntil { writes.count == 1 })
        answers.release()
        await model.latestPlaceTask?.value
        #expect(model.latestPlaceOffer == nil, "a withdrawn question came back with its late answer")
        await model.saveProgress()
        #expect(writes.count == 1)
        await expectTheNextMoveIsWrittenOnce(model, writes)
    }

    @Test("opening again withdraws the check and lifts the hold")
    func openingAgainWithdrawsTheCheck() async throws {
        let answers = LatestPlaceAnswers(Self.newerElsewhere, holding: true)
        defer { answers.release() }
        let (model, opening, writes) = try await opened(answers)
        defer { opening.tearDown() }
        model.checkLatestPlace()
        try #require(await answers.waitUntilAsked())

        await model.retryOpen(pageSize: Self.pageSize)
        try #require(model.phase == .ready)
        answers.release()
        await model.latestPlaceTask?.value

        #expect(model.latestPlaceOffer == nil)
        #expect(writes.count == 0, "the reopened place was written")
        await expectTheNextMoveIsWrittenOnce(model, writes)
    }

    // MARK: - When a check is made at all

    @Test("a check waits for the book to open, and is not repeated within the gap between checks")
    func aCheckIsNotMadeWhenItShouldNotBe() async throws {
        let answers = LatestPlaceAnswers(Self.openedPlace)
        let opening = try ReaderOpening(epub: Self.book(), position: Self.openedPlace)
        defer { opening.tearDown() }
        let model = opening.model()
        model.enqueuePosition = { _, _, _ in true }
        model.fetchLatestPosition = { await answers.answer() }

        model.checkLatestPlace()
        #expect(model.latestPlaceTask == nil, "a book still opening was checked")
        await model.open(pageSize: Self.pageSize)
        try #require(model.phase == .ready)

        model.checkLatestPlace()
        await model.latestPlaceTask?.value
        #expect(answers.asked == 1)
        model.checkLatestPlace()
        #expect(answers.asked == 1, "asked again within the gap between checks")
        model.latestPlaceRecheckInterval = 0
        model.checkLatestPlace()
        await model.latestPlaceTask?.value
        #expect(answers.asked == 2)
    }

    // MARK: - The words

    @Test("the message names the chapter and the percent where it can, and says less where it cannot")
    func theMessageSaysWhatItCan() {
        func text(_ title: String?, _ total: Double?) -> ReadiumLocator {
            ReadiumLocator(
                href: "OEBPS/ch12.xhtml", type: "application/xhtml+xml", title: title,
                locations: .init(totalProgression: total))
        }
        let lead = "You read this book on another device more recently"
        #expect(ReaderModel.latestPlaceMessage(for: text("Chapter 12", 0.63), contentsTitle: "Twelve")
            == "\(lead), up to Chapter 12 (63%).")
        #expect(ReaderModel.latestPlaceMessage(for: text(nil, nil), contentsTitle: "Chapter 12")
            == "\(lead), up to Chapter 12.")
        // A file's path is not a chapter's name.
        #expect(ReaderModel.latestPlaceMessage(for: text("OEBPS/ch12.xhtml", 0.63), contentsTitle: nil)
            == "\(lead), up to 63%.")
        #expect(ReaderModel.latestPlaceMessage(for: text(nil, .nan), contentsTitle: " ")
            == "\(lead).")

        // An audiobook's place names a track; the contents say which chapter
        // it lands in.
        let audio = ReadiumLocator(
            href: "OEBPS/Audio/track2.mp3", type: "audio/mpeg", title: "Track 2",
            locations: .init(totalProgression: 0.4))
        #expect(ReaderModel.latestPlaceMessage(for: audio, contentsTitle: "Chapter Two")
            == "\(lead), up to Chapter Two (40%).")
        #expect(ReaderModel.latestPlaceMessage(for: audio, contentsTitle: nil)
            == "\(lead), up to Track 2 (40%).")
    }
}

/// The hook's answers, as the server would give them through `AppModel`: a
/// place (nil is no answer — a timeout or a failed request), optionally held
/// until the test lets it go.
@MainActor
private final class LatestPlaceAnswers {
    var place: StoredPosition?
    private(set) var asked = 0
    private var holding: Bool
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ place: StoredPosition?, holding: Bool = false) {
        self.place = place
        self.holding = holding
    }

    func answer() async -> StoredPosition? {
        asked += 1
        if holding { await withCheckedContinuation { waiting.append($0) } }
        return place
    }

    func release() {
        holding = false
        let held = waiting
        waiting = []
        held.forEach { $0.resume() }
    }

    func waitUntilAsked(_ count: Int = 1) async -> Bool {
        await waitUntil { self.asked >= count }
    }
}

/// The positions a model handed over, in order.
@MainActor
private final class Writes {
    private(set) var all: [(locator: ReadiumLocator, origin: PositionOrigin)] = []
    var count: Int { all.count }
    var last: (locator: ReadiumLocator, origin: PositionOrigin)? { all.last }

    func record(_ locator: ReadiumLocator, _ origin: PositionOrigin) {
        all.append((locator, origin))
    }
}

import Foundation
import IssaAsk
import IssaCore
import IssaEPUB
import IssaPlayback
import IssaRender
import Testing

@testable import IssaReader_iOS

/// The reader's place while they look at where a link led.
///
/// A link to the notes at the back of a book used to be a thing nobody could
/// follow. Followed as a jump from the contents is, it would save the notes as
/// the place they had read to, tell the server the book was nearly finished,
/// and let Ask answer from everything before them. So a link is a visit: the
/// page left stays the reader's place in all of those, until they read on from
/// where they went, or choose another place, or go back.
@Suite("Where the reader is while a link has them elsewhere", .serialized)
@MainActor
struct LinkVisitTests {
    /// What the book told everybody about the reader.
    @MainActor
    final class Told {
        struct Save {
            let locator: ReadiumLocator
            let origin: PositionOrigin
            /// The sentence the voice was on as it was made.
            let voice: String?
        }

        var saves: [Save] = []
        var anchors: [AudioAnchor] = []
        var widget: [ReadingSnapshot] = []
    }

    /// The book of `PageMoveTests`, open part way through chapter one, with
    /// everything it says about the reader kept.
    static func opened() async throws -> (model: ReaderModel, told: Told, opening: ReaderOpening) {
        let (model, opening) = try await PageMoveTests.opened()
        let told = Told()
        model.enqueuePosition = { [weak model] locator, _, origin in
            told.saves.append(.init(
                locator: locator, origin: origin, voice: model?.readalong?.activeEntry?.fragmentID))
            return true
        }
        model.recordAudioAnchor = { told.anchors.append($0) }
        model.publishReading = { told.widget.append($0) }
        model.setReaderVisible(true)
        #expect(await waitUntil { model.bookPages != nil })
        return (model, told, opening)
    }

    static func speak(_ fragment: String, in chapter: Int, of model: ReaderModel) async throws {
        let entry = try #require(
            model.timeline?.exactEntry(forFragment: fragment, inDocument: PageMoveTests.href(chapter)))
        #expect(await model.readalong?.play(from: entry) == true)
        try #require(model.isPlaying)
    }

    static func select(_ fragment: String, in model: ReaderModel) throws {
        let layout = try #require(model.layout)
        let page = try #require(model.currentPage)
        let range = try #require(layout.fragmentRange(for: fragment))
        let rect = try #require(layout.rects(forRange: range, on: page).first { $0.maxY > 1 })
        model.beginSelection(at: CGPoint(x: rect.midX, y: rect.midY))
        try #require(model.hasUserSelection)
    }

    /// A page further on in the reader's own chapter, where a book that keeps
    /// its notes at the chapter's foot has them, and one in the last chapter.
    nonisolated static let led: [(chapter: Int, fragment: String)] = [(0, "c1s29"), (2, "c3s15"), (2, "c3s29")]

    // MARK: - Nobody is told

    @Test("a link moves the page and nothing else", arguments: led)
    func nothingIsSaved(chapter: Int, fragment: String) async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        let left = model.pageKey
        let progress = model.bookProgress
        let title = model.chapterTitle
        let boundary = try #require(model.readingBoundary())
        let place = try #require(model.placeOnScreen()).locator

        #expect(await model.visit(chapter: chapter, fragment: fragment))

        #expect(model.chapterIndex == chapter)
        #expect(model.pageIndex == model.layout?.page(containingFragment: fragment)?.index)
        #expect(model.pageKey != left)
        #expect(model.isVisiting)
        await model.saveProgress()
        #expect(told.saves.isEmpty, "the server was told of a page the reader only looked at")
        #expect(told.widget.allSatisfy { $0.progress == progress && $0.chapter == title })
        #expect(!told.widget.isEmpty)
        #expect(model.readersPlace()?.locator == place)
        #expect(model.placeProgress == progress)
        #expect(model.bookProgress > progress, "the footer is about the page on screen")
        #expect(model.placeTitle == title)
        #expect(model.placeInSpine.chapter == 0)
        #expect(model.placeInSpine.offset == place.locations?.charOffset)
        #expect(model.readingBoundary() == boundary, "Ask may now read past the reader's place")
    }

    /// Endnotes in the chapter's own file are the case a highlight could use
    /// to lift the boundary: it does so within a chapter.
    @Test("words selected where a link led are not Ask's, and do not move its boundary", arguments: led)
    func selectionsAreNotAsks(chapter: Int, fragment: String) async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        let boundary = try #require(model.readingBoundary())
        #expect(await model.visit(chapter: chapter, fragment: fragment))

        try Self.select(fragment, in: model)

        #expect(model.askHighlight() == nil)
        #expect(model.askHighlight(userInitiatedOnly: true) == nil)
        let end = try NSMaxRange(#require(model.selection))
        let forced = AskHighlight(text: "Sentence", spineIndex: chapter, end: end)
        #expect(model.readingBoundary(reaching: forced) == boundary)
        // Still theirs to copy and to mark.
        #expect(model.selectedText?.hasPrefix("Sentence") == true)
        #expect(model.annotate(kind: .highlight) != nil)
    }

    /// The debounce is two seconds, and a link can be pressed inside them.
    @Test("a page turned just before a link is still saved, as that page")
    func theTurnBeforeIsSaved() async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        await model.nextPage()
        let left = try #require(model.currentPage).characterRange.location
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))

        model.cancelPendingSave()
        await model.saveProgress()

        let save = try #require(told.saves.last)
        #expect(told.saves.count == 1)
        #expect(save.locator.href == PageMoveTests.href(1))
        #expect(save.locator.locations?.charOffset == left)
        #expect(save.origin == .chosen)
    }

    // MARK: - While the voice speaks

    @Test("the voice's sentence is what is saved, and it does not turn the page", arguments: led)
    func theVoiceIsThePlace(chapter: Int, fragment: String) async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        try await Self.speak("c1s12", in: 1, of: model)
        #expect(await model.visit(chapter: chapter, fragment: fragment))
        let here = model.pageKey

        try await Self.speak("c1s16", in: 1, of: model)
        model.cancelPendingSave()
        await model.saveProgress()

        #expect(model.pageKey == here, "the voice turned the page")
        let save = try #require(told.saves.last)
        #expect(save.locator.href == PageMoveTests.href(1))
        #expect(save.locator.locations?.fragments?.first == save.voice)
        #expect(save.origin == .derived)
        #expect(told.anchors.count == told.saves.count)
        // Exact, though its chapter is no longer the one laid out.
        #expect(save.locator.locations?.charOffset != nil)
        #expect(save.locator.text?.highlight?.hasPrefix("Sentence 1") == true)
        #expect(try #require(save.locator.locations?.totalProgression) < 0.34)
        // Ask hears what the reader has heard.
        model.readalong?.player.pause()
        let sentence = try #require(model.voicesPlace())
        let boundary = try #require(model.readingBoundary())
        #expect(boundary.spineIndex == 0)
        #expect(boundary.charOffset == NSMaxRange(sentence.characters))
        #expect(boundary.kind == .narratedSentence)
    }

    @Test("the voice crossing into a chapter that is not on screen is saved by its sentence")
    func theVoiceCrosses() async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        try await Self.speak("c1s29", in: 1, of: model)
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        let here = model.pageKey

        try await Self.speak("c2s15", in: 2, of: model)
        try await Task.sleep(for: .milliseconds(300))
        model.cancelPendingSave()
        await model.saveProgress()

        #expect(model.pageKey == here, "the voice loaded its own chapter over the page")
        let save = try #require(told.saves.last)
        #expect(save.locator.href == PageMoveTests.href(2))
        #expect(save.locator.locations?.fragments?.first == save.voice)
        #expect(save.locator.title == "Chapter 2")
        let overall = try #require(save.locator.locations?.totalProgression)
        #expect(overall > 0.4 && overall < 0.7, "half way through the second of three chapters")
        #expect(model.placeInSpine.chapter == 1)
        // Up to the voice's chapter, and no word of what it has not measured.
        let boundary = try #require(model.readingBoundary())
        #expect(boundary.spineIndex == 1)
        #expect(boundary.charOffset == 0)
    }

    /// An hour of listening is an hour read, wherever the page is.
    @Test("a voice that read on and was paused leaves the place where it stopped")
    func pausedFurtherOn() async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        try await Self.speak("c1s12", in: 1, of: model)
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        try await Self.speak("c1s28", in: 1, of: model)
        model.readalong?.player.pause()
        let stopped = try #require(model.readalong?.activeEntry?.fragmentID)

        model.cancelPendingSave()
        await model.saveProgress()

        #expect(told.saves.last?.locator.locations?.fragments == [stopped])
        // Stopping it altogether forgets the voice's place and not the reader's.
        model.clearNarration()
        #expect(model.readersPlace()?.locator.locations?.fragments == [stopped])
        // Back goes where the page would have been, and does not claim to go
        // to the page the link was on.
        #expect(model.visitReturnTitle == "Back to your place")

        await model.returnFromVisit()

        #expect(model.chapterIndex == 0)
        #expect(model.layout?.page(containingFragment: stopped)?.index == model.pageIndex)
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(told.saves.last?.locator.href == PageMoveTests.href(1))
        #expect(told.saves.last?.locator.locations?.charOffset == model.placeOnScreen()?.offset)
    }

    @Test("back, with the voice further on, is the page the voice is on")
    func backToTheVoice() async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        try await Self.speak("c1s12", in: 1, of: model)
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        try await Self.speak("c1s28", in: 1, of: model)
        model.readalong?.player.pause()
        let stopped = try #require(model.readalong?.activeEntry?.fragmentID)
        #expect(model.visitReturnTitle == "Back to your place")

        await model.returnFromVisit()

        #expect(model.chapterIndex == 0)
        #expect(model.layout?.page(containingFragment: stopped)?.index == model.pageIndex)
        #expect(model.visit == nil)
        #expect(model.voiceMovesPage)
    }

    // MARK: - Reading on

    @Test("the second page turned from where a link led makes it the reader's place", arguments: [true, false])
    func twoTurnsAdopt(forward: Bool) async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        let boundary = try #require(model.readingBoundary())
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        try #require(model.pageIndex >= 2 && model.pageIndex + 2 < model.pageCount)

        if forward { await model.nextPage() } else { await model.previousPage() }
        await model.saveProgress()
        #expect(model.isVisiting)
        #expect(told.saves.isEmpty, "one page is still only a look")
        #expect(model.readingBoundary() == boundary)

        if forward { await model.nextPage() } else { await model.previousPage() }
        #expect(!model.isVisiting)
        model.cancelPendingSave()
        await model.saveProgress()

        let save = try #require(told.saves.last)
        #expect(told.saves.count == 1)
        #expect(save.locator.href == PageMoveTests.href(3))
        #expect(save.locator.locations?.charOffset == model.currentPage?.characterRange.location)
        #expect(save.origin == .chosen)
        #expect(model.readingBoundary()?.spineIndex == 2)
        #expect(model.placeProgress == model.bookProgress)
    }

    @Test("a turn on and a turn back are no turns")
    func thereAndBack() async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        for _ in 0 ..< 3 {
            await model.nextPage()
            await model.previousPage()
        }
        await model.saveProgress()
        #expect(model.isVisiting)
        #expect(told.saves.isEmpty)
    }

    /// A chapter's edge is one turn, though the page lands twice for it.
    @Test("a turn into the next chapter counts once")
    func acrossAChapterIsOneTurn() async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 1, fragment: "c2s29"))
        model.pageIndex = model.pageCount - 1

        await model.nextPage()
        #expect(model.chapterIndex == 2)
        #expect(model.isVisiting)

        await model.nextPage()
        #expect(!model.isVisiting)
    }

    @Test("the end of the book is not a turn")
    func theEndIsNotATurn() async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 2, fragment: "c3s29"))
        model.pageIndex = model.pageCount - 1

        for _ in 0 ..< 3 { await model.nextPage() }

        #expect(model.isVisiting)
    }

    @Test("turning the pages of the notes never makes them the reader's place")
    func aNoteIsNeverAdopted() async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        let boundary = try #require(model.readingBoundary())
        #expect(await model.visit(chapter: 2, fragment: "c3s2", isNote: true))

        for _ in 0 ..< 4 { await model.nextPage() }
        #expect(await model.turnChapter(forward: false))
        await model.saveProgress()

        #expect(model.isVisiting)
        #expect(told.saves.isEmpty)
        #expect(model.readingBoundary() == boundary)
    }

    /// Listening is reading; what is on screen is only looked at.
    @Test("turning pages while the voice speaks does not take the place from it")
    func notWhileTheVoiceSpeaks() async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        try await Self.speak("c1s12", in: 1, of: model)
        #expect(await model.visit(chapter: 2, fragment: "c3s5"))
        for _ in 0 ..< 3 { await model.nextPage() }
        #expect(model.isVisiting)
        #expect(model.narrationTargetOnVisiblePage() == nil, "VoiceOver's turn would take the voice along")
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(told.saves.last?.locator.href == PageMoveTests.href(1))

        model.readalong?.player.pause()
        await model.nextPage()

        #expect(!model.isVisiting)
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(told.saves.last?.locator.href == PageMoveTests.href(3))
    }

    /// What the scrolling page will call; a page's two turns are its screen.
    @Test("a full screen scrolled is reading on, and less is not", arguments: [1.0, -1.0])
    func aScreenScrolled(screens: Double) async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        #expect(!model.readerScrolled(screensFromLanding: screens * 0.9))
        #expect(model.isVisiting)
        #expect(model.readerScrolled(screensFromLanding: screens))
        #expect(!model.isVisiting)

        #expect(await model.visit(chapter: 0, fragment: "c1s2", isNote: true))
        #expect(!model.readerScrolled(screensFromLanding: screens * 3))
        #expect(model.isVisiting)
    }

    @Test("going on by a whole chapter is reading on")
    func aWholeChapterAdopts() async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 1, fragment: "c2s15"))
        #expect(await model.turnChapter(forward: true))
        #expect(!model.isVisiting)
        #expect(model.readersPlace()?.chapter == 2)
    }

    // MARK: - Going back

    @Test("back is the page the link was on, exactly", arguments: led)
    func backExactly(chapter: Int, fragment: String) async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        let left = (chapter: model.chapterIndex, page: model.pageIndex, characters: model.currentPage?.characterRange)
        let boundary = model.readingBoundary()
        #expect(await model.visit(chapter: chapter, fragment: fragment))
        await model.nextPage()

        await model.returnFromVisit()

        #expect(model.chapterIndex == left.chapter)
        #expect(model.pageIndex == left.page)
        #expect(model.currentPage?.characterRange == left.characters)
        #expect(model.landing?.reason == .linkBack)
        #expect(model.visit == nil)
        #expect(model.readingBoundary() == boundary)
        await model.saveProgress()
        #expect(told.saves.isEmpty, "the reader has been nowhere")
    }

    @Test("back finds the same words after the type has changed")
    func backAfterAChangeOfType() async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        // A footer that counts the chapter's own pages, which change with it.
        model.style.progressDisplay = .chapterPage
        let words = try #require(model.currentPage).characterRange.location
        let number = model.pageIndex + 1
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        #expect(model.visitReturnTitle == "Back to page \(number)")
        let revision = model.layoutRevision
        model.style.fontSize += 4
        #expect(await waitUntil { model.layoutRevision != revision })
        #expect(model.isVisiting, "a reflow is not a move")
        #expect(model.visitReturnTitle == "Back to your place", "that page has another number now")

        await model.returnFromVisit()

        #expect(model.chapterIndex == 0)
        #expect(NSLocationInRange(words, try #require(model.currentPage).characterRange))
    }

    @Test("a second link followed from the first still goes back to the page they left")
    func aSecondLink() async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        let left = (model.chapterIndex, model.pageIndex)
        let title = model.visitReturnTitle
        #expect(title == nil)
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        let back = model.visitReturnTitle
        await model.nextPage()
        #expect(await model.visit(chapter: 1, fragment: "c2s15"))
        #expect(model.visitReturnTitle == back)
        // One turn before it and one after are not two from here.
        await model.nextPage()
        #expect(model.isVisiting)
        await model.saveProgress()
        #expect(told.saves.isEmpty)

        await model.returnFromVisit()

        #expect((model.chapterIndex, model.pageIndex) == left)
    }

    /// The way back stays when the place has moved, for a reader who followed
    /// a link by accident and noticed late.
    @Test("back is still there after reading on, and is then the reader's choice")
    func backAfterReadingOn() async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        let left = (model.chapterIndex, model.pageIndex)
        #expect(await model.visit(chapter: 2, fragment: "c3s10"))
        await model.nextPage()
        await model.nextPage()
        model.cancelPendingSave()
        await model.saveProgress()
        try #require(told.saves.count == 1)
        #expect(model.visitReturnTitle != nil)

        await model.returnFromVisit()

        #expect((model.chapterIndex, model.pageIndex) == left)
        #expect(model.visit == nil)
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(told.saves.last?.locator.href == PageMoveTests.href(1))
        #expect(told.saves.last?.origin == .chosen)
    }

    /// The voice while a link is followed: none, on the page the link is on or
    /// in another chapter, paused or playing.
    enum Voice: CaseIterable { case none, paused, playing, pausedElsewhere, playingElsewhere }

    /// Puts it there with the page where it was, and nothing left to save.
    private static func put(_ voice: Voice, in model: ReaderModel, told: Told) async throws {
        guard voice != .none else { return }
        let index = model.pageIndex
        let page = try #require(model.currentPage)
        let shown = try #require(model.layout?.firstFragment(beginningOn: page))
        let elsewhere = voice == .pausedElsewhere || voice == .playingElsewhere
        try await speak(elsewhere ? "c2s4" : shown, in: elsewhere ? 2 : 1, of: model)
        try await Task.sleep(for: .milliseconds(200))
        if voice == .paused || voice == .pausedElsewhere { model.readalong?.player.pause() }
        if model.chapterIndex != 0 { await model.go(toChapter: 0, fragment: shown) }
        try #require(model.pageIndex == index)
        model.cancelPendingSave()
        await model.saveProgress()
        told.saves = []
    }

    @Test("turning back to the page they left ends the visit", arguments: Voice.allCases)
    func turnedBackByHand(voice: Voice) async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        try await Self.put(voice, in: model, told: told)
        let left = model.pageIndex
        let layout = try #require(model.layout)
        let next = try #require(layout.firstFragment(beginningOn: layout.pages[left + 1]))
        #expect(await model.visit(chapter: 0, fragment: next))
        try #require(model.pageIndex == left + 1)

        await model.previousPage()

        #expect(model.visit == nil)
        #expect(model.pageIndex == left)
        await model.saveProgress()
        // A voice that has moved on since then moves the place with it.
        #expect(told.saves.isEmpty || voice == .playing)
        #expect(told.saves.allSatisfy { $0.locator.href == PageMoveTests.href(1) })
    }

    @Test("a note's link back to its mark ends the visit", arguments: Voice.allCases)
    func theNotesOwnLinkBack(voice: Voice) async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        try await Self.put(voice, in: model, told: told)
        let page = try #require(model.currentPage)
        let mark = try #require(model.layout?.firstFragment(beginningOn: page))
        #expect(await model.visit(chapter: 2, fragment: "c3s15", isNote: true))
        #expect(await model.visit(chapter: 0, fragment: mark))
        #expect(model.visit == nil)
    }

    @Test("a link to somewhere already on the page does nothing")
    func alreadyThere() async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        let here = model.pageKey
        let landing = model.landing
        let page = try #require(model.currentPage)
        let shown = try #require(model.layout?.firstFragment(beginningOn: page))
        #expect(await model.visit(chapter: 0, fragment: shown))
        #expect(model.pageKey == here)
        #expect(model.landing == landing)
        #expect(model.visit == nil)
    }

    @Test("a link to nowhere moves nothing, and is not a visit")
    func nowhere() async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        let here = model.pageKey
        #expect(await model.visit(chapter: 0, fragment: "no-such-id") == false)
        #expect(await model.visit(chapter: 9, fragment: nil) == false)
        #expect(model.pageKey == here)
        #expect(model.visit == nil)
        #expect(model.voiceMovesPage)
    }

    // MARK: - Choosing another place

    enum Choice: CaseIterable { case contents, search, mark, pageNumber, askSource, latestPlace }

    @Test("a place the reader chooses ends the visit there, and is saved", arguments: Choice.allCases)
    func aChoiceEndsIt(choice: Choice) async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        model.toggleBookmark()
        await model.go(toChapter: 1, fragment: "c2s20")
        await model.go(toChapter: 0, fragment: "c1s5")
        model.cancelPendingSave()
        await model.saveProgress()
        told.saves = []
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        try #require(model.isVisiting)

        switch choice {
        case .contents: await model.go(toChapter: 1, fragment: "c2s15")
        case .search:
            let layout = try #require(model.layout)
            let hit = try #require(BookSearch.hits(
                for: "Sentence 21 of", in: layout.attributedText.string, chapterIndex: 2, chapterTitle: "",
                navigation: [], fragmentRanges: layout.fragmentRanges).first)
            await model.go(to: hit, matching: "Sentence 21 of")
        case .mark: try await model.go(to: #require(model.annotations.first))
        case .pageNumber: #expect(await model.go(toPage: "2"))
        case .askSource: await model.go(toChapter: 1, charOffset: 0, marking: 8)
        case .latestPlace:
            model.fetchLatestPosition = { PageMoveTests.place(2, "c2s20", at: ProgressService.now()) }
            model.checkLatestPlace()
            await model.latestPlaceTask?.value
            try model.answerLatestPlace(#require(model.latestPlaceOffer), goThere: true)
            await model.latestPlaceTask?.value
        }

        #expect(model.visit == nil)
        #expect(model.voiceMovesPage)
        #expect(model.readersPlace()?.chapter == model.chapterIndex)
        model.cancelPendingSave()
        await model.saveProgress()
        // Go There writes nothing: the server has that place already.
        guard choice != .latestPlace else {
            #expect(told.saves.isEmpty)
            return
        }
        #expect(told.saves.last?.locator.locations?.charOffset == model.currentPage?.characterRange.location)
        #expect(told.saves.last?.origin == .chosen)
    }

    @Test("Play ends it where the voice is", arguments: [true, false])
    func playGoesToTheVoice(follows: Bool) async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        model.style.followNarration = follows
        try await PageMoveTests.putVoice(on: "c1s12", in: 1, of: model)
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))

        await model.togglePlayback()

        #expect(model.isPlaying)
        #expect(model.visit == nil)
        #expect(model.chapterIndex == 0)
        #expect(model.landing?.reason == .returnToVoice)
        #expect(model.layout?.page(containingFragment: "c1s12")?.index == model.pageIndex)
    }

    /// Nothing has been played, so there is no voice to go to: Play reads the
    /// page it was pressed on, which is the place the reader chose by it.
    @Test("Play in a book nobody has listened to reads from where the link led")
    func playFromHere() async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))

        await model.togglePlayback()

        #expect(model.isPlaying)
        #expect(model.visit == nil)
        #expect(model.chapterIndex == 2)
        #expect(model.readalong?.activeEntry?.textHref == PageMoveTests.href(3))
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(told.saves.last?.locator.href == PageMoveTests.href(3))
    }

    enum Named: CaseIterable { case skip, scrub, sentence, cue }

    @Test("a place named to the voice ends it there", arguments: Named.allCases)
    func namingAPlaceToTheVoice(named: Named) async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        try await PageMoveTests.putVoice(on: "c1s12", in: 1, of: model)
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        let readalong = try #require(model.readalong)

        switch named {
        case .skip: await readalong.skipBook(by: 14)
        case .scrub: await readalong.seek(toBookProgress: 0.5)
        case .sentence:
            let layout = try #require(model.layout)
            let page = try #require(model.currentPage)
            let range = try #require(layout.fragmentRange(for: "c3s15"))
            let rect = try #require(layout.rects(forRange: range, on: page).first { $0.maxY > 1 })
            #expect(await model.playSentence(at: CGPoint(x: rect.midX, y: rect.midY)))
        case .cue: await model.cueNarration(toBookProgress: 0.5)
        }

        #expect(await waitUntil {
            model.visit == nil && readalong.activeEntry.map {
                $0.textHref == model.currentSpineHref
                    && model.layout?.page(containingFragment: $0.fragmentID)?.index == model.pageIndex
            } == true
        })
        #expect(model.positionOrigin == .chosen)
        #expect(model.voiceMovesPage)
    }

    @Test("the car handing the book back ends it at the car's sentence")
    func theCarHandsItBack() async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        let entry = try #require(model.timeline?.exactEntry(forFragment: "c2s7", inDocument: PageMoveTests.href(2)))

        #expect(await model.resumeNarration(at: entry, playing: false))

        #expect(model.visit == nil)
        #expect(model.chapterIndex == 1)
        #expect(model.layout?.page(containingFragment: "c2s7")?.index == model.pageIndex)
    }

    // MARK: - Closing

    @Test("closing the book leaves it at the reader's place", arguments: led)
    func closing(chapter: Int, fragment: String) async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        let left = (model.chapterIndex, model.pageIndex)
        #expect(await model.visit(chapter: chapter, fragment: fragment))
        await model.nextPage()

        model.setReaderVisible(false)
        await model.saveProgress()

        #expect((model.chapterIndex, model.pageIndex) == left)
        #expect(model.visit == nil)
        #expect(told.saves.isEmpty)
    }

    @Test("closing it while the voice reads on leaves it with the voice")
    func closingOnTheVoice() async throws {
        let (model, told, opening) = try await Self.opened()
        defer { opening.tearDown() }
        try await Self.speak("c1s12", in: 1, of: model)
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        try await Self.speak("c2s15", in: 2, of: model)
        model.readalong?.player.pause()
        let stopped = try #require(model.readalong?.activeEntry?.fragmentID)

        model.setReaderVisible(false)
        model.cancelPendingSave()
        await model.saveProgress()

        #expect(model.chapterIndex == 1)
        #expect(model.layout?.page(containingFragment: stopped)?.index == model.pageIndex)
        #expect(told.saves.last?.locator.href == PageMoveTests.href(2))
        // And opened again, it is still there: the voice has not moved since.
        let here = model.pageKey
        model.setReaderVisible(true)
        await model.syncToNarration()
        #expect(model.pageKey == here)
    }

    // MARK: - Another device's place

    @Test("a newer place on the page only being looked at is still asked about")
    func aNewerPlaceWhereTheLinkLed() async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        model.fetchLatestPosition = { PageMoveTests.place(3, "c3s15", at: ProgressService.now()) }
        model.checkLatestPlace()
        await model.latestPlaceTask?.value
        #expect(model.latestPlaceOffer != nil)
    }

    @Test("a newer place on the page they left is the one they have")
    func aNewerPlaceOnThePageLeft() async throws {
        let (model, _, opening) = try await Self.opened()
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        model.fetchLatestPosition = { PageMoveTests.place(1, "c1s12", at: ProgressService.now()) }
        model.checkLatestPlace()
        await model.latestPlaceTask?.value
        #expect(model.latestPlaceOffer == nil)
        #expect(model.isVisiting)
    }
}

/// The same place, kept for a page the reader has moved by hand while the voice
/// reads on. The scrolling page sets the flag; what is saved is this rule's.
@Suite("Whose place it is while the page is not following", .serialized)
@MainActor
struct SuspendedPlaceTests {
    @Test("the voice's sentence is saved, not the page the reader wandered to")
    func theVoicesSentence() async throws {
        let (model, told, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        try await LinkVisitTests.speak("c1s12", in: 1, of: model)
        model.followSuspended = true
        model.pageIndex = 0

        try await LinkVisitTests.speak("c1s28", in: 1, of: model)
        model.cancelPendingSave()
        await model.saveProgress()

        #expect(model.pageIndex == 0)
        let save = try #require(told.saves.last)
        #expect(save.locator.locations?.fragments?.first == save.voice)
        #expect(save.origin == .derived)
        #expect(model.placeProgress > model.bookProgress)
        #expect(told.widget.last?.progress ?? 0 > model.bookProgress)
    }

    /// Paused before it reaches another sentence, and after.
    @Test("pausing the voice leaves the place with it, until the page is moved again", arguments: [true, false])
    func paused(readOn: Bool) async throws {
        let (model, _, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        try await LinkVisitTests.speak("c1s12", in: 1, of: model)
        model.followSuspended = true
        model.pageIndex = 0
        if readOn { try await LinkVisitTests.speak("c1s28", in: 1, of: model) }
        model.readalong?.player.pause()
        let stopped = try #require(model.readalong?.activeEntry?.fragmentID)

        #expect(model.readersPlace()?.locator.locations?.fragments == [stopped])

        // Now they are reading in silence, and it is where they are.
        #expect(model.readerScrolled(screensFromLanding: 0.2))
        #expect(model.readersPlace()?.offset == model.currentPage?.characterRange.location)
    }

    /// The words selected there are past the voice, so past what was heard.
    @Test("a selection there is not asked about, and Ask's boundary is the voice's")
    func askWhileSuspended() async throws {
        let (model, _, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        try await LinkVisitTests.speak("c1s5", in: 1, of: model)
        model.followSuspended = true
        await model.nextPage()
        await model.nextPage()

        let boundary = try #require(model.readingBoundary())
        let page = try #require(model.currentPage)
        let shown = try #require(model.layout?.firstFragment(beginningOn: page))
        try LinkVisitTests.select(shown, in: model)
        #expect(model.askHighlight(userInitiatedOnly: true) == nil)
        model.readalong?.player.pause()

        #expect(boundary.kind == .narratedSentence)
        #expect(boundary.spineIndex == 0)
        #expect(boundary.charOffset <= (model.voicesPlace().map { NSMaxRange($0.characters) } ?? 0))
        #expect(try boundary.charOffset < #require(model.currentPage).characterRange.location)
    }

    @Test("the page following again is the reader's place again")
    func followingAgain() async throws {
        let (model, _, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        try await LinkVisitTests.speak("c1s12", in: 1, of: model)
        model.followSuspended = true
        model.pageIndex = 0
        model.readalong?.player.pause()
        model.followSuspended = false
        #expect(model.readersPlace()?.offset == model.currentPage?.characterRange.location)
    }

    @Test("Play brings the page back to the voice, and it follows again")
    func playAgain() async throws {
        let (model, _, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        try await PageMoveTests.putVoice(on: "c1s28", in: 1, of: model)
        model.followSuspended = true
        model.pageIndex = 0

        await model.togglePlayback()

        #expect(!model.followSuspended)
        #expect(model.pageIndex != 0)
        #expect(model.landing?.reason == .returnToVoice)
    }

    @Test("closing the book leaves it with the voice")
    func closing() async throws {
        let (model, _, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        try await LinkVisitTests.speak("c1s28", in: 1, of: model)
        model.followSuspended = true
        await model.previousPage()
        await model.previousPage()

        model.setReaderVisible(false)
        model.readalong?.player.pause()

        #expect(!model.followSuspended)
        let spoken = try #require(model.readalong?.activeEntry?.fragmentID)
        #expect(model.layout?.page(containingFragment: spoken)?.index == model.pageIndex)
    }
}

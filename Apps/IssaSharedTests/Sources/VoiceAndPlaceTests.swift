import Foundation
import IssaAsk
import IssaCore
import IssaEPUB
import IssaPlayback
import IssaRender
import Testing

@testable import IssaReader_iOS

/// Whose place it is while the page and the voice are apart.
///
/// The voice may take over as the reader's place only from a page that was
/// going with it when the link was followed, the note opened or the page
/// scrolled, and only by reading on. A voice playing in a chapter the reader
/// has walked away from never moves their page, is never saved as their place
/// because they tapped a link, and never lets Ask read further.
@MainActor
enum Apart {
    /// The voice playing in one chapter, and the page in another the reader
    /// went to from the contents, saved.
    static func leave(
        voiceOn spoken: String, in chapter: Int, for page: (chapter: Int, fragment: String), of model: ReaderModel,
    ) async throws -> ReaderPlace {
        try await LinkVisitTests.speak(spoken, in: chapter, of: model)
        // It takes the page along, where it crosses into its chapter.
        try await Task.sleep(for: .milliseconds(200))
        await model.go(toChapter: page.chapter, fragment: page.fragment)
        try #require(model.chapterIndex == page.chapter)
        try #require(model.isPlaying)
        model.cancelPendingSave()
        await model.saveProgress()
        return try #require(model.placeOnScreen())
    }

    /// Whether the sentence the voice is on is on the page.
    static func voiceIsShown(in model: ReaderModel) -> Bool {
        guard let entry = model.readalong?.activeEntry, entry.textHref == model.currentSpineHref,
              let page = model.layout?.page(containingFragment: entry.fragmentID) else { return false }
        return page.index == model.pageIndex
    }
}

@Suite("A link or a note away from the voice", .serialized)
@MainActor
struct VoiceElsewhereTests {
    /// The voice in the chapter before the page's and in the one after, and the
    /// link into the third.
    @Test("a link leaves the reader's place, the way back and Ask's boundary with the page it was on",
          arguments: [1, 3], [true, false])
    func aLink(voice: Int, follows: Bool) async throws {
        let (model, told, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        model.style.followNarration = follows
        let left = try await Apart.leave(voiceOn: "c\(voice)s4", in: voice, for: (1, "c2s12"), of: model)
        let boundary = try #require(model.readingBoundary())

        #expect(await model.visit(chapter: voice == 1 ? 2 : 0, fragment: voice == 1 ? "c3s15" : "c1s15"))
        try await LinkVisitTests.speak("c\(voice)s20", in: voice, of: model)
        model.cancelPendingSave()
        await model.saveProgress()

        #expect(model.isVisiting)
        #expect(model.readersPlace()?.chapter == 1)
        #expect(model.readersPlace()?.offset == left.offset)
        #expect(told.saves.last?.locator.href == PageMoveTests.href(2), "the voice's chapter was saved")
        #expect(told.saves.last?.locator.locations?.charOffset == left.offset)
        let there = try #require(model.readingBoundary())
        #expect(there.spineIndex == boundary.spineIndex && there.charOffset <= boundary.charOffset)
        if let label = model.visit?.pageLabel { #expect(model.visitReturnTitle == "Back to page \(label)") }

        await model.returnFromVisit()

        #expect(!model.isVisiting)
        #expect(model.chapterIndex == 1)
        #expect(model.placeOnScreen()?.offset == left.offset)
    }

    @Test("closing the book where the link led leaves it on the page the link was on", arguments: [1, 3])
    func closing(voice: Int) async throws {
        let (model, told, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        let left = try await Apart.leave(voiceOn: "c\(voice)s4", in: voice, for: (1, "c2s12"), of: model)
        #expect(await model.visit(chapter: voice == 1 ? 2 : 0, fragment: voice == 1 ? "c3s15" : "c1s15"))
        try await LinkVisitTests.speak("c\(voice)s20", in: voice, of: model)

        model.setReaderVisible(false)
        model.cancelPendingSave()
        await model.saveProgress()

        #expect(model.chapterIndex == 1)
        #expect(model.placeOnScreen()?.offset == left.offset)
        #expect(told.saves.last?.locator.href == PageMoveTests.href(2))
    }

    /// Turned on from there it is what they are reading, voice or no voice.
    @Test("reading on from where the link led makes it their place, though the voice plays elsewhere")
    func readingOn() async throws {
        let (model, told, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        _ = try await Apart.leave(voiceOn: "c1s4", in: 1, for: (1, "c2s12"), of: model)
        #expect(await model.visit(chapter: 2, fragment: "c3s5"))
        await model.nextPage()
        #expect(model.isVisiting)
        await model.nextPage()
        #expect(!model.isVisiting)
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(told.saves.last?.locator.href == PageMoveTests.href(3))
    }

    /// With Follow narration off it was never what they were reading.
    @Test("so does reading on beside a voice the page is not following", arguments: [true, false])
    func readingOnBesideIt(follows: Bool) async throws {
        let (model, told, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        model.style.followNarration = follows
        try await LinkVisitTests.speak("c1s4", in: 1, of: model)
        #expect(await model.visit(chapter: 2, fragment: "c3s5"))
        await model.nextPage()
        await model.nextPage()
        #expect(model.isVisiting == follows)
        model.cancelPendingSave()
        await model.saveProgress()
        guard !follows else { return }
        #expect(told.saves.last?.locator.href == PageMoveTests.href(3))
        try await LinkVisitTests.speak("c2s0", in: 2, of: model)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.chapterIndex == 2, "the page was thrown into the voice's chapter")
    }

    /// "Try again", from a page before the one the words were on.
    @Test("words asked about on a later page take Ask no further than the page on screen")
    func askingAgainFromBefore() async throws {
        let (model, _, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        let here = try #require(model.readingBoundary())
        await model.nextPage()
        await model.nextPage()
        let page = try #require(model.currentPage)
        try LinkVisitTests.select(try #require(model.layout?.firstFragment(beginningOn: page)), in: model)
        let words = try #require(model.askHighlight(userInitiatedOnly: true))
        #expect(try #require(model.readingBoundary(reaching: words)).charOffset >= words.end)
        model.clearSelection()
        await model.previousPage()
        await model.previousPage()
        try #require(model.readingBoundary() == here)

        #expect(model.readingBoundary(reaching: words) == here)
        #expect(words.clamped(to: here) == nil)
    }

    @Test("a note opened and closed leaves the page, the place and Ask's boundary alone",
          arguments: [2, 3], [true, false])
    func aNote(voice: Int, follows: Bool) async throws {
        let (model, told, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        model.style.followNarration = follows
        let left = try await Apart.leave(voiceOn: "c\(voice)s4", in: voice, for: (0, "c1s8"), of: model)
        let boundary = try #require(model.readingBoundary())

        #expect(await model.follow(model.shownLinks[1]) == nil)
        try #require(model.openNote != nil)
        try await LinkVisitTests.speak("c\(voice)s16", in: voice, of: model)
        model.cancelPendingSave()
        await model.saveProgress()

        #expect(model.readersPlace()?.offset == left.offset)
        #expect(told.saves.last?.locator.href == PageMoveTests.href(1), "the voice's chapter was saved")
        let there = try #require(model.readingBoundary())
        #expect(there.spineIndex == boundary.spineIndex && there.charOffset <= boundary.charOffset)

        model.closeNote()
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.chapterIndex == 0, "the page was thrown into the voice's chapter")
        #expect(model.placeOnScreen()?.offset == left.offset)
    }

    /// The reader has turned to where the sentence ends. It began on the page
    /// before, which is no reason to put them back there.
    @Test("a note closed while the voice is still on the sentence it was on leaves the page alone")
    func aSentenceOverThePageBreak() async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let layout = try #require(model.layout)
        let split = try #require((0 ..< LinkedBook.sentences).first { index in
            guard let range = layout.fragmentRange(for: "c1s\(index)"),
                  let page = layout.page(containingFragment: "c1s\(index)") else { return false }
            return NSMaxRange(range) > NSMaxRange(page.characterRange) + 1
        }, "no sentence runs over a page break")
        let page = try #require(layout.page(containingFragment: "c1s\(split)")).index + 1
        try await LinkVisitTests.speak("c1s\(split)", in: 1, of: model)
        model.pageIndex = page
        let last = try #require(model.shownLinks.last)
        #expect(await model.follow(last) == nil)
        try #require(model.openNote != nil)

        model.closeNote()

        try await Task.sleep(for: .milliseconds(150))
        #expect(model.pageIndex == page)
    }

    // MARK: - A voice that was with the page

    @Test("what it read under a note, and was then stopped, is where the note leaves the page")
    func stoppedUnderANote() async throws {
        let (model, told, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        try await LinkVisitTests.speak("c1s8", in: 1, of: model)
        #expect(await model.follow(model.shownLinks[1]) == nil)
        try await LinkVisitTests.speak("c1s20", in: 1, of: model)
        model.readalong?.player.pause()
        let stopped = try #require(model.readalong?.activeEntry?.fragmentID)
        model.clearNarration()
        try #require(model.openNote != nil)

        model.closeNote()

        #expect(model.layout?.page(containingFragment: stopped)?.index == model.pageIndex)
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(told.saves.last?.locator.href == PageMoveTests.href(1))
        #expect(told.saves.last?.locator.locations?.charOffset == model.placeOnScreen()?.offset)
    }

    /// Its own chapter's foot is where a book may keep its notes, so the page
    /// is showing it already and going to it lands nowhere.
    @Test("going to a note that is on the page already still goes after the voice")
    func aNoteOnThePage() async throws {
        let body = "<p><span id=\"a0\">The only sentence here.</span><a \(LinkedBook.ns) epub:type=\"noteref\" "
            + "id=\"r0\" href=\"#n0\">1</a></p><aside \(LinkedBook.ns) epub:type=\"footnote\" id=\"n0\">"
            + "<p>What there is to say of it.</p></aside>"
        let opening = try ReaderOpening(epub: TestEPUB.data(
            chapters: [
                .init(id: "ch1", title: "One", body: body, narrated: ["a0"]),
                .init(id: "ch2", title: "Two", body: "<p><span id=\"b0\">The next chapter's.</span></p>",
                      narrated: ["b0"]),
            ], audio: SilentAudio.wav(seconds: 8)))
        defer { opening.tearDown() }
        let model = opening.model()
        model.enqueuePosition = { _, _, _ in true }
        await model.open(pageSize: PageMoveTests.pageSize)
        model.setReaderVisible(true)
        try await LinkVisitTests.speak("a0", in: 1, of: model)
        let mark = try #require(model.shownLinks.first)
        #expect(await model.follow(mark) == nil)
        try #require(model.openNote != nil)
        try await LinkVisitTests.speak("b0", in: 2, of: model)
        try await Task.sleep(for: .milliseconds(150))
        try #require(model.chapterIndex == 0)

        await model.goToOpenNote()

        #expect(model.openNote == nil)
        #expect(await waitUntil { model.chapterIndex == 1 })
    }

    // MARK: - Chapters and files that will not open

    private static func broken() -> Data {
        func prose(_ chapter: Int) -> TestEPUB.Chapter {
            .init(
                id: "ch\(chapter)", title: "Chapter \(chapter)",
                body: (0 ..< 20).map {
                    "<p><span id=\"c\(chapter)s\($0)\">Sentence \($0) of chapter \(chapter), set down at length "
                        + "so that the chapter runs over a few pages.</span></p>"
                }.joined(),
                narrated: (0 ..< 20).map { "c\(chapter)s\($0)" })
        }
        return TestEPUB.data(
            chapters: [
                prose(1),
                .init(id: "ch2", title: "Chapter 2", body: "<p>A <b>broken chapter</p>", narrated: ["c2s0", "c2s1"]),
                prose(3),
            ], audio: SilentAudio.wav(seconds: 48))
    }

    @Test("a voice in a chapter that will not open leaves the page the link was on, by Back and by closing",
          arguments: [true, false])
    func aBrokenChapter(goesBack: Bool) async throws {
        let opening = try ReaderOpening(epub: Self.broken())
        defer { opening.tearDown() }
        let model = opening.model()
        var saves: [ReadiumLocator] = []
        model.enqueuePosition = { locator, _, _ in
            saves.append(locator)
            return true
        }
        await model.open(pageSize: PageMoveTests.pageSize)
        model.setReaderVisible(true)
        try await LinkVisitTests.speak("c1s1", in: 1, of: model)
        let left = try #require(model.placeOnScreen())
        #expect(await model.visit(chapter: 2, fragment: "c3s12"))
        try await LinkVisitTests.speak("c2s0", in: 2, of: model)

        if goesBack { await model.returnFromVisit() } else { model.setReaderVisible(false) }
        model.readalong?.player.pause()
        model.cancelPendingSave()
        await model.saveProgress()

        #expect(!model.isVisiting)
        #expect(model.chapterIndex == 0, "the page stayed where the link led")
        #expect(model.placeOnScreen()?.offset == left.offset)
        #expect(saves.last?.href != PageMoveTests.href(3))
    }

    @Test("Play that fails where a link led leaves the place with the page the link was on")
    func playThatFails() async throws {
        let (model, _, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        let left = try #require(model.placeOnScreen())
        let timeline = try #require(model.timeline)
        let nothing = FileManager.default.temporaryDirectory.appending(path: "issa-no-such-\(UUID().uuidString).wav")
        model.attachNarration(
            timeline: timeline,
            audioFiles: Dictionary(uniqueKeysWithValues: Set(timeline.entries.map(\.audioHref)).map { ($0, nothing) }))
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))

        await model.togglePlayback()

        #expect(!model.isPlaying)
        #expect(model.isVisiting)
        #expect(model.readersPlace()?.offset == left.offset && model.readersPlace()?.chapter == 0)
        #expect(model.readalong?.activeEntry == nil, "the next Play would go back to where the link led")
        await model.returnFromVisit()
        #expect(model.chapterIndex == 0)
        #expect(model.placeOnScreen()?.offset == left.offset)
    }

    // MARK: - What is shown of it

    /// The upright half of a phone propped open on a table.
    @Test("the sentence being read is still shown when a link has the page in another chapter")
    func thePassageBeingRead() async throws {
        let (model, _, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        try await LinkVisitTests.speak("c1s12", in: 1, of: model)
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        try await LinkVisitTests.speak("c1s16", in: 1, of: model)

        let passage = try #require(model.narratedPassage)

        let sentence = (passage.text as NSString).substring(with: passage.sentence)
        let spoken = try #require(model.readalong?.activeEntry?.fragmentID.dropFirst(3))
        #expect(sentence.hasPrefix("Sentence \(spoken) of chapter 1"))
    }

    /// In a chapter whose words are not at hand there is only its name to show.
    @Test("a voice that is speaking is never asked for with \"press play\"")
    func theOtherLine() async throws {
        let (model, _, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        #expect(NarratedPassageView(model: model).asksForPlay)
        try await LinkVisitTests.speak("c1s28", in: 1, of: model)
        #expect(await model.visit(chapter: 2, fragment: "c3s15"))
        try await LinkVisitTests.speak("c2s4", in: 2, of: model)
        #expect(model.narratedPassage == nil)
        #expect(!NarratedPassageView(model: model).asksForPlay)
        model.readalong?.player.pause()
        #expect(NarratedPassageView(model: model).asksForPlay)
    }

    // MARK: - A note that is slow to be found

    /// Its files can take a while to read, and the reader has opened the
    /// contents by then.
    @Test("a note found after the reader has opened something else does not open", arguments: [true, false])
    func aLateNote(opensSomething: Bool) async throws {
        let (model, _, opening) = try await LinkedBook.opened()
        defer { opening.tearDown() }
        let link = model.shownLinks[1], here = model.pageKey
        let following = Task { await model.follow(link) }
        // As far as the search, which is not on this actor.
        await Task.yield()
        try #require(model.openNote == nil)
        if opensSomething { model.forgetLinkBeingFollowed() }
        _ = await following.value
        #expect((model.openNote == nil) == opensSomething)
        #expect(!model.isVisiting && model.pageKey == here)
    }
}

@Suite("The voice left behind by a scroll", .serialized)
@MainActor
struct ScrollVoicePlaceTests {
    private func playing(_ fragment: String, in chapter: Int) async throws
        -> (model: ReaderModel, opening: ReaderOpening, saves: Scrolling.Saves)
    {
        let made = try await ScrollNarrationTests.playing(fragment, in: chapter)
        made.model.cancelPendingSave()
        return made
    }

    /// The app leaving the screen with the page still running from a throw.
    @Test("a save while the page still runs is of the voice's sentence once that is off the screen")
    func savedInTheAir() async throws {
        let (model, opening, saves) = try await playing("c1s4", in: 1)
        defer { opening.tearDown() }
        model.readerScrolled(to: model.scrollExtent.furthest / 2)
        model.readerScrolled(to: model.scrollExtent.furthest)
        try #require(model.scrollIsHeld)

        await model.saveProgress()

        let save = try #require(saves.made.last)
        #expect(["c1s4", "c1s5", "c1s6"].contains(save.locator.locations?.fragments?.first))
        #expect(save.origin == .derived, "a place nobody chose was saved as if they had")
        model.readerScrollSettled()
        #expect(model.followSuspended)
    }

    /// Words selected out ahead of the voice are what the reader has not got
    /// to. Asked about, they would take the line with them, and everything
    /// between it and them.
    @Test("Ask reads no further than the voice for words selected ahead of it")
    func askingAheadOfTheVoice() async throws {
        let (model, opening, _) = try await playing("c1s4", in: 1)
        defer { opening.tearDown() }
        Scrolling.hand(model, to: model.scrollExtent.furthest / 2)
        try #require(model.followSuspended)
        let line = try #require(model.readingBoundary())
        #expect(line.kind == .narratedSentence)

        model.beginSelection(at: CGPoint(x: 120, y: Scrolling.setting.above + 200))
        let selection = try #require(model.selection)
        try #require(selection.location > line.charOffset)
        #expect(model.askHighlight() == nil, "words past the voice went along with a question")
        #expect(model.askHighlight(userInitiatedOnly: true) == nil)
        let forced = AskHighlight(text: "ahead", spineIndex: model.chapterIndex, end: NSMaxRange(selection))
        #expect(model.readingBoundary(reaching: forced) == line, "and took the line with them")

        // In the chapter after the voice's, none of it at all.
        model.clearSelection()
        #expect(await model.turnChapter(forward: true))
        try #require(model.chapterIndex == 1 && model.followSuspended)
        model.beginSelection(at: CGPoint(x: 120, y: Scrolling.setting.above + 200))
        try #require(model.selection != nil)
        #expect(model.askHighlight() == nil)
        let next = AskHighlight(text: "ahead", spineIndex: 1, end: 400)
        #expect(model.readingBoundary(reaching: next)?.spineIndex == 0)

        // In the one it has read, all of it; and with the page going with the
        // voice again, whatever is on the screen, as it was before.
        model.clearSelection()
        #expect(await model.turnChapter(forward: false))
        let layout = try #require(model.layout)
        let spoken = try #require(layout.fragmentRange(for: "c1s4"))
        Scrolling.hand(model, to: max(layout.offset(ofCharacter: spoken.location) - 60, 0))
        #expect(await waitUntil { !model.followSuspended })
        model.beginSelection(at: CGPoint(x: 120, y: Scrolling.setting.above + 300))
        let onScreen = try #require(model.askHighlight())
        #expect(try #require(model.readingBoundary(reaching: onScreen)).charOffset >= onScreen.end)
    }

    /// Pulled at the end and let go short of the next chapter, and nudged.
    @Test("a voice that crosses into the next chapter while the page is held takes it along when it is let go",
          arguments: [0, 20])
    func crossingUnderAFinger(nudge: CGFloat) async throws {
        let (model, opening, saves) = try await playing("c1s39", in: 1)
        defer { opening.tearDown() }
        Scrolling.hand(model, to: model.scrollExtent.furthest)
        try #require(!model.followSuspended, "the last sentence is on the screen")
        let furthest = model.scrollExtent.furthest

        model.readerScrolled(to: furthest + 40)
        try await ScrollNarrationTests.voice(goesTo: "c2s0", in: 2, of: model)
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.chapterIndex == 0, "the page went from under the finger")
        model.readerScrolled(to: furthest - nudge)
        model.readerScrollSettled()

        #expect(await waitUntil { model.chapterIndex == 1 })
        #expect(!model.followSuspended)
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(saves.made.last?.locator.href == PageMoveTests.href(2))
    }

    /// Scrolled well back from there, they are reading that, and the voice
    /// keeps the place.
    @Test("one that crosses while the reader scrolls back up the chapter does not")
    func crossingWhileLookingBack() async throws {
        let (model, opening, saves) = try await playing("c1s39", in: 1)
        defer { opening.tearDown() }
        Scrolling.hand(model, to: model.scrollExtent.furthest)
        model.readerScrolled(to: 900)
        try await ScrollNarrationTests.voice(goesTo: "c2s0", in: 2, of: model)
        model.readerScrolled(to: 400)
        model.readerScrollSettled()
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.chapterIndex == 0)
        #expect(model.scrollTop == 400)
        #expect(model.followSuspended)
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(saves.made.last?.locator.href == PageMoveTests.href(2))
    }

    /// The reader who went to another chapter without it is reading that one.
    @Test("a scroll in a chapter the reader went to from the contents is their place, wherever the voice is")
    func elsewhere() async throws {
        let (model, opening, saves) = try await playing("c1s4", in: 1)
        defer { opening.tearDown() }
        await model.go(toChapter: 2, fragment: "c3s4")
        try #require(model.isPlaying)
        Scrolling.hand(model, to: model.scrollTop + 300)
        #expect(!model.followSuspended)
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(saves.made.last?.locator.href == PageMoveTests.href(3))
        #expect(saves.made.last?.origin == .chosen)
    }

    /// The voice comes to the end of its chapter, and by and by to theirs.
    @Test("one reading a chapter of their own is not taken off it by a voice that crosses into another",
          arguments: [true, false])
    func crossingElsewhere(follows: Bool) async throws {
        let (model, opening, saves) = try await playing("c1s39", in: 1)
        defer { opening.tearDown() }
        let revision = model.layoutRevision
        model.style.followNarration = follows
        // The switch sets the chapter again a moment later, and the page comes
        // back to a whole line then.
        if !follows { #expect(await waitUntil { model.layoutRevision != revision }) }
        await model.go(toChapter: 2, fragment: "c3s4")
        Scrolling.hand(model, to: model.scrollTop + 600)
        let top = model.scrollTop

        try await ScrollNarrationTests.voice(goesTo: "c2s0", in: 2, of: model)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.chapterIndex == 2, "the page was thrown into the voice's chapter")
        try await ScrollNarrationTests.voice(goesTo: "c3s0", in: 3, of: model)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.chapterIndex == 2 && model.scrollTop == top, "the page was pulled to the voice")
        // Nor by moving on ahead of it: they were never with it.
        Scrolling.hand(model, to: top + 300)
        #expect(!model.followSuspended)
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(saves.made.last?.origin == .chosen)
        #expect(saves.made.last?.locator.locations?.charOffset == (try Scrolling.firstLine(model)))

        // It reads its way to them, and takes the page along from there.
        let layout = try #require(model.layout)
        let here = try #require((0 ..< Scrolling.sentences).map { "c3s\($0)" }.first { fragment in
            layout.fragmentRange(for: fragment).flatMap { layout.heights(of: $0) }
                .map { model.scrollExtent.isWhole($0, from: model.scrollTop) } ?? false
        })
        try await ScrollNarrationTests.voice(goesTo: here, in: 3, of: model)
        #expect(!model.readsWithoutVoice)
        try await ScrollNarrationTests.voice(goesTo: "c3s39", in: 3, of: model)
        #expect((model.scrollTop > top + 300) == follows)
    }

    /// It is the page they are at that Ask reads to, whether the voice has got
    /// further through their chapter or not so far.
    @Test("Ask reads to the page of one reading without the voice, not to the voice", arguments: ["c3s0", "c3s39"])
    func askingWithoutTheVoice(arrivesAt: String) async throws {
        let (model, opening, _) = try await playing("c1s4", in: 1)
        defer { opening.tearDown() }
        await model.go(toChapter: 2, fragment: "c3s14")
        Scrolling.hand(model, to: model.scrollTop + 200)
        let boundary = try #require(model.readingBoundary())
        #expect(boundary.kind == .pageEnd)
        try await ScrollNarrationTests.voice(goesTo: arrivesAt, in: 3, of: model)
        #expect(model.readingBoundary() == boundary)
    }

    enum Named: CaseIterable { case skip, skipPaused, scrub, play }

    @Test("a place they name to the voice, and Play, take the page to it", arguments: Named.allCases)
    func calledBack(by named: Named) async throws {
        let (model, opening, _) = try await playing("c1s4", in: 1)
        defer { opening.tearDown() }
        let readalong = try #require(model.readalong)
        await model.go(toChapter: 2, fragment: "c3s14")
        Scrolling.hand(model, to: model.scrollTop + 200)
        try #require(model.readsWithoutVoice)
        switch named {
        case .skip: await readalong.skipBook(by: 14)
        case .skipPaused:
            readalong.player.pause()
            await readalong.skipBook(by: 14)
        case .scrub: await readalong.seek(toBookProgress: 0.5)
        case .play:
            readalong.player.pause()
            await model.togglePlayback()
        }
        #expect(await waitUntil { model.currentSpineHref == readalong.activeEntry?.textHref })
        #expect(!model.readsWithoutVoice)
        #expect(await waitUntil {
            guard let id = model.activeFragmentID, let lines = try? ScrollNarrationTests.lines(of: id, in: model)
            else { return false }
            return model.scrollExtent.isInView(lines, from: model.scrollTop)
        })
    }

    /// Reading on from a link, beside a voice in a chapter they have left.
    @Test("nor is one reading on from a link", arguments: [true, false])
    func crossingAfterALink(byThePull: Bool) async throws {
        let (model, opening, saves) = try await playing("c1s39", in: 1)
        defer { opening.tearDown() }
        model.style.followNarration = false
        #expect(await model.visit(chapter: 2, fragment: "c3s4"))
        if byThePull {
            #expect(await model.turnChapter(forward: false))
            #expect(await model.turnChapter(forward: true))
        } else {
            Scrolling.hand(model, to: model.scrollTop + Scrolling.size.height + 40)
        }
        try #require(!model.isVisiting)
        try await ScrollNarrationTests.voice(goesTo: "c2s0", in: 2, of: model)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.chapterIndex == 2, "the page was thrown into the voice's chapter")
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(saves.made.last?.locator.href == PageMoveTests.href(3))
    }

    /// The page goes with the voice from its own chapter into the next, with
    /// Follow narration off as well, and an hour of listening is saved by it.
    @Test("one who comes back to the voice's chapter, by Back or by turning, goes on with it into the next",
          arguments: [true, false])
    func backWhereTheVoiceIs(fromALink: Bool) async throws {
        let (model, opening, saves) = try await playing("c1s4", in: 1)
        defer { opening.tearDown() }
        let revision = model.layoutRevision
        model.style.followNarration = false
        #expect(await waitUntil { model.layoutRevision != revision })
        if fromALink {
            #expect(await model.visit(chapter: 2, fragment: "c3s4"))
            Scrolling.hand(model, to: model.scrollTop + Scrolling.size.height + 40)
            try #require(!model.isVisiting)
        } else {
            #expect(await model.turnChapter(forward: true))
            Scrolling.hand(model, to: model.scrollTop + 300)
        }
        try #require(model.readsWithoutVoice)

        if fromALink { await model.returnFromVisit() } else { #expect(await model.turnChapter(forward: false)) }

        try #require(model.chapterIndex == 0)
        #expect(!model.readsWithoutVoice)
        try await ScrollNarrationTests.voice(goesTo: "c2s0", in: 2, of: model)
        #expect(await waitUntil { model.chapterIndex == 1 }, "the voice went on without the page")
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(saves.made.last?.locator.href == PageMoveTests.href(2))
    }

    @Test("with pages, too: by Back, and by turning back into the voice's chapter", arguments: [true, false])
    func backWhereTheVoiceIsWithPages(byBack: Bool) async throws {
        let (model, told, opening) = try await LinkVisitTests.opened()
        defer { opening.tearDown() }
        let revision = model.layoutRevision
        model.style.followNarration = false
        #expect(await waitUntil { model.layoutRevision != revision })
        await model.go(toChapter: 0, fragment: "c1s4")
        try await LinkVisitTests.speak("c1s4", in: 1, of: model)
        try #require(model.chapterIndex == 0)
        #expect(await model.visit(chapter: 1, fragment: "c2s0"))
        await model.nextPage()
        await model.nextPage()
        try #require(!model.isVisiting && model.readsWithoutVoice && model.chapterIndex == 1)

        if byBack { await model.returnFromVisit() } else {
            for _ in 0 ..< 40 where model.chapterIndex == 1 { await model.previousPage() }
        }

        try #require(model.chapterIndex == 0)
        #expect(!model.readsWithoutVoice)
        try await ScrollNarrationTests.voice(goesTo: "c2s0", in: 2, of: model)
        #expect(await waitUntil { model.chapterIndex == 1 }, "the voice went on without the page")
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(told.saves.last?.locator.href == PageMoveTests.href(2))
    }

    @Test("with Follow narration on, coming to the voice's chapter does not hand it a page it was never with")
    func turnedToWhereTheVoiceIs() async throws {
        let (model, opening, _) = try await playing("c1s4", in: 1)
        defer { opening.tearDown() }
        await model.go(toChapter: 1, fragment: "c2s14")
        Scrolling.hand(model, to: model.scrollTop + 200)
        try #require(model.readsWithoutVoice)
        #expect(await model.turnChapter(forward: false))
        try #require(model.chapterIndex == 0)
        let top = model.scrollTop
        try await ScrollNarrationTests.voice(goesTo: "c1s6", in: 1, of: model)
        #expect(model.readsWithoutVoice && model.scrollTop == top, "the page was pulled to the voice")
    }

    @Test("Follow narration turned on takes the page to a voice the reader was reading without")
    func followingTurnedOn() async throws {
        let (model, opening, _) = try await playing("c1s39", in: 1)
        defer { opening.tearDown() }
        model.style.followNarration = false
        #expect(await model.turnChapter(forward: true))
        Scrolling.hand(model, to: model.scrollTop + 900)
        try #require(model.readsWithoutVoice)
        model.style.followNarration = true
        #expect(!model.readsWithoutVoice)
        try await ScrollNarrationTests.voice(goesTo: "c2s0", in: 2, of: model)
        #expect(await waitUntil {
            (try? ScrollNarrationTests.lines(of: "c2s0", in: model))
                .map { model.scrollExtent.isInView($0, from: model.scrollTop) } == true
        }, "the page stood still")
    }

    @Test("a chapter pulled past from where a link led is their place, with the voice left behind and paused")
    func pastWhereALinkLed() async throws {
        let (model, opening, _) = try await playing("c1s4", in: 1)
        defer { opening.tearDown() }
        Scrolling.hand(model, to: model.scrollExtent.furthest / 2)
        try #require(model.followSuspended)
        #expect(await model.visit(chapter: 1, fragment: "c2s14"))
        model.readalong?.player.pause()
        #expect(await model.turnChapter(forward: true))
        #expect(!model.isVisiting && !model.followSuspended)
        let boundary = try #require(model.readingBoundary(), "Ask had nowhere to read to")
        #expect(boundary.spineIndex == 2 && boundary.kind == .pageEnd)
    }

    /// Started again from headphones, which tell the page nothing.
    @Test("with pages, the page goes with the voice again from a page its sentence is on")
    func pagesAndTheVoiceAgain() async throws {
        let (model, opening, _) = try await playing("c1s4", in: 1)
        defer { opening.tearDown() }
        Scrolling.hand(model, to: model.scrollExtent.furthest)
        try #require(model.followSuspended)
        model.readalong?.player.pause()
        await model.show(nil, size: Scrolling.size)
        let page = model.pageIndex
        try await ScrollNarrationTests.voice(goesTo: "c1s5", in: 1, of: model)
        #expect(model.followSuspended && model.pageIndex == page, "it is not on this page")
        let onScreen = try #require(model.currentPage)
        let shown = try #require(model.layout?.firstFragment(beginningOn: onScreen))
        try await ScrollNarrationTests.voice(goesTo: shown, in: 1, of: model)
        #expect(!model.followSuspended && model.pageIndex == page)
    }

    /// The way out of Scroll with the voice paused behind.
    @Test("pages turned after a voice was scrolled away from and paused are the reader's, for Ask too")
    func pagesAfterwards() async throws {
        let (model, opening, saves) = try await playing("c1s4", in: 1)
        defer { opening.tearDown() }
        Scrolling.hand(model, to: model.scrollExtent.furthest / 2)
        try #require(model.followSuspended)
        model.readalong?.player.pause()
        await model.show(nil, size: Scrolling.size)
        #expect(model.readingBoundary()?.kind == .narratedSentence, "nobody has turned a page yet")

        await model.nextPage()

        #expect(!model.followSuspended)
        let page = try #require(model.currentPage)
        let boundary = try #require(model.readingBoundary(), "Ask had nowhere to read to")
        #expect(boundary.kind == .pageEnd && boundary.charOffset > page.characterRange.location)
        let shown = try #require(model.layout?.firstFragment(beginningOn: page))
        try LinkVisitTests.select(shown, in: model)
        #expect(model.askHighlight(userInitiatedOnly: true) != nil)
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(saves.made.last?.locator.locations?.charOffset == page.characterRange.location)
    }

    @Test("going back a chapter from the sentence being read leaves the place with the voice")
    func backAChapter() async throws {
        let (model, opening, saves) = try await playing("c2s0", in: 2)
        defer { opening.tearDown() }
        #expect(await waitUntil { model.chapterIndex == 1 })
        #expect(await model.turnChapter(forward: false))
        try #require(model.chapterIndex == 0)

        #expect(model.followSuspended)
        model.cancelPendingSave()
        await model.saveProgress()
        let save = try #require(saves.made.last)
        #expect(save.locator.href == PageMoveTests.href(2))
        #expect(save.locator.locations?.fragments?.first?.hasPrefix("c2s") == true)
        #expect(save.locator.locations?.charOffset != nil, "the chapter's words were still to hand")
        #expect(save.origin == .derived)
    }

    @Test("Play, with the page pulled into another chapter since it was paused, goes to the voice")
    func playFromAnotherChapter() async throws {
        let (model, opening, _) = try await playing("c2s3", in: 2)
        defer { opening.tearDown() }
        #expect(await waitUntil { model.chapterIndex == 1 })
        model.readalong?.player.pause()
        #expect(await model.turnChapter(forward: true))
        try #require(model.chapterIndex == 2)
        await model.togglePlayback()
        #expect(model.isPlaying)
        #expect(await waitUntil { model.chapterIndex == 1 })
    }

    @Test("a page sent on by a key while it still ran from a throw goes with the voice again", arguments: [true, false])
    func aKeyDuringAThrow(forward: Bool) async throws {
        let (model, opening, _) = try await playing("c1s14", in: 1)
        defer { opening.tearDown() }
        model.readerScrolled(to: model.scrollTop + 60)
        try #require(model.scrollIsHeld)

        model.scrollAScreen(forward: forward)

        #expect(!model.scrollIsHeld)
        await model.bringPageToVoice(origin: .derived, named: false)
        try await ScrollNarrationTests.voice(goesTo: "c1s30", in: 1, of: model)
        #expect(await waitUntil {
            (try? ScrollNarrationTests.lines(of: "c1s30", in: model))
                .map { model.scrollExtent.isInView($0, from: model.scrollTop) } == true
        }, "the page stood still")
    }

    // MARK: - The Layout setting

    @Test("Pages chosen with the voice left behind goes to it while it reads, and keeps its place when it is paused",
          arguments: [true, false])
    func pagesChosen(reads: Bool) async throws {
        let (model, opening, saves) = try await playing("c1s4", in: 1)
        defer { opening.tearDown() }
        Scrolling.hand(model, to: model.scrollExtent.furthest)
        try #require(model.followSuspended)
        if !reads { model.readalong?.player.pause() }

        await model.show(nil, size: Scrolling.size)

        if reads {
            #expect(await waitUntil { Apart.voiceIsShown(in: model) })
            #expect(!model.followSuspended)
        } else {
            #expect(model.readersPlace()?.locator.locations?.fragments?.first?.hasPrefix("c1s") == true)
            #expect(!Apart.voiceIsShown(in: model), "a paused voice moved the page")
        }
        model.cancelPendingSave()
        await model.saveProgress()
        let saved = try #require(saves.made.last?.locator.locations?.charOffset)
        let later = try #require(model.layout?.fragmentRange(for: "c1s12")).location
        #expect(saved < later)
    }
}

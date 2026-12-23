import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback
import IssaRender
import SwiftUI
import Testing
import UIKit

@testable import IssaReader_iOS

/// A chapter that scrolls, driven the way the view drives it: a hand on the
/// page is `readerScrolled` and then `readerScrollSettled`, and everything else
/// is the app's own.
@MainActor
enum Scrolling {
    nonisolated static let size = CGSize(width: 340, height: 560)
    nonisolated static let setting = ScrollSetting(tail: 132, above: 100, below: 90)
    nonisolated static let sentences = 40

    /// What a reader's saves were.
    final class Saves {
        var made: [(locator: ReadiumLocator, origin: PositionOrigin)] = []
    }

    /// Three narrated chapters, two sentences to a paragraph, so that a line
    /// often opens in the middle of one and a tile's edge often cuts one.
    static func epub(chapters: Int = 3) -> Data {
        TestEPUB.data(
            chapters: (1 ... chapters).map { chapter in
                TestEPUB.Chapter(
                    id: "ch\(chapter)", title: "Chapter \(chapter)",
                    body: "<h1>Chapter \(chapter)</h1>" + stride(from: 0, to: sentences, by: 2).map { first in
                        "<p>" + [first, first + 1].map {
                            "<span id=\"c\(chapter)s\($0)\">Sentence \($0) of chapter \(chapter), set down at length "
                                + "so that it runs over more than one line of the page and is cut by its edge.</span>"
                        }.joined(separator: " ") + "</p>"
                    }.joined(),
                    narrated: (0 ..< sentences).map { "c\(chapter)s\($0)" })
            },
            audio: SilentAudio.wav(seconds: chapters * sentences))
    }

    static func opened(
        _ epub: Data = epub(), at position: ReadiumLocator? = nil, scrolls: Bool = true,
        size: CGSize = size, style: ReaderStyle = ReaderStyle(),
    ) async throws -> (model: ReaderModel, opening: ReaderOpening, saves: Saves) {
        let opening = try ReaderOpening(
            epub: epub,
            position: position.map { StoredPosition(locator: $0, timestamp: ProgressService.now() - 60_000) })
        let model = opening.model(style: style)
        let saves = Saves()
        model.enqueuePosition = { locator, _, origin in
            saves.made.append((locator, origin))
            return true
        }
        model.scroll = scrolls ? setting : nil
        await model.open(pageSize: size)
        try #require(model.phase == .ready)
        model.setReaderVisible(true)
        return (model, opening, saves)
    }

    /// A hand taking the page to a height, by way of somewhere else.
    static func hand(_ model: ReaderModel, to top: CGFloat) {
        model.readerScrolled(to: (model.scrollTop + top) / 2)
        model.readerScrolled(to: top)
        model.readerScrollSettled()
    }

    /// The first characters of the first whole line in view.
    static func firstLine(_ model: ReaderModel) throws -> Int {
        let layout = try #require(model.layout)
        return layout.character(atOrBelow: model.scrollTop)
    }

    static func locator(_ model: ReaderModel) throws -> ReadiumLocator {
        try #require(model.placeOnScreen()).locator
    }
}

@Suite("A chapter that scrolls keeps the reader's line", .serialized)
@MainActor
struct ScrollPlaceTests {
    /// The gate this feature had to pass before anything else was built on it.
    @Test("ten reopenings land on the same line, and none of them writes anything",
          arguments: [0.17, 0.5, 0.83, 1.0])
    func tenReopenings(share: Double) async throws {
        let book = Scrolling.epub()
        let (first, firstOpening, firstSaves) = try await Scrolling.opened(book)
        defer { firstOpening.tearDown() }
        await first.go(toChapter: 1)
        // Between two lines, as a finger leaves it.
        Scrolling.hand(first, to: first.scrollExtent.furthest * share - 3.4)
        let line = try Scrolling.firstLine(first)
        await first.saveProgress()
        var stored = try #require(firstSaves.made.last).locator
        #expect(stored.locations?.charOffset == line)

        for time in 1 ... 10 {
            let (model, opening, saves) = try await Scrolling.opened(book, at: stored)
            defer { opening.tearDown() }
            #expect(model.chapterIndex == 1)
            let landed = try Scrolling.firstLine(model)
            #expect(landed == line, "opening \(time) landed on another line")
            let top = try #require(model.layout).top(openingOn: line)
            #expect(model.scrollTop == model.scrollExtent.clamped(top), "opening \(time) cuts the line")
            // Going to the background, and closing, with nothing touched.
            await model.saveProgress()
            #expect(saves.made.isEmpty, "opening \(time) wrote \(saves.made.map(\.locator.locations?.charOffset))")
            // What it would write is what the next one opens at, so that a
            // drift of one line would be ten by the end.
            stored = try Scrolling.locator(model)
            #expect(stored.locations?.charOffset == line)
        }
    }

    @Test("a place saved in pages opens on that page's first line, and one saved scrolling on the page it is on")
    func betweenPagesAndScrolling() async throws {
        let book = Scrolling.epub()
        let (paged, pagedOpening, _) = try await Scrolling.opened(book, scrolls: false)
        defer { pagedOpening.tearDown() }
        await paged.go(toChapter: 1)
        for page in [paged.pageCount / 2, paged.pageCount - 1] {
            paged.pageIndex = page
            let start = try #require(paged.currentPage).characterRange.location
            let (model, opening, _) = try await Scrolling.opened(book, at: Scrolling.locator(paged))
            defer { opening.tearDown() }
            #expect(model.scrolled?.character == start, "page \(page)")
            let shown = try #require(model.shownPages.first).characterRange
            #expect(shown.location <= start && NSLocationInRange(start, shown))
        }

        let (scrolling, scrollingOpening, _) = try await Scrolling.opened(book)
        defer { scrollingOpening.tearDown() }
        await scrolling.go(toChapter: 1)
        for share in [0.3, 0.62] {
            Scrolling.hand(scrolling, to: scrolling.scrollExtent.furthest * share)
            let line = try Scrolling.firstLine(scrolling)
            let (model, opening, _) = try await Scrolling.opened(
                book, at: Scrolling.locator(scrolling), scrolls: false)
            defer { opening.tearDown() }
            let page = try #require(model.currentPage).characterRange
            #expect(NSLocationInRange(line, page), "line \(line) is not on \(page)")
        }
    }

    @Test("switching between pages and scrolling, there and back, stays on the words and writes nothing")
    func switching() async throws {
        let (model, opening, saves) = try await Scrolling.opened(scrolls: false)
        defer { opening.tearDown() }
        await model.go(toChapter: 1)
        model.pageIndex = 3
        await model.saveProgress()
        let written = saves.made.count
        let start = try #require(model.currentPage).characterRange.location

        for _ in 0 ..< 3 {
            await model.show(Scrolling.setting, size: Scrolling.size)
            #expect(model.isScrolling)
            let line = try Scrolling.firstLine(model)
            #expect(line == start)
            await model.show(nil, size: Scrolling.size)
            #expect(model.scrolled == nil)
            #expect(model.pageIndex == 3)
        }
        await model.saveProgress()
        #expect(saves.made.count == written)

        // And from the middle of a page, which is where scrolling leaves one.
        await model.show(Scrolling.setting, size: Scrolling.size)
        let layout = try #require(model.layout)
        let middle = try #require(layout.lineBoxes.first { $0.top > model.scrollTop + 200 })
        Scrolling.hand(model, to: middle.top)
        await model.show(nil, size: Scrolling.size)
        let page = try #require(model.currentPage).characterRange
        #expect(NSLocationInRange(middle.start, page))
        await model.show(Scrolling.setting, size: Scrolling.size)
        let line = try Scrolling.firstLine(model)
        #expect(line == middle.start)
    }

    @Test("a change of type, a turned phone and a phone folded in steps keep the line, and coming back is exact")
    func reflows() async throws {
        let (model, opening, saves) = try await Scrolling.opened()
        defer { opening.tearDown() }
        await model.go(toChapter: 1)
        Scrolling.hand(model, to: model.scrollExtent.furthest * 0.55)
        let words = try Scrolling.firstLine(model)
        await model.saveProgress()
        let written = saves.made.count
        func holdsWords(_ what: String) throws {
            let layout = try #require(model.layout)
            let line = try layout.line(ofCharacter: Scrolling.firstLine(model))
            #expect(NSLocationInRange(words, line), "\(what): \(words) is not in \(line)")
        }

        await model.show(Scrolling.setting, size: CGSize(width: 700, height: 300))
        try holdsWords("on its side")
        for width in stride(from: CGFloat(680), to: 340, by: -47) {
            await model.show(Scrolling.setting, size: CGSize(width: width, height: 560))
            try holdsWords("folding, at \(width)")
        }
        await model.show(Scrolling.setting, size: Scrolling.size)
        let line = try Scrolling.firstLine(model)
        #expect(line == words, "back as it was")

        for size: CGFloat in [26, 15, 32] {
            let landed = model.landing?.serial
            model.style.fontSize = size
            #expect(await waitUntil { model.landing?.serial != landed })
            // The reload lands, and then lands on the words.
            try await Task.sleep(for: .milliseconds(80))
            try holdsWords("at \(size) points")
        }
        await model.saveProgress()
        #expect(saves.made.count == written, "nothing the reader did not do is saved")
    }

    @Test("half a screen back is the reader's place, though the line saved before is still in view")
    func halfAScreenBack() async throws {
        let (model, opening, saves) = try await Scrolling.opened()
        defer { opening.tearDown() }
        Scrolling.hand(model, to: 900)
        await model.saveProgress()
        let before = try #require(saves.made.last?.locator.locations?.charOffset)

        Scrolling.hand(model, to: 900 - Scrolling.size.height / 2)
        await model.saveProgress()

        let after = try #require(saves.made.last?.locator.locations?.charOffset)
        #expect(after < before)
        #expect(saves.made.last?.origin == .chosen)
        #expect(model.shownPages.contains { NSLocationInRange(before, $0.characterRange) })
    }

    @Test("a page pulled past its end and let go, or nudged and put back, is where it was")
    func bounced() async throws {
        let (model, opening, saves) = try await Scrolling.opened()
        defer { opening.tearDown() }
        await model.go(toChapter: 1)
        Scrolling.hand(model, to: model.scrollExtent.furthest)
        await model.saveProgress()
        let place = model.scrolled, count = saves.made.count

        model.readerScrolled(to: model.scrollExtent.furthest + 60)
        #expect(model.scrollTop == model.scrollExtent.furthest, "an end that has been pulled is not a place")
        model.readerScrolled(to: model.scrollExtent.furthest)
        model.readerScrollSettled()
        #expect(model.scrolled == place)
        model.readerScrolled(to: model.scrollExtent.furthest - 300)
        model.readerScrolled(to: model.scrollExtent.furthest)
        model.readerScrollSettled()
        #expect(model.scrolled == place)
        await model.saveProgress()
        #expect(saves.made.count == count)
        #expect(model.pageIndex == model.pageCount - 1, "the end of the chapter is its last page")
    }

    @Test("leaving the app with the page still moving saves where it has got to")
    func leavingMidScroll() async throws {
        let (model, opening, saves) = try await Scrolling.opened()
        defer { opening.tearDown() }
        model.readerScrolled(to: 700)
        await model.saveProgress()
        let line = try Scrolling.firstLine(model)
        #expect(saves.made.last?.locator.locations?.charOffset == line)
        #expect(saves.made.last?.origin == .chosen)
    }

    @Test("the line asked for is at the top: from the contents, a search, a mark; or in view when the chapter ends first")
    func landings() async throws {
        let (model, opening, _) = try await Scrolling.opened()
        defer { opening.tearDown() }
        for sentence in ["c2s1", "c2s17", "c2s39"] {
            await model.go(toChapter: 1, fragment: sentence)
            let layout = try #require(model.layout)
            let range = try #require(layout.fragmentRange(for: sentence))
            let top = layout.offset(ofCharacter: range.location)
            #expect(model.scrollTop == model.scrollExtent.clamped(top))
            let shown = try #require(model.shownPages.first).characterRange
            #expect(NSLocationInRange(range.location, shown), "\(sentence) is not in view")
            #expect(model.scrolled?.character == range.location, "and it is the place, wherever it stands")
        }
        // Near the end, where it cannot reach the top.
        #expect(model.scrollTop == model.scrollExtent.furthest)
    }

    /// Ask answers from what has been read, and half a line has not been.
    @Test("Ask reads to the last whole line in view and no further")
    func askBoundary() async throws {
        let (model, opening, _) = try await Scrolling.opened()
        defer { opening.tearDown() }
        await model.go(toChapter: 1)
        let layout = try #require(model.layout)
        for top: CGFloat in [0, 311, 700.5] {
            if top > 0 { Scrolling.hand(model, to: top) }
            let boundary = try #require(model.readingBoundary())
            let last = try #require(layout.lineBoxes.last { $0.bottom <= top + Scrolling.size.height + 0.5 })
            #expect(boundary.charOffset <= last.end)
            #expect(boundary.charOffset > last.start, "the last whole line has been read")
        }
    }

    @Test("a bookmark is made on the first line, found there again, and only while it is in view")
    func bookmark() async throws {
        let (model, opening, _) = try await Scrolling.opened()
        defer { opening.tearDown() }
        Scrolling.hand(model, to: 600)
        let line = try Scrolling.firstLine(model)
        model.toggleBookmark()
        #expect(model.isPageBookmarked)
        #expect(model.annotations.last?.locator.locations?.charOffset == line)
        Scrolling.hand(model, to: 1400)
        #expect(!model.isPageBookmarked)
        Scrolling.hand(model, to: 600)
        #expect(model.isPageBookmarked)
    }
}

@Suite("The ends of a chapter that scrolls", .serialized)
@MainActor
struct ScrollChapterTests {
    @Test("the page keys and VoiceOver go a screen at a time and stop at the end of the chapter")
    func screens() async throws {
        let (model, opening, _) = try await Scrolling.opened()
        defer { opening.tearDown() }
        let turner = PageTurner(model: model)
        turner.adopt(style: .instant)
        func press(forward: Bool) async {
            await withCheckedContinuation { done in
                turner.requestTurn(forward: forward) { done.resume() }
            }
        }
        var presses = 0
        while !model.scrollExtent.isAtEnd(model.scrollTop), presses < 40 {
            await press(forward: true)
            presses += 1
        }
        #expect(presses > 3 && presses < 40)
        #expect(model.landing?.reason == .pageTurn)
        let end = model.scrolled
        for _ in 0 ..< 3 { await press(forward: true) }
        #expect(model.chapterIndex == 0 && model.scrolled == end)
        await press(forward: false)
        #expect(model.scrollTop < model.scrollExtent.furthest)
    }

    @Test("the next chapter opens at its top and the one before at its end, both ready before they are asked for")
    func nextAndPrevious() async throws {
        let (model, opening, saves) = try await Scrolling.opened()
        defer { opening.tearDown() }
        // From a turn set to None, which keeps no chapters ready for itself.
        PageTurner(model: model).adopt(style: .instant)
        await model.go(toChapter: 1)
        #expect(await waitUntil { model.neighbours.count == 2 })
        for forward in [true, false] {
            await model.neighbourSettled(forward: forward)
            #expect(model.pastEnd(forward: forward)
                == .chapter(title: forward ? "Chapter 3" : "Chapter 1", isReady: true))
        }
        Scrolling.hand(model, to: 500)

        #expect(await model.turnChapter(forward: true))
        #expect(model.chapterIndex == 2 && model.scrollTop == 0 && model.pageIndex == 0)
        #expect(!model.hasChapter(forward: true))
        #expect(await model.turnChapter(forward: false))
        #expect(model.chapterIndex == 1)
        #expect(model.scrollTop == model.scrollExtent.furthest)
        await model.saveProgress()
        #expect(saves.made.last?.origin == .chosen)
    }

    @Test("the words at each end: a title, none, the same one, the end of the book, and what a pull will do")
    func words() {
        func line(
            _ edge: ChapterPull.Edge, _ past: ReaderModel.PastEnd, _ phase: ChapterPull.Phase = .idle,
        ) -> String { ChapterEnd.Words(edge: edge, past: past, phase: phase).line }
        let titled = ReaderModel.PastEnd.chapter(title: "The Lamp", isReady: true)
        let untitled = ReaderModel.PastEnd.chapter(title: nil, isReady: true)
        #expect(line(.bottom, titled) == "Next chapter")
        #expect(line(.bottom, untitled) == "Keep reading")
        #expect(line(.bottom, .chapter(title: nil, isReady: false)) == "Next chapter")
        #expect(line(.bottom, .nothing) == "End of book")
        #expect(line(.bottom, titled, .pulling(.bottom)) == "Keep pulling")
        #expect(line(.bottom, titled, .armed(.bottom)) == "Let go to continue")
        #expect(line(.top, titled, .pulling(.top)) == "Previous chapter")
        #expect(line(.top, titled, .armed(.top)) == "Let go to go back")
        // One end's pull is not the other's.
        #expect(line(.bottom, titled, .armed(.top)) == "Next chapter")
        #expect(ChapterEnd.Words(edge: .bottom, past: titled, phase: .idle).title == "The Lamp")
    }

    @Test("a chapter with nothing on it is stepped over, one whose title is this one's is not named, and one that will not open is said")
    func awkwardChapters() async throws {
        func named(_ id: String, _ title: String) -> TestEPUB.Chapter {
            TestEPUB.Chapter(id: id, title: title, body: NeighbourChapterTests.prose(id))
        }
        let book = TestEPUB.data(chapters: [
            named("a", "Part One"), NeighbourChapterTests.empty(1), named("b", "Part One"),
            NeighbourChapterTests.broken(3),
        ])
        let (model, opening, _) = try await Scrolling.opened(book)
        defer { opening.tearDown() }
        model.prefetchNeighbours()
        await model.neighbourSettled(forward: true)
        #expect(model.pastEnd(forward: true) == .chapter(title: nil, isReady: true))
        #expect(model.pastEnd(forward: false) == .nothing)
        #expect(await model.turnChapter(forward: true))
        #expect(model.chapterIndex == 2)
        #expect(await !model.turnChapter(forward: true))
        #expect(model.chapterIndex == 2, "and the page is still there")
        #expect(model.chapterNotice != nil)
    }
}

@Suite("The voice, in a chapter that scrolls", .serialized)
@MainActor
struct ScrollNarrationTests {
    static func playing(_ fragment: String, in chapter: Int) async throws
        -> (model: ReaderModel, opening: ReaderOpening, saves: Scrolling.Saves)
    {
        let (model, opening, saves) = try await Scrolling.opened()
        try await play(fragment, in: chapter, of: model)
        return (model, opening, saves)
    }

    static func play(_ fragment: String, in chapter: Int, of model: ReaderModel) async throws {
        let entry = try #require(model.timeline?.exactEntry(
            forFragment: fragment, inDocument: PageMoveTests.href(chapter)))
        #expect(await model.resumeNarration(at: entry, playing: true))
        try #require(model.isPlaying)
    }

    /// The voice going on by itself, playing: nothing announces it as the
    /// reader's.
    static func voice(goesTo fragment: String, in chapter: Int, of model: ReaderModel) async throws {
        let entry = try #require(model.timeline?.exactEntry(
            forFragment: fragment, inDocument: PageMoveTests.href(chapter)))
        #expect(await model.readalong?.play(from: entry, because: .handOff) == true)
    }

    static func lines(of fragment: String, in model: ReaderModel) throws -> ClosedRange<CGFloat> {
        let layout = try #require(model.layout)
        let range = try #require(layout.fragmentRange(for: fragment))
        return try #require(layout.heights(of: range))
    }

    @Test("its sentence is brought about a third of the way down, and the next on the screen moves nothing")
    func follows() async throws {
        let (model, opening, _) = try await Self.playing("c1s14", in: 1)
        defer { opening.tearDown() }
        let lines = try Self.lines(of: "c1s14", in: model)
        #expect(abs(lines.lowerBound - model.scrollTop - Scrolling.size.height / 3) < 2)
        let top = model.scrollTop
        try await Self.play("c1s15", in: 1, of: model)
        #expect(model.scrollTop == top)
        try await Self.play("c1s30", in: 1, of: model)
        #expect(model.scrollTop > top)
        #expect(model.positionOrigin == .derived)
    }

    @Test("scrolled away from, it moves nothing; scrolled back to, it goes on; and Play goes back to it")
    func suspended() async throws {
        let (model, opening, saves) = try await Self.playing("c1s4", in: 1)
        defer { opening.tearDown() }
        // A little way, with the sentence still there to be read.
        Scrolling.hand(model, to: model.scrollTop + 20)
        #expect(!model.followSuspended)

        Scrolling.hand(model, to: model.scrollExtent.furthest)
        #expect(model.followSuspended)
        let away = model.scrollTop
        try await Self.voice(goesTo: "c1s6", in: 1, of: model)
        #expect(model.scrollTop == away, "the voice moved the page")
        // An hour of listening is an hour read, whatever is on the screen.
        await model.saveProgress()
        #expect(saves.made.last?.locator.locations?.fragments == ["c1s6"])

        // Back to where it is reading, by hand.
        let lines = try Self.lines(of: "c1s6", in: model)
        Scrolling.hand(model, to: max(lines.lowerBound - 200, 0))
        try #require(model.isPlaying)
        #expect(!model.followSuspended, "its sentence is on the screen again")

        // And away once more, and back by asking for it.
        Scrolling.hand(model, to: model.scrollExtent.furthest)
        try #require(model.followSuspended)
        await model.bringPageToVoice(origin: .derived, named: false)
        #expect(model.scrollTop < away)
        #expect(!model.followSuspended)
        #expect(model.scrollExtent.isWhole(lines, from: model.scrollTop))
    }

    @Test("it reads its way back to a reader who went on ahead, and takes the page with it from there")
    func catchesUp() async throws {
        let (model, opening, _) = try await Self.playing("c1s2", in: 1)
        defer { opening.tearDown() }
        Scrolling.hand(model, to: 1500)
        try #require(model.followSuspended)
        let here = model.scrollTop
        let layout = try #require(model.layout)
        let onScreen = try #require((0 ..< Scrolling.sentences).first {
            guard let range = layout.fragmentRange(for: "c1s\($0)"), let lines = layout.heights(of: range)
            else { return false }
            return model.scrollExtent.isWhole(lines, from: here)
        })
        try await Self.voice(goesTo: "c1s\(onScreen)", in: 1, of: model)
        #expect(!model.followSuspended)
        #expect(model.scrollTop == here)
    }

    @Test("it crosses into the next chapter with the page, and without it when the reader is elsewhere")
    func crossesAChapter() async throws {
        let (model, opening, _) = try await Self.playing("c1s39", in: 1)
        defer { opening.tearDown() }
        try await Self.voice(goesTo: "c2s0", in: 2, of: model)
        #expect(await waitUntil { model.chapterIndex == 1 })
        #expect(model.scrollTop == 0)

        Scrolling.hand(model, to: model.scrollExtent.furthest)
        try #require(model.followSuspended)
        try await Self.voice(goesTo: "c3s0", in: 3, of: model)
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.chapterIndex == 1, "the voice loaded its chapter over the page")
        #expect(model.scrollTop == model.scrollExtent.furthest)
    }

    @Test("a page the reader has hold of is not moved by it")
    func held() async throws {
        let (model, opening, _) = try await Self.playing("c1s4", in: 1)
        defer { opening.tearDown() }
        let top = model.scrollTop + 10
        model.readerScrolled(to: top)
        try await PageMoveTests.putVoice(on: "c1s30", in: 1, of: model)
        #expect(model.scrollTop == top)
    }
}

@Suite("Touches on a page that scrolls", .serialized)
@MainActor
struct ScrollTouchTests {
    /// The two share what a touch means, and a page that turns leaves behind
    /// whether the last one moved it.
    @Test("a page swiped before the reader chose Scroll does not make the taps after it do nothing")
    func afterASwipe() async throws {
        let (model, opening, _) = try await Scrolling.opened(scrolls: false)
        defer { opening.tearDown() }
        let turner = PageTurner(model: model)
        turner.style = .curl
        let touches = PageTouches(model: model, turner: turner)
        let placement = PagePlacement(column: ScrollColumn(x: 24, width: 340), above: 0)
        let start = CGPoint(x: 300, y: 300), end = CGPoint(x: 80, y: 300)
        touches.dragged(from: start, to: end, translation: CGSize(width: -220, height: 0), in: placement)
        touches.lifted(from: start, translation: CGSize(width: -220, height: 0), velocity: -900)
        turner.finish()
        var shown = 0
        touches.tapped(in: .middle) { shown += 1 }
        try #require(shown == 0, "the swipe is still the last touch")

        await model.show(Scrolling.setting, size: Scrolling.size)
        touches.began()
        touches.tapped(in: .middle) { shown += 1 }
        #expect(shown == 1)
    }
}

/// Where a link in the text led, in a chapter that scrolls: `LinkVisitTests`
/// has the rules, and this is what a hand on the page makes of them.
@Suite("Looking at where a link led, in a chapter that scrolls", .serialized)
@MainActor
struct ScrollVisitTests {
    @Test("less than a screen of scrolling there is still a look, and Back is the line that was left")
    func looking() async throws {
        let (model, opening, saves) = try await Scrolling.opened()
        defer { opening.tearDown() }
        Scrolling.hand(model, to: 700)
        await model.saveProgress()
        let line = try Scrolling.firstLine(model)
        let written = saves.made.count

        #expect(await model.visit(chapter: 1, fragment: "c2s20"))
        #expect(model.chapterIndex == 1)
        let landed = model.scrollTop
        Scrolling.hand(model, to: landed + Scrolling.size.height / 2)
        #expect(model.isVisiting)
        await model.saveProgress()
        #expect(saves.made.count == written, "looking is not reading")

        await model.returnFromVisit()
        #expect(model.chapterIndex == 0)
        let back = try Scrolling.firstLine(model)
        #expect(back == line)
        #expect(!model.isVisiting)
    }

    @Test("a screen on from there is reading, and the place is the line it came to")
    func readingOn() async throws {
        let (model, opening, saves) = try await Scrolling.opened()
        defer { opening.tearDown() }
        #expect(await model.visit(chapter: 1, fragment: "c2s10"))
        let landed = model.scrollTop
        // In two drags, neither of them a screen.
        Scrolling.hand(model, to: landed + Scrolling.size.height * 0.6)
        try #require(model.isVisiting)
        Scrolling.hand(model, to: landed + Scrolling.size.height * 1.2)
        #expect(!model.isVisiting)
        await model.saveProgress()
        let line = try Scrolling.firstLine(model)
        #expect(saves.made.last?.locator.href == PageMoveTests.href(2))
        #expect(saves.made.last?.locator.locations?.charOffset == line)
    }
}

/// The view itself, in a window: that it is where the model says, and that its
/// own scrolling is not taken for the reader's.
@Suite("The scrolling page on screen", .serialized)
@MainActor
struct ScrollViewTests {
    private func shown(_ model: ReaderModel) throws -> (window: UIWindow, scrollView: UIScrollView) {
        let turner = PageTurner(model: model)
        let column = ScrollColumn(x: 24, width: Scrolling.size.width)
        let above = Scrolling.setting.above
        let view = ReaderScrollView(
            model: model, touches: PageTouches(model: model, turner: turner), column: column,
            placement: PagePlacement(column: column, above: above), scroll: Scrolling.setting,
            topExtension: above, readsAloud: false, onLink: nil) { _ in }
        let size = CGSize(
            width: Scrolling.size.width + 48,
            height: Scrolling.size.height + above + Scrolling.setting.below)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let host = UIHostingController(rootView: view.ignoresSafeArea())
        host.safeAreaRegions = []
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        func find(_ view: UIView) -> UIScrollView? {
            (view as? UIScrollView) ?? view.subviews.lazy.compactMap(find).first
        }
        return (window, try #require(find(host.view)))
    }

    @Test("it opens on the reader's line with the chapter's height, follows every landing, and saves none of it")
    func placed() async throws {
        let (model, opening, saves) = try await Scrolling.opened()
        defer { opening.tearDown() }
        await model.go(toChapter: 1)
        Scrolling.hand(model, to: 640)
        await model.saveProgress()
        let written = saves.made.count
        let (window, scrollView) = try shown(model)
        defer { window.isHidden = true }
        let above = Scrolling.setting.above

        #expect(scrollView.contentOffset.y == model.scrollTop - above)
        #expect(scrollView.contentSize.height == model.scrollExtent.height)
        #expect(scrollView.alwaysBounceVertical)
        #expect(!scrollView.scrollsToTop)
        // The end the scroll view goes to is the end the model means.
        #expect(abs(scrollView.contentSize.height + scrollView.contentInset.bottom - scrollView.bounds.height
                + above - model.scrollExtent.furthest) < 0.01)

        for (chapter, sentence) in [(2, "c3s20"), (0, "c1s39"), (0, "c1s0")] {
            await model.go(toChapter: chapter, fragment: sentence)
            #expect(await waitUntil { abs(scrollView.contentOffset.y - (model.scrollTop - above)) < 0.5 })
            #expect(scrollView.contentSize.height == model.scrollExtent.height)
        }
        await model.show(Scrolling.setting, size: CGSize(width: Scrolling.size.width, height: 500))
        #expect(await waitUntil { scrollView.contentSize.height == model.scrollExtent.height })
        #expect(!model.scrollIsHeld, "its own moves were taken for the reader's")
        model.cancelPendingSave()
        #expect(saves.made.count == written)
    }

    @Test("a page the window changes shape under is left where the reader had got to, and that is saved")
    func caughtByAResize() async throws {
        let (model, opening, saves) = try await Scrolling.opened()
        defer { opening.tearDown() }
        let (window, scrollView) = try shown(model)
        defer { window.isHidden = true }
        scrollView.delegate?.scrollViewWillBeginDragging?(scrollView)
        scrollView.contentOffset.y = 900 - Scrolling.setting.above
        try #require(model.scrollIsHeld)

        window.frame.size.height += 40
        window.layoutIfNeeded()
        #expect(await waitUntil { !model.scrollIsHeld }, "nothing would move the page again")
        #expect(model.scrollTop == 900)
        await model.saveProgress()
        let line = try Scrolling.firstLine(model)
        #expect(saves.made.last?.locator.locations?.charOffset == line)
    }

    @Test("a throw that runs past the end comes to rest there, and the chapter is the same")
    func thrownPastTheEnd() async throws {
        let (model, opening, saves) = try await Scrolling.opened()
        defer { opening.tearDown() }
        let (window, scrollView) = try shown(model)
        defer { window.isHidden = true }
        let end = model.scrollExtent.furthest - Scrolling.setting.above
        let delegate = try #require(scrollView.delegate)
        delegate.scrollViewWillBeginDragging?(scrollView)
        scrollView.contentOffset.y = end - 300
        var target = CGPoint(x: 0, y: end)
        delegate.scrollViewWillEndDragging?(
            scrollView, withVelocity: CGPoint(x: 0, y: 6), targetContentOffset: &target)
        delegate.scrollViewDidEndDragging?(scrollView, willDecelerate: true)
        // Well past what a pull would take.
        for past in [40.0, 160, 90, 0] { scrollView.contentOffset.y = end + past }
        delegate.scrollViewDidEndDecelerating?(scrollView)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.chapterIndex == 0)
        #expect(model.scrollTop == model.scrollExtent.furthest)
        await model.saveProgress()
        #expect(saves.made.last?.locator.href == PageMoveTests.href(1))
    }
}

/// The chapter is drawn a page at a time, and nothing may show where one ends
/// and the next begins.
@Suite("The joins of a chapter that scrolls", .serialized)
@MainActor
struct ScrollSeamTests {
    private func pixels(_ view: some View) throws -> (bytes: [UInt8], width: Int, height: Int) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return (bytes, image.width, image.height)
    }

    /// Held at one character and drawn to another, as a finger does it.
    private static func select(_ range: NSRange, in model: ReaderModel) {
        guard let layout = model.layout else { return }
        model.scrollTop = max(layout.offset(ofCharacter: range.location) - 60, 0)
        let from = layout.offset(ofCharacter: range.location), to = layout.offset(ofCharacter: NSMaxRange(range))
        let below = Scrolling.setting.above - model.scrollTop
        model.beginSelection(at: CGPoint(x: 120, y: from + below + 6))
        model.extendSelection(to: CGPoint(x: 120, y: to + below + 6))
    }

    @Test("a mark, a selection and the sentence being read run over a join as they would with none there")
    func seamless() async throws {
        let (model, opening, _) = try await Scrolling.opened()
        defer { opening.tearDown() }
        let layout = try #require(model.layout)
        let tiles = layout.pages.indices.compactMap(layout.tile)
        try #require(tiles.count > 5)
        // Something over every join: marks, the voice's sentence, a selection.
        for (index, tile) in tiles.enumerated().dropFirst() {
            let start = layout.character(atOrBelow: tile.top)
            let over = NSRange(location: max(start - 60, 0), length: 120)
            switch index {
            case 2:
                let sentence = try #require(layout.fragment(at: start))
                try await PageMoveTests.putVoice(on: sentence, in: 1, of: model)
            case 3:
                continue
            default:
                Self.select(over, in: model)
                model.annotate(kind: .highlight, tint: index.isMultiple(of: 2) ? .moss : .rose)
            }
        }
        let third = layout.character(atOrBelow: tiles[3].top)
        Self.select(NSRange(location: third - 60, length: 120), in: model)

        let width = Scrolling.size.width
        let whole = layout.page(touching: 0, height: layout.contentHeight.rounded(.up))
        for index in 1 ..< tiles.count {
            // Two hundred points either side of the join.
            let seam = tiles[index].top
            func window(_ view: some View) -> some View {
                view.offset(y: -(seam - 100)).frame(width: width, height: 200, alignment: .top)
                    .clipped().background(Color.white)
            }
            let drawn = model.scrollTiles(index - 1 ..< min(index + 1, tiles.count))
            let tiled = try pixels(window(ZStack(alignment: .top) {
                Color.clear
                ForEach(drawn, id: \.tile.index) { piece in
                    ScrollTileView(tile: piece.tile, snapshot: piece.snapshot, width: width)
                        .offset(y: piece.tile.top)
                }
            }.frame(width: width, height: whole.height, alignment: .top)))
            let one = try pixels(window(PageSurface(
                model.snapshot(layout, whole), size: CGSize(width: width, height: whole.height))))
            #expect(tiled.width == one.width && tiled.height == one.height)
            let different = zip(tiled.bytes, one.bytes).count { abs(Int($0) - Int($1)) > 6 }
            #expect(different == 0, "\(different) channel values differ at the join above page \(index)")
            #expect(Set(one.bytes).count > 20, "there is something there to compare")
        }
    }
}

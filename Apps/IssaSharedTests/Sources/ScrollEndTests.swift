import Foundation
import IssaCore
import IssaPlayback
import IssaRender
import Testing

@testable import IssaReader_iOS

@Suite("The ends of a chapter that scrolls, pressed and waited for", .serialized)
@MainActor
struct ScrollEndTests {
    private static let prose = NeighbourChapterTests.prose("a chapter")

    private static func book(startingWith first: String) -> Data {
        TestEPUB.data(chapters: [
            .init(id: "ch1", title: "Part One", body: first),
            .init(id: "ch2", title: "Chapter 2", body: prose),
        ])
    }

    /// The middle of the words at the end, in the page view, where the end of
    /// the chapter is on screen.
    private func words(in model: ReaderModel) throws -> CGPoint {
        let end = try #require(model.layout).contentHeight - model.scrollTop
        return CGPoint(x: Scrolling.size.width / 2 + 24, y: end + Scrolling.setting.tail / 2)
    }

    @Test("beside the words at the end a tap is a tap on the page, and on them it goes on")
    func beside() async throws {
        let (model, opening, _) = try await Scrolling.opened(Self.book(startingWith: "<h1>Part One</h1>"))
        defer { opening.tearDown() }
        // It opens past a page with so little on it.
        await model.go(toChapter: 0)
        let screen = try ScrollScreen(model)
        defer { screen.close() }
        try await Task.sleep(for: .milliseconds(200))
        try #require(model.chapterIndex == 0)
        let words = try words(in: model)

        for x in [CGFloat(6), Scrolling.size.width + 40] {
            screen.tap(CGPoint(x: x, y: words.y))
        }
        #expect(screen.middles == 2)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.chapterIndex == 0)

        screen.tap(CGPoint(x: words.x, y: words.y - 20))
        #expect(await waitUntil { model.chapterIndex == 1 })
        #expect(screen.middles == 2)
    }

    @Test("a chapter still being got ready is not gone to once the reader has scrolled away")
    func withdrawn() async throws {
        let (model, opening, _) = try await Scrolling.opened(Self.book(startingWith: Self.prose))
        defer { opening.tearDown() }
        try #require(model.chapterIndex == 0)
        Scrolling.hand(model, to: model.scrollExtent.furthest)
        let screen = try ScrollScreen(model)
        defer { screen.close() }
        model.dropNeighbours()
        let hold = Hold()
        model.whilePreparingNeighbour = { await hold.wait() }
        model.prefetchNeighbours()
        #expect(await hold.waitUntilHeld())

        // The words at the end, which is what a pull comes to as well.
        screen.tap(try words(in: model))
        #expect(screen.middles == 0)
        try await Task.sleep(for: .milliseconds(100))
        try #require(model.chapterIndex == 0)
        screen.scroll(to: model.scrollExtent.furthest - 300)
        hold.release()

        try await Task.sleep(for: .milliseconds(400))
        #expect(model.chapterIndex == 0, "the chapter changed under a reader who had gone back to it")
        // And asked for again, it goes.
        screen.scroll(to: model.scrollExtent.furthest)
        screen.tap(try words(in: model))
        #expect(await waitUntil { model.chapterIndex == 1 })
    }

    /// Audio that takes a while to unpack, on the first opening of a book.
    @Test("the next chapter is named without a scroll, however long the book took to open, and on coming back to it")
    func named() async throws {
        let opening = try ReaderOpening(epub: Scrolling.epub())
        defer { opening.tearDown() }
        let model = opening.model()
        model.enqueuePosition = { _, _, _ in true }
        model.scroll = Scrolling.setting
        model.setReaderVisible(true)
        model.whilePreparingNarration = { try? await Task.sleep(for: .milliseconds(500)) }
        await model.open(pageSize: Scrolling.size)
        try #require(model.phase == .ready)
        let ready = ReaderModel.PastEnd.chapter(title: "Chapter 2", isReady: true)
        #expect(await waitUntil { model.pastEnd(forward: true) == ready })

        model.setReaderVisible(false)
        #expect(model.pastEnd(forward: true) != ready)
        model.setReaderVisible(true)
        #expect(await waitUntil { model.pastEnd(forward: true) == ready })
    }
}

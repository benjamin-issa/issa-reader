import CoreGraphics
import Foundation
import ImageIO
import IssaCore
import IssaPlayback
import Testing

@testable import IssaWatchCore

/// A group container that is a few variables, since `swift test` has none.
private final class MemoryGroup: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: CurrentBookSnapshot?
    private var cover: Data?
    private var coverWrites = 0

    var storage: WatchSnapshotWriter.Storage {
        .init(
            read: { self.lock.withLock { self.snapshot } },
            write: { value in self.lock.withLock { self.snapshot = value } },
            writeCover: { data in
                self.lock.withLock {
                    self.cover = data
                    self.coverWrites += 1
                }
            },
            clear: {
                self.lock.withLock {
                    self.snapshot = nil
                    self.cover = nil
                }
            })
    }

    var held: CurrentBookSnapshot? { lock.withLock { snapshot } }
    var heldCover: Data? { lock.withLock { cover } }
    var coversWritten: Int { lock.withLock { coverWrites } }
}

/// The record the complications read, and the link they open the app with.
@Suite("What the Watch's complications are given")
struct SnapshotWriterTests {
    static let saltRoad = WatchSnapshotWriter.State(
        bookID: "book-1", title: "The Salt Road", author: "A. Fixture", chapter: "The Ferry at Dusk",
        progress: 0.43, remaining: 4 * 3600 + 12 * 60, isPlaying: false)

    /// A cover as a shelf would hold one: a PNG far larger than a
    /// complication draws.
    static func cover(width: Int = 600, height: Int = 900) throws -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.24, green: 0.49, blue: 0.53, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func size(of image: Data) throws -> (width: Int, height: Int) {
        let source = try #require(CGImageSourceCreateWithData(image as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return (decoded.width, decoded.height)
    }

    // MARK: - The record

    @Test("the record is the book, its place and its time left, with a cover cut down to size")
    func writing() throws {
        let group = MemoryGroup()
        let writer = WatchSnapshotWriter(storage: group.storage)

        #expect(writer.write(Self.saltRoad, cover: try Self.cover()))
        let held = try #require(group.held)
        #expect(held.bookID == "book-1")
        #expect(held.title == "The Salt Road")
        #expect(held.chapter == "The Ferry at Dusk")
        #expect(held.progress == 0.43)
        #expect(held.remaining == 15_120)
        #expect(held.hasMatchingCover)
        #expect(!held.coverIsSquare)

        let small = try #require(group.heldCover)
        let size = try Self.size(of: small)
        #expect(max(size.width, size.height) == WatchSnapshotWriter.coverPixels)
        #expect(size.width < size.height, "still a page, not squared off")
    }

    @Test("the cover is written once a book, not at every pause")
    func theCoverIsWrittenOnce() throws {
        let group = MemoryGroup()
        let writer = WatchSnapshotWriter(storage: group.storage)
        let cover = try Self.cover()
        writer.write(Self.saltRoad, cover: cover)
        var later = Self.saltRoad
        later.progress = 0.5
        writer.write(later, cover: cover)
        #expect(group.coversWritten == 1)

        var another = Self.saltRoad
        another.bookID = "book-2"
        another.title = "Dracula"
        writer.write(another, cover: cover)
        #expect(group.coversWritten == 2)
        #expect(group.held?.coverBookID == "book-2")
    }

    @Test("a book with no cover, or one that will not decode, says so rather than borrowing the last book's")
    func noCover() {
        let group = MemoryGroup()
        let writer = WatchSnapshotWriter(storage: group.storage)
        writer.write(Self.saltRoad, cover: nil)
        #expect(group.held?.hasMatchingCover == false)
        writer.write(Self.saltRoad, cover: Data("not an image".utf8))
        #expect(group.held?.hasMatchingCover == false)
        #expect(group.coversWritten == 0)
        #expect(WatchSnapshotWriter.thumbnail(from: Data()) == nil)
    }

    /// A complication has a budget of reloads, so the writer says whether
    /// there is anything new to draw.
    @Test("a write that would draw the same picture asks for no reload")
    func worthAReload() {
        let group = MemoryGroup()
        let writer = WatchSnapshotWriter(storage: group.storage)
        #expect(writer.write(Self.saltRoad, cover: nil), "the first is always news")
        #expect(!writer.write(Self.saltRoad, cover: nil))

        // Twenty seconds on: the same minute left, the same percent.
        var moved = Self.saltRoad
        moved.remaining = 4 * 3600 + 12 * 60 + 20
        moved.progress = 0.4302
        #expect(!writer.write(moved, cover: nil))
        // A minute on.
        moved.remaining = 4 * 3600 + 11 * 60
        #expect(writer.write(moved, cover: nil))
        // A percent on.
        moved.progress = 0.44
        #expect(writer.write(moved, cover: nil))
        // Started, and stopped.
        moved.isPlaying = true
        #expect(writer.write(moved, cover: nil))
        // Another book.
        moved.bookID = "book-2"
        #expect(writer.write(moved, cover: nil))
    }

    @Test("clearing takes the book and its cover away")
    func clearing() throws {
        let group = MemoryGroup()
        let writer = WatchSnapshotWriter(storage: group.storage)
        writer.write(Self.saltRoad, cover: try Self.cover())
        #expect(writer.current() != nil)
        writer.clear()
        #expect(group.held == nil)
        #expect(group.heldCover == nil)
        #expect(writer.current() == nil)
    }

    @Test("a progress that is no number is written as none")
    func nonsenseProgress() {
        let group = MemoryGroup()
        let writer = WatchSnapshotWriter(storage: group.storage)
        var state = Self.saltRoad
        state.progress = .nan
        writer.write(state, cover: nil)
        #expect(group.held?.progress == 0)
    }

    // MARK: - What the complications say

    @Test("every complication's words come from the one record")
    func theContent() throws {
        let group = MemoryGroup()
        let writer = WatchSnapshotWriter(storage: group.storage)
        writer.write(Self.saltRoad, cover: try Self.cover())
        let content = try #require(writer.current())
        #expect(content.title == "The Salt Road")
        #expect(content.percentText == "43%")
        #expect(content.leftText == "4h 12m left")
        #expect(content.inlineText == "Salt Road · 4h 12m left")
        #expect(content.hasCover)
        #expect(content.url?.absoluteString == "issareader://book/book-1?paused=1")
    }

    @Test("a book of unknown length says nothing about time left")
    func unknownLength() {
        let content = WatchGlanceContent(
            bookID: "book-1", title: "Dracula", progress: 0.1, remaining: nil, hasCover: false)
        #expect(content.leftText == nil)
        #expect(content.inlineText == "Dracula")
    }

    @Test("the card is wanted while the book is unfinished, and not once it is read")
    func relevance() {
        func content(_ progress: Double) -> WatchGlanceContent {
            WatchGlanceContent(bookID: "b", title: "T", progress: progress, remaining: 60, hasCover: false)
        }
        #expect(content(0).isUnfinished)
        #expect(content(0.979).isUnfinished)
        #expect(content(0.979).relevance == WatchGlanceContent.unfinishedRelevance)
        #expect(!content(0.98).isUnfinished)
        #expect(content(1).relevance == 0)
        #expect(content(0.5).relevance > content(1).relevance)
    }

    // MARK: - The link

    @Test("the link names the book and says not to start it")
    func theLink() throws {
        let url = try #require(WatchPlayerLink.url(bookID: "8f0f6e0a-41c7-4d7c-9d55-0a3c5f6f1b11"))
        #expect(url.absoluteString == "issareader://book/8f0f6e0a-41c7-4d7c-9d55-0a3c5f6f1b11?paused=1")
        #expect(
            WatchPlayerLink.route(for: url)
                == .init(bookID: "8f0f6e0a-41c7-4d7c-9d55-0a3c5f6f1b11", startsPaused: true))
    }

    /// Every complication and the Smart Stack card take their link from the
    /// one place, and the app reads it with the one reader.
    @Test("what a complication opens is that link, and the app reads it as the book, not started")
    func theGlancesLink() throws {
        let bookID = "96bc0e87-0000-4000-8000-000000000002"
        let content = WatchGlanceContent(bookID: bookID, title: "Dracula", progress: 0.4, remaining: 3600, hasCover: false)
        let url = try #require(content.url)
        #expect(url == WatchPlayerLink.url(bookID: bookID))
        #expect(WatchPlayerLink.route(for: url) == .init(bookID: bookID, startsPaused: true))
    }

    @Test("a link from outside never starts sound unless it says so in as many words")
    func aLinkOpensPaused() throws {
        // The iPhone's own book link, with no word about pausing.
        let plain = try #require(URL(string: "issareader://book/book-1"))
        #expect(WatchPlayerLink.route(for: plain) == .init(bookID: "book-1", startsPaused: true))
        let nonsense = try #require(URL(string: "issareader://book/book-1?paused=yes"))
        #expect(WatchPlayerLink.route(for: nonsense)?.startsPaused == true)
        let playing = try #require(URL(string: "issareader://book/book-1?paused=0"))
        #expect(WatchPlayerLink.route(for: playing)?.startsPaused == false)
    }

    @Test("anything that is not a book's link is no route")
    func notABookLink() throws {
        for text in ["issareader://book", "issareader://book/", "issareader://settings/x",
                     "https://example.com/book/book-1", "storyteller://book/book-1"] {
            let url = try #require(URL(string: text))
            #expect(WatchPlayerLink.route(for: url) == nil, "\(text)")
        }
    }
}

/// The Now Playing page's lines, awake and dimmed.
@Suite("What the Now Playing page says")
struct NowPlayingPresentationTests {
    /// Chapter 12 of 38, six minutes twenty into a chapter of eighteen forty,
    /// with four hours twelve and fifty seconds left in the book.
    static let state = NowPlayingPresentation.State(
        bookTitle: "The Salt Road", chapterIndex: 11, chapterCount: 38,
        chapterTitle: "The Ferry at Dusk",
        bookTime: 5 * 3600 + 2 * 60, totalDuration: 9 * 3600 + 14 * 60 + 50,
        chapterStart: 5 * 3600 + 2 * 60 - 380, chapterDuration: 1_120,
        isPlaying: true)

    @Test("awake: the chapter, the bar with a clock at each end, and the time left in the book")
    func awake() {
        let page = NowPlayingPresentation(Self.state)
        #expect(page.chapterLabel == "CHAPTER 12")
        #expect(page.chapterTitle == "The Ferry at Dusk")
        #expect(page.bookTitle == "The Salt Road")
        #expect(page.elapsed == "6:20")
        #expect(page.remaining == "\u{2212}12:20")
        #expect(page.leftInBook == "4h 12m left in the book")
        #expect(abs(page.fraction - 380.0 / 1_120) < 1e-9)
        #expect(page.isPlaying)
    }

    @Test("dimmed: the same lines to the minute, and a bar that moves with them")
    func dimmed() {
        let page = NowPlayingPresentation(Self.state, isDimmed: true)
        #expect(page.chapterLabel == "CHAPTER 12")
        #expect(page.elapsed == "6m")
        #expect(page.remaining == "\u{2212}12m")
        #expect(page.leftInBook == "4h 12m left in the book")
        #expect(abs(page.fraction - 360.0 / 1_120) < 1e-9)

        // Thirty-nine seconds later nothing on the dimmed page has changed.
        var later = Self.state
        later.bookTime += 39
        #expect(NowPlayingPresentation(later, isDimmed: true) == page)
        // And at the minute, it has.
        later.bookTime += 1
        let next = NowPlayingPresentation(later, isDimmed: true)
        #expect(next.elapsed == "7m")
        #expect(next.remaining == "\u{2212}11m")
        #expect(next != page)
    }

    @Test("a book with no chapters to tell apart shows the whole book on its bar, and no number")
    func noChapters() {
        let state = NowPlayingPresentation.State(
            bookTitle: "Dracula", chapterIndex: 0, chapterCount: 1, chapterTitle: "OEBPS/part1.xhtml",
            bookTime: 600, totalDuration: 3_600, isPlaying: false)
        let page = NowPlayingPresentation(state)
        #expect(page.chapterLabel == nil)
        #expect(page.chapterTitle == nil)
        #expect(page.elapsed == "10:00")
        #expect(page.remaining == "\u{2212}50:00")
        #expect(abs(page.fraction - 1.0 / 6) < 1e-9)
    }

    @Test("a chapter titled by its own number says it once")
    func aNumberedTitle() {
        var state = Self.state
        state.chapterTitle = "Chapter 12"
        #expect(NowPlayingPresentation(state).chapterTitle == nil)
        #expect(NowPlayingPresentation(state).chapterLabel == "CHAPTER 12")
    }

    @Test("a book whose length is not known yet draws an empty bar rather than a wrong one")
    func noLength() {
        let state = NowPlayingPresentation.State(
            bookTitle: "Dracula", chapterIndex: 0, chapterCount: 3, chapterTitle: "One",
            bookTime: .nan, totalDuration: 0, isPlaying: false)
        let page = NowPlayingPresentation(state)
        #expect(page.fraction == 0)
        #expect(page.elapsed == "0:00")
        #expect(page.leftInBook == "0m left in the book")
    }

    @Test("the More page's rows: the speed, where in the chapters, the timer, and where the sound is going")
    func moreRows() {
        let rows = MorePresentation(
            speed: 1, chapterIndex: 11, chapterCount: 38, sleepTimer: .off, sleepRemaining: nil,
            route: .headphones(name: "AirPods Pro"))
        #expect(rows.speed == "1.0×")
        #expect(rows.chapters == "12 of 38")
        #expect(rows.sleepTimer == "Off")
        #expect(rows.output == .headphones(name: "AirPods Pro"))
        #expect(rows.output.label == "AirPods Pro")

        let running = MorePresentation(
            speed: 1.25, chapterIndex: 0, chapterCount: 1, sleepTimer: .duration(900),
            sleepRemaining: "12:30", route: .speaker)
        #expect(running.speed == "1.25×")
        #expect(running.chapters == nil, "one chapter is nothing to choose between")
        #expect(running.sleepTimer == "12:30")
        #expect(running.output.label == "Watch speaker")

        let unplayed = MorePresentation(
            speed: 2, chapterIndex: 0, chapterCount: 4, sleepTimer: .endOfChapter, sleepRemaining: nil,
            route: nil)
        #expect(unplayed.sleepTimer == "End of chapter")
        #expect(unplayed.output == .unknown)
        #expect(unplayed.output.label == "Sound")
    }

    @Test("the sleep timer offers Off, five lengths and the end of the chapter")
    func sleepChoices() {
        #expect(MorePresentation.sleepChoices.map(MorePresentation.title(of:)) == [
            "Off", "5 min", "15 min", "30 min", "45 min", "60 min", "End of chapter",
        ])
    }

    @Test("the cover's sizes run from the design's down, so it is the cover that gives way")
    func theCoverGivesWay() {
        #expect(WatchPlayerMetrics.coverSides.first == 71)
        #expect(WatchPlayerMetrics.coverSides == WatchPlayerMetrics.coverSides.sorted(by: >))
        #expect(WatchPlayerMetrics.playButton == 47)
    }
}

import Foundation
import IssaEPUB
import IssaPlayback
import Testing

@testable import IssaWatchCore

/// The window of narration chunks kept unpacked on the Watch.
///
/// The archive is the only whole copy of the book's audio. What is on disk
/// beside it is the chunk before the one playing, the one playing, and the
/// next two, and the rest has to go: a window that only grows is the second
/// copy of the book the Watch has no room for.
@Suite("The window of unpacked chunks")
struct ChunkWindowTests {
    // MARK: - Which chunks

    @Test("one behind, the one playing, and two ahead")
    func theWindow() {
        #expect(ChunkWindow.kept(around: 10, count: 176) == 9 ... 12)
        #expect(ChunkWindow.order(around: 10, count: 176) == [10, 11, 12, 9])
    }

    @Test("the window stops at the ends of the book")
    func atTheEnds() {
        #expect(ChunkWindow.kept(around: 0, count: 176) == 0 ... 2)
        #expect(ChunkWindow.order(around: 0, count: 176) == [0, 1, 2])
        #expect(ChunkWindow.kept(around: 175, count: 176) == 174 ... 175)
        #expect(ChunkWindow.order(around: 175, count: 176) == [175, 174])
        #expect(ChunkWindow.kept(around: 174, count: 176) == 173 ... 175)
    }

    @Test("a book that is one file keeps that file, and one that has none keeps nothing")
    func aSingleFileBook() {
        #expect(ChunkWindow.kept(around: 0, count: 1) == 0 ... 0)
        #expect(ChunkWindow.order(around: 0, count: 1) == [0])
        #expect(ChunkWindow.evictions(present: [0], around: 0, count: 1) == [])
        #expect(ChunkWindow.kept(around: 0, count: 0) == nil)
        #expect(ChunkWindow.order(around: 3, count: 0) == [])
    }

    @Test("a centre outside the book is its nearest end")
    func aCentreOutsideTheBook() {
        #expect(ChunkWindow.kept(around: -4, count: 6) == 0 ... 2)
        #expect(ChunkWindow.kept(around: 99, count: 6) == 4 ... 5)
    }

    @Test("a far seek evicts everything the old window held")
    func aFarSeek() {
        // Playing chunk 10, then a chapter chosen at chunk 100.
        let held: Set<Int> = [9, 10, 11, 12]
        #expect(ChunkWindow.evictions(present: held, around: 100, count: 176) == [9, 10, 11, 12])
        // One step on evicts one.
        #expect(ChunkWindow.evictions(present: held, around: 11, count: 176) == [9])
        // And staying put evicts nothing.
        #expect(ChunkWindow.evictions(present: held, around: 10, count: 176) == [])
    }

    // MARK: - On disk, over both read-along fixtures

    struct Opened {
        let book: WatchReadaloud
        let directory: URL
    }

    static func open(_ name: String) throws -> Opened {
        let directory = PlayFixtures.scratch("window")
        let book = try WatchReadaloud.open(
            archive: PlayFixtures.readalong(name), audioDirectory: directory, title: nil)
        return Opened(book: book, directory: directory)
    }

    static func audioFiles(in directory: URL) -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0 != "durations.json" })
    }

    @Test("opening a book unpacks nothing, and names every chunk's file")
    func openingUnpacksNothing() throws {
        let opened = try Self.open("readalong-v3")
        defer { try? FileManager.default.removeItem(at: opened.directory) }
        let book = opened.book
        #expect(book.hrefs.count == 6, "the fixture's six chunks, one track each")
        #expect(Set(book.files.keys) == Set(book.hrefs))
        #expect(!FileManager.default.fileExists(atPath: opened.directory.path))
        #expect(book.chapters.count == 4)
        #expect(book.manifest.totalDuration > 0)
    }

    @Test("the window holds four chunks of six, and follows the one playing")
    func theWindowFollows() async throws {
        let opened = try Self.open("readalong-v3")
        defer { try? FileManager.default.removeItem(at: opened.directory) }
        let book = opened.book
        let window = book.window()

        #expect(await window.settle(around: 0) == [0, 1, 2])
        #expect(await window.settle(around: 1) == [0, 1, 2, 3])
        #expect(await window.settle(around: 2) == [1, 2, 3, 4])
        #expect(await window.settle(around: 3) == [2, 3, 4, 5])
        #expect(await window.settle(around: 5) == [4, 5])
        // What is on disk is exactly what the window says, under the names
        // the track list was given.
        let names = Set([4, 5].map { book.files[book.hrefs[$0]]!.lastPathComponent })
        #expect(Self.audioFiles(in: opened.directory) == names)
        #expect(await window.present() == [4, 5])
    }

    @Test("a far seek leaves only the new window on disk")
    func aFarSeekOnDisk() async throws {
        let opened = try Self.open("readalong-v3")
        defer { try? FileManager.default.removeItem(at: opened.directory) }
        let window = opened.book.window()
        await window.settle(around: 0)
        #expect(await window.settle(around: 5) == [4, 5])
        #expect(await window.settle(around: 0) == [0, 1, 2])
        #expect(Self.audioFiles(in: opened.directory).count == 3)
    }

    @Test("preparing a chunk unpacks that one alone, and removes nothing")
    func preparingOneChunk() async throws {
        let opened = try Self.open("readalong-v3")
        defer { try? FileManager.default.removeItem(at: opened.directory) }
        let window = opened.book.window()
        await window.settle(around: 0)
        #expect(await window.prepare(5))
        #expect(await window.present() == [0, 1, 2, 5])
        #expect(await !window.prepare(6), "a chunk the book does not have")
        #expect(await !window.prepare(-1))
        #expect(await window.unpacked == 4)
        // Already there: nothing is unpacked twice.
        #expect(await window.prepare(5))
        #expect(await window.unpacked == 4)
    }

    @Test("a chunk held for a move outlives a slide round somewhere else, and goes once it is let go")
    func heldForAMove() async throws {
        let opened = try Self.open("readalong-v3")
        defer { try? FileManager.default.removeItem(at: opened.directory) }
        let window = opened.book.window()
        #expect(await window.hold(5))
        // The slide round where the book was, finishing after the jump was
        // asked for: it removes nothing the engine is about to open.
        #expect(await window.settle(around: 0) == [0, 1, 2, 5])
        // Held twice, by two moves: one letting go is not both.
        #expect(await window.hold(5))
        await window.release(5)
        #expect(await window.settle(around: 0) == [0, 1, 2, 5])
        await window.release(5)
        #expect(await window.settle(around: 0) == [0, 1, 2])
        #expect(await !window.hold(6), "a chunk the book does not have")
        await window.release(6)
    }

    @Test("a slide that was overtaken unpacks nothing and removes nothing")
    func anOvertakenSlide() async throws {
        let opened = try Self.open("readalong-v3")
        defer { try? FileManager.default.removeItem(at: opened.directory) }
        let window = opened.book.window()
        #expect(await window.settle(around: 5, turn: 2) == [4, 5])
        // Asked for first, begun second: a task of its own starts when it
        // starts.
        #expect(await window.settle(around: 0, turn: 1) == [4, 5])
        #expect(await window.unpacked == 2)
        // The next one asked for is the newest again.
        #expect(await window.settle(around: 0, turn: 3) == [0, 1, 2])
    }

    @Test("letting go of a hold says which slide is the newest asked for")
    func theNewestSlideIsSaidWithTheHold() async throws {
        let opened = try Self.open("readalong-v3")
        defer { try? FileManager.default.removeItem(at: opened.directory) }
        let window = opened.book.window()
        await window.settle(around: 0, turn: 1)
        // A jump to the last chunk: held, landed, its own slide asked for as
        // the second, and the hold let go before that slide has begun.
        #expect(await window.hold(5, asOf: 1))
        await window.release(5, asOf: 2)
        // The first slide, were it still at work, is no longer the one to
        // tidy: the chunk now playing stays.
        #expect(await window.settle(around: 0, turn: 1) == [0, 1, 2, 5])
        #expect(await window.settle(around: 5, turn: 2) == [4, 5])
    }

    @Test("a chunk an earlier listen left behind is kept if it is in the window, and removed if it is not")
    func leftovers() async throws {
        let opened = try Self.open("readalong-v3")
        defer { try? FileManager.default.removeItem(at: opened.directory) }
        let first = opened.book.window()
        await first.settle(around: 4)
        // A new opening of the same book, at its start.
        let second = opened.book.window()
        #expect(await second.present() == [3, 4, 5])
        #expect(await second.settle(around: 0) == [0, 1, 2])
    }

    @Test("each chunk is measured as it arrives, and its length is there at the next opening")
    func measuredAsTheyPass() async throws {
        let opened = try Self.open("readalong-v3")
        defer { try? FileManager.default.removeItem(at: opened.directory) }
        let book = opened.book
        let window = book.window()
        #expect(await window.measured().isEmpty)

        await window.settle(around: 0)
        let measured = await window.measured()
        #expect(Set(measured.keys) == Set(book.hrefs[0 ... 2]))
        #expect(measured.values.allSatisfy { $0 > 0 })
        #expect(ChunkDurations.load(fromDirectory: opened.directory) == measured)

        // The same book, opened again: the measured chunks have their real
        // lengths and the rest still have the overlay's.
        let again = try WatchReadaloud.open(
            archive: PlayFixtures.readalong("readalong-v3"), audioDirectory: opened.directory, title: nil)
        for (index, track) in again.manifest.playableTracks.enumerated() {
            let estimated = book.manifest.playableTracks[index].duration
            if index <= 2 {
                #expect(track.duration == measured[track.href])
            } else {
                #expect(track.duration == estimated)
            }
        }
        // And re-measuring a book in hand changes its clock, not its tracks.
        let remeasured = book.remeasured(with: measured)
        #expect(remeasured.hrefs == book.hrefs)
        #expect(remeasured.chapters == book.chapters)
        #expect(remeasured.manifest.playableTracks[0].duration == measured[book.hrefs[0]])
    }

    @Test("the two-chunk fixture is one window: everything is kept wherever it plays")
    func theTwoChunkBook() async throws {
        let opened = try Self.open("readalong")
        defer { try? FileManager.default.removeItem(at: opened.directory) }
        #expect(opened.book.hrefs.count == 2)
        let window = opened.book.window()
        #expect(await window.settle(around: 0) == [0, 1])
        #expect(await window.settle(around: 1) == [0, 1])
    }

    @Test("an archive with no narration is refused by name")
    func noNarration() throws {
        let directory = PlayFixtures.scratch("window")
        let plain = PlayFixtures.root.appending(path: "Packages/IssaEPUB/Tests/Fixtures/alice.epub")
        #expect(throws: WatchReadaloud.Failure.noNarration) {
            try WatchReadaloud.open(archive: plain, audioDirectory: directory, title: "Alice")
        }
    }
}

import Foundation
import IssaCore
import IssaPlayback
import Testing

@testable import IssaWatchCore

private func hour(_ hours: Double) -> Date {
    Date(timeIntervalSince1970: 1_796_400_000 + hours * 3600)
}

/// Identifiers shaped as a book's are: a file is only taken for a book's
/// archive when its name is one.
private enum BookID {
    static let alice = "35f8896e-0000-4000-8000-000000000001"
    static let dracula = "96bc0e87-0000-4000-8000-000000000002"
    static let emma = "893377f2-0000-4000-8000-000000000003"
}

@Suite("The Watch's shelf")
struct WatchShelfTests {
    static func shelf() -> WatchShelf {
        var shelf = WatchShelf()
        shelf.add(id: BookID.alice, title: "Alice's Adventures in Wonderland", author: "Lewis Carroll", duration: 9000, bytes: 210_000_000, at: hour(1))
        shelf.add(id: BookID.dracula, title: "Dracula", author: "Bram Stoker", duration: 55000, bytes: 640_000_000, at: hour(2))
        shelf.add(id: BookID.emma, title: "Emma", author: "Jane Austen", duration: 60000, bytes: 700_000_000, at: hour(3))
        return shelf
    }

    @Test("the book last used is first, and is the one Resume plays")
    func order() {
        var shelf = Self.shelf()
        // Not yet opened: the last to arrive.
        #expect(shelf.onWatch.map(\.id) == [BookID.emma, BookID.dracula, BookID.alice])
        #expect(shelf.currentBookID == BookID.emma)

        shelf.opened(BookID.alice, at: hour(10))
        #expect(shelf.onWatch.map(\.id) == [BookID.alice, BookID.emma, BookID.dracula])
        #expect(shelf.currentBookID == BookID.alice)
        shelf.opened(BookID.dracula, at: hour(11))
        #expect(shelf.currentBookID == BookID.dracula)
    }

    @Test("books used at the same moment keep to title order")
    func ties() {
        var shelf = WatchShelf()
        for (id, title) in [(BookID.emma, "Emma"), (BookID.alice, "Alice"), (BookID.dracula, "Dracula")] {
            shelf.add(id: id, title: title, author: nil, duration: nil, bytes: 1, at: hour(1))
        }
        #expect(shelf.onWatch.map(\.title) == ["Alice", "Dracula", "Emma"])
    }

    @Test("what the books take is the sum of those on the Watch")
    func usedBytes() {
        var shelf = Self.shelf()
        #expect(shelf.usedBytes == 1_550_000_000)
        shelf.removed(BookID.emma)
        #expect(shelf.usedBytes == 850_000_000)
    }

    @Test("removing a book keeps its entry and its place")
    func removalKeepsThePlace() {
        var shelf = Self.shelf()
        let place = WatchShelf.Place(bookTime: 40_000, total: 55_000, chapterTitle: "Chapter 15", chapterNumber: 15, timestamp: 1_796_500_000_123)
        shelf.setPlace(place, for: BookID.dracula)
        shelf.finished(BookID.dracula, at: hour(20))
        shelf.keep(BookID.dracula)
        shelf.removed(BookID.dracula)

        let entry = shelf.entry(BookID.dracula)
        #expect(entry?.isOnWatch == false)
        #expect(entry?.place == place)
        #expect(entry?.bytes == 640_000_000)
        // Off the Watch, it is neither finished-and-waiting nor kept.
        #expect(entry?.finishedAt == nil)
        #expect(entry?.keepAfterFinish == false)
        #expect(shelf.onWatch.map(\.id) == [BookID.emma, BookID.alice])
    }

    @Test("a book downloaded again is a book just added, with its old place")
    func addedAgain() {
        var shelf = Self.shelf()
        let place = WatchShelf.Place(bookTime: 54_990, total: 55_000, timestamp: 1)
        shelf.setPlace(place, for: BookID.dracula)
        shelf.finished(BookID.dracula, at: hour(20))
        shelf.removed(BookID.dracula)
        shelf.add(id: BookID.dracula, title: "Dracula", author: "Bram Stoker", duration: nil, bytes: 650_000_000, at: hour(50))

        let entry = shelf.entry(BookID.dracula)
        #expect(entry?.isOnWatch == true)
        #expect(entry?.addedAt == hour(50))
        #expect(entry?.finishedAt == nil)
        #expect(entry?.place == place)
        #expect(entry?.bytes == 650_000_000)
        // A length the catalogue did not repeat is not forgotten.
        #expect(entry?.duration == 55000)
        #expect(shelf.entries.count == 3)
    }

    /// The wearer went back to a book they had finished: from then it is a
    /// book being listened to, not one waiting to be cleared, until it ends
    /// again.
    @Test("a finished book opened again is out of Cleanup's reach until it is finished again")
    func openedAgainAfterFinishing() {
        var shelf = Self.shelf()
        func cleared(at hours: Double) -> [String] {
            StoragePolicy.plan(
                entries: shelf.entries, clearFinished: true, limitBytes: 10_000_000_000, playing: nil,
                now: hour(hours)
            ).removals.map(\.bookID)
        }
        shelf.finished(BookID.dracula, at: hour(20))
        // Two days on, the wearer goes back to it, and leaves the player.
        shelf.opened(BookID.dracula, at: hour(68))
        #expect(shelf.entry(BookID.dracula)?.finishedAt == nil)
        #expect(cleared(at: 69).isEmpty)
        #expect(cleared(at: 500).isEmpty)
        // Finished again, it goes a day after that, and not before.
        shelf.finished(BookID.dracula, at: hour(80))
        #expect(cleared(at: 103).isEmpty)
        #expect(cleared(at: 104) == [BookID.dracula])
    }

    @Test("finishing marks only a book that is on the Watch")
    func finishing() {
        var shelf = Self.shelf()
        shelf.finished(BookID.alice, at: hour(9))
        #expect(shelf.entry(BookID.alice)?.finishedAt == hour(9))
        shelf.removed(BookID.emma)
        shelf.finished(BookID.emma, at: hour(9))
        #expect(shelf.entry(BookID.emma)?.finishedAt == nil)
        // A book the shelf has never heard of changes nothing.
        let before = shelf
        shelf.finished("nobody", at: hour(9))
        shelf.opened("nobody", at: hour(9))
        shelf.keep("nobody")
        #expect(shelf == before)
    }

    @Test("a place that is not a number is no place at all")
    func placeIsClamped() {
        let place = WatchShelf.Place(bookTime: .nan, total: -.infinity, timestamp: 1)
        #expect(place.bookTime == 0)
        #expect(place.total == 0)
        #expect(place.remaining == 0)
        #expect(WatchShelf.Place(bookTime: 100, total: 40, timestamp: 1).remaining == 0)
    }

    @Test("the record is brought into line with the files that are there")
    func reconcile() {
        var shelf = Self.shelf()
        // Dracula's file has gone; Emma's is a different size; and a book
        // arrived while the app could not be told.
        let stray = "d47d9454-0000-4000-8000-000000000004"
        let unknown = "c42c908d-0000-4000-8000-000000000005"
        shelf.reconcile(
            files: [BookID.alice: 210_000_000, BookID.emma: 701_000_000, stray: 300_000_000, unknown: 5],
            at: hour(40),
            describe: { $0 == stray ? ("Anne of Green Gables", "L. M. Montgomery", 36000) : nil })

        #expect(shelf.entry(BookID.dracula)?.isOnWatch == false)
        #expect(shelf.entry(BookID.emma)?.bytes == 701_000_000)
        let adopted = shelf.entry(stray)
        #expect(adopted?.title == "Anne of Green Gables")
        #expect(adopted?.isOnWatch == true)
        #expect(adopted?.addedAt == hour(40))
        // A file nothing can name is not listed as a book.
        #expect(shelf.entry(unknown) == nil)
    }

    @Test("the shelf reads back as it was written")
    func codable() throws {
        var shelf = Self.shelf()
        shelf.opened(BookID.alice, at: hour(10))
        shelf.setPlace(WatchShelf.Place(bookTime: 12.5, total: 9000, chapterTitle: "Down the Rabbit-Hole", chapterNumber: 1, timestamp: 1_796_500_000_123), for: BookID.alice)
        shelf.finished(BookID.dracula, at: hour(12))
        shelf.keep(BookID.dracula)
        let data = try JSONEncoder().encode(shelf)
        #expect(try JSONDecoder().decode(WatchShelf.self, from: data) == shelf)
    }
}

@Suite("The Watch's shelf, on disk")
@MainActor
struct WatchShelfStoreTests {
    /// A directory of its own for each test, removed afterwards.
    static func withRoot(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "watch-shelf-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    /// Puts a file where a downloaded read-along would be.
    static func download(_ id: String, bytes: Int, in root: URL) throws {
        let books = root.appending(path: "Books", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        try Data(repeating: 0x50, count: bytes).write(to: WatchShelfStore.archiveURL(for: id, in: books))
    }

    @Test("a book's archive is the one copy, under the name the app gives a read-along")
    func archiveName() throws {
        try Self.withRoot { root in
            let store = WatchShelfStore(root: root)
            let expected = root.appending(path: "Books/\(BookID.dracula)-readaloud.epub")
            #expect(WatchShelfStore.archiveURL(for: BookID.dracula, in: store.booksDirectory).path == expected.path)
            // Nothing on the Watch yet: nothing to play.
            #expect(store.archiveURL(for: BookID.dracula) == nil)
        }
    }

    @Test("a download that arrives is on the shelf with its real size, and can be played")
    func add() throws {
        try Self.withRoot { root in
            let store = WatchShelfStore(root: root, now: { hour(5) })
            try Self.download(BookID.dracula, bytes: 4096, in: root)
            store.add(id: BookID.dracula, title: "Dracula", author: "Bram Stoker", duration: 55000)

            let entry = try #require(store.shelf.entry(BookID.dracula))
            #expect(entry.bytes == 4096)
            #expect(entry.addedAt == hour(5))
            #expect(store.archiveURL(for: BookID.dracula)?.lastPathComponent == "\(BookID.dracula)-readaloud.epub")
            #expect(store.currentBookID == BookID.dracula)
            // Its audio is unpacked into a folder of its own, under Audio.
            #expect(store.audioDirectory(for: BookID.dracula).path
                == root.appending(path: "Audio/\(BookID.dracula)").path)
        }
    }

    @Test("what the player records is kept across a relaunch")
    func playerRecords() throws {
        try Self.withRoot { root in
            var clock = hour(5)
            let store = WatchShelfStore(root: root, now: { clock })
            try Self.download(BookID.dracula, bytes: 10, in: root)
            try Self.download(BookID.alice, bytes: 10, in: root)
            store.add(id: BookID.dracula, title: "Dracula", author: nil, duration: 55000)
            store.add(id: BookID.alice, title: "Alice", author: nil, duration: 9000)

            clock = hour(6)
            store.recordOpened(BookID.dracula)
            let place = WatchShelf.Place(
                bookTime: 18_120.5, total: 55_000, chapterTitle: "Chapter 15", chapterNumber: 15,
                timestamp: 1_796_500_000_123)
            store.recordPlace(place, for: BookID.dracula)
            #expect(store.currentBookID == BookID.dracula)

            let relaunched = WatchShelfStore(root: root)
            #expect(relaunched.currentBookID == BookID.dracula)
            #expect(relaunched.shelf.entry(BookID.dracula)?.place == place)
            #expect(relaunched.shelf.entry(BookID.dracula)?.lastOpenedAt == hour(6))
            #expect(relaunched.shelf.onWatch.map(\.id) == [BookID.dracula, BookID.alice])
        }
    }

    @Test("finishing a book says so once, for the Finished screen")
    func finished() throws {
        try Self.withRoot { root in
            let store = WatchShelfStore(root: root, now: { hour(7) })
            try Self.download(BookID.dracula, bytes: 10, in: root)
            store.add(id: BookID.dracula, title: "Dracula", author: nil, duration: nil)
            var announced: [String] = []
            store.onFinished = { announced.append($0) }

            store.markFinished(BookID.dracula)
            #expect(announced == [BookID.dracula])
            #expect(store.shelf.entry(BookID.dracula)?.finishedAt == hour(7))
            // A book that is not on the Watch has no Finished screen.
            store.markFinished(BookID.alice)
            #expect(announced == [BookID.dracula])

            store.keep(BookID.dracula)
            #expect(store.shelf.entry(BookID.dracula)?.keepAfterFinish == true)
        }
    }

    /// By identity: the book removed is the one named, and its neighbours'
    /// files are still there.
    @Test("removing a book deletes its archive and its unpacked audio, and no other book's", arguments: [
        BookID.dracula, BookID.emma,
    ])
    func remove(_ target: String) throws {
        try Self.withRoot { root in
            let store = WatchShelfStore(root: root)
            let all = [BookID.alice, BookID.dracula, BookID.emma]
            for id in all {
                try Self.download(id, bytes: 64, in: root)
                store.add(id: id, title: id, author: nil, duration: nil)
                let audio = store.audioDirectory(for: id)
                try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
                try Data([1, 2, 3]).write(to: audio.appending(path: "00001.mp4"))
            }
            store.recordPlace(WatchShelf.Place(bookTime: 100, total: 900, timestamp: 1), for: target)
            store.playingBookID = target
            var changes = 0
            store.onChange = { changes += 1 }

            store.remove(target)

            for id in all {
                let kept = id != target
                #expect(FileManager.default.fileExists(
                    atPath: WatchShelfStore.archiveURL(for: id, in: store.booksDirectory).path) == kept, "\(id)")
                #expect(FileManager.default.fileExists(atPath: store.audioDirectory(for: id).path) == kept, "\(id)")
                #expect(store.shelf.entry(id)?.isOnWatch == kept, "\(id)")
                #expect((store.archiveURL(for: id) != nil) == kept, "\(id)")
            }
            #expect(store.shelf.entry(target)?.place?.bookTime == 100)
            #expect(store.playingBookID == nil)
            #expect(changes == 1)
        }
    }

    @Test("at launch the shelf is brought into line with the books folder")
    func reconcileWithDisk() throws {
        try Self.withRoot { root in
            let first = WatchShelfStore(root: root)
            try Self.download(BookID.dracula, bytes: 64, in: root)
            first.add(id: BookID.dracula, title: "Dracula", author: nil, duration: nil)
            // Its file goes missing, and another arrives unannounced, beside
            // a file that is not a book at all.
            try FileManager.default.removeItem(at: WatchShelfStore.archiveURL(for: BookID.dracula, in: first.booksDirectory))
            try Self.download(BookID.alice, bytes: 128, in: root)
            try Data([0]).write(to: first.booksDirectory.appending(path: "notes-readaloud.epub"))
            try Data([0]).write(to: first.booksDirectory.appending(path: "\(BookID.emma)-ebook.epub"))

            let store = WatchShelfStore(root: root, now: { hour(9) })
            store.reconcileWithDisk { id in id == BookID.alice ? ("Alice", "Lewis Carroll", 9000) : nil }
            #expect(store.shelf.onWatch.map(\.id) == [BookID.alice])
            #expect(store.shelf.entry(BookID.alice)?.bytes == 128)
            #expect(store.shelf.entry(BookID.dracula)?.isOnWatch == false)
        }
    }

    @Test("a seeded shelf is what a store opened on the same folder holds")
    func seeded() throws {
        try Self.withRoot { root in
            var shelf = WatchShelfTests.shelf()
            shelf.opened(BookID.alice, at: hour(10))
            shelf.finished(BookID.dracula, at: hour(12))
            try WatchShelfStore.seed(shelf, in: root)
            #expect(WatchShelfStore(root: root).shelf == shelf)
        }
    }

    @Test("a shelf file that cannot be read is an empty shelf, not a crash")
    func unreadable() throws {
        try Self.withRoot { root in
            let folder = root.appending(path: "Watch", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("not json".utf8).write(to: folder.appending(path: "shelf.json"))
            #expect(WatchShelfStore(root: root).shelf == WatchShelf())
        }
    }
}

import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

/// A moment, in hours from an arbitrary start, so that "a day later" reads as
/// 24 in a test.
private func hour(_ hours: Double) -> Date {
    Date(timeIntervalSince1970: 1_796_400_000 + hours * 3600)
}

private let megabyte: Int64 = 1_000_000

/// A book on the Watch, for the storage rules.
private func book(
    _ id: String, megabytes: Int64, added: Double = 0, opened: Double? = nil, finished: Double? = nil,
    kept: Bool = false, onWatch: Bool = true,
) -> WatchShelf.Entry {
    WatchShelf.Entry(
        id: id, title: id.capitalized, bytes: megabytes * megabyte, isOnWatch: onWatch, addedAt: hour(added),
        lastOpenedAt: opened.map(hour), finishedAt: finished.map(hour), keepAfterFinish: kept)
}

@Suite("Cleanup: what the Watch clears on its own")
struct StoragePolicyTests {
    static let twoGigabytes: Int64 = 2_000_000_000

    static func plan(
        _ entries: [WatchShelf.Entry], clearFinished: Bool = true, limit: Int64 = twoGigabytes,
        inFlight: Int64 = 0, playing: String? = nil, at hours: Double,
    ) -> StoragePolicy.Plan {
        StoragePolicy.plan(
            entries: entries, clearFinished: clearFinished, limitBytes: limit, inFlightBytes: inFlight,
            playing: playing, now: hour(hours))
    }

    // MARK: - Finished books

    @Test("a finished book stays for 23 hours and 59 minutes, and goes at 24")
    func aDayAfterFinishing() {
        let shelf = [book("dracula", megabytes: 640, finished: 10), book("alice", megabytes: 200)]

        let early = Self.plan(shelf, at: 10 + 23 + 59.0 / 60)
        #expect(early.removals.isEmpty)
        #expect(early.nextCheck == hour(34))

        let due = Self.plan(shelf, at: 34)
        #expect(due.removals == [.init(bookID: "dracula", reason: .finished)])
        #expect(due.nextCheck == nil)

        // The app is given time when the system chooses: late is still due.
        #expect(Self.plan(shelf, at: 90).removals == [.init(bookID: "dracula", reason: .finished)])
    }

    @Test("Keep it keeps a finished book")
    func keepIt() {
        let shelf = [book("dracula", megabytes: 640, finished: 10, kept: true)]
        let plan = Self.plan(shelf, at: 100)
        #expect(plan.removals.isEmpty)
        #expect(plan.nextCheck == nil)
    }

    @Test("with Clear finished books off, nothing is cleared for being finished")
    func clearFinishedOff() {
        let shelf = [book("dracula", megabytes: 640, finished: 10)]
        let plan = Self.plan(shelf, clearFinished: false, at: 100)
        #expect(plan.removals.isEmpty)
        #expect(plan.nextCheck == nil)
    }

    @Test("a finished book that is playing again is left alone")
    func finishedButPlaying() {
        let shelf = [book("dracula", megabytes: 640, finished: 10)]
        #expect(Self.plan(shelf, playing: "dracula", at: 100).removals.isEmpty)
        #expect(Self.plan(shelf, playing: nil, at: 100).removals.count == 1)
    }

    @Test("the next check is the first finished book to fall due")
    func nextCheck() {
        let shelf = [
            book("dracula", megabytes: 640, finished: 12), book("alice", megabytes: 200, finished: 8),
            book("emma", megabytes: 300, finished: 2),
        ]
        let plan = Self.plan(shelf, at: 30)
        #expect(plan.removals == [.init(bookID: "emma", reason: .finished)])
        #expect(plan.nextCheck == hour(32))
    }

    @Test("a book no longer on the Watch is nothing to clear")
    func offTheWatch() {
        let shelf = [book("dracula", megabytes: 640, finished: 10, onWatch: false)]
        #expect(Self.plan(shelf, at: 100) == StoragePolicy.Plan(removals: [], nextCheck: nil))
    }

    // MARK: - Keep at most

    @Test("past the limit, the book opened least recently goes first, and only as many as it takes")
    func leastRecentlyOpenedFirst() {
        let shelf = [
            book("alice", megabytes: 700, added: 1, opened: 30),
            book("dracula", megabytes: 700, added: 2, opened: 10),
            book("emma", megabytes: 700, added: 3, opened: 20),
            book("kim", megabytes: 700, added: 4, opened: 40),
        ]
        // 2.8 GB against 2 GB: one book's worth too many, then exactly 2.1.
        let plan = Self.plan(shelf, at: 50)
        #expect(plan.removals == [
            .init(bookID: "dracula", reason: .overLimit), .init(bookID: "emma", reason: .overLimit),
        ])
    }

    @Test("a book never opened is as recent as the day it arrived")
    func neverOpened() {
        let shelf = [
            book("alice", megabytes: 900, added: 1, opened: 5),
            book("dracula", megabytes: 900, added: 20),
            book("emma", megabytes: 900, added: 2, opened: 30),
        ]
        #expect(Self.plan(shelf, at: 50).removals == [.init(bookID: "alice", reason: .overLimit)])
    }

    @Test("the book that is playing is never removed for room")
    func neverThePlayingBook() {
        let shelf = [
            book("alice", megabytes: 900, added: 1, opened: 5),
            book("dracula", megabytes: 900, added: 2, opened: 10),
            book("emma", megabytes: 900, added: 3, opened: 30),
        ]
        // Alice is the oldest, and it is in the wearer's ears.
        let plan = Self.plan(shelf, playing: "alice", at: 50)
        #expect(plan.removals == [.init(bookID: "dracula", reason: .overLimit)])
    }

    @Test("the book used last is never removed for room, even alone and over the limit")
    func neverTheNewest() {
        let alone = [book("dracula", megabytes: 3200, added: 1)]
        #expect(Self.plan(alone, at: 50).removals.isEmpty)

        let two = [book("alice", megabytes: 900, added: 1), book("dracula", megabytes: 3200, added: 2)]
        #expect(Self.plan(two, at: 50).removals == [.init(bookID: "alice", reason: .overLimit)])
    }

    @Test("a download on its way is counted, so room is made before it lands")
    func countsInFlight() {
        let shelf = [
            book("alice", megabytes: 800, added: 1, opened: 5), book("dracula", megabytes: 800, added: 2, opened: 10),
        ]
        #expect(Self.plan(shelf, at: 50).removals.isEmpty)
        let plan = Self.plan(shelf, inFlight: 640 * megabyte, at: 50)
        #expect(plan.removals == [.init(bookID: "alice", reason: .overLimit)])
    }

    @Test("a finished book that is due makes room before any other is touched")
    func finishedCountsFirst() {
        let shelf = [
            book("alice", megabytes: 900, added: 1, opened: 5),
            book("dracula", megabytes: 900, added: 2, opened: 40, finished: 10),
            book("emma", megabytes: 900, added: 3, opened: 30),
        ]
        // 2.7 GB, but Dracula is due anyway, which leaves 1.8.
        #expect(Self.plan(shelf, at: 50).removals == [.init(bookID: "dracula", reason: .finished)])
    }

    @Test("under the limit, nothing goes")
    func underTheLimit() {
        let shelf = [book("alice", megabytes: 900, added: 1), book("dracula", megabytes: 900, added: 2)]
        #expect(Self.plan(shelf, at: 50) == StoragePolicy.Plan(removals: [], nextCheck: nil))
    }
}

@Suite("Room: whether a book fits before it is fetched")
struct RoomCheckTests {
    static let twoGigabytes: Int64 = 2_000_000_000

    @Test("a book needs its own size and 200 MB beyond it, and says it needs both")
    func headroom() {
        let book: Int64 = 640 * megabyte
        func check(free: Int64) -> RoomCheck.Verdict {
            RoomCheck.check(bookBytes: book, freeBytes: free, entries: [], limitBytes: Self.twoGigabytes, playing: nil)
        }
        #expect(check(free: 6_200 * megabyte) == .fits(removing: []))
        // Its size and the margin, exactly, is room: the margin is what is
        // left. A byte less is not.
        #expect(check(free: 840 * megabyte) == .fits(removing: []))
        // What a refusal says the book needs is what would have let it in,
        // so "needs 640 MB" is never said with 840 MB free.
        #expect(check(free: 840 * megabyte - 1) == .refused(needed: 840 * megabyte, free: 840 * megabyte - 1))
        #expect(check(free: 700 * megabyte) == .refused(needed: 840 * megabyte, free: 700 * megabyte))
        #expect(check(free: 310 * megabyte) == .refused(needed: 840 * megabyte, free: 310 * megabyte))
        #expect(RoomCheck.headroom == 200 * megabyte)
    }

    /// "The Salt Road needs 640 MB. 840 MB is free." was shown for a book
    /// refused within the margin. Whatever is in the way, a refusal names
    /// more than is free.
    @Test("a refusal always says the book needs more than is free")
    func refusalIsTrue() {
        let shelf = [book("alice", megabytes: 900, added: 1, opened: 30)]
        let cases: [(book: Int64, held: Int64, free: Int64, limit: Int64)] = [
            (640 * megabyte, 0, 700 * megabyte, Self.twoGigabytes),
            (640 * megabyte, 0, 840 * megabyte - 1, Self.twoGigabytes),
            (640 * megabyte, 270 * megabyte, 40 * megabyte, Self.twoGigabytes),
            (3_200 * megabyte, 0, 3_390 * megabyte, 5 * Self.twoGigabytes),
            // Alice is let go for the limit, and the disk is still short.
            (3_200 * megabyte, 0, 2_000 * megabyte, Self.twoGigabytes),
            (0, 0, 150 * megabyte, Self.twoGigabytes),
        ]
        for item in cases {
            let verdict = RoomCheck.check(
                bookBytes: item.book, heldBytes: item.held, freeBytes: item.free, entries: shelf,
                limitBytes: item.limit, playing: nil)
            guard case let .refused(needed, free) = verdict else {
                Issue.record("\(item) was let in")
                continue
            }
            #expect(free == item.free)
            #expect(needed > free, "\(item): needs \(needed), \(free) free")
        }
    }

    @Test("what a paused transfer already holds is not asked for twice")
    func resumeCredit() {
        let verdict = RoomCheck.check(
            bookBytes: 640 * megabyte, heldBytes: 400 * megabyte, freeBytes: 450 * megabyte, entries: [],
            limitBytes: Self.twoGigabytes, playing: nil)
        #expect(verdict == .fits(removing: []))
        // And the refusal names what is still needed, not the whole book:
        // the rest of it, and the margin.
        let refused = RoomCheck.check(
            bookBytes: 640 * megabyte, heldBytes: 400 * megabyte, freeBytes: 300 * megabyte, entries: [],
            limitBytes: Self.twoGigabytes, playing: nil)
        #expect(refused == .refused(needed: 440 * megabyte, free: 300 * megabyte))
        // More held than the book is long is still nothing needed.
        let over = RoomCheck.check(
            bookBytes: 640 * megabyte, heldBytes: 900 * megabyte, freeBytes: 201 * megabyte, entries: [],
            limitBytes: Self.twoGigabytes, playing: nil)
        #expect(over == .fits(removing: []))
    }

    @Test("when Keep at most is in the way, the books opened least recently make way and the download goes ahead")
    func evictsForTheLimit() {
        let shelf = [
            book("alice", megabytes: 700, added: 1, opened: 30),
            book("dracula", megabytes: 700, added: 2, opened: 10),
            book("emma", megabytes: 500, added: 3, opened: 20),
        ]
        // 1.9 GB held, 640 MB wanted, 2 GB allowed: Dracula alone is enough.
        let verdict = RoomCheck.check(
            bookBytes: 640 * megabyte, freeBytes: 5_000 * megabyte, entries: shelf,
            limitBytes: Self.twoGigabytes, playing: nil)
        #expect(verdict == .fits(removing: ["dracula"]))
    }

    @Test("what is removed for the limit counts as room on the disk")
    func evictionFreesTheDisk() {
        let shelf = [
            book("alice", megabytes: 900, added: 1, opened: 30), book("dracula", megabytes: 900, added: 2, opened: 10),
        ]
        // 500 MB free is not 840, but Dracula's 900 comes back first.
        let verdict = RoomCheck.check(
            bookBytes: 640 * megabyte, freeBytes: 500 * megabyte, entries: shelf,
            limitBytes: Self.twoGigabytes, playing: nil)
        #expect(verdict == .fits(removing: ["dracula"]))
    }

    /// Evict, then refuse: the limit's removals are counted first, and the
    /// refusal comes only if the disk is still short with them. Nothing is
    /// removed for a download that is refused.
    @Test("if the disk is still short after everything the limit allows, the download is refused and nothing is removed")
    func evictThenRefuse() {
        let shelf = [
            book("alice", megabytes: 900, added: 1, opened: 30), book("dracula", megabytes: 900, added: 2, opened: 10),
        ]
        // The limit lets both go: 100 + 1,800 free is still short of 3,200 + 200.
        let verdict = RoomCheck.check(
            bookBytes: 3_200 * megabyte, freeBytes: 100 * megabyte, entries: shelf,
            limitBytes: Self.twoGigabytes, playing: nil)
        #expect(verdict == .refused(needed: 3_400 * megabyte, free: 100 * megabyte))
    }

    @Test("the limit alone never refuses a book the disk has room for")
    func theLimitNeverRefuses() {
        let shelf = [book("alice", megabytes: 900, added: 1, opened: 30)]
        // 3.2 GB is over a 2 GB limit on its own. Asked for, it is fetched.
        let verdict = RoomCheck.check(
            bookBytes: 3_200 * megabyte, freeBytes: 6_000 * megabyte, entries: shelf,
            limitBytes: Self.twoGigabytes, playing: nil)
        #expect(verdict == .fits(removing: ["alice"]))
    }

    @Test("the disk being short is never a reason to remove a book the limit would keep")
    func noEvictionForTheDisk() {
        let shelf = [book("alice", megabytes: 300, added: 1, opened: 30)]
        let verdict = RoomCheck.check(
            bookBytes: 640 * megabyte, freeBytes: 700 * megabyte, entries: shelf,
            limitBytes: Self.twoGigabytes, playing: nil)
        #expect(verdict == .refused(needed: 840 * megabyte, free: 700 * megabyte))
    }

    @Test("the book that is playing is never removed to make room")
    func neverThePlayingBook() {
        let shelf = [
            book("alice", megabytes: 900, added: 1, opened: 30), book("dracula", megabytes: 900, added: 2, opened: 10),
        ]
        let verdict = RoomCheck.check(
            bookBytes: 640 * megabyte, freeBytes: 5_000 * megabyte, entries: shelf,
            limitBytes: Self.twoGigabytes, playing: "dracula")
        #expect(verdict == .fits(removing: ["alice"]))
    }

    @Test("other downloads on their way count against the limit")
    func countsInFlight() {
        let shelf = [book("alice", megabytes: 900, added: 1, opened: 30)]
        let alone = RoomCheck.check(
            bookBytes: 640 * megabyte, freeBytes: 5_000 * megabyte, entries: shelf,
            limitBytes: Self.twoGigabytes, playing: nil)
        #expect(alone == .fits(removing: []))
        let crowded = RoomCheck.check(
            bookBytes: 640 * megabyte, freeBytes: 5_000 * megabyte, entries: shelf, inFlightBytes: 700 * megabyte,
            limitBytes: Self.twoGigabytes, playing: nil)
        #expect(crowded == .fits(removing: ["alice"]))
    }

    @Test("a Watch that will not say what it has free refuses nothing")
    func unknownFreeSpace() {
        let verdict = RoomCheck.check(
            bookBytes: 640 * megabyte, freeBytes: nil, entries: [], limitBytes: Self.twoGigabytes, playing: nil)
        #expect(verdict == .fits(removing: []))
    }

    @Test("a book of unknown size needs only the margin")
    func unknownSize() {
        let fits = RoomCheck.check(
            bookBytes: 0, freeBytes: 201 * megabyte, entries: [], limitBytes: Self.twoGigabytes, playing: nil)
        #expect(fits == .fits(removing: []))
        let refused = RoomCheck.check(
            bookBytes: 0, freeBytes: 150 * megabyte, entries: [], limitBytes: Self.twoGigabytes, playing: nil)
        #expect(refused == .refused(needed: 200 * megabyte, free: 150 * megabyte))
    }
}

@Suite("Downloads that stopped: wanted, and waiting on the wearer")
struct StalledDownloadsTests {
    static func item(
        _ id: String, origin: StalledDownloads.Origin, reason: StalledDownloads.Reason,
    ) -> StalledDownloads.Item {
        StalledDownloads.Item(id: id, title: id.capitalized, bytes: 640 * megabyte, origin: origin, reason: reason)
    }

    /// Room running out part-way is the same "Not enough room" as before a
    /// download starts, whatever the failure called itself.
    @Test("a failure with no room left for the rest of the book is Not enough room")
    func failureForWantOfRoom() {
        let short = RoomCheck.check(
            bookBytes: 640 * megabyte, heldBytes: 270 * megabyte, freeBytes: 40 * megabyte, entries: [],
            limitBytes: 2_000_000_000, playing: nil)
        let reason = StalledDownloads.reason(forFailure: "The operation couldn’t be completed.", room: short)
        #expect(reason == .noRoom(needed: 570 * megabyte, free: 40 * megabyte))

        let presentation = DownloadPresentation.make(
            state: .failed("The operation couldn’t be completed."), isOnWatch: false, expectedBytes: 640 * megabyte,
            stall: reason, conditions: .init(isOnWiFi: true, isCharging: true, idle: 0))
        #expect(presentation == .notEnoughRoom(needed: 570 * megabyte, free: 40 * megabyte))
    }

    @Test("a failure with room to spare keeps its own reason")
    func failureForItsOwnReason() {
        let roomy = RoomCheck.check(
            bookBytes: 640 * megabyte, freeBytes: 6_000 * megabyte, entries: [], limitBytes: 2_000_000_000,
            playing: nil)
        #expect(StalledDownloads.reason(forFailure: "The server returned 500.", room: roomy)
            == .failed("The server returned 500."))
    }

    @Test("a stalled book stays on the list, with its reason, until it is cleared")
    func staysUntilCleared() {
        var stalled = StalledDownloads()
        stalled.record(Self.item("dracula", origin: .phone, reason: .noRoom(needed: 640 * megabyte, free: 10)))
        stalled.record(Self.item("alice", origin: .wearer, reason: .failed("The server returned 500.")))
        #expect(stalled.ids == ["dracula", "alice"])
        #expect(stalled.item("dracula")?.reason == .noRoom(needed: 640 * megabyte, free: 10))

        // Stopping again for another reason replaces the first; it is one book.
        stalled.record(Self.item("dracula", origin: .phone, reason: .failed("Timed out.")))
        #expect(stalled.items.count == 2)
        #expect(stalled.item("dracula")?.reason == .failed("Timed out."))

        stalled.clear("dracula")
        #expect(stalled.ids == ["alice"])
        stalled.clear("nobody")
        #expect(stalled.ids == ["alice"])
    }

    /// No loop: only a removal asks again, and only of the books the iPhone
    /// wanted that stopped for room.
    @Test("making room retries the iPhone's books that had none, and nothing else")
    func retryAfterRoomIsMade() {
        var stalled = StalledDownloads()
        stalled.record(Self.item("dracula", origin: .phone, reason: .noRoom(needed: 1, free: 0)))
        stalled.record(Self.item("alice", origin: .wearer, reason: .noRoom(needed: 1, free: 0)))
        stalled.record(Self.item("emma", origin: .phone, reason: .failed("The server returned 500.")))
        stalled.record(Self.item("kim", origin: .phone, reason: .noRoom(needed: 1, free: 0)))
        #expect(stalled.toRetryAfterRoomIsMade.map(\.id) == ["dracula", "kim"])

        // One that still does not fit goes straight back on, and is the same
        // list as before: nothing was removed, so nothing asks again.
        let before = stalled
        stalled.record(Self.item("dracula", origin: .phone, reason: .noRoom(needed: 1, free: 0)))
        #expect(stalled == before)
    }

    @Test("the list survives a relaunch")
    func kept() throws {
        var stalled = StalledDownloads()
        stalled.record(Self.item("dracula", origin: .phone, reason: .noRoom(needed: 640 * megabyte, free: 10)))
        stalled.record(Self.item("alice", origin: .wearer, reason: .failed("The server returned 500.")))
        let data = try JSONEncoder().encode(stalled)
        #expect(try JSONDecoder().decode(StalledDownloads.self, from: data) == stalled)
    }

    @Test("a stalled book's row says which it was")
    func rowText() {
        #expect(StalledDownloads.rowText(for: .noRoom(needed: 1, free: 0)) == "Not enough room")
        #expect(StalledDownloads.rowText(for: .failed("anything")) == "Couldn't download")
    }
}

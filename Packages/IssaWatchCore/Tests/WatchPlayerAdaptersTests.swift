import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

private func hour(_ hours: Double) -> Date {
    Date(timeIntervalSince1970: 1_796_400_000 + hours * 3600)
}

private enum BookID {
    static let alice = "35f8896e-0000-4000-8000-000000000001"
    static let dracula = "96bc0e87-0000-4000-8000-000000000002"
    static let emma = "893377f2-0000-4000-8000-000000000003"
}

/// The app's shelf and settings behind the player's ports.
///
/// The player was built and tested against stand-ins for these. What is
/// tested here is the join: that what the player says reaches the real
/// shelf as the screens read it, and that the book in the player is the one
/// book the Watch will not clear.
@Suite("The shelf and the settings, as the player is handed them")
@MainActor
struct WatchPlayerAdaptersTests {
    /// A shelf in a directory of its own, with three books downloaded to it.
    @MainActor
    final class Rig {
        let root: URL
        let store: WatchShelfStore
        let port: WatchShelfPlayerPort

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appending(path: "watch-player-port-\(UUID().uuidString)", directoryHint: .isDirectory)
            let books = root.appending(path: "Books", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
            let store = WatchShelfStore(root: root, now: { hour(10) })
            for (id, title, author, bytes) in [
                (BookID.alice, "Alice's Adventures in Wonderland", "Lewis Carroll", 1024),
                (BookID.dracula, "Dracula", "Bram Stoker", 4096),
                (BookID.emma, "Emma", "Jane Austen", 2048),
            ] {
                try Data(repeating: 0x50, count: bytes).write(to: WatchShelfStore.archiveURL(for: id, in: books))
                store.add(id: id, title: title, author: author, duration: 55_000)
            }
            self.store = store
            port = WatchShelfPlayerPort(store: store, cover: { id in id == BookID.dracula ? Data([1, 2, 3]) : nil })
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        /// What Cleanup would clear now, with a limit nothing fits under.
        func cleared(at now: Date) -> Set<String> {
            let plan = StoragePolicy.plan(
                entries: store.shelf.entries, clearFinished: true, limitBytes: 1, playing: store.playingBookID,
                now: now)
            return Set(plan.removals.map(\.bookID))
        }
    }

    // MARK: - The shelf

    @Test("a book on the Watch is found by its files and described by its entry and its cover")
    func filesAndDetails() async throws {
        let rig = try Rig()
        let files = try #require(await rig.port.files(for: BookID.dracula))
        #expect(files.archive.lastPathComponent == "\(BookID.dracula)-readaloud.epub")
        #expect(files.audioDirectory == rig.store.audioDirectory(for: BookID.dracula))
        #expect(await rig.port.details(for: BookID.dracula)
            == WatchBookDetails(title: "Dracula", author: "Bram Stoker", cover: Data([1, 2, 3]), totalDuration: 55_000))
        #expect(await rig.port.details(for: BookID.emma)?.cover == nil)

        // Taken off the Watch: its entry is still there to describe it, and
        // there is nothing to play.
        rig.store.remove(BookID.dracula)
        #expect(await rig.port.files(for: BookID.dracula) == nil)
        #expect(await rig.port.details(for: BookID.dracula)?.title == "Dracula")
        #expect(await rig.port.files(for: "a-book-never-here") == nil)
        #expect(await rig.port.details(for: "a-book-never-here") == nil)
    }

    @Test("opening a book makes it the current one, at the time the player gives")
    func opening() async throws {
        let rig = try Rig()
        await rig.port.recordOpened(BookID.alice, at: hour(11))
        #expect(await rig.port.currentBookID() == BookID.alice)
        #expect(rig.store.shelf.entry(BookID.alice)?.lastOpenedAt == hour(11))
    }

    /// The home screen's hero reads the shelf. What the player saves has to
    /// arrive there whole, the chapter's number included.
    @Test("a place the player saves is the hero's chapter, its number and its time left")
    func thePlaceReachesTheHero() async throws {
        let rig = try Rig()
        await rig.port.recordOpened(BookID.dracula, at: hour(11))
        let place = WatchShelfPlace(
            bookTime: 55_000 - (4 * 3600 + 12 * 60), totalDuration: 55_000, chapterNumber: 12,
            chapterTitle: "The Palace of Green Porcelain", date: hour(11.5))
        await rig.port.recordPlace(place, for: BookID.dracula)

        let kept = try #require(rig.store.shelf.entry(BookID.dracula)?.place)
        #expect(kept == WatchShelf.Place(
            bookTime: place.bookTime, total: 55_000, chapterTitle: "The Palace of Green Porcelain",
            chapterNumber: 12, timestamp: hour(11.5).timeIntervalSince1970 * 1000))
        let hero = try #require(WatchHomeContent(shelf: rig.store.shelf).hero)
        #expect(hero.id == BookID.dracula)
        #expect(hero.chapterTitle == "The Palace of Green Porcelain")
        #expect(hero.detail == "Ch 12 · 4h 12m left")
        #expect(hero.actionTitle == "Resume")
    }

    @Test("a book with no chapters keeps a place with no chapter, and the hero says only what is left")
    func aPlaceWithNoChapter() {
        let place = WatchShelf.Place(WatchShelfPlace(bookTime: 600, totalDuration: 3600, date: hour(1)))
        #expect(place.chapterNumber == nil)
        #expect(place.chapterTitle == nil)
        #expect(place.remaining == 3000)
        #expect(place.timestamp == hour(1).timeIntervalSince1970 * 1000)
    }

    @Test("a book that plays to its end raises the Finished screen, and starts its day from when it ended")
    func finishing() async throws {
        let rig = try Rig()
        var raised: [String] = []
        rig.store.onFinished = { raised.append($0) }
        await rig.port.recordOpened(BookID.emma, at: hour(11))
        await rig.port.markFinished(BookID.emma, at: hour(12))
        #expect(raised == [BookID.emma])
        #expect(rig.store.shelf.entry(BookID.emma)?.finishedAt == hour(12))
    }

    // MARK: - The book in the player

    /// Cleanup clears a finished book a day on and whatever "Keep at most"
    /// has no room for. Neither may take the book in the player.
    @Test("from opening to closing, the book in the player is the one book nothing clears")
    func theBookInThePlayerIsNeverCleared() async throws {
        let rig = try Rig()
        #expect(rig.store.playingBookID == nil)
        await rig.port.recordOpened(BookID.dracula, at: hour(11))
        #expect(rig.store.playingBookID == BookID.dracula)
        await rig.port.markFinished(BookID.dracula, at: hour(12))

        // Two days on, finished, and over a limit that nothing fits under:
        // everything else goes, and it stays.
        let later = hour(60)
        #expect(rig.cleared(at: later) == [BookID.alice, BookID.emma])
        // Nor is it made way for a download, which the others are.
        let room = RoomCheck.check(
            bookBytes: 1_000_000, heldBytes: 0, freeBytes: 10_000_000_000, entries: rig.store.shelf.entries,
            inFlightBytes: 0, limitBytes: 1_000_000, playing: rig.store.playingBookID)
        #expect(room == .fits(removing: [BookID.alice, BookID.emma]))

        // The player lets go of it: now it is a finished book like any
        // other, and its day was up yesterday.
        await rig.port.recordClosed(BookID.dracula)
        #expect(rig.store.playingBookID == nil)
        #expect(rig.cleared(at: later).contains(BookID.dracula))
    }

    @Test("a book taking another's place in the player is not let go of by the first one closing")
    func oneBookAfterAnother() async throws {
        let rig = try Rig()
        await rig.port.recordOpened(BookID.alice, at: hour(11))
        // The next book opens before the last has finished closing.
        await rig.port.recordOpened(BookID.emma, at: hour(12))
        await rig.port.recordClosed(BookID.alice)
        #expect(rig.store.playingBookID == BookID.emma)
        await rig.port.recordClosed(BookID.emma)
        #expect(rig.store.playingBookID == nil)
    }

    @Test("a book removed from the Watch is no longer the book in the player")
    func removedWhileOpen() async throws {
        let rig = try Rig()
        await rig.port.recordOpened(BookID.alice, at: hour(11))
        rig.store.remove(BookID.alice)
        #expect(rig.store.playingBookID == nil)
        // Its closing, arriving afterwards, changes nothing.
        await rig.port.recordClosed(BookID.alice)
        #expect(rig.store.playingBookID == nil)
    }

    // MARK: - Another reader

    /// A place is filed by its book alone, and every reader of a library is
    /// handed the same books.
    @Test("the places are the last reader's: kept for the same one and for nobody, let go for another")
    func whoseThePlacesAre() {
        #expect(!WatchListeningOwner.isAnotherReader(previous: nil, now: "reader-a"), "listened to signed out")
        #expect(!WatchListeningOwner.isAnotherReader(previous: "", now: "reader-a"))
        #expect(!WatchListeningOwner.isAnotherReader(previous: "reader-a", now: "reader-a"))
        #expect(WatchListeningOwner.isAnotherReader(previous: "reader-a", now: "reader-b"))
    }

    @Test("letting the places go leaves every book on the Watch, in its order, with no place")
    func forgettingPlaces() async throws {
        let rig = try Rig()
        await rig.port.recordOpened(BookID.dracula, at: hour(11))
        await rig.port.recordPlace(
            WatchShelfPlace(bookTime: 600, totalDuration: 55_000, chapterNumber: 2, date: hour(11)),
            for: BookID.dracula)
        let before = rig.store.shelf.onWatch.map(\.id)
        rig.store.forgetPlaces()
        #expect(rig.store.shelf.onWatch.map(\.id) == before)
        #expect(rig.store.shelf.entries.allSatisfy { $0.place == nil })
        #expect(rig.store.archiveURL(for: BookID.dracula) != nil)
        #expect(WatchHomeContent(shelf: rig.store.shelf).hero?.actionTitle == "Listen")
        // Kept that way.
        #expect(WatchShelfStore(root: rig.root).shelf == rig.store.shelf)
    }

    @Test("the player's own places all go together, and what the iPhone was seen to write with them")
    func forgettingThePlayersPlaces() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "watch-places-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let places = WatchPlaceStore(directory: directory)
        _ = await places.rememberPhoneWrites(PositionWrites([BookID.alice: 5]))
        #expect(await places.rememberPhoneWrites(PositionWrites()).wrote(5, for: BookID.alice))

        await places.removeAll()
        #expect(await places.unsent().isEmpty)
        #expect(await places.place(for: BookID.alice) == nil)
        #expect(await !places.rememberPhoneWrites(PositionWrites()).wrote(5, for: BookID.alice))
        // And it goes on keeping what comes next.
        _ = await places.rememberPhoneWrites(PositionWrites([BookID.emma: 9]))
        #expect(await places.rememberPhoneWrites(PositionWrites()).wrote(9, for: BookID.emma))
    }

    // MARK: - The settings

    @Test("a speed chosen in the player is the Watch's setting, kept and announced")
    func speed() async throws {
        let suite = "watch-player-port-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WatchSettingsStore(defaults: defaults, now: { hour(1) })
        var announced = 0
        store.onChange = { announced += 1 }
        let port = WatchSettingsPlayerPort(store: store)

        #expect(await port.settings() == WatchSettings())
        await port.setPlaybackSpeed(1.5)
        #expect(await port.settings().playbackSpeed.value == 1.5)
        #expect(announced == 1)
        // The same speed again is not a change.
        await port.setPlaybackSpeed(1.5)
        #expect(announced == 1)
        #expect(WatchSettingsStore(defaults: defaults).settings.playbackSpeed.value == 1.5)
    }

    // MARK: - Waiting on the iPhone

    /// The iPhone answers a hand-off only once it has tried to play, which
    /// from a cold start is its launch settling and the library being asked.
    @Test("a hand-off is waited for longer than the iPhone can take to answer one")
    func theWaitForAHandOff() {
        let handoff = Handoff(bookID: BookID.alice, bookTime: 12, timestamp: 1)
        let longest = WatchLinkWait.phoneSettles + WatchLinkWait.phoneRefreshesPosition
        #expect(WatchLinkWait.reply(to: .handoffPlay(handoff)) >= longest + 10)
        #expect(WatchLinkWait.reply(to: .authRequest) >= WatchLinkWait.phoneSettles + 5)
    }
}

/// A link whose iPhone answers whatever the test says.
@MainActor
private final class AnsweringPhone: WatchPhoneLinking {
    var answer: [String: Any] = [:]
    private(set) var asked: [WatchRequest] = []

    var isPhoneReachable: Bool { true }

    func send(_ request: WatchRequest) async throws -> [String: Any] {
        asked.append(request)
        return answer
    }

    func queue(_: WatchTransfer) {}

    func publish(_: WatchContext) {}
}

@Suite("What the Watch makes of the iPhone's answer to a hand-off")
@MainActor
struct WatchHandoffAnswerTests {
    static let handoff = Handoff(bookID: BookID.alice, bookTime: 12, timestamp: 1)

    @Test("playing and ready are read as the iPhone said them")
    func answers() async throws {
        let phone = AnsweringPhone()
        phone.answer = try crossed(HandoffReply.playing.propertyList)
        #expect(try await phone.send(.handoffPlay(Self.handoff), expecting: HandoffReply.self) == .playing)
        phone.answer = try crossed(HandoffReply.ready.propertyList)
        #expect(try await phone.send(.handoffPlay(Self.handoff), expecting: HandoffReply.self) == .ready)
        #expect(phone.asked == [.handoffPlay(Self.handoff), .handoffPlay(Self.handoff)])
    }

    /// An iPhone that could not read the message answers with an empty
    /// dictionary. That is no answer: the player falls back to leaving the
    /// book ready there, and never says "playing".
    @Test("an empty answer, or one that is not an answer to a hand-off, is thrown and not read as playing")
    func noAnswer() async throws {
        let phone = AnsweringPhone()
        await #expect(throws: (any Error).self) {
            _ = try await phone.send(.handoffPlay(Self.handoff), expecting: HandoffReply.self)
        }
        phone.answer = ["v": 1]
        await #expect(throws: (any Error).self) {
            _ = try await phone.send(.handoffPlay(Self.handoff), expecting: HandoffReply.self)
        }
        // The answer to another question altogether.
        phone.answer = try crossed(AuthReply.notSignedIn(lastServer: nil).propertyList)
        await #expect(throws: (any Error).self) {
            _ = try await phone.send(.handoffPlay(Self.handoff), expecting: HandoffReply.self)
        }
    }
}

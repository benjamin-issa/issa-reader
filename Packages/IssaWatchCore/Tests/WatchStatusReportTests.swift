import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

private func hour(_ hours: Double) -> Date {
    Date(timeIntervalSince1970: 1_796_400_000 + hours * 3600)
}

@Suite("What the Watch tells the iPhone about itself")
struct WatchStatusReportTests {
    static func shelf() -> WatchShelf {
        var shelf = WatchShelf()
        shelf.add(id: "book-time-machine", title: "The Time Machine", author: nil, duration: 12000, bytes: 640_000_000, at: hour(1))
        shelf.add(id: "book-alice", title: "Alice's Adventures in Wonderland", author: nil, duration: 9000, bytes: 210_000_000, at: hour(2))
        shelf.add(id: "book-emma", title: "Emma", author: nil, duration: 60000, bytes: 700_000_000, at: hour(3))
        shelf.removed("book-emma")
        return shelf
    }

    static func download(_ id: String, _ presentation: DownloadPresentation) -> WatchStatusReport.Download {
        WatchStatusReport.Download(id: id, title: id, bytes: 3_200_000_000, presentation: presentation)
    }

    @Test("the books on the Watch are listed whole, and those taken off it are not")
    func onWatch() {
        let status = WatchStatusReport.status(signedIn: true, shelf: Self.shelf(), downloads: [])
        #expect(status.signedIn)
        #expect(status.books == [
            WatchBookStatus(id: "book-alice", title: "Alice's Adventures in Wonderland", bytes: 210_000_000, state: .onWatch, fraction: 1),
            WatchBookStatus(id: "book-time-machine", title: "The Time Machine", bytes: 640_000_000, state: .onWatch, fraction: 1),
        ])
        #expect(status.usedBytes == 850_000_000)
    }

    @Test("each download is reported in the state the iPhone's page draws")
    func downloads() {
        let status = WatchStatusReport.status(signedIn: true, shelf: WatchShelf(), downloads: [
            Self.download("d", .waiting),
            Self.download("a", .downloading(fraction: 0.42, writtenBytes: 1, totalBytes: 2)),
            Self.download("c", .paused(fraction: 0.5)),
            // Slow is still downloading, as far as it has got.
            Self.download("b", .slow(fraction: 0.3, writtenBytes: 3, totalBytes: 10)),
        ])
        #expect(status.books.map(\.id) == ["a", "b", "c", "d"])
        #expect(status.books.map(\.state) == [.downloading, .downloading, .paused, .waiting])
        #expect(status.books.map(\.fraction) == [0.42, 0.3, 0.5, 0])
        #expect(status.books.allSatisfy { $0.bytes == 3_200_000_000 })
        #expect(status.books.allSatisfy { $0.offWiFi == nil }, "nothing was said of Wi-Fi")
        #expect(status.usedBytes == 0)
    }

    @Test("a waiting book says whether the Watch is off Wi-Fi, and no other book says anything of it")
    func offWiFi() throws {
        let downloads = [
            Self.download("d", .waiting),
            Self.download("a", .downloading(fraction: 0.42, writtenBytes: 1, totalBytes: 2)),
        ]
        let off = WatchStatusReport.status(signedIn: true, shelf: Self.shelf(), downloads: downloads, isOnWiFi: false)
        #expect(off.books.map(\.offWiFi) == [nil, nil, nil, true])
        let on = WatchStatusReport.status(signedIn: true, shelf: Self.shelf(), downloads: downloads, isOnWiFi: true)
        #expect(on.books.first { $0.id == "d" }?.offWiFi == false)
        // On the wire only beside the waiting book.
        let wire = try crossed(StatusReply(status: off).propertyList)
        let books = try #require((wire["status"] as? [String: Any])?["books"] as? [[String: Any]])
        #expect(books.filter { $0["offWiFi"] != nil }.compactMap { $0["id"] as? String } == ["d"])
        #expect(try StatusReply(propertyList: wire).status == off)
    }

    /// A Watch woken in the background builds its status before the network
    /// has said where it is. The book the wake has just begun was told to the
    /// iPhone as downloading, and the Watch as on Wi-Fi.
    @Test("before the Watch knows whether it is on Wi-Fi, a book just begun is waiting, with no word of why")
    func wiFiNotYetKnown() throws {
        let unknown = DownloadPresentation.Conditions(isOnWiFi: nil, isCharging: false, idle: nil)
        let begun = try #require(DownloadPresentation.make(
            state: .queued, isOnWatch: false, expectedBytes: 3_200_000_000, conditions: unknown))
        let status = WatchStatusReport.status(
            signedIn: true, shelf: WatchShelf(), downloads: [Self.download("a", begun)], isOnWiFi: nil)
        #expect(status.books.map(\.state) == [.waiting])
        #expect(status.books.map(\.offWiFi) == [nil])
        let wire = try crossed(StatusReply(status: status).propertyList)
        let books = try #require((wire["status"] as? [String: Any])?["books"] as? [[String: Any]])
        #expect(books.allSatisfy { $0["offWiFi"] == nil })
    }

    /// The owner's rule: a wanted book that cannot arrive without the wearer
    /// is reported, as needing attention, and with no word of why.
    @Test("a book there is no room for, or whose download failed, needs attention")
    func needsAttention() {
        let status = WatchStatusReport.status(signedIn: true, shelf: Self.shelf(), downloads: [
            Self.download("book-dracula", .notEnoughRoom(needed: 3_200_000_000, free: 310_000_000)),
            Self.download("book-kim", .failed("The server returned 500.")),
        ])
        let stalled = status.books.filter { $0.state == .needsAttention }
        #expect(stalled.map(\.id) == ["book-dracula", "book-kim"])
        #expect(stalled.allSatisfy { $0.fraction == 0 })
        #expect(WatchBookStatus.State.needsAttention.rawValue == "needsAttention")
    }

    /// Apple's rule for the free-space reading: shown on the device it was
    /// read on, and sent nowhere. Checked on the bytes that would travel.
    @Test("neither the room that is free nor anything derived from it is ever sent")
    func noFreeSpaceOnTheWire() throws {
        let status = WatchStatusReport.status(signedIn: true, shelf: Self.shelf(), downloads: [
            Self.download("book-dracula", .notEnoughRoom(needed: 3_200_000_000, free: 310_123_456)),
        ])
        #expect(status.freeBytes == nil)

        let context = WatchContextAssembly(status: status, settings: WatchSettings()).context
        for payload in [context.propertyList, StatusReply(status: status).propertyList] {
            let wire = try crossed(payload)
            let text = String(describing: wire)
            #expect(!text.contains("freeBytes"))
            // The figure the Watch read, in any form.
            #expect(!text.contains("310123456"))
            #expect(!text.lowercased().contains("room"))
            let books = try #require((wire["status"] as? [String: Any])?["books"] as? [[String: Any]])
            let stalled = try #require(books.first { $0["id"] as? String == "book-dracula" })
            #expect(Set(stalled.keys) == ["id", "title", "bytes", "state", "fraction"])
            #expect(stalled["state"] as? String == "needsAttention")
        }
    }

    /// What lets the iPhone tell a book the Watch let go from one it has
    /// yet to hear of. Nothing said where nothing has been acted on.
    @Test("the status says how far the iPhone's set has been acted on, and it crosses the link")
    func acted() throws {
        #expect(WatchStatusReport.status(signedIn: true, shelf: Self.shelf(), downloads: []).acted == nil)
        let acted = WatchStatus.ActedOn(revision: 7, books: ["book-time-machine", "book-dracula"])
        let status = WatchStatusReport.status(signedIn: true, shelf: Self.shelf(), downloads: [], acted: acted)
        #expect(status.acted == acted)
        #expect(try StatusReply(propertyList: crossed(StatusReply(status: status).propertyList)).status.acted == acted)
        // One that cannot be read costs nothing else.
        var wire = StatusReply(status: status).propertyList
        var fields = try #require(wire["status"] as? [String: Any])
        fields["acted"] = ["books": ["book-dracula"]]
        wire["status"] = fields
        let read = try StatusReply(propertyList: wire).status
        #expect(read.acted == nil)
        #expect(read.books == status.books)
    }

    @Test("a download of a book already on the Watch is not listed twice")
    func notTwice() {
        let status = WatchStatusReport.status(signedIn: false, shelf: Self.shelf(), downloads: [
            Self.download("book-alice", .readyOffline),
            Self.download("book-time-machine", .downloading(fraction: 0.1, writtenBytes: 1, totalBytes: 10)),
            Self.download("book-kim", .readyOffline),
        ])
        #expect(status.books.map(\.id) == ["book-alice", "book-time-machine"])
        #expect(status.books.allSatisfy { $0.state == .onWatch })
        #expect(!status.signedIn)
    }

    // MARK: - The fixture

    /// A status with a book that needs attention, as a 1.11.0 build writes
    /// it: no free-space key at all.
    @Test("a status holding a book that needs attention still reads as it was written")
    func needsAttentionFixture() throws {
        let fixture = try WatchLinkFixtureTests.fixture("status-needs-attention")
        let reply = try StatusReply(propertyList: fixture)
        #expect(reply.status.books.map(\.state) == [.onWatch, .needsAttention])
        #expect(reply.status.books.last?.id == "book-dracula")
        #expect(reply.status.freeBytes == nil)
        #expect(reply.status.usedBytes == 640_000_000)

        // And it is what this build writes for the same status.
        var shelf = WatchShelf()
        shelf.add(id: "book-time-machine", title: "The Time Machine", author: nil, duration: nil, bytes: 640_000_000, at: hour(1))
        let written = StatusReply(status: WatchStatusReport.status(signedIn: true, shelf: shelf, downloads: [
            WatchStatusReport.Download(
                id: "book-dracula", title: "Dracula", bytes: 3_200_000_000,
                presentation: .notEnoughRoom(needed: 3_200_000_000, free: 1)),
        ]))
        #expect(written == reply)
        #expect(try StatusReply(propertyList: crossed(written.propertyList)) == reply)
    }

    /// The state type is open, which is what makes the new name safe to
    /// send: a reader that has no constant for it keeps the book.
    @Test("a reader that does not know the state still lists the book")
    func unknownStateIsKept() throws {
        var fixture = try WatchLinkFixtureTests.fixture("status-needs-attention")
        var status = try #require(fixture["status"] as? [String: Any])
        var books = try #require(status["books"] as? [[String: Any]])
        books[1]["state"] = "somethingLater"
        status["books"] = books
        fixture["status"] = status
        let reply = try StatusReply(propertyList: fixture)
        #expect(reply.status.books.count == 2)
        #expect(reply.status.books[1].state == WatchBookStatus.State(rawValue: "somethingLater"))
    }

    // MARK: - The context

    @Test("the context carries the status, the settings, and what the player gave it")
    func assembly() {
        var assembly = WatchContextAssembly()
        #expect(assembly.context == WatchContext(status: WatchStatus(signedIn: false)))

        let status = WatchStatusReport.status(signedIn: true, shelf: Self.shelf(), downloads: [])
        let listen = LastListen(bookID: "book-alice", bookTime: 120, timestamp: 1_796_500_000_123)
        assembly.status = status
        assembly.settings = WatchSettings()
        assembly.lastListen = listen
        assembly.writes = PositionWrites(["book-alice": 1_796_500_000_123])
        #expect(assembly.context == WatchContext(
            status: status, settings: WatchSettings(), lastListen: listen,
            writes: PositionWrites(["book-alice": 1_796_500_000_123])))
    }

    @Test("the context names the newest positions only, however many books have been listened to")
    func boundedWrites() {
        var timestamps: [String: Double] = [:]
        for index in 0 ..< 100 { timestamps["book-\(index)"] = Double(1_000 + index) }
        let assembly = WatchContextAssembly(writes: PositionWrites(timestamps))
        let kept = assembly.context.writes.timestamps
        #expect(kept.count == WatchContextAssembly.maxWrites)
        // The newest thirty-two: 68 to 99.
        #expect(kept.values.min() == 1_068)
        #expect(kept["book-99"] == 1_099)
        // Fewer than the limit are all kept.
        let few = WatchContextAssembly(writes: PositionWrites(["a": 1, "b": 2]))
        #expect(few.context.writes.timestamps.count == 2)
    }
}

@Suite("Which screen the Watch opens on")
struct WatchScreensTests {
    typealias Phase = CredentialHandshake.Phase

    static let account = WatchAccount(server: "https://library.example.com", user: "reader", origin: .phone, epoch: 1)

    @Test("with a book on the Watch it opens on home, whatever the sign-in", arguments: [
        Phase.signedIn(WatchScreensTests.account), .asking, .signInOnPhone, .sessionEnded, .signedOut,
    ])
    func homeWhenThereAreBooks(_ phase: Phase) {
        #expect(WatchRootScreen.resolve(phase: phase, hasBooks: true, noticeRead: false) == .home)
        #expect(WatchRootScreen.resolve(phase: phase, hasBooks: true, noticeRead: true) == .home)
    }

    @Test("with no book it opens on what the sign-in has to say")
    func withoutBooks() {
        func screen(_ phase: Phase, read: Bool = false) -> WatchRootScreen {
            WatchRootScreen.resolve(phase: phase, hasBooks: false, noticeRead: read)
        }
        #expect(screen(.signedIn(Self.account)) == .noBooks(user: "reader"))
        #expect(screen(.asking) == .connecting)
        #expect(screen(.signInOnPhone) == .signInOnPhone)
        #expect(screen(.signedOut) == .signedOut)
        #expect(screen(.signedOut, read: true) == .signedOut)
        #expect(screen(.sessionEnded) == .sessionEnded)
        // OK on "Library session ended" leads to the way back in.
        #expect(screen(.sessionEnded, read: true) == .signInOnPhone)
    }

    @Test("over the home screen, the news is shown once and then not again")
    func notice() {
        func notice(_ phase: Phase, books: Bool = true, read: Bool = false) -> WatchNotice? {
            WatchNotice.resolve(phase: phase, hasBooks: books, noticeRead: read)
        }
        #expect(notice(.sessionEnded) == .sessionEnded)
        #expect(notice(.signedOut) == .signedOut)
        #expect(notice(.sessionEnded, read: true) == nil)
        #expect(notice(.signedOut, read: true) == nil)
        // With no books the same words are the first screen, not laid over it.
        #expect(notice(.sessionEnded, books: false) == nil)
        #expect(notice(.signedOut, books: false) == nil)
        for phase in [Phase.signedIn(Self.account), .asking, .signInOnPhone] {
            #expect(notice(phase) == nil)
        }
    }

    @Test("Get books opens the Library when signed in, and the way to sign in when not")
    func getBooks() {
        #expect(WatchGetBooksDestination.resolve(phase: .signedIn(Self.account)) == .library)
        #expect(WatchGetBooksDestination.resolve(phase: .signedOut) == .signedOut)
        for phase in [Phase.asking, .signInOnPhone, .sessionEnded] {
            #expect(WatchGetBooksDestination.resolve(phase: phase) == .signInOnPhone)
        }
    }

    // MARK: - Home

    @Test("the hero is the book last used, with its chapter and what is left")
    func hero() {
        var shelf = WatchShelf()
        shelf.add(id: "dracula", title: "Dracula", author: nil, duration: 55_000, bytes: 1, at: hour(1))
        shelf.add(id: "alice", title: "Alice", author: nil, duration: 9 * 3600 + 5 * 60, bytes: 1, at: hour(2))
        shelf.add(id: "emma", title: "Emma", author: nil, duration: 14 * 3600 + 22 * 60, bytes: 1, at: hour(3))
        shelf.opened("dracula", at: hour(10))
        shelf.setPlace(
            WatchShelf.Place(
                bookTime: 55_000 - (4 * 3600 + 12 * 60), total: 55_000, chapterTitle: "The Ferry at Dusk",
                chapterNumber: 12, timestamp: 1),
            for: "dracula")
        shelf.setPlace(WatchShelf.Place(bookTime: 600, total: 600 + 9 * 3600 + 5 * 60, timestamp: 1), for: "alice")

        let home = WatchHomeContent(shelf: shelf)
        #expect(home.hero == .init(
            id: "dracula", title: "Dracula", chapterTitle: "The Ferry at Dusk", detail: "Ch 12 · 4h 12m left",
            actionTitle: "Resume"))
        // The rest, the one last used first: a started book says what is
        // left, one not started its length.
        #expect(home.rows == [
            .init(id: "emma", title: "Emma", detail: "14h 22m"),
            .init(id: "alice", title: "Alice", detail: "9h 05m left"),
        ])
    }

    @Test("a book not yet started offers Listen, with its length")
    func heroNotStarted() {
        var shelf = WatchShelf()
        shelf.add(id: "emma", title: "Emma", author: nil, duration: 14 * 3600 + 22 * 60, bytes: 1, at: hour(3))
        let home = WatchHomeContent(shelf: shelf)
        #expect(home.hero == .init(id: "emma", title: "Emma", chapterTitle: nil, detail: "14h 22m", actionTitle: "Listen"))
        #expect(home.rows.isEmpty)
    }

    @Test("with nothing on the Watch there is no hero and no list")
    func emptyHome() {
        var shelf = WatchShelf()
        shelf.add(id: "emma", title: "Emma", author: nil, duration: nil, bytes: 1, at: hour(3))
        shelf.removed("emma")
        let home = WatchHomeContent(shelf: shelf)
        #expect(home.hero == nil)
        #expect(home.rows.isEmpty)
    }
}

@Suite("The Watch's copy of its settings")
@MainActor
struct WatchSettingsStoreTests {
    static func defaults() throws -> (UserDefaults, String) {
        let suite = "watch-settings-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    @Test("a change on the Watch is stamped as the Watch's, kept, and announced")
    func change() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_796_400_000)
        let store = WatchSettingsStore(defaults: defaults, now: { now })
        #expect(store.settings == WatchSettings())
        var announced = 0
        store.onChange = { announced += 1 }

        store.set(\.playbackSpeed, to: 1.5)
        store.set(\.clearFinished, to: false)
        store.set(\.keepAtMostBytes, to: 4_000_000_000)
        store.set(\.speakerPolicy, to: .never)
        store.set(\.doubleTap, to: .bookmark)
        #expect(announced == 5)
        #expect(store.settings.playbackSpeed.value == 1.5)
        #expect(store.settings.playbackSpeed.origin == .watch)
        #expect(store.settings.playbackSpeed.modifiedAt == 1_796_400_000_000)
        #expect(store.settings.speakerPolicy.value == .never)

        // Setting a value to what it is changes nothing and announces nothing.
        store.set(\.playbackSpeed, to: 1.5)
        #expect(announced == 5)

        // And the next launch finds it all.
        let relaunched = WatchSettingsStore(defaults: defaults)
        #expect(relaunched.settings == store.settings)
    }

    @Test("the iPhone's newer change is taken in, and not sent back")
    func receiveNewer() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WatchSettingsStore(defaults: defaults, now: { Date(timeIntervalSince1970: 1_796_400_000) })
        var announced = 0
        store.onChange = { announced += 1 }

        var theirs = WatchSettings()
        theirs.set(\.keepCurrentBook, to: true, at: Date(timeIntervalSince1970: 1_796_400_100), on: .phone)
        #expect(store.receive(theirs) == false)
        #expect(store.settings.keepCurrentBook.value)
        #expect(announced == 1)
        #expect(WatchSettingsStore(defaults: defaults).settings == theirs)

        // The same copy again is nothing new.
        #expect(store.receive(theirs) == false)
        #expect(announced == 1)
    }

    @Test("when the Watch holds something the iPhone's copy lacks, the iPhone is sent it")
    func receiveOlder() throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WatchSettingsStore(defaults: defaults, now: { Date(timeIntervalSince1970: 1_796_400_200) })
        store.set(\.playbackSpeed, to: 2.0)

        var theirs = WatchSettings()
        theirs.set(\.clearFinished, to: false, at: Date(timeIntervalSince1970: 1_796_400_100), on: .phone)
        // Each side has a change the other has not seen: neither is lost.
        #expect(store.receive(theirs) == true)
        #expect(store.settings.playbackSpeed.value == 2.0)
        #expect(store.settings.clearFinished.value == false)
    }
}

@Suite("The link, as the Watch app sees it")
@MainActor
struct WatchPhoneLinkingTests {
    /// A link whose iPhone answers with whatever it was given to say.
    final class Answering: WatchPhoneLinking {
        var answer: [String: Any]
        var sent: [WatchRequest] = []
        init(answer: [String: Any]) { self.answer = answer }
        var isPhoneReachable: Bool { true }
        func send(_ request: WatchRequest) async throws -> [String: Any] {
            sent.append(request)
            return answer
        }
        func queue(_: WatchTransfer) {}
        func publish(_: WatchContext) {}
    }

    @Test("an answer is read as the reply it should be")
    func typedReply() async throws {
        let grant = AuthGrant(server: "https://library.example.com", token: "sample-token-7f3a9c", user: "reader")
        let link = Answering(answer: AuthReply.grant(grant).propertyList)
        let reply = try await link.send(.authRequest, expecting: AuthReply.self)
        #expect(reply == .grant(grant))
        #expect(link.sent == [.authRequest])

        link.answer = HandoffReply.ready.propertyList
        #expect(try await link.send(.authRequest, expecting: HandoffReply.self) == .ready)
    }

    @Test("an answer that is not that reply is an error, not a sign-in")
    func wrongReply() async {
        let link = Answering(answer: HandoffReply.playing.propertyList)
        await #expect(throws: WatchLinkError.self) {
            _ = try await link.send(.authRequest, expecting: AuthReply.self)
        }
    }

    /// What an iPhone that could not read the question sends back, at once.
    @Test("an empty answer is no answer: neither a sign-in nor the news that there is none")
    func emptyReply() async {
        let link = Answering(answer: [:])
        await #expect(throws: WatchLinkError.self) {
            _ = try await link.send(.authRequest, expecting: AuthReply.self)
        }
    }

    @Test("a Watch with no link reaches nobody, and keeps what it would have said")
    func unlinked() async {
        let link = UnlinkedPhone()
        #expect(!link.isPhoneReachable)
        await #expect(throws: WatchLinkFailure.unavailable) {
            _ = try await link.send(.authRequest)
        }
        let context = WatchContext(status: WatchStatus(signedIn: true))
        link.publish(context)
        #expect(link.published == context)
        let handoff = Handoff(bookID: "book-alice", bookTime: 12, timestamp: 1)
        link.queue(.handoffReady(handoff))
        #expect(link.queued == [.handoffReady(handoff)])
    }
}

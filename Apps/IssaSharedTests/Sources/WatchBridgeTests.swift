import Foundation
import IssaWatchCore
import Testing

@testable import IssaCore
@testable import IssaPlayback
@testable import IssaReader_iOS

extension WidgetStorage {
    /// The iPhone's side of the Apple Watch link, against a real `AppModel`.
    ///
    /// `IssaWatchCoreTests` plays every exchange through a stand-in for the
    /// app. These are the same exchanges with the app itself on the end of
    /// them: a reader signed in against `LifecycleServer`, a `WatchCompanion`
    /// over an in-memory link, and the Watch's messages handed to the bridge
    /// as WatchConnectivity would hand them.
    ///
    /// Nested here, and serialised, because several sign out or switch
    /// account, which clears the widget's store, and each writes its server's
    /// account key into `UserDefaults.standard`.
    @Suite("The iPhone's side of the Apple Watch link", .serialized)
    @MainActor
    struct WatchBridgeTests {
        @MainActor
        struct Fixture {
            let app: AppModel
            let server: URL
            let transport: InMemoryWatchTransport
            let storage: InMemoryWatchStorage
            let companion: WatchCompanion
            let settings: PlaybackSettings
            let directory: URL
            let suite: String

            var bridge: PhoneBridge { companion.bridge }

            func ask(_ request: WatchRequest) async -> [String: Any]? {
                await bridge.received(message: request.propertyList)
            }

            func tearDown() {
                app.stopListening(nowPlaying: nil)
                LifecycleServer.forget(server)
                UserDefaults.standard.removeObject(forKey: "issa.account.\(server.absoluteString)")
                UserDefaults().removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: directory)
            }
        }

        /// A read-along of a given size, as the library lists one.
        static func readalong(_ title: String, uuid: String, bytes: Int64? = nil, position: Double? = nil) -> Book {
            var edition: [String: Any] = ["uuid": "r", "filepath": "r.epub", "identifiers": []]
            if let bytes { edition["fileSize"] = bytes }
            var json: [String: Any] = [
                "uuid": uuid, "title": title,
                "authors": [], "narrators": [], "creators": [], "collections": [],
                "identifiers": [], "tags": [], "series": [],
                "ebook": ["uuid": "e", "filepath": "e.epub", "identifiers": []],
                "readaloud": edition,
            ]
            if let position {
                json["position"] = [
                    "locator": [
                        "href": "Audio/00012.mp4", "type": "audio/mp4",
                        "locations": ["totalProgression": 0.5, "progression": 0.5],
                    ],
                    "timestamp": position,
                ]
            }
            return try! JSONDecoder().decode(Book.self, from: JSONSerialization.data(withJSONObject: json))
        }

        static let third = "33333333-3333-4333-8333-333333333333"
        /// When the Watch last wrote, in milliseconds, and twelve minutes on.
        static let stamp: Double = 1_796_500_000_000
        static let twelveMinutesOn = Date(timeIntervalSince1970: stamp / 1000 + 12 * 60)

        /// Reader A, signed in on a server of the test's own, with three
        /// read-along books and a Watch with the app found.
        static func signedIn() async throws -> Fixture {
            let server = LifecycleServer.make("watch-bridge")
            UserDefaults.standard.set("reader-A", forKey: "issa.account.\(server.absoluteString)")
            let app = AppModel(keychain: LifecycleTokens(), notificationCentre: NotificationCenter())
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "watch-bridge-\(UUID().uuidString)", directoryHint: .isDirectory)
            app.useStore(try LibraryStore(serverKey: server.absoluteString, directory: directory))
            let session = LifecycleServer.session(on: server, storing: "token-A")
            await session.restore()
            app.session = session
            app.serverAddress = server.absoluteString
            app.books = [
                readalong("First", uuid: LifecycleServer.first, bytes: 640_000_000, position: stamp),
                readalong("Second", uuid: LifecycleServer.second, bytes: 3_200_000_000),
                readalong("Third", uuid: third),
                SharedFixtures.book("Text only", uuid: "text-only"),
            ]
            app.rebuildDerived()
            app.phase = .ready

            let suite = "watch-bridge.\(UUID().uuidString)"
            let transport = InMemoryWatchTransport()
            let storage = InMemoryWatchStorage()
            let settings = PlaybackSettings(suiteName: suite)
            let companion = WatchCompanion(
                app: app, settings: settings, nowPlaying: NowPlayingController(),
                transport: transport, storage: storage)
            companion.settleLimit = .milliseconds(300)
            companion.refreshLimit = .seconds(5)
            companion.now = { twelveMinutesOn }
            companion.start()
            let fixture = Fixture(
                app: app, server: server, transport: transport, storage: storage, companion: companion,
                settings: settings, directory: directory, suite: suite)
            try #require(transport.contexts.last?.auth.state == .signedIn)
            return fixture
        }

        /// What the Watch says is on it: the three books, in three states.
        static var watchContext: WatchContext {
            WatchContext(
                status: WatchStatus(
                    signedIn: true,
                    books: [
                        WatchBookStatus(id: LifecycleServer.first, title: "First", bytes: 640_000_000, state: .onWatch, fraction: 1),
                        WatchBookStatus(id: LifecycleServer.second, title: "Second", bytes: 3_200_000_000, state: .downloading, fraction: 0.4),
                        WatchBookStatus(id: third, title: "Third", bytes: 210_000_000, state: .onWatch, fraction: 1),
                    ],
                    usedBytes: 850_000_000),
                lastListen: LastListen(bookID: LifecycleServer.first, bookTime: 5 * 3600 + 2 * 60, timestamp: stamp),
                writes: PositionWrites([LifecycleServer.first: stamp]))
        }

        /// Every string in everything the iPhone sent or kept.
        static func texts(in value: Any) -> [String] {
            if let dictionary = value as? [String: Any] { return dictionary.flatMap { [$0.key] + texts(in: $0.value) } }
            if let array = value as? [Any] { return array.flatMap(texts(in:)) }
            if let string = value as? String { return [string] }
            return []
        }

        static func resting(_ fixture: Fixture) -> [String] {
            let sent: [[String: Any]] = fixture.transport.contexts.map(\.propertyList)
                + fixture.transport.commands.map(\.propertyList)
            return texts(in: sent) + texts(in: fixture.storage.kept ?? [:])
        }

        // MARK: - The sign-in

        @Test("signed in, the Watch's request is granted the address, the token and nothing at rest")
        func signInIsGranted() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            let auth = try #require(fixture.transport.contexts.last?.auth)
            #expect(auth == AuthStatus(epoch: auth.epoch, state: .signedIn, server: fixture.server.absoluteString))
            // Begun from the clock and not from one: an app installed again
            // must not say an epoch the Watch has heard before.
            let now = Int(Date().timeIntervalSinceReferenceDate)
            #expect((now - 600 ... now).contains(auth.epoch))

            let answer = try #require(await fixture.ask(.authRequest))
            #expect(try AuthReply(propertyList: answer)
                == .grant(AuthGrant(server: fixture.server.absoluteString, token: "token-A")))
            // In the reply, and in nothing the system or the app writes down.
            #expect(!Self.resting(fixture).contains { $0.contains("token-A") })
            #expect(!Self.resting(fixture).contains { $0.lowercased().contains("token") })
        }

        @Test("signing out on the iPhone moves the epoch at once, and the Watch is then refused")
        func signOutIsToldAtOnce() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            _ = await fixture.ask(.authRequest)
            let signedIn = try #require(fixture.transport.contexts.last?.auth.epoch)

            await fixture.app.signOut(keepDownloads: true)
            let told = await waitUntil { fixture.transport.contexts.last?.auth.state == .signedOut }
            try #require(told, "the Watch was never told of the sign-out")
            let auth = try #require(fixture.transport.contexts.last?.auth)
            #expect(auth == AuthStatus(epoch: auth.epoch, state: .signedOut))
            #expect(auth.epoch > signedIn)
            #expect(fixture.transport.contexts.last?.desired == nil)

            let answer = try #require(await fixture.ask(.authRequest))
            #expect(try AuthReply(propertyList: answer) == .notSignedIn(lastServer: fixture.server.absoluteString))
            #expect(!Self.resting(fixture).contains { $0.contains("token-A") })
        }

        @Test("another account on the same library is a new epoch, and the grant is then its token")
        func accountSwitchIsANewEpoch() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            fixture.companion.keep(Self.third, onWatch: true)
            #expect(fixture.transport.contexts.last?.desired?.books == [Self.third])
            let first = try #require(fixture.transport.contexts.last?.auth.epoch)

            await fixture.app.adopt(token: "token-B")
            let told = await waitUntil { (fixture.transport.contexts.last?.auth.epoch ?? 0) > first }
            try #require(told, "the Watch was never told of the new account")
            let context = try #require(fixture.transport.contexts.last)
            #expect(context.auth.state == .signedIn)
            // The switches were the other reader's.
            #expect(context.desired?.books == [])

            let answer = try #require(await fixture.ask(.authRequest))
            guard case let .grant(grant) = try AuthReply(propertyList: answer) else {
                Issue.record("signed in as B, and refused")
                return
            }
            #expect(grant.token == "token-B")
        }

        @Test("what the app's state says of its sign-in")
        func signInMapping() {
            let server = URL(string: "https://library.example.com")!
            let user = User(id: "reader-A", name: "Ada", username: "ada")
            func signIn(_ phase: AppModel.Phase, _ session: Session.State?, connecting: Bool = false) -> PhoneSignIn {
                WatchCompanion.signIn(
                    phase: phase, session: session, server: server, storedAccount: "kept",
                    lastServer: "library.example.com", isConnecting: connecting)
            }
            let address = server.absoluteString
            #expect(signIn(.launching, nil) == .unsettled)
            #expect(signIn(.signingIn, .signingIn) == .unsettled)
            #expect(signIn(.ready, nil) == .unsettled)
            #expect(signIn(.ready, .signedIn(user)) == .signedIn(server: address, accountID: "reader-A", user: "Ada"))
            // A launch away from the network: the kept shelf, the kept token,
            // and the account it was last signed in as.
            #expect(signIn(.ready, .failed("offline")) == .signedIn(server: address, accountID: "kept", user: nil))
            #expect(signIn(.ready, .signingIn) == .signedIn(server: address, accountID: "kept", user: nil))
            // The moment a sign-out has let go of the token, before the
            // library has left the screen.
            #expect(signIn(.ready, .signedOut) == .signedOut(lastServer: "library.example.com"))
            #expect(signIn(.ready, .expired) == .signedOut(lastServer: "library.example.com"))
            #expect(signIn(.expired, .expired) == .signedOut(lastServer: "library.example.com"))
            #expect(signIn(.chooseServer, nil) == .signedOut(lastServer: "library.example.com"))
            #expect(WatchCompanion.signIn(
                phase: .chooseServer, session: nil, server: nil, storedAccount: nil, lastServer: "",
                isConnecting: false) == .signedOut(lastServer: nil))
            // A name that is there but empty is no name.
            let unnamed = User(id: "reader-A", name: "", username: "ada")
            #expect(signIn(.ready, .signedIn(unnamed)).user == "ada")
        }

        /// Every launch with a kept shelf puts the library on screen before
        /// the session's stored token has been looked at, and a session that
        /// new says signed out. Read as a sign-out, that told the Watch so
        /// and moved the epoch twice on every launch, and threw away what the
        /// Watch had said of listening on it: found by the layout sweep, as a
        /// Reading tab with no line and no card.
        @Test("a launch with a kept shelf is not a sign-out, though its new session says signed out for a moment")
        func aLaunchIsNotASignOut() async throws {
            let server = URL(string: "https://library.example.com")!
            func during(_ session: Session.State) -> PhoneSignIn {
                WatchCompanion.signIn(
                    phase: .ready, session: session, server: server, storedAccount: "kept",
                    lastServer: server.absoluteString, isConnecting: true)
            }
            #expect(during(.signedOut) == .unsettled)
            #expect(during(.expired) == .unsettled)
            // Once the stored token is being asked about, it is a sign-in.
            #expect(during(.signingIn).state == .signedIn)

            // And through the bridge: the moment passes, and nothing was told
            // the Watch, nor forgotten.
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            fixture.bridge.received(context: Self.watchContext.propertyList)
            let told = fixture.transport.contexts.count
            let epoch = fixture.bridge.state.auth.epoch
            fixture.bridge.signInChanged(during(.signedOut))
            fixture.bridge.signInChanged(fixture.companion.currentSignIn)
            #expect(fixture.transport.contexts.count == told)
            #expect(fixture.bridge.state.auth.epoch == epoch)
            #expect(fixture.bridge.state.listening.last?.bookID == LifecycleServer.first)
        }

        /// What the Watch makes of the answer to its request, as its app
        /// does: the empty reply the transport sends for none cannot be read,
        /// and is no answer.
        static func watchReads(_ answer: [String: Any]?) -> CredentialHandshake.Event {
            guard let reply = try? AuthReply(propertyList: answer ?? [:]) else { return .phoneUnreachable }
            return .phoneAnswered(reply)
        }

        /// A Watch signed in with this iPhone's own token.
        static func followingWatch(_ fixture: Fixture) async throws -> CredentialHandshake {
            var watch = CredentialHandshake()
            _ = watch.handle(.launched)
            _ = watch.handle(.phoneSaid(try #require(fixture.transport.contexts.last).auth))
            _ = watch.handle(watchReads(await fixture.ask(.authRequest)))
            try #require(watch.account?.origin == .phone)
            return watch
        }

        /// "Not signed in", given by a launch that had not worked out its
        /// sign-in in time, had a Watch holding this iPhone's token forget it.
        @Test("a request that arrives while the app is still launching waits, and then gives up with no answer")
        func aLaunchThatNeverSettles() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            var watch = try await Self.followingWatch(fixture)
            let account = try #require(watch.account)
            let told = fixture.transport.contexts.count

            fixture.app.phase = .launching
            let answer = await fixture.ask(.authRequest)
            #expect(answer == nil, "a launch that had not settled answered")
            #expect(watch.handle(Self.watchReads(answer)) == [])
            #expect(watch.account == account)
            #expect(fixture.transport.contexts.count == told)
            // Settled a moment later, it is granted.
            let app = fixture.app
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100))
                app.phase = .ready
            }
            app.phase = .launching
            let later = try #require(await fixture.ask(.authRequest))
            guard case .grant = try AuthReply(propertyList: later) else {
                Issue.record("a launch that settled in time was refused")
                return
            }
        }

        /// Preferences before the iPhone's first unlock after a restart:
        /// there, and read as nothing.
        @MainActor
        final class LockedStorage: PhoneBridgeStorage {
            private(set) var kept: [String: Any]?
            private(set) var saves = 0
            var isUnreadable = true

            init(kept: [String: Any]?) { self.kept = kept }

            func load() -> [String: Any]? { isUnreadable ? nil : kept }

            func save(_ state: [String: Any]) {
                kept = state
                saves += 1
            }
        }

        /// The Watch's message may launch the app before the iPhone has been
        /// unlocked since it restarted. Nothing kept can be read: `AppModel`
        /// finds no library and lands on the server form, which the Watch
        /// was told was a sign-out, and forgot the iPhone's token.
        @Test("a launch before the first unlock is no sign-out, and unlocked it says what it had kept")
        func aLaunchBeforeTheFirstUnlock() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            var watch = try await Self.followingWatch(fixture)
            let account = try #require(watch.account)
            let auth = try #require(fixture.transport.contexts.last?.auth)

            // What the blind launch concludes, over the record it cannot read.
            let app = AppModel(keychain: LifecycleTokens(), notificationCentre: NotificationCenter())
            app.serverAddress = ""
            app.phase = .chooseServer
            let transport = InMemoryWatchTransport()
            let storage = LockedStorage(kept: fixture.storage.kept)
            let companion = WatchCompanion(
                app: app, settings: PlaybackSettings(suiteName: fixture.suite), nowPlaying: NowPlayingController(),
                transport: transport, storage: storage)
            companion.settleLimit = .milliseconds(300)
            companion.isProtectedDataAvailable = { false }
            companion.start()
            #expect(companion.currentSignIn.state == .signedOut)

            let answer = await companion.bridge.received(message: WatchRequest.authRequest.propertyList)
            #expect(answer == nil, "a launch that could read nothing answered")
            #expect(watch.handle(Self.watchReads(answer)) == [])
            #expect(watch.account == account)
            #expect(transport.contexts.isEmpty)
            #expect(storage.saves == 0)

            // Unlocked: the record is read, and said as any launch says it.
            // The app, which does not look again, is still no sign-out.
            storage.isUnreadable = false
            companion.protectedDataBecameAvailable()
            #expect(transport.contexts.last?.auth == auth)
            #expect(watch.handle(.phoneSaid(try #require(transport.contexts.last).auth)) == [])
            #expect(await companion.bridge.received(message: WatchRequest.authRequest.propertyList) == nil)
            #expect(companion.bridge.state.auth.status == auth)
        }

        // MARK: - The Settings row, and the switch on a book's screen

        @Test("the Watch's row and switches show only for a paired Watch with the app, and never on an iPad")
        func visibility() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            let book = try #require(fixture.app.bookByUUID[LifecycleServer.first])
            #expect(fixture.companion.isWatchFound)
            #expect(fixture.companion.keepRow(for: book) != nil)

            let states: [(WatchPresence, Bool)] = [
                (WatchPresence(isSupported: true, isPaired: true, isWatchAppInstalled: false, isReachable: false), false),
                (WatchPresence(isSupported: true, isPaired: false, isWatchAppInstalled: false, isReachable: false), false),
                // An iPad.
                (WatchPresence(isSupported: false, isPaired: false, isWatchAppInstalled: false, isReachable: false), false),
                (WatchPresence(isSupported: true, isPaired: true, isWatchAppInstalled: true, isReachable: false), true),
            ]
            for (presence, shown) in states {
                // As `sessionWatchStateDidChange` would report it.
                fixture.transport.watchBecomes(presence)
                #expect(fixture.companion.isWatchFound == shown)
                #expect((fixture.companion.keepRow(for: book) != nil) == shown)
            }
        }

        @Test("the Watch's row is offered only for a book with a read-along the Watch could play")
        func theSwitchNeedsAReadalong() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            let text = try #require(fixture.app.bookByUUID["text-only"])
            #expect(fixture.companion.keepRow(for: text) == nil)
            // First has a place short of the end, and no status: being read.
            #expect(fixture.companion.addBooks.sections.map(\.title) == ["Currently reading", "All books"])
            #expect(fixture.companion.addBooks.sections.map { $0.rows.map(\.title) } == [["First"], ["Second", "Third"]])
        }

        /// The owner's ask: the book wanted from a long list is the one being
        /// read, so those come first, the most recently read at the top.
        @Test("Add books lists the books being read first, most recently read first, then the rest A to Z")
        func currentlyReadingFirst() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            fixture.app.books = [
                Self.readalong("Anna Karenina", uuid: "book-anna"),
                Self.readalong("Zuleika Dobson", uuid: "book-zuleika", position: Self.stamp - 60_000),
                Self.readalong("Middlemarch", uuid: "book-middlemarch", position: Self.stamp),
                Self.readalong("Bleak House", uuid: "book-bleak"),
                SharedFixtures.book("Text only", uuid: "text-only"),
            ]
            fixture.app.rebuildDerived()
            let page = fixture.companion.addBooks
            #expect(page.sections.map(\.title) == ["Currently reading", "All books"])
            #expect(page.sections[0].rows.map(\.title) == ["Middlemarch", "Zuleika Dobson"])
            #expect(page.sections[1].rows.map(\.title) == ["Anna Karenina", "Bleak House"])
        }

        // MARK: - Add books, and Remove

        /// CLAUDE.md's rule for a per-row action: each of the page's actions
        /// is tried on a middle row and on the last, and the book it reached
        /// is named, by the command sent or the set published. They go by the
        /// row's own book, as the page's buttons, swipe and menu do.
        @Test("Add, the ring's stop and Remove each reach their own row's book, in the middle and at the end")
        func rowActionsReachTheirBook() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            let (fourth, fifth, sixth) = ("book-fourth", "book-fifth", "book-sixth")
            fixture.app.books = [
                Self.readalong("First", uuid: LifecycleServer.first, bytes: 640_000_000, position: Self.stamp),
                Self.readalong("Second", uuid: LifecycleServer.second, bytes: 300_000_000),
                Self.readalong("Third", uuid: Self.third, bytes: 210_000_000),
                Self.readalong("Fourth", uuid: fourth, bytes: 100_000_000),
                Self.readalong("Fifth", uuid: fifth, bytes: 100_000_000),
                Self.readalong("Sixth", uuid: sixth, bytes: 100_000_000),
            ]
            fixture.app.rebuildDerived()
            fixture.bridge.changeSettings { $0.set(\.keepAtMostBytes, to: 8_000_000_000, at: $1, on: .phone) }
            var status = Self.watchContext.status
            status.books[1].bytes = 300_000_000
            status.books.append(WatchBookStatus(
                id: fourth, title: "Fourth", bytes: 100_000_000, state: .onWatch, fraction: 1))
            status.books.append(WatchBookStatus(
                id: sixth, title: "Sixth", bytes: 100_000_000, state: .downloading, fraction: 0.2))
            fixture.bridge.received(context: WatchContext(status: status).propertyList)

            func controls() -> [String: WatchAddBooks.Row.Control] {
                Dictionary(uniqueKeysWithValues: fixture.companion.addBooks.rows.map { ($0.id, $0.control) })
            }
            let rows = fixture.companion.addBooks.rows
            try #require(rows.map(\.title) == ["First", "Fifth", "Fourth", "Second", "Sixth", "Third"])
            let before = controls()
            try #require(before == [
                LifecycleServer.first: .onWatch, fifth: .add, fourth: .onWatch,
                LifecycleServer.second: .downloading(fraction: 0.4), sixth: .downloading(fraction: 0.2),
                Self.third: .onWatch,
            ])

            // Add, on a middle row.
            fixture.companion.keep(rows[1].id, onWatch: true)
            #expect(fixture.transport.contexts.last?.desired?.books == [fifth])
            #expect(controls()[fifth] == .waitingForWatch(isFollowed: true))
            #expect(controls().filter { $0.key != fifth } == before.filter { $0.key != fifth }, "Add moved another row")

            // Remove, from the tick's menu, on a middle row.
            fixture.companion.keep(rows[2].id, onWatch: false)
            #expect(fixture.transport.commands.last == .remove(bookID: fourth, revision: 1))
            #expect(controls()[fourth] == .add)

            // The ring's stop, on a middle row.
            fixture.companion.keep(rows[3].id, onWatch: false)
            #expect(fixture.transport.commands.last == .remove(bookID: LifecycleServer.second, revision: 1))
            #expect(controls()[LifecycleServer.second] == .add)
            #expect(controls()[sixth] == .downloading(fraction: 0.2), "the stop reached another row")

            // Remove, on the last row.
            fixture.companion.keep(rows[5].id, onWatch: false)
            #expect(fixture.transport.commands.last == .remove(bookID: Self.third, revision: 1))
            #expect(controls()[Self.third] == .add)

            // Add, on the last row: wanted again, and the Watch still has it.
            fixture.companion.keep(rows[5].id, onWatch: true)
            #expect(fixture.transport.contexts.last?.desired?.books == [fifth, Self.third])
            #expect(controls()[Self.third] == .onWatch)

            // The ring's stop, on the last row, once the Watch is fetching it.
            status.books[2].state = .downloading
            status.books[2].fraction = 0.5
            fixture.bridge.received(context: WatchContext(status: status).propertyList)
            try #require(controls()[Self.third] == .downloading(fraction: 0.5))
            let last = try #require(fixture.companion.addBooks.rows.last)
            fixture.companion.keep(last.id, onWatch: false)
            let revision = try #require(fixture.transport.contexts.last?.desired?.revision)
            #expect(fixture.transport.commands.last == .remove(bookID: Self.third, revision: revision))
            #expect(fixture.transport.contexts.last?.desired?.books == [fifth])
            #expect(fixture.transport.commands == [
                .remove(bookID: fourth, revision: 1), .remove(bookID: LifecycleServer.second, revision: 1),
                .remove(bookID: Self.third, revision: 1), .remove(bookID: Self.third, revision: revision),
            ])
        }

        @Test("while a page with a book on its way is open, the Watch is asked how it is getting on, and not after")
        func followsTheWatch() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            fixture.companion.statusInterval = .milliseconds(20)
            // Room for the second book, so that it is not held back for its size.
            fixture.bridge.changeSettings { $0.set(\.keepAtMostBytes, to: 8_000_000_000, at: $1, on: .phone) }
            var status = Self.watchContext.status
            status.books[1].fraction = 0.6
            fixture.transport.statusAnswer = status
            // The page asks only while a book on it is on its way: none yet,
            // since the Watch has said nothing.
            #expect(!fixture.companion.addBooks.hasBookInFlight)

            let following = Task { await fixture.companion.followStatus() }
            for _ in 0 ..< 300 where fixture.transport.requests.count < 3 {
                try await Task.sleep(for: .milliseconds(10))
            }
            following.cancel()
            await following.value
            #expect(fixture.transport.requests.count >= 3, "asked once and not again")
            #expect(fixture.transport.requests.allSatisfy { $0 == .statusRequest })
            let second = try #require(fixture.app.bookByUUID[LifecycleServer.second])
            #expect(fixture.companion.keepRow(for: second)?.control == .downloading(fraction: 0.6))
            #expect(fixture.companion.keepRow(for: second)?.status == "3.2 GB · Downloading · 60%")
            #expect(fixture.companion.addBooks.hasBookInFlight)
            // Arrived: the page that drew it asks no more.
            status.books[1].state = .onWatch
            status.books[1].fraction = 1
            fixture.bridge.received(context: WatchContext(status: status).propertyList)
            #expect(!fixture.companion.addBooks.hasBookInFlight)

            let asked = fixture.transport.requests.count
            try await Task.sleep(for: .milliseconds(100))
            #expect(fixture.transport.requests.count == asked, "it went on asking after the page closed")

            // A Watch out of reach is not asked at all.
            fixture.transport.watchBecomes(
                WatchPresence(isSupported: true, isPaired: true, isWatchAppInstalled: true, isReachable: false))
            let away = Task { await fixture.companion.followStatus() }
            try await Task.sleep(for: .milliseconds(100))
            away.cancel()
            await away.value
            #expect(fixture.transport.requests.count == asked)
        }

        @Test("a switch turned on is a new revision naming that book, and off is a command naming it")
        func switches() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            fixture.companion.keep(Self.third, onWatch: true)
            fixture.companion.keep(LifecycleServer.first, onWatch: true)
            #expect(fixture.transport.contexts.last?.desired == DesiredBooks(
                revision: 2, books: [Self.third, LifecycleServer.first],
                added: [Self.third: 1, LifecycleServer.first: 2]))

            fixture.companion.keep(Self.third, onWatch: false)
            #expect(fixture.transport.contexts.last?.desired
                == DesiredBooks(revision: 3, books: [LifecycleServer.first], added: [LifecycleServer.first: 2]))
            // Numbered with the revision that has the book off, so a Watch
            // that hears it after the book was switched back on knows it for
            // the older word.
            #expect(fixture.transport.commands == [.remove(bookID: Self.third, revision: 3)])
        }

        /// CLAUDE.md's rule for a per-row action: tried on a middle row and
        /// on the last, and the book it reached named.
        @Test("Remove on the Watch Settings page names its own row's book, in the middle and at the end")
        func removeNamesItsRow() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            fixture.bridge.received(context: Self.watchContext.propertyList)
            // Room for the second book, so that it is wanted as well as there.
            fixture.bridge.changeSettings { $0.set(\.keepAtMostBytes, to: 8_000_000_000, at: $1, on: .phone) }
            fixture.companion.keep(LifecycleServer.second, onWatch: true)
            try #require(fixture.transport.contexts.last?.desired?.books == [LifecycleServer.second])
            let rows = fixture.companion.settingsPage.books
            try #require(rows.map(\.title) == ["First", "Second", "Third"])

            fixture.bridge.remove(rows[1].id)
            let off = try #require(fixture.transport.contexts.last?.desired?.revision)
            #expect(fixture.transport.commands == [.remove(bookID: LifecycleServer.second, revision: off)])
            #expect(fixture.companion.settingsPage.books.map(\.title) == ["First", "Third"])
            #expect(fixture.transport.contexts.last?.desired?.books == [], "still wanted after Remove")

            // The third was never switched on from here: the Watch fetched it
            // itself, and removing it moves no switch and no revision.
            let last = try #require(fixture.companion.settingsPage.books.last)
            fixture.bridge.remove(last.id)
            #expect(fixture.transport.commands == [
                .remove(bookID: LifecycleServer.second, revision: off), .remove(bookID: Self.third, revision: off),
            ])
            #expect(fixture.companion.settingsPage.books.map(\.title) == ["First"])
        }

        /// The second book is 3.2 GB, and "Keep at most" is 2 GB.
        @Test("a book larger than Keep at most is held, says why, and is asked for once the setting allows")
        func tooLargeToKeep() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            let book = try #require(fixture.app.bookByUUID[LifecycleServer.second])
            fixture.companion.keep(book.uuid, onWatch: true)

            let row = try #require(fixture.companion.keepRow(for: book))
            #expect(row.isOn)
            #expect(row.warning == "Second is 3.2 GB, more than your Keep at most setting (2 GB). "
                + "Raise it in Downloads to keep this book on the Watch.")
            #expect(fixture.transport.contexts.last?.desired?.books == [])

            fixture.bridge.changeSettings { $0.set(\.keepAtMostBytes, to: 4_000_000_000, at: $1, on: .phone) }
            #expect(fixture.transport.contexts.last?.desired?.books == [book.uuid])
            #expect(fixture.companion.keepRow(for: book)?.warning == nil)
        }

        @Test("the page asks a Watch within reach what is on it")
        func statusIsRequested() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            fixture.transport.statusAnswer = Self.watchContext.status
            await fixture.bridge.refreshStatus()
            #expect(fixture.transport.requests == [.statusRequest])
            #expect(fixture.companion.settingsPage.storage == "850 MB of books")
            #expect(fixture.companion.settingsPage.rowValue == "Signed in")
        }

        // MARK: - What the Watch sends

        @Test("a bookmark from the Watch is saved once, and one deleted since is not put back")
        func bookmarkArrivesOnce() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            let bookmark = Annotation(
                id: "6F1B5E0C-0000-4000-8000-000000000015", bookUUID: LifecycleServer.first, kind: .bookmark,
                locator: ReadiumLocator(
                    href: "Audio/00012.mp4", type: "audio/mp4", title: "Chapter 15",
                    locations: .init(progression: 0.25, totalProgression: 0.615)),
                excerpt: "", chapterTitle: "Chapter 15")
            let transfer = WatchTransfer.bookmarkAdd(bookmark).propertyList

            await fixture.bridge.received(transfer: transfer)
            await fixture.bridge.received(transfer: transfer)
            let saved = await waitUntil { await fixture.app.annotations(for: LifecycleServer.first).count == 1 }
            try #require(saved, "the bookmark was never saved")
            let kept = try #require(await fixture.app.annotations(for: LifecycleServer.first).first)
            #expect(kept.id == bookmark.id)
            #expect(kept.kind == .bookmark)
            #expect(kept.chapterTitle == "Chapter 15")
            #expect(kept.locator.isAudioScaled)

            fixture.app.delete(kept)
            let gone = await waitUntil { await fixture.app.annotations(for: LifecycleServer.first).isEmpty }
            try #require(gone)
            await fixture.bridge.received(transfer: transfer)
            try await Task.sleep(for: .milliseconds(200))
            #expect(await fixture.app.annotations(for: LifecycleServer.first).isEmpty,
                    "a second delivery put back a bookmark the reader had deleted")
        }

        @Test("Play on iPhone keeps the Watch's place and calls the listening start, as a car does")
        func handoffStartsListening() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            let handoff = Handoff(
                bookID: LifecycleServer.first, bookTime: 18_120,
                anchor: AudioAnchor(audioHref: "Audio/00012.mp4", offset: 380.25, writtenAt: Self.stamp / 1000),
                timestamp: Self.stamp + 60_000)

            let answer = try #require(await fixture.ask(.handoffPlay(handoff)))
            // The stub server's manifest has nothing in it to play, so the
            // start reaches it and no sound comes: the book is left ready.
            #expect(try HandoffReply(propertyList: answer) == .ready)
            let paths = LifecycleServer.requests(to: fixture.server).map(\.path)
            #expect(paths.contains(LifecycleServer.manifestPath(LifecycleServer.first)),
                    "the listening start was never called")
            #expect(paths.contains(Endpoint.book(LifecycleServer.first)),
                    "the position the Watch wrote was never asked for")
            let anchor = try #require(try await fixture.app.store?.audioAnchor(forBook: LifecycleServer.first))
            #expect(anchor.audioHref == "Audio/00012.mp4")
            #expect(anchor.offset == 380.25)
            #expect(anchor.isNewerThan(Date(timeIntervalSince1970: handoff.timestamp / 1000)))
            #expect(fixture.app.pendingBook == nil)
        }

        @Test("a hand-off that was queued opens the book's screen and never calls the listening start")
        func handoffLeftReady() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            // A hand-off of just now, by the system's clock, which is the
            // bridge's here.
            let handoff = Handoff(
                bookID: LifecycleServer.first, bookTime: 18_120,
                timestamp: Date().timeIntervalSince1970 * 1000)
            await fixture.bridge.received(transfer: WatchTransfer.handoffReady(handoff).propertyList)

            #expect(fixture.app.pendingBook?.uuid == LifecycleServer.first)
            #expect(fixture.app.pendingBook?.destination == .details)
            let paths = LifecycleServer.requests(to: fixture.server).map(\.path)
            #expect(!paths.contains(LifecycleServer.manifestPath(LifecycleServer.first)))
            #expect(fixture.app.listening == nil)
        }

        @Test("what is playing on the iPhone is what its player says is making sound")
        func whatIsPlaying() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            let book = try #require(fixture.app.bookByUUID[LifecycleServer.first])
            #expect(fixture.companion.handoffState(for: book.uuid)
                == PhoneHandoff.Phone(isSignedIn: true, hasBook: true, positionTimestamp: Self.stamp))
            #expect(fixture.companion.handoffState(for: "no-such-book")
                == PhoneHandoff.Phone(isSignedIn: true, hasBook: false))

            let coordinator = AudiobookCoordinator(
                manifest: AudiobookManifest(
                    metadata: .init(title: ["und": "First"]),
                    readingOrder: [.init(href: "t0.mp3", type: "audio/mpeg", duration: 1_000)]),
                source: .local(URL(fileURLWithPath: "/dev/null")))
            fixture.app.installListening(coordinator, book: book, reading: .audiobook)
            #expect(fixture.companion.handoffState(for: book.uuid).playingBookID == nil, "paused is not playing")
            coordinator.player.isPlaying = true
            #expect(fixture.companion.handoffState(for: book.uuid).playingBookID == book.uuid)
        }

        // MARK: - Positions

        @Test("a position this iPhone writes is published for the Watch, under its book and timestamp")
        func writesArePublished() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            let locator = ReadiumLocator(
                href: "OEBPS/ch01.xhtml", type: "application/xhtml+xml",
                locations: .init(progression: 0.2, totalProgression: 0.2))
            let timestamp = Self.stamp + 5_000
            let written = await fixture.app.writePosition(
                locator, timestamp: timestamp, for: LifecycleServer.second, origin: .chosen)
            try #require(written)
            #expect(fixture.transport.contexts.last?.writes == PositionWrites([LifecycleServer.second: timestamp]))

            // A write the guard refuses was never the server's, and is not published.
            let behind = ReadiumLocator(
                href: "OEBPS/ch01.xhtml", type: "application/xhtml+xml",
                locations: .init(progression: 0.01, totalProgression: 0.01))
            let accepted = await fixture.app.writePosition(
                behind, timestamp: timestamp + 5_000, for: LifecycleServer.second, origin: .derived)
            try #require(!accepted, "a derived write far behind the mark has to be refused for this to mean anything")
            #expect(fixture.transport.contexts.last?.writes == PositionWrites([LifecycleServer.second: timestamp]))
        }

        @Test("Keep sync history is one switch for both, and clearing it here clears the Watch's too")
        func historyIsOneSwitch() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            // On from the start on both, which is nothing to tell.
            #expect(fixture.bridge.state.settings.keepsHistory.origin == .standard)

            fixture.settings.keepsHistory = false
            #expect(await waitUntil { fixture.transport.contexts.last?.settings?.keepsHistory.value == false })
            fixture.settings.keepsHistory = true
            #expect(await waitUntil { fixture.transport.contexts.last?.settings?.keepsHistory.value == true })

            #expect(fixture.transport.contexts.last?.settings?.historyClearedAt.value == 0)
            let before = Int64(Date().timeIntervalSince1970 * 1000)
            await fixture.app.history.clear()
            #expect(try #require(fixture.transport.contexts.last?.settings?.historyClearedAt.value) >= before)
        }

        @Test("a book whose place the Watch wrote says so, and the card is offered only once switched on")
        func listenedOnWatch() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            let first = try #require(fixture.app.bookByUUID[LifecycleServer.first])
            let second = try #require(fixture.app.bookByUUID[LifecycleServer.second])
            #expect(fixture.companion.listenedLine(for: first) == nil)

            fixture.bridge.received(context: Self.watchContext.propertyList)
            #expect(fixture.companion.listenedLine(for: first) == "Listened on Apple Watch · 12 min ago")
            #expect(fixture.companion.listenedLine(for: second) == nil)

            // Off by default.
            #expect(fixture.companion.continueOffer == nil)
            fixture.bridge.changeSettings { $0.set(\.offerContinueOnPhone, to: true, at: $1, on: .phone) }
            let found = try #require(fixture.companion.continueOffer)
            #expect(found.book.uuid == LifecycleServer.first)
            #expect(found.offer.title(for: found.book.title) == "Continue First")
            #expect(found.offer.detail == "From your Apple Watch · 5h 02m")

            // Drawn with its "12 min ago" held together, and the same words.
            let drawn = WatchListenedLine.unbroken("Listened on Apple Watch · 12 min ago")
            #expect(drawn == "Listened on Apple Watch · 12\u{00A0}min\u{00A0}ago")
            #expect(WatchListenedLine.unbroken("no separator") == "no separator")

            // With no Watch, neither is shown.
            fixture.transport.watchBecomes(.none)
            #expect(fixture.companion.listenedLine(for: first) == nil)
            #expect(fixture.companion.continueOffer == nil)
        }

        @Test("the Watch's free space is never kept, whatever a Watch sends")
        func freeSpaceIsNeverKept() async throws {
            let fixture = try await Self.signedIn()
            defer { fixture.tearDown() }
            var context = Self.watchContext
            context.status.freeBytes = 6_200_000_000
            fixture.bridge.received(context: context.propertyList)
            #expect(fixture.bridge.state.status?.freeBytes == nil)
            #expect(!Self.texts(in: fixture.storage.kept ?? [:]).contains("freeBytes"))
            #expect(!fixture.companion.settingsPage.storage.lowercased().contains("free"))
        }
    }
}

/// The layout sweep's stand-in for a paired Watch has to agree with the
/// fixture library it is drawn beside: a book it names that the library does
/// not have, or a timestamp one digit off, and the sweep photographs a page
/// with a row, a line or a card missing and nothing to say why.
@Suite("The sweep's stand-in for a Watch agrees with its library")
@MainActor
struct WatchFixtureTests {
    private func library() throws -> [String: Book] {
        let books = try JSONDecoder().decode([Book].self, from: FixtureLibrary.booksJSON)
        return Dictionary(books.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
    }

    @Test("the books it says are the library's are read-along books there, and the others are not there")
    func theBooks() throws {
        let library = try library()
        let peter = try #require(library[FixtureLibrary.readalongUUID])
        let pride = try #require(library[WatchFixture.prideID])
        #expect(WatchAddBooks.offers(peter))
        #expect(WatchAddBooks.offers(pride))
        #expect(library[WatchFixture.timeMachineID] == nil)
        #expect(library[WatchFixture.aliceID] == nil)
        #expect(WatchFixture.context.status.books.map(\.id) == [
            FixtureLibrary.readalongUUID, WatchFixture.timeMachineID, WatchFixture.prideID, WatchFixture.emmaID,
            WatchFixture.treasureIslandID, WatchFixture.middlemarchID, WatchFixture.wutheringHeightsID,
            WatchFixture.aliceID,
        ])
        // The Add books page's own read-alongs are the library's only beside
        // the stand-in, and are read-alongs the Watch could play.
        let added = try watchRows()
        #expect(added.map(\.uuid) == [
            WatchFixture.emmaID, WatchFixture.treasureIslandID, WatchFixture.windInTheWillowsID,
            WatchFixture.littleWomenID, WatchFixture.middlemarchID, WatchFixture.wutheringHeightsID,
        ])
        #expect(added.allSatisfy { library[$0.uuid] == nil && WatchAddBooks.offers($0) && !ReadingOrder.isReading($0) })
        #expect(!WatchFixture.isRequested, "the tests' own launch asked for the stand-in")
    }

    private func watchRows() throws -> [Book] {
        try JSONDecoder().decode([Book].self, from: JSONSerialization.data(withJSONObject: WatchFixture.catalogueRows))
    }

    /// "Listened on Apple Watch" shows only where the book's own timestamp is
    /// one the Watch published.
    @Test("the place it says the Watch wrote is the place the library holds")
    func theTimestamp() throws {
        let peter = try #require(try library()[FixtureLibrary.readalongUUID])
        #expect(peter.position?.timestamp == WatchFixture.positionTimestamp)
        #expect(WatchFixture.context.lastListen?.timestamp == WatchFixture.positionTimestamp)
        #expect(WatchFixture.context.writes.wrote(WatchFixture.positionTimestamp, for: peter.uuid))
    }

    @Test("what it says crosses the link, and draws the page the sweep expects")
    func thePage() throws {
        let context = WatchFixture.context
        #expect(try WatchContext(propertyList: context.propertyList) == context)
        // As the launch has it: what was kept, then the sign-in, then the Watch.
        var state = PhoneBridgeState(propertyList: WatchFixture.kept)
        state.observe(.signedIn(server: UITestFixture.server, accountID: "fixture-user", user: "Sweep"))
        state.receive(context)
        let page = WatchSettingsPage(state: state)
        #expect(page.rowValue == "Signed in")
        #expect(page.storage == "1.9 GB of books")
        #expect(page.storageFraction == 0.95)
        #expect(page.books.map(\.detail) == [
            "640 MB", "860 MB", "3.2 GB", "700 MB · Downloading to Watch", "420 MB · Downloading to Watch",
            "250 MB", "150 MB", "210 MB · Downloading to Watch",
        ])
        #expect(page.books.map(\.warning) == [
            nil, nil, "Couldn't download. Open Issa Reader on your Watch to see why.", nil, nil, nil, nil, nil,
        ])
        #expect(state.desired.books == [WatchFixture.windInTheWillowsID], "the kept set was lost at the sign-in")

        // Add books: a row in each state its button is drawn in, under both
        // titles, as the sweep photographs it.
        let books = Array(try library().values) + (try watchRows())
        let addBooks = WatchAddBooks(state: state, library: books)
        #expect(addBooks.sections.map(\.title) == ["Currently reading", "All books"])
        #expect(addBooks.sections.map { $0.rows.map(\.title) } == [
            ["Peter and Wendy", "Pride and Prejudice"],
            ["Emma", "Little Women", "Middlemarch", "The Wind in the Willows", "Treasure Island", "Wuthering Heights"],
        ])
        let rows = addBooks.rows
        // The Wind in the Willows was asked for by a launch before this one,
        // and is no longer followed: this Watch says nothing of what it has
        // acted on, and the two minutes went with that launch.
        #expect(rows.map(\.control) == [
            .onWatch, .attention, .downloading(fraction: 0.68), .add, .onWatch, .waitingForWatch(isFollowed: false),
            .waiting, .onWatch,
        ])
        #expect(rows.map(\.status) == [
            "640 MB · On your Watch", "3.2 GB", "700 MB · Downloading · 68%", "640 MB", "250 MB · On your Watch",
            "380 MB · Waiting for your Watch", "420 MB · Waiting for Wi-Fi", "150 MB · On your Watch",
        ])
        #expect(rows.map(\.isOn) == [true, true, true, false, true, true, true, true])
        #expect(rows[1].warning == "Couldn't download. Open Issa Reader on your Watch to see why.")
        #expect(WatchCommandProbe.value([]) == "none")
        #expect(WatchCommandProbe.value([.signOut, .remove(bookID: "b")]) == "2:remove:b")
    }
}

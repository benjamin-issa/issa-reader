import Foundation
import Testing

@testable import IssaCore
@testable import IssaReader_iOS

extension WidgetStorage {
    /// The library's spinner stays up while any refresh for the account signed in
    /// is still out.
    ///
    /// `isLoadingLibrary` was a flag every refresh set and every refresh cleared
    /// on its way out, so with two in flight the first to come back took the
    /// spinner down over the other. A pull to refresh during the launch's own
    /// refresh did it; so did a departed account's slow refresh coming back after
    /// a switch, which now returns at the generation fence without publishing
    /// anything — and took the arriving account's spinner with it, leaving "No
    /// books yet" on screen over a library still on its way.
    ///
    /// Through `refreshLibrary` and `adopt(token:)` against `ScriptedServer`,
    /// whose catalogue requests are held and answered one at a time, oldest first.
    ///
    /// `.serialized`: the switch writes the account key for its own server into
    /// `UserDefaults.standard`.
    @Suite("The library spinner counts every refresh in flight", .serialized)
    @MainActor
    struct LibraryLoadingTests {
        nonisolated static let first = "11111111-1111-4111-8111-111111111111"

        struct Fixture {
            let app: AppModel
            let server: URL

            var accountKey: String { "issa.account.\(server.absoluteString)" }

            func tearDown() {
                ScriptedServer.forget(server)
                UserDefaults.standard.removeObject(forKey: accountKey)
            }
        }

        /// Reader A, signed in on a server of the test's own that serves one book,
        /// with every catalogue read held.
        static func signedInAsA() async throws -> Fixture {
            let server = ScriptedServer.make("library-loading")
            UserDefaults.standard.set("reader-A", forKey: "issa.account.\(server.absoluteString)")
            ScriptedServer.answer(Endpoint.books, on: server, json: [
                ScriptedServer.book(first, title: "First"),
            ])
            let app = AppModel(keychain: LifecycleTokens(), notificationCentre: NotificationCenter())
            let session = ScriptedServer.session(on: server, storing: "token-A")
            await session.restore()
            app.session = session
            app.serverAddress = server.absoluteString
            app.phase = .ready
            let fixture = Fixture(app: app, server: server)
            guard case let .signedIn(user) = session.state, user.id == "reader-A" else {
                Issue.record("the fixture has to be signed in as reader A, not \(session.state)")
                return fixture
            }
            ScriptedServer.hold(Endpoint.books, on: server)
            return fixture
        }

        /// The finding's commonest form: the launch's refresh still out when the
        /// reader pulls to refresh. Whichever came back first cleared the flag.
        @Test("two overlapping refreshes keep the spinner up until both have come back")
        func overlappingRefreshesKeepTheSpinnerUp() async throws {
            let fixture = try await Self.signedInAsA()
            defer { fixture.tearDown() }
            let app = fixture.app

            let launch = Task { await app.refreshLibrary() }
            try #require(await waitUntil { ScriptedServer.held(Endpoint.books, on: fixture.server) == 1 })
            #expect(app.isLoadingLibrary)
            let pull = Task { await app.refreshLibrary() }
            try #require(await waitUntil { ScriptedServer.held(Endpoint.books, on: fixture.server) == 2 })

            ScriptedServer.releaseOne(Endpoint.books, on: fixture.server)
            await launch.value
            #expect(app.isLoadingLibrary, "the first refresh back took the spinner down over the second")

            ScriptedServer.releaseOne(Endpoint.books, on: fixture.server)
            await pull.value
            #expect(!app.isLoadingLibrary, "the spinner outlived every refresh")
            #expect(app.bookByUUID[Self.first]?.title == "First", "the refreshes have to have landed")
        }

        /// A departed account's refresh, slow to come back, returns after the
        /// switch at the generation fence and publishes nothing — and its way out
        /// cleared the flag the arriving account's refresh had set.
        @Test("a departed account's refresh coming back leaves the arriving account's spinner up")
        func aDepartedRefreshLeavesTheArrivingSpinnerUp() async throws {
            let fixture = try await Self.signedInAsA()
            defer { fixture.tearDown() }
            let app = fixture.app

            let departing = Task { await app.refreshLibrary() }
            try #require(await waitUntil { ScriptedServer.held(Endpoint.books, on: fixture.server) == 1 })
            let generation = app.catalogueGeneration
            // Reader B's token: a switch, whose library refresh is held as well.
            let arriving = Task { await app.adopt(token: "token-B") }
            try #require(await waitUntil { ScriptedServer.held(Endpoint.books, on: fixture.server) == 2 })
            try #require(app.catalogueGeneration > generation, "the adopt has to have been a switch")
            #expect(app.isLoadingLibrary)

            ScriptedServer.releaseOne(Endpoint.books, on: fixture.server)
            await departing.value
            #expect(app.isLoadingLibrary,
                    "the departed account's refresh took the arriving account's spinner down")
            #expect(app.books.isEmpty, "and published nothing, which is what left the placeholder showing")

            ScriptedServer.releaseOne(Endpoint.books, on: fixture.server)
            await arriving.value
            #expect(!app.isLoadingLibrary)
            #expect(app.bookByUUID[Self.first] != nil, "the arriving account's refresh has to have landed")
        }

        // MARK: - A row that cannot be read

        nonisolated static let library = [
            (uuid: first, title: "First"),
            (uuid: "22222222-2222-4222-8222-222222222222", title: "Second"),
            (uuid: "33333333-3333-4333-8333-333333333333", title: "Third"),
        ]

        /// Reader A with a real store, nothing held, and the whole library
        /// already fetched once, in memory and on disk.
        static func withTheLibraryHere() async throws -> (Fixture, LibraryStore, URL) {
            let (fixture, store, directory) = try await withAStore()
            answerWithLibrary(on: fixture.server)
            await fixture.app.refreshLibrary()
            try #require(fixture.app.books.count == library.count)
            try #require(await waitUntil { (try? await store.allBooks().count) == library.count })
            return (fixture, store, directory)
        }

        /// Reader A with a real store, nothing held, and nothing fetched yet.
        static func withAStore() async throws -> (Fixture, LibraryStore, URL) {
            let fixture = try await signedInAsA()
            ScriptedServer.release(Endpoint.books, on: fixture.server)
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "library-loading-\(UUID().uuidString)", directoryHint: .isDirectory)
            let store = try LibraryStore(serverKey: fixture.server.absoluteString, directory: directory)
            fixture.app.useStore(store)
            return (fixture, store, directory)
        }

        static func answerWithLibrary(on server: URL, unreadable bad: Set<String> = []) {
            ScriptedServer.answer(Endpoint.books, on: server, json: library.map { book -> [String: Any] in
                guard bad.contains(book.uuid) else {
                    return ScriptedServer.book(book.uuid, title: book.title)
                }
                // Renamed as well, so a copy kept can be told from one replaced.
                var row = ScriptedServer.book(book.uuid, title: "Changed on the server")
                row["rating"] = "five"
                return row
            })
        }

        static let locator = ReadiumLocator(
            href: "OEBPS/ch09.xhtml", type: "application/xhtml+xml",
            locations: .init(progression: 0.62, totalProgression: 0.62))

        /// The reported failure, at the level the reader met it: one book's
        /// read-along being redone took the whole library down for the length of
        /// the job. The first, a middle and the last row, because a loop that
        /// stops or slips at a bad row only shows on some of them, and by
        /// identity, because a count cannot tell which book survived.
        @Test("a row that cannot be read keeps this device's copy of that book, and takes the rest",
              arguments: library.map(\.uuid))
        func anUnreadableRowKeepsItsCopy(_ bad: String) async throws {
            let (fixture, store, directory) = try await Self.withTheLibraryHere()
            defer {
                fixture.tearDown()
                try? FileManager.default.removeItem(at: directory)
            }
            let app = fixture.app
            let title = try #require(Self.library.first { $0.uuid == bad }?.title)
            // Something the refresh has to bring in, so this can tell it ran.
            let other = try #require(Self.library.first { $0.uuid != bad }?.uuid)
            var rows: [[String: Any]] = Self.library.map { book in
                book.uuid == other ? ScriptedServer.book(book.uuid, title: "Arrived")
                    : ScriptedServer.book(book.uuid, title: book.title)
            }
            let index = try #require(Self.library.firstIndex { $0.uuid == bad })
            rows[index]["title"] = "Changed on the server"
            rows[index]["rating"] = "five"
            ScriptedServer.answer(Endpoint.books, on: fixture.server, json: rows)

            await app.refreshLibrary()

            #expect(app.bookByUUID[other]?.title == "Arrived", "the rest of the library has to come in")
            #expect(Set(app.books.map(\.uuid)) == Set(Self.library.map(\.uuid)))
            #expect(app.bookByUUID[bad]?.title == title, "kept as it was")
            #expect(app.books.map(\.uuid) == Self.library.map(\.uuid), "and where it was")
            #expect(app.loadError == nil)
            #expect(app.unreadableBookCount == 1, "and the reader is told")
            #expect(!app.knowsWholeLibrary, "and nothing may be swept on this answer")

            try #require(await waitUntil { (try? await store.book(other)?.title) == "Arrived" })
            #expect(try await store.book(bad)?.title == title, "the stored row survived the replace")

            // Dropped silently if the book had left `books`.
            await app.recordPosition(Self.locator, timestamp: 1, for: bad)
            let progress = app.bookByUUID[bad]?.position?.locator.totalProgression
            #expect(progress.map { abs($0 - 0.62) < 0.0001 } == true)

            // And over as soon as the server's answer can be read.
            Self.answerWithLibrary(on: fixture.server)
            await app.refreshLibrary()
            #expect(app.knowsWholeLibrary)
            #expect(app.unreadableBookCount == 0)
        }

        /// What is stored for a kept book may be newer than the copy in memory, and
        /// with its own row unreadable no later refresh would put a loss right.
        @Test("a refresh leaves a book it could not read as the store holds it")
        func aKeptBookIsNotRewritten() async throws {
            let (fixture, store, directory) = try await Self.withTheLibraryHere()
            defer {
                fixture.tearDown()
                try? FileManager.default.removeItem(at: directory)
            }
            let app = fixture.app
            let bad = Self.library[1]
            let other = Self.library[0].uuid
            // The memory's copy and the store's disagree, as they do when a
            // position is saved while a refresh is on its way.
            let index = try #require(app.books.firstIndex { $0.uuid == bad.uuid })
            app.books[index].title = "Only in memory"
            var rows: [[String: Any]] = Self.library.map { ScriptedServer.book($0.uuid, title: $0.title) }
            rows[0]["title"] = "Arrived"
            rows[1]["rating"] = "five"
            ScriptedServer.answer(Endpoint.books, on: fixture.server, json: rows)

            await app.refreshLibrary()

            try #require(await waitUntil { (try? await store.book(other)?.title) == "Arrived" })
            #expect(try await store.book(bad.uuid)?.title == bad.title)
        }

        /// The first thing the reporter saw: a fresh install has no copy to keep.
        @Test("a first sync shows every book it can read")
        func aFirstSyncShowsTheRest() async throws {
            let (fixture, _, directory) = try await Self.withAStore()
            defer {
                fixture.tearDown()
                try? FileManager.default.removeItem(at: directory)
            }
            let app = fixture.app
            let bad = Self.library[1].uuid
            Self.answerWithLibrary(on: fixture.server, unreadable: [bad])

            await app.refreshLibrary()

            #expect(app.books.map(\.uuid).sorted() == [Self.library[0].uuid, Self.library[2].uuid].sorted())
            #expect(app.loadError == nil, "a shelf with a gap is not a failed library")
            #expect(app.unreadableBookCount == 1, "but the reader is told of the gap")
            #expect(!app.knowsWholeLibrary, "a file for the book left out is not an orphan")
        }

        /// Two of three unreadable used to drop the answer, with the third book's
        /// position and status, and on a shelf nothing said so.
        @Test("most of a library unreadable still brings in the rest, and says so")
        func mostRowsUnreadable() async throws {
            let (fixture, _, directory) = try await Self.withTheLibraryHere()
            defer {
                fixture.tearDown()
                try? FileManager.default.removeItem(at: directory)
            }
            let app = fixture.app
            var rows: [[String: Any]] = Self.library.map { book in
                var row = ScriptedServer.book(book.uuid, title: "Changed on the server")
                row["rating"] = "five"
                return row
            }
            rows[1] = ScriptedServer.book(Self.library[1].uuid, title: "Arrived")
            ScriptedServer.answer(Endpoint.books, on: fixture.server, json: rows)

            await app.refreshLibrary()

            #expect(app.bookByUUID[Self.library[1].uuid]?.title == "Arrived")
            #expect(app.books.map(\.title) == [Self.library[0].title, "Arrived", Self.library[2].title])
            #expect(app.unreadableBookCount == 2)
            #expect(app.loadError == nil)
        }

        @Test("a library with no readable row reaches the reader as an error")
        func nothingReadable() async throws {
            let (fixture, _, directory) = try await Self.withAStore()
            defer {
                fixture.tearDown()
                try? FileManager.default.removeItem(at: directory)
            }
            let app = fixture.app
            Self.answerWithLibrary(on: fixture.server, unreadable: Set(Self.library.map(\.uuid)))

            await app.refreshLibrary()

            #expect(app.books.isEmpty)
            #expect(app.loadError != nil)
            #expect(!app.knowsWholeLibrary)
        }

        /// The catalogue this came from can say what is not in the library again,
        /// so the sweep and the storage bar's claim come back with it.
        @Test("a complete library is one this device can say what is missing from")
        func aCompleteLibraryIsKnown() async throws {
            let (fixture, _, directory) = try await Self.withTheLibraryHere()
            defer {
                fixture.tearDown()
                try? FileManager.default.removeItem(at: directory)
            }
            #expect(fixture.app.knowsWholeLibrary)
        }

        /// What a launch has before its refresh comes back. A first sync that left
        /// a book out wrote a shelf without it, and the claim used to default to
        /// true: that book's files read as orphans on the next launch.
        @Test("a shelf read from the store is not a library this device can vouch for")
        func aCachedShelfIsNotKnown() async throws {
            let (fixture, _, directory) = try await Self.withAStore()
            defer {
                fixture.tearDown()
                try? FileManager.default.removeItem(at: directory)
            }
            fixture.app.books = [SharedFixtures.book("Cached", uuid: Self.first, progress: 0.1)]
            #expect(fixture.app.loadError == nil)
            #expect(!fixture.app.knowsWholeLibrary)
        }

        @Test("a refresh that fails leaves the shelf and withdraws the claim")
        func aFailedRefreshWithdrawsIt() async throws {
            let (fixture, _, directory) = try await Self.withTheLibraryHere()
            defer {
                fixture.tearDown()
                try? FileManager.default.removeItem(at: directory)
            }
            let app = fixture.app
            try #require(app.knowsWholeLibrary)
            ScriptedServer.answer(Endpoint.books, on: fixture.server, status: 500, json: ["message": "no"])

            await app.refreshLibrary()

            #expect(app.books.count == Self.library.count)
            #expect(app.loadError == nil, "a shelf is on screen, so there is nothing to apologise for")
            #expect(!app.knowsWholeLibrary)
        }

        /// The store deletes nothing on this answer, and the shelf has to agree
        /// with it, or the book is gone until the next launch brings it back.
        @Test("a row that cannot say which book it was leaves every book where it is")
        func anUnnamedRowKeepsEveryBook() async throws {
            let (fixture, store, directory) = try await Self.withTheLibraryHere()
            defer {
                fixture.tearDown()
                try? FileManager.default.removeItem(at: directory)
            }
            let app = fixture.app
            var unnamed = ScriptedServer.book(Self.library[1].uuid, title: "No uuid")
            unnamed["uuid"] = nil
            ScriptedServer.answer(Endpoint.books, on: fixture.server, json: [
                ScriptedServer.book(Self.first, title: "Arrived"), unnamed,
            ])

            await app.refreshLibrary()

            #expect(app.bookByUUID[Self.first]?.title == "Arrived")
            #expect(Set(app.books.map(\.uuid)) == Set(Self.library.map(\.uuid)))
            #expect(!app.knowsWholeLibrary)
            try #require(await waitUntil { (try? await store.book(Self.first)?.title) == "Arrived" })
            #expect(try await store.allBooks().count == Self.library.count)
        }

        /// One answer for all four shelves, which is why it is tested here and not
        /// on each: Library, Reading, Listening and the television draw it through
        /// `LibraryLoadOverlay`.
        @Test("a shelf with nothing to show says the library is coming, then why it did not")
        func whatAShelfSays() async throws {
            let fixture = try await Self.signedInAsA()
            defer { fixture.tearDown() }
            let app = fixture.app
            #expect(app.libraryLoad == .settled)

            Self.answerWithLibrary(on: fixture.server, unreadable: Set(Self.library.map(\.uuid)))
            let failing = Task { await app.refreshLibrary() }
            try #require(await waitUntil { ScriptedServer.held(Endpoint.books, on: fixture.server) == 1 })
            #expect(app.libraryLoad == .loading)

            ScriptedServer.release(Endpoint.books, on: fixture.server)
            await failing.value
            guard case .failed = app.libraryLoad else {
                Issue.record("expected the failure, got \(app.libraryLoad)")
                return
            }

            Self.answerWithLibrary(on: fixture.server)
            await app.refreshLibrary()
            #expect(app.libraryLoad == .settled)
            #expect(app.books.count == Self.library.count)
        }

        /// Kept shelves are for a launch with no connection, and not for a server
        /// that was put back to version 2.
        @Test("shelves kept from Storyteller 3 go when the server is version 2 again")
        func keptShelvesGoWithVersion3() async throws {
            let (fixture, store, directory) = try await Self.withTheLibraryHere()
            defer {
                fixture.tearDown()
                try? FileManager.default.removeItem(at: directory)
            }
            let app = fixture.app
            let session = try #require(app.session)
            try #require(await waitUntil { session.capabilities.generation == .v2 })
            let club = Shelf(uuid: "shelf-club", name: "Book club", bookUUIDs: [Self.library[2].uuid])
            try await store.setAccountValue([club], for: .shelves)
            try await store.setAccountValue([RatingDimension(id: "plot", label: "Plot")], for: .ratingDimensions)
            await app.openPersonal(session: session, store: store)
            try #require(app.hasShelves, "the fixture has to begin with the kept shelf")

            await app.refreshLibrary()

            #expect(await waitUntil { !app.hasShelves }, "shelves are offered by a server that has none")
            #expect(app.ratingDimensions == nil)
            #expect(await waitUntil { (try? await store.accountValue(.shelves, as: [Shelf].self)) == nil })
            #expect(try await store.accountValue(.ratingDimensions, as: [RatingDimension].self) == nil)
        }
    }
}

import Foundation
import IssaWatchCore
import Testing

@testable import IssaCore
@testable import IssaPlayback
@testable import IssaReader_iOS

extension WidgetStorage {
    /// The Watch's "Playing on iPhone": what the iPhone tells it, read off the
    /// iPhone's own player.
    ///
    /// Against a real `AppModel` and `WatchCompanion`, as `WatchBridgeTests`
    /// are, and nested beside them for the reason they give. The player is a
    /// real one with nothing in it to play; whether it is playing is set by
    /// hand, as `WatchBridgeTests` sets it.
    @Suite("The iPhone tells its Watch what is playing", .serialized)
    @MainActor
    struct WatchNowPlayingTests {
        typealias Bridge = WatchBridgeTests

        /// A book open in the listening player, not yet playing.
        static func listening(to book: Book, in app: AppModel) -> AudiobookCoordinator {
            let coordinator = AudiobookCoordinator(
                manifest: AudiobookManifest(
                    metadata: .init(title: ["und": book.title]),
                    readingOrder: [.init(href: "t0.mp3", type: "audio/mpeg", duration: 1_000)]),
                source: .local(URL(fileURLWithPath: "/dev/null")))
            app.installListening(coordinator, book: book, reading: .audiobook)
            return coordinator
        }

        /// Whether the Watch has been told `expected` within `limit`: the
        /// book, said at whatever time, or nothing playing.
        static func told(
            _ expected: PhoneNowPlaying?, _ fixture: Bridge.Fixture, within limit: Duration = .seconds(5),
        ) async -> Bool {
            func isTold() -> Bool {
                let last = fixture.transport.contexts.last?.nowPlaying
                return expected.map { $0.isSameBook(as: last) } ?? (last == nil)
            }
            let deadline = ContinuousClock.now + limit
            while ContinuousClock.now < deadline {
                if isTold() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return isTold()
        }

        @Test("a book that starts playing is told to the Watch by its id, title and time, and so is its stop")
        func startAndStop() async throws {
            let fixture = try await Bridge.signedIn()
            defer { fixture.tearDown() }
            fixture.companion.nowPlayingSettle = .milliseconds(100)
            let book = try #require(fixture.app.bookByUUID[LifecycleServer.first])
            #expect(fixture.transport.contexts.last?.nowPlaying == nil)

            let coordinator = Self.listening(to: book, in: fixture.app)
            try await Task.sleep(for: .milliseconds(400))
            #expect(fixture.transport.contexts.last?.nowPlaying == nil, "a book open and paused was said to be playing")

            let before = Date().timeIntervalSince1970
            coordinator.player.isPlaying = true
            let playing = PhoneNowPlaying(bookID: LifecycleServer.first, title: "First")
            #expect(await Self.told(playing, fixture), "the Watch was never told the book is playing")
            let said = try #require(fixture.transport.contexts.last?.nowPlaying)
            let at = try #require(said.at, "said with no time")
            #expect(at >= before - 1 && at <= Date().timeIntervalSince1970 + 1)

            // Something that is kept, written while the book plays: the record
            // has no word of what is playing.
            fixture.companion.keep(Bridge.third, onWatch: true)
            let kept = try #require(fixture.storage.kept)
            #expect(Bridge.texts(in: kept).contains(Bridge.third), "nothing was written while the book played")
            #expect(fixture.bridge.state.nowPlaying != nil)
            #expect(kept["nowPlaying"] == nil)
            #expect(!Bridge.texts(in: kept).contains("nowPlaying"))
            // And the record itself, read straight off the state.
            #expect(fixture.bridge.state.propertyList["nowPlaying"] == nil)

            coordinator.player.isPlaying = false
            #expect(await Self.told(nil, fixture), "the Watch was never told the book stopped")
        }

        /// An app paused from the Lock Screen, headphones or the Watch may be
        /// suspended a moment later, and a telling that waited would never
        /// be run.
        @Test("a stop is told at once, not after the settle")
        func aStopAtOnce() async throws {
            let fixture = try await Bridge.signedIn()
            defer { fixture.tearDown() }
            fixture.companion.nowPlayingSettle = .milliseconds(100)
            let book = try #require(fixture.app.bookByUUID[LifecycleServer.first])
            let coordinator = Self.listening(to: book, in: fixture.app)
            coordinator.player.isPlaying = true
            #expect(await Self.told(PhoneNowPlaying(bookID: LifecycleServer.first, title: "First"), fixture))

            fixture.companion.nowPlayingSettle = .seconds(30)
            coordinator.player.isPlaying = false
            #expect(await Self.told(nil, fixture, within: .seconds(1)), "the stop waited")
        }

        @Test("a pause and Play again within the settle: the stop at once, and the book again after the settle")
        func aPauseWithinTheSettle() async throws {
            let fixture = try await Bridge.signedIn()
            defer { fixture.tearDown() }
            fixture.companion.nowPlayingSettle = .milliseconds(100)
            let book = try #require(fixture.app.bookByUUID[LifecycleServer.second])
            let coordinator = Self.listening(to: book, in: fixture.app)
            coordinator.player.isPlaying = true
            let playing = PhoneNowPlaying(bookID: LifecycleServer.second, title: "Second")
            #expect(await Self.told(playing, fixture))
            let sent = fixture.transport.contexts.count

            fixture.companion.nowPlayingSettle = .seconds(1)
            coordinator.player.isPlaying = false
            try await Task.sleep(for: .milliseconds(200))
            #expect(fixture.transport.contexts.count == sent + 1, "the stop was not told at once")
            #expect(fixture.transport.contexts.last?.nowPlaying == nil)
            coordinator.player.isPlaying = true
            try await Task.sleep(for: .milliseconds(300))
            #expect(fixture.transport.contexts.count == sent + 1, "Play again was told before the settle")
            try await Task.sleep(for: .milliseconds(1_500))
            #expect(fixture.transport.contexts.count == sent + 2)
            #expect(playing.isSameBook(as: fixture.transport.contexts.last?.nowPlaying))
        }

        @Test("a book still playing is told again with a new time, and a stopped one is not")
        func confirmedWhilePlaying() async throws {
            let fixture = try await Bridge.signedIn()
            defer { fixture.tearDown() }
            fixture.companion.nowPlayingSettle = .milliseconds(50)
            fixture.companion.nowPlayingConfirmEvery = .milliseconds(300)
            let book = try #require(fixture.app.bookByUUID[LifecycleServer.first])
            let coordinator = Self.listening(to: book, in: fixture.app)
            coordinator.player.isPlaying = true
            let playing = PhoneNowPlaying(bookID: LifecycleServer.first, title: "First")
            #expect(await Self.told(playing, fixture))
            let first = try #require(fixture.transport.contexts.last?.nowPlaying?.at)
            let sent = fixture.transport.contexts.count

            try await Task.sleep(for: .milliseconds(1_200))
            let again = fixture.transport.contexts.dropFirst(sent).compactMap(\.nowPlaying)
            #expect(again.count >= 2, "the book was not said again while it played")
            #expect(again.allSatisfy { playing.isSameBook(as: $0) })
            #expect((again.last?.at ?? 0) > first, "said again with the time it was first said")

            coordinator.player.isPlaying = false
            #expect(await Self.told(nil, fixture))
            let stopped = fixture.transport.contexts.count
            try await Task.sleep(for: .milliseconds(800))
            #expect(fixture.transport.contexts.count == stopped, "a stopped book was said again")
        }

        /// The Watch app may have been opened on the context the system
        /// kept, said longer ago than it believes: it is told again, now.
        @Test("a Watch that comes within reach while a book plays is told the book again with a new time")
        func toldAgainOnReach() async throws {
            let fixture = try await Bridge.signedIn()
            defer { fixture.tearDown() }
            fixture.companion.nowPlayingSettle = .milliseconds(100)
            let book = try #require(fixture.app.bookByUUID[LifecycleServer.first])
            let coordinator = Self.listening(to: book, in: fixture.app)
            coordinator.player.isPlaying = true
            let playing = PhoneNowPlaying(bookID: LifecycleServer.first, title: "First")
            #expect(await Self.told(playing, fixture))
            let first = try #require(fixture.transport.contexts.last?.nowPlaying?.at)

            let reachable = fixture.transport.presence
            var away = reachable
            away.isReachable = false
            fixture.transport.watchBecomes(away)
            let sent = fixture.transport.contexts.count
            #expect(fixture.transport.contexts.count == sent, "a Watch going out of reach was told again")
            // A second on, so the new time is another time.
            try await Task.sleep(for: .milliseconds(1_100))
            fixture.transport.watchBecomes(reachable)
            #expect(fixture.transport.contexts.count == sent + 1, "the Watch was not told again")
            let again = try #require(fixture.transport.contexts.last?.nowPlaying)
            #expect(playing.isSameBook(as: again))
            #expect((again.at ?? 0) > first, "told again with the time it was first said")

            // With nothing playing, coming within reach tells it nothing new.
            coordinator.player.isPlaying = false
            #expect(await Self.told(nil, fixture))
            fixture.transport.watchBecomes(away)
            let stopped = fixture.transport.contexts.count
            fixture.transport.watchBecomes(reachable)
            #expect(fixture.transport.contexts.count == stopped)
        }

        @Test("what is said is the book making sound, and nothing while none is")
        func theValue() {
            let book = Bridge.readalong("The Time Machine", uuid: "book-time-machine")
            #expect(WatchCompanion.nowPlaying(isPlaying: true, book: book)
                == PhoneNowPlaying(bookID: "book-time-machine", title: "The Time Machine"))
            #expect(WatchCompanion.nowPlaying(isPlaying: false, book: book) == nil)
            #expect(WatchCompanion.nowPlaying(isPlaying: true, book: nil) == nil)
        }
    }
}

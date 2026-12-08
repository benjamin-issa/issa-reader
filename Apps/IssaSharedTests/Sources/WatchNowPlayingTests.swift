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

        /// Whether the Watch has been told `expected` within `limit`.
        static func told(
            _ expected: PhoneNowPlaying?, _ fixture: Bridge.Fixture, within limit: Duration = .seconds(5),
        ) async -> Bool {
            let deadline = ContinuousClock.now + limit
            while ContinuousClock.now < deadline {
                if fixture.transport.contexts.last?.nowPlaying == expected { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return fixture.transport.contexts.last?.nowPlaying == expected
        }

        @Test("a book that starts playing is told to the Watch by its id and title, and so is its stop")
        func startAndStop() async throws {
            let fixture = try await Bridge.signedIn()
            defer { fixture.tearDown() }
            fixture.companion.nowPlayingSettle = .milliseconds(100)
            let book = try #require(fixture.app.bookByUUID[LifecycleServer.first])
            #expect(fixture.transport.contexts.last?.nowPlaying == nil)

            let coordinator = Self.listening(to: book, in: fixture.app)
            try await Task.sleep(for: .milliseconds(400))
            #expect(fixture.transport.contexts.last?.nowPlaying == nil, "a book open and paused was said to be playing")

            coordinator.player.isPlaying = true
            let playing = PhoneNowPlaying(bookID: LifecycleServer.first, title: "First")
            #expect(await Self.told(playing, fixture), "the Watch was never told the book is playing")

            coordinator.player.isPlaying = false
            #expect(await Self.told(nil, fixture), "the Watch was never told the book stopped")

            // Said, and never written down with what is kept.
            let kept = Bridge.texts(in: fixture.storage.kept ?? [:])
            #expect(!kept.contains("nowPlaying"))
        }

        @Test("a pause and Play again within the settle tell the Watch nothing")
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
            coordinator.player.isPlaying = true
            try await Task.sleep(for: .milliseconds(1_500))
            #expect(fixture.transport.contexts.count == sent, "a pause of a moment was told to the Watch")
            #expect(fixture.transport.contexts.last?.nowPlaying == playing)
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

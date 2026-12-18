import Foundation
import IssaCore
import Testing

@testable import IssaPlayback
@testable import IssaReader_iOS

/// What the lock screen is told when the book is paused from it.
///
/// The system draws its own clock: it takes the elapsed time and the rate it
/// was last given and counts on from there by itself. So a pause has to be
/// published with a rate of zero, or the lock screen goes on counting over a
/// book that has stopped. A listener's account of a read-along that went
/// silent (17 Dec 2026) included, uncertainly, the lock screen counting on
/// while the app showed Play; this pins the half of that the app controls.
///
/// A real player over a real file of silence, because the rate published is
/// the engine's own (`AudioPlayer.effectiveRate`) and nothing stands in for
/// that.
///
/// `.serialized` for the reason `NowPlayingConfigureTests` is: each case
/// builds a `PlaybackSettings`, which reads and writes the App Group defaults.
@Suite("Now Playing after a pause from the lock screen", .serialized)
@MainActor
struct NowPlayingRemotePauseTests {
    /// One track, the length `SilentAudio`'s file is: thirty minutes.
    static func engine() -> AudiobookCoordinator {
        AudiobookCoordinator(
            manifest: AudiobookManifest(
                metadata: .init(title: ["und": "Dracula"]),
                readingOrder: [.init(href: "track1.wav", type: "audio/wav", duration: 1_800)]),
            source: .local(SilentAudio.url))
    }

    /// Polls until `condition` holds or ten seconds pass.
    static func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test("a pause from the lock screen publishes a rate of zero, and the elapsed time stays where it stopped")
    func aRemotePauseStopsTheClock() async throws {
        let controller = NowPlayingController()
        controller.configure(settings: PlaybackSettings(suiteName: "test.\(UUID().uuidString)"))
        let engine = Self.engine()
        controller.attach(coordinator: engine, book: SharedFixtures.book("Dracula", uuid: "remote-pause-uuid"))
        defer { controller.attach(coordinator: nil, book: nil) }
        try #require(await engine.start(atProgress: 0.25) == .landed)
        engine.player.play()
        // Playing, as the system is told it: without this the zero below
        // would be the zero of a book that never started.
        let playing = await Self.waitUntil {
            controller.publish()
            return (controller.lastPublished?.rate ?? 0) > 0
        }
        try #require(playing, "the engine never reported that it was playing")

        await controller.remoteAction(.pause)?.value

        #expect(!engine.player.isPlaying)
        let paused = try #require(controller.lastPublished)
        #expect(paused.rate == 0, "the lock screen was left counting at \(paused.rate)× over a paused book")

        // And it stays there: the five-second refresh publishes the same
        // place, once the last tick of the clock has landed.
        try await Task.sleep(for: .milliseconds(1_500))
        controller.publish()
        let first = try #require(controller.lastPublished)
        try await Task.sleep(for: .milliseconds(1_500))
        controller.publish()
        let second = try #require(controller.lastPublished)
        #expect(first.rate == 0)
        #expect(second.rate == 0)
        #expect(second.elapsed == first.elapsed, "the elapsed time moved under a paused book")
        #expect(abs(first.elapsed - paused.elapsed) < 2, "the pause was published somewhere else in the book")
    }

    /// The same for the two other ways a remote says stop: the toggle a
    /// headset button sends, and a play that is then paused again.
    @Test("the headset's toggle, pressed on a playing book, publishes a rate of zero too")
    func aRemoteToggleStopsTheClock() async throws {
        let controller = NowPlayingController()
        controller.configure(settings: PlaybackSettings(suiteName: "test.\(UUID().uuidString)"))
        let engine = Self.engine()
        controller.attach(coordinator: engine, book: SharedFixtures.book("Dracula", uuid: "remote-toggle-uuid"))
        defer { controller.attach(coordinator: nil, book: nil) }
        try #require(await engine.start(atProgress: 0.25) == .landed)
        engine.player.play()
        let playing = await Self.waitUntil {
            controller.publish()
            return (controller.lastPublished?.rate ?? 0) > 0
        }
        try #require(playing, "the engine never reported that it was playing")

        await controller.remoteAction(.playPause)?.value

        #expect(!engine.player.isPlaying)
        #expect(controller.lastPublished?.rate == 0)
    }
}

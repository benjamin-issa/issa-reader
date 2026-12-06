#if !os(tvOS)
import Foundation
import Testing
@testable import IssaPlayback

@Suite("MicrophoneSession audio-session serialization and playback hold")
struct MicrophoneSessionTests {
    private final class MockDriver: MicrophoneSession.SessionDriver, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var events: [String] = []
        var failActivate = false
        var activateDelayMs: UInt32 = 0

        func activateRecord() throws {
            if activateDelayMs > 0 {
                usleep(activateDelayMs * 1000)
            }
            lock.lock()
            events.append("activate")
            let shouldFail = failActivate
            lock.unlock()
            if shouldFail { throw NSError(domain: "test", code: 1) }
        }

        func restorePlayback(deactivate: Bool) throws {
            lock.lock()
            events.append(deactivate ? "restore:deactivate" : "restore:keepActive")
            lock.unlock()
        }
    }

    @Test("beginCapture and stopCapture serialize activate before restore")
    @MainActor
    func serializesRecordAndPlaybackRestore() async throws {
        let driver = MockDriver()
        let session = MicrophoneSession(driver: driver)
        try await session.beginCapture(pausing: nil)
        session.stopCapture()
        try await Task.sleep(for: .milliseconds(50))
        #expect(driver.events == ["activate", "restore:deactivate"])
    }

    @Test("failed activation leaves session idle without spuriously restoring")
    @MainActor
    func failedActivationDoesNotRestore() async {
        let driver = MockDriver()
        driver.failActivate = true
        let session = MicrophoneSession(driver: driver)
        do {
            try await session.beginCapture(pausing: nil)
            Issue.record("expected error")
        } catch {}
        session.stopCapture()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(driver.events == ["activate"])
    }

    @Test("cancelling an in-flight capture and immediately starting another never runs a stale restore")
    @MainActor
    func fastCancelThenRestartDoesNotRestoreOverNewCapture() async throws {
        let driver = MockDriver()
        driver.activateDelayMs = 20
        let session = MicrophoneSession(driver: driver)
        let first = Task { try? await session.beginCapture(pausing: nil) }
        await Task.yield()
        first.cancel()
        session.stopCapture()
        try await session.beginCapture(pausing: nil)
        await first.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(driver.events == ["activate", "restore:deactivate", "activate"])
        session.stopCapture()
        try await Task.sleep(for: .milliseconds(50))
        #expect(driver.events == ["activate", "restore:deactivate", "activate", "restore:deactivate"])
    }

    @Test("a voice hold pauses narration as the voice's own stop, and resumes it only when released to")
    @MainActor
    func holdPausesAndResumesNarration() async throws {
        StartChecks.byHand()
        let player = AudioPlayer()
        #expect(await player.load(url: SilentAudio.url, href: "silence.wav") == .loaded)
        player.play()
        #expect(player.lastStopReason == nil)
        let session = MicrophoneSession(driver: MockDriver())

        try await session.beginCapture(pausing: player)
        #expect(!player.isPlaying)
        #expect(player.lastStopReason == .voiceInput)

        // A stop that finds the book already paused is not why it stopped.
        player.interruptionBegan()
        #expect(player.lastStopReason == .voiceInput)

        // Released without a resume, as when the reader leaves for a cited
        // page: still paused, and still by the voice.
        session.releasePlaybackHold(resuming: false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!player.isPlaying)
        #expect(player.lastStopReason == .voiceInput)

        // Nothing is held any more, so a second release resumes nothing.
        session.releasePlaybackHold(resuming: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!player.isPlaying)

        // Held again and released to resume: playing, with no stop to remember.
        player.play()
        #expect(player.lastStopReason == nil)
        try await session.beginCapture(pausing: player)
        #expect(player.lastStopReason == .voiceInput)
        session.releasePlaybackHold(resuming: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(player.isPlaying)
        #expect(player.lastStopReason == nil)

        // And an unloaded player has no stop to speak of.
        player.pause()
        #expect(player.lastStopReason == .requested)
        player.unload()
        #expect(player.lastStopReason == nil)
    }
}
#endif

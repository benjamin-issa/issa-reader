#if !os(tvOS)
import Foundation
import IssaCore
#if os(iOS)
import AVFAudio
#endif

/// Coordinates iOS/iPadOS audio-session transitions and audiobook pause/resume
/// holds during Ask by voice.
///
/// Uses `.record` with `.default` mode so automatic gain control and voice
/// processing remain active at normal tablet/phone reading distance, and
/// serializes every session switch off the main actor in strict FIFO order.
@MainActor
public final class MicrophoneSession {
    public protocol SessionDriver: Sendable {
        func activateRecord() throws
        func restorePlayback(deactivate: Bool) throws
    }

    public struct SystemDriver: SessionDriver {
        public init() {}

        public func activateRecord() throws {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default, options: [])
            do {
                try session.setActive(true)
            } catch {
                // Never leave the app stranded in `.record` if activation fails.
                try? session.setCategory(.playback, mode: .spokenAudio, options: [])
                throw error
            }
            #endif
        }

        public func restorePlayback(deactivate: Bool) throws {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            // Match `AudioPlayer.configureAudioSession()` exactly.
            try session.setCategory(.playback, mode: .spokenAudio, options: [])
            if deactivate {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            }
            #endif
        }
    }

    private let driver: any SessionDriver
    /// The capture that holds `.record`, or is on its way to: set before the
    /// switch is asked for and cleared by whatever ends it, so a stale switch
    /// that lands late can tell it has been superseded.
    private var activeToken: UUID?
    /// The narration this session paused, and so owes a resume.
    private weak var heldPlayer: AudioPlayer?
    /// FIFO chain ensuring `restorePlayback` never overtakes `activateRecord`.
    private var lastSessionWork: Task<Void, Never>?

    public init(driver: any SessionDriver = SystemDriver()) {
        self.driver = driver
    }

    /// Pauses active narration (holding it until `releasePlaybackHold`) and
    /// activates `.record` off the main actor.
    public func beginCapture(pausing player: AudioPlayer?) async throws {
        if let player, player.isPlaying {
            heldPlayer = player
            player.pause(reason: .voiceInput)
        }

        let token = UUID()
        activeToken = token
        let driver = self.driver
        let previous = lastSessionWork
        let work = Task<Result<Void, Error>, Never>.detached(priority: .userInitiated) {
            await previous?.value
            do {
                try driver.activateRecord()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        lastSessionWork = Task { _ = await work.value }

        let result = await work.value
        if Task.isCancelled || activeToken != token {
            // Only restore here if `stopCapture()` hasn't already superseded `token`
            // (a stale capture must never enqueue a restore after a newer `beginCapture`).
            if activeToken == token {
                activeToken = nil
                if case .success = result {
                    enqueueRestore(deactivate: true)
                }
            }
            throw CancellationError()
        }

        if case let .failure(error) = result {
            activeToken = nil
            IssaLog.info("mic session record activation failed", ["error": error.localizedDescription])
            throw error
        }
    }

    /// Leaves `.record` and restores `.playback` without resuming the held
    /// audiobook (the reader is still reviewing/editing the transcript).
    public func stopCapture(deactivate: Bool = true) {
        guard activeToken != nil else { return }
        activeToken = nil
        enqueueRestore(deactivate: deactivate)
    }

    /// Releases any playback hold acquired for Ask by voice, chaining playback
    /// resume strictly after `.playback` category restore completes so playback
    /// never races `.record` or `setActive(false)`.
    public func releasePlaybackHold(resuming: Bool) {
        let player = resuming ? heldPlayer : nil
        heldPlayer = nil
        stopCapture(deactivate: player == nil)

        guard let player else { return }
        let pending = lastSessionWork
        Task { [weak self, weak player] in
            await pending?.value
            guard let self, self.activeToken == nil, let player, !player.isPlaying else { return }
            player.play(because: .askEnded)
        }
    }

    private func enqueueRestore(deactivate: Bool) {
        let driver = self.driver
        let previous = lastSessionWork
        lastSessionWork = Task.detached(priority: .userInitiated) {
            await previous?.value
            do {
                try driver.restorePlayback(deactivate: deactivate)
            } catch {
                IssaLog.info("mic session playback restore failed", ["error": error.localizedDescription])
            }
        }
    }
}
#endif

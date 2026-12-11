#if !os(tvOS)
import Foundation
import IssaAsk
import IssaPlayback
import Observation

/// Single-instance voice-capture controller owned by `AskCoordinator`.
///
/// Spoken words stream directly into the Ask question/follow-up box, never
/// auto-sending. Multi-window safe via `(ownerBookUUID, ownerSheetID)`.
@MainActor
@Observable
final class AskVoiceSession {
    enum Target: Equatable {
        case compose
        case followUp
    }

    enum Phase: Equatable {
        case idle
        case preparing
        case downloading
        case listening
        case finishing
        case notice(String)
        case unavailable(AskVoiceFailure)

        var isActive: Bool {
            switch self {
            case .preparing, .downloading, .listening, .finishing: true
            case .idle, .notice, .unavailable: false
            }
        }
    }

    struct Timings: Sendable {
        var trailingSilence: Duration = .milliseconds(2200)
        var initialSilence: Duration = .seconds(6)
        var maxDuration: Duration = .seconds(60)
        var finishingTimeout: Duration = .seconds(4)
    }

    private(set) var phase: Phase = .idle
    private(set) var target: Target = .compose
    private(set) var ownerBookUUID: String?
    private(set) var ownerSheetID: UUID?
    private(set) var finalizedText: String = ""
    private(set) var volatileText: String = ""
    private(set) var level: Float = 0
    private(set) var micReadyPulse = 0
    private(set) var pendingLaunchBookUUID: String?

    /// A dictation that finished with something heard: the transcript it left
    /// in the field, Apple's alternatives for its segments, and what the field
    /// held before it. Kept while that transcript is the last thing dictated,
    /// so that a correction is offered, and dictating again replaces it, only
    /// for as long as the reader has not touched it.
    private struct CompletedDictation {
        let transcript: String
        let segments: [AskVoiceAlternative.Segment]
        let basePrefix: String
    }

    private var basePrefix = ""
    private var cancelRestoreText = ""
    /// Apple's alternatives for the segments heard so far in this turn.
    private var heardSegments: [AskVoiceAlternative.Segment] = []
    private var lastDictation: CompletedDictation?
    /// What `stop(sending:)` asked for, until the turn ends one way or another.
    private var sendWhenHeard: (@MainActor () -> Void)?

    private let capture: any AskVoiceCapturing
    private let microphone: MicrophoneSession
    private let timings: Timings

    private var activeStream: AskVoiceStream?
    private var startupTask: Task<Void, Never>?
    private var consumeTask: Task<Void, Never>?
    private var silenceTask: Task<Void, Never>?
    private var maxDurationTask: Task<Void, Never>?
    private var finishingTask: Task<Void, Never>?
    private var lastLevelRearm: ContinuousClock.Instant?
    private var onTranscriptChange: (@MainActor (String) -> Void)?
    private var sessionToken = UUID()

    init(
        capture: any AskVoiceCapturing = AppleSpeechVoiceCapture(),
        microphone: MicrophoneSession = MicrophoneSession(),
        timings: Timings = Timings(),
    ) {
        self.capture = capture
        self.microphone = microphone
        self.timings = timings
    }

    var combinedText: String {
        AskVoiceText.join(basePrefix, AskVoiceText.join(finalizedText, volatileText))
    }

    var stableText: String {
        AskVoiceText.join(basePrefix, finalizedText)
    }

    func isListening(for target: Target, bookUUID: String? = nil, sheetID: UUID? = nil) -> Bool {
        guard phase.isActive, self.target == target else { return false }
        return matchesOwner(bookUUID: bookUUID, sheetID: sheetID)
    }

    func showsBanner(for target: Target, bookUUID: String? = nil, sheetID: UUID? = nil) -> Bool {
        guard self.target == target else { return false }
        switch phase {
        case .notice, .unavailable: return matchesOwner(bookUUID: bookUUID, sheetID: sheetID)
        default: return false
        }
    }

    /// Returns Apple's captured per-segment N-best alternatives ONLY while `text`
    /// still matches the untouched finalized voice transcript for `(bookUUID, target)`.
    func alternativeSegments(
        for text: String,
        bookUUID: String,
        target: Target,
    ) -> [AskVoiceAlternative.Segment] {
        guard let lastDictation,
              ownerBookUUID == bookUUID,
              self.target == target,
              text.trimmingCharacters(in: .whitespacesAndNewlines) == lastDictation.transcript
        else { return [] }
        return lastDictation.segments
    }

    func requestLaunch(for bookUUID: String) {
        pendingLaunchBookUUID = bookUUID
    }

    func consumePendingLaunch(for bookUUID: String) -> Bool {
        guard pendingLaunchBookUUID == bookUUID else { return false }
        pendingLaunchBookUUID = nil
        return true
    }

    func start(
        bookUUID: String,
        sheetID: UUID,
        target: Target,
        existingText: String,
        locale: Locale = .autoupdatingCurrent,
        hintsProvider: (@MainActor @Sendable () async -> [String])? = nil,
        pausing player: AudioPlayer?,
        onTranscript: @escaping @MainActor (String) -> Void,
    ) {
        let switchingOwner = ownerBookUUID != nil && !matchesOwner(bookUUID: bookUUID, sheetID: sheetID)
        if phase.isActive {
            cancel(restoreText: false)
        }
        if switchingOwner {
            microphone.releasePlaybackHold(resuming: false)
        }

        let trimmedExisting = existingText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Dictating again over a transcript the reader has not touched
        // replaces it, back to what the field held before.
        let replaced = lastDictation.flatMap { last in
            ownerBookUUID == bookUUID && self.target == target && trimmedExisting == last.transcript
                ? last : nil
        }

        let token = UUID()
        sessionToken = token
        ownerBookUUID = bookUUID
        ownerSheetID = sheetID
        self.target = target
        cancelRestoreText = trimmedExisting
        basePrefix = replaced?.basePrefix ?? trimmedExisting
        finalizedText = ""
        volatileText = ""
        heardSegments = []
        lastDictation = nil
        lastLevelRearm = nil
        level = 0
        onTranscriptChange = onTranscript
        phase = .preparing

        let asyncHints: (@Sendable () async -> [String])? = hintsProvider.map { provider in
            { @Sendable in await provider() }
        }

        startupTask = Task { [weak self] in
            guard let self else { return }
            if !self.capture.hasRecordPermissionSync {
                let granted = await self.capture.requestPermission()
                guard !Task.isCancelled, self.sessionToken == token else { return }
                guard granted else {
                    self.onTranscriptChange = nil
                    self.phase = .unavailable(.microphonePermissionDenied)
                    return
                }
            }
            do {
                try await self.microphone.beginCapture(pausing: player)
            } catch {
                guard !Task.isCancelled, self.sessionToken == token else { return }
                self.onTranscriptChange = nil
                self.phase = .unavailable(.audioUnavailable)
                return
            }

            let stream = self.capture.start(locale: locale, hintsProvider: asyncHints)
            self.activeStream = stream
            self.consumeTask = Task { [weak self] in
                for await event in stream.events {
                    guard let self, self.sessionToken == token else { break }
                    self.handle(event, token: token)
                }
                guard let self, self.sessionToken == token else { return }
                self.finishCleanup(token: token)
            }
        }
    }

    func stop() {
        switch phase {
        case .preparing, .downloading:
            cancel(restoreText: true)
        case .listening:
            cancelWatchdogs()
            let token = sessionToken
            phase = .finishing
            armFinishingWatchdog(token: token)
            let stream = activeStream
            Task { await stream?.stop() }
        case .idle, .finishing, .notice, .unavailable:
            break
        }
    }

    /// Stops listening and, if the turn ends with something heard, calls
    /// `send` once the transcript is in the field.
    ///
    /// The one way a voice turn sends. A turn that is cancelled, fails, hears
    /// nothing, or was still warming up never calls it, so nothing but a
    /// finished dictation can leave the field on its own.
    func stop(sending send: @escaping @MainActor () -> Void) {
        if phase == .listening || phase == .finishing { sendWhenHeard = send }
        stop()
    }

    func cancel(forBookUUID bookUUID: String? = nil, sheetID: UUID? = nil, restoreText: Bool = true) {
        if bookUUID != nil || sheetID != nil {
            guard matchesOwner(bookUUID: bookUUID, sheetID: sheetID) else { return }
        }
        sessionToken = UUID()
        startupTask?.cancel()
        startupTask = nil
        consumeTask?.cancel()
        consumeTask = nil
        if let stream = tearDownCapture() { Task { await stream.cancel() } }
        sendWhenHeard = nil
        let restored = cancelRestoreText
        let callback = onTranscriptChange
        finalizedText = ""
        volatileText = ""
        if restoreText { lastDictation = nil }
        onTranscriptChange = nil
        phase = .idle
        if restoreText { callback?(restored) }
    }

    func sheetClosed(bookUUID: String? = nil, sheetID: UUID? = nil, resumingPlayback: Bool) {
        if let bookUUID {
            if pendingLaunchBookUUID == bookUUID { pendingLaunchBookUUID = nil }
            guard ownerBookUUID == nil || matchesOwner(bookUUID: bookUUID, sheetID: sheetID) else { return }
        } else {
            pendingLaunchBookUUID = nil
        }
        cancel(restoreText: false)
        lastDictation = nil
        microphone.releasePlaybackHold(resuming: resumingPlayback)
        ownerBookUUID = nil
        ownerSheetID = nil
    }

    func clearNotice(forBookUUID bookUUID: String? = nil, sheetID: UUID? = nil) {
        if bookUUID != nil || sheetID != nil {
            guard matchesOwner(bookUUID: bookUUID, sheetID: sheetID) else { return }
        }
        if case .notice = phase { phase = .idle }
        else if case .unavailable = phase { phase = .idle }
    }

    // MARK: - Event handling

    private func handle(_ event: AskVoiceEvent, token: UUID) {
        guard sessionToken == token else { return }
        switch event {
        case .downloading:
            phase = .downloading
        case .ready:
            micReadyPulse &+= 1
            phase = .listening
            armSilenceWatchdog(token: token)
            maxDurationTask?.cancel()
            maxDurationTask = stopListening(after: timings.maxDuration, token: token)
        case let .transcript(finalized, volatile, segmentAlternatives):
            finalizedText = finalized
            volatileText = volatile
            if let seg = segmentAlternatives {
                if let idx = heardSegments.firstIndex(where: { $0.text == seg.text }) {
                    heardSegments[idx] = seg
                } else {
                    heardSegments.append(seg)
                }
            }
            onTranscriptChange?(combinedText)
            if phase == .listening {
                armSilenceWatchdog(token: token)
            }
        case let .level(newLevel):
            level = newLevel
            if phase == .listening, newLevel >= 0.25, hasHeardSpeech {
                let now = ContinuousClock.now
                if lastLevelRearm == nil || now - lastLevelRearm! >= .milliseconds(500) {
                    lastLevelRearm = now
                    armSilenceWatchdog(token: token)
                }
            }
        case let .failed(failure):
            tearDownCapture()
            sendWhenHeard = nil
            onTranscriptChange = nil
            phase = .unavailable(failure)
        }
    }

    private var hasHeardSpeech: Bool {
        !finalizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !volatileText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Stops the microphone and everything timing it, and hands back the
    /// stream that was feeding it, for a caller that has to cancel it.
    @discardableResult
    private func tearDownCapture() -> AskVoiceStream? {
        cancelWatchdogs()
        let stream = activeStream
        activeStream = nil
        stream?.stopEngineSync()
        microphone.stopCapture()
        level = 0
        return stream
    }

    /// The turn's stream has ended: what was heard stays in the field, or the
    /// reader is told nothing was.
    private func finishCleanup(token: UUID) {
        guard sessionToken == token, phase.isActive else { return }
        tearDownCapture()
        let send = sendWhenHeard
        sendWhenHeard = nil
        let callback = onTranscriptChange
        onTranscriptChange = nil
        guard hasHeardSpeech else {
            lastDictation = nil
            phase = .notice(AskAICopy.voiceDidntCatchThat)
            return
        }
        let finalCombined = combinedText
        finalizedText = AskVoiceText.join(finalizedText, volatileText)
        volatileText = ""
        lastDictation = CompletedDictation(
            transcript: finalCombined.trimmingCharacters(in: .whitespacesAndNewlines),
            segments: heardSegments,
            basePrefix: basePrefix,
        )
        callback?(finalCombined)
        phase = .idle
        // Last, with everything settled: sending asks the coordinator, which
        // cancels whatever voice turn the book still has.
        send?()
    }

    private func matchesOwner(bookUUID: String?, sheetID: UUID?) -> Bool {
        if let sheetID, let ownerSheetID { return sheetID == ownerSheetID }
        if let bookUUID, !bookUUID.isEmpty, let ownerBookUUID, !ownerBookUUID.isEmpty {
            return bookUUID == ownerBookUUID
        }
        return true
    }

    /// Stops the turn after the reader goes quiet: sooner once something has
    /// been heard, later while nothing has.
    private func armSilenceWatchdog(token: UUID) {
        silenceTask?.cancel()
        silenceTask = stopListening(
            after: hasHeardSpeech ? timings.trailingSilence : timings.initialSilence, token: token,
        )
    }

    /// Stops the turn if it is still listening when `delay` is up.
    private func stopListening(after delay: Duration, token: UUID) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.sessionToken == token, self.phase == .listening else { return }
            self.stop()
        }
    }

    private func armFinishingWatchdog(token: UUID) {
        finishingTask?.cancel()
        let timeout = timings.finishingTimeout
        finishingTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, !Task.isCancelled, self.sessionToken == token, self.phase == .finishing else { return }
            let hung = self.activeStream
            self.consumeTask?.cancel()
            self.consumeTask = nil
            self.finishCleanup(token: token)
            self.sessionToken = UUID()
            if let hung { Task { await hung.cancel() } }
        }
    }

    private func cancelWatchdogs() {
        silenceTask?.cancel(); silenceTask = nil
        maxDurationTask?.cancel(); maxDurationTask = nil
        finishingTask?.cancel(); finishingTask = nil
    }
}
#endif

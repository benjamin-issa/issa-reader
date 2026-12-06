#if !os(tvOS)
import CoreMedia
import Foundation
import IssaAsk
import IssaPlayback
import Testing
@testable import IssaReader_iOS

@Suite("AskVoiceSession and ExactRangeTranscript")
struct AskVoiceSessionTests {
    private struct MockDriver: MicrophoneSession.SessionDriver {
        func activateRecord() throws {}
        func restorePlayback(deactivate _: Bool) throws {}
    }

    private final class ScriptedCapture: AskVoiceCapturing, @unchecked Sendable {
        var hasRecordPermissionSync = true
        var grantPermission = true
        /// Whether asking the stream to stop ends it, as Apple's does once it
        /// has finalised. Off for a capture that hangs on stop.
        var finishesOnStop = true
        private let lock = NSLock()
        private var continuation: AsyncStream<AskVoiceEvent>.Continuation?
        private(set) var lastHints: [String] = []

        func requestPermission() async -> Bool { grantPermission }

        func start(
            locale _: Locale,
            hintsProvider: (@Sendable () async -> [String])?,
        ) -> AskVoiceStream {
            let (stream, cont) = AsyncStream<AskVoiceEvent>.makeStream()
            lock.lock()
            continuation = cont
            lock.unlock()
            Task {
                let hints = await hintsProvider?() ?? []
                self.lock.withLock { self.lastHints = hints }
            }
            return AskVoiceStream(
                events: stream,
                stop: { [weak self] in
                    if self?.finishesOnStop == true { self?.finish() }
                },
                cancel: { [weak self] in
                    self?.finish()
                },
                stopEngineSync: {},
            )
        }

        func emit(_ event: AskVoiceEvent) {
            lock.lock()
            let cont = continuation
            lock.unlock()
            cont?.yield(event)
        }

        /// Ends the turn's stream, which is how a capture says it is over.
        func finish() {
            lock.lock()
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.finish()
        }
    }

    @Test("ExactRangeTranscript never deletes an adjacent short finalized word like 'Who' when 'is' arrives")
    func exactRangeNeverDeletesAdjacentShortWord() {
        var acc = ExactRangeTranscript()
        let rWho = CMTimeRange(start: CMTime(seconds: 0.00, preferredTimescale: 600), duration: CMTime(seconds: 0.14, preferredTimescale: 600))
        let rIs = CMTimeRange(start: CMTime(seconds: 0.14, preferredTimescale: 600), duration: CMTime(seconds: 0.22, preferredTimescale: 600))
        let rName = CMTimeRange(start: CMTime(seconds: 0.36, preferredTimescale: 600), duration: CMTime(seconds: 0.60, preferredTimescale: 600))

        _ = acc.ingest(text: "Who", range: rWho, isFinal: true)
        _ = acc.ingest(text: "is", range: rIs, isFinal: true)
        let s1 = acc.ingest(text: "Kestrel?", range: rName, isFinal: true)
        #expect(s1.finalized == "Who is Kestrel?")

        // Apple's real DictationTranscriber re-emits finalized segments with the exact same range on finish
        _ = acc.ingest(text: "Who", range: rWho, isFinal: true)
        _ = acc.ingest(text: "is", range: rIs, isFinal: true)
        let s2 = acc.ingest(text: "Kestrel?", range: rName, isFinal: true)
        #expect(s2.finalized == "Who is Kestrel?")

        // Overlapping revision of a finalized span (e.g. punctuation added) replaces without duplicating
        let rNameRevised = CMTimeRange(start: CMTime(seconds: 0.36, preferredTimescale: 600), duration: CMTime(seconds: 0.68, preferredTimescale: 600))
        let s3 = acc.ingest(text: "Kestrel!", range: rNameRevised, isFinal: true)
        #expect(s3.finalized == "Who is Kestrel!")
    }

    @Test("streams transcript, promotes trailing volatile on finish, and exposes untouched alternatives")
    @MainActor
    func streamsAndFinalizesCleanly() async throws {
        let capture = ScriptedCapture()
        let session = AskVoiceSession(
            capture: capture,
            microphone: MicrophoneSession(driver: MockDriver()),
        )
        let sheetID = UUID()
        var latest = ""
        session.start(
            bookUUID: "b1", sheetID: sheetID, target: .compose, existingText: "",
            hintsProvider: { ["Kestrel", "Maren"] },
            pausing: nil,
        ) { latest = $0 }

        try await Task.sleep(for: .milliseconds(30))
        capture.emit(.ready)
        let altSegment = AskVoiceAlternative.Segment(text: "coastal?", alternatives: ["Kestrel?"])
        capture.emit(.transcript(finalized: "Who is", volatile: "coastal?", segmentAlternatives: altSegment))
        capture.finish()
        try await Task.sleep(for: .milliseconds(30))

        #expect(session.phase == .idle)
        #expect(latest == "Who is coastal?")
        #expect(capture.lastHints == ["Kestrel", "Maren"])
        #expect(session.alternativeSegments(for: "Who is coastal?", bookUUID: "b1", target: .compose) == [altSegment])
        #expect(session.alternativeSegments(for: "Edited manually", bookUUID: "b1", target: .compose).isEmpty)
        #expect(session.alternativeSegments(for: "Who is coastal?", bookUUID: "b2", target: .compose).isEmpty)

        // Dictating again over the untouched transcript replaces it, where
        // dictating after an edit would add to what is there.
        session.start(
            bookUUID: "b1", sheetID: sheetID, target: .compose, existingText: latest,
            pausing: nil,
        ) { latest = $0 }
        try await Task.sleep(for: .milliseconds(30))
        capture.emit(.ready)
        capture.emit(.transcript(finalized: "Who is Kestrel?", volatile: ""))
        capture.finish()
        try await Task.sleep(for: .milliseconds(30))
        #expect(latest == "Who is Kestrel?")
        #expect(session.alternativeSegments(for: "Who is Kestrel?", bookUUID: "b1", target: .compose).isEmpty)
    }

    @Test("stop(sending:) sends a dictation that finished with something heard, and nothing else")
    @MainActor
    func onlyAFinishedDictationSends() async throws {
        let capture = ScriptedCapture()
        let session = AskVoiceSession(
            capture: capture,
            microphone: MicrophoneSession(driver: MockDriver()),
        )
        let sheetID = UUID()
        var text = ""
        var sent: [String] = []
        func start(existing: String = "") {
            text = existing
            session.start(
                bookUUID: "b1", sheetID: sheetID, target: .compose, existingText: existing,
                pausing: nil,
            ) { text = $0 }
        }
        func settle() async throws { try await Task.sleep(for: .milliseconds(30)) }

        // Heard, then stopped to send: sent once, with the transcript already
        // in the field.
        start()
        try await settle()
        capture.emit(.ready)
        capture.emit(.transcript(finalized: "Who is", volatile: "Maren?"))
        try await settle()
        session.stop { sent.append(text) }
        try await settle()
        #expect(session.phase == .idle)
        #expect(sent == ["Who is Maren?"])

        // Stopped to send, then cancelled before the capture finished: the
        // cancel wins, whatever the stream does afterwards.
        capture.finishesOnStop = false
        start()
        try await settle()
        capture.emit(.ready)
        capture.emit(.transcript(finalized: "Does she", volatile: ""))
        try await settle()
        session.stop { sent.append(text) }
        #expect(session.phase == .finishing)
        session.cancel(forBookUUID: "b1", sheetID: sheetID, restoreText: false)
        capture.finish()
        try await settle()
        #expect(session.phase == .idle)
        #expect(sent == ["Who is Maren?"])

        // Still warming up: there is nothing heard to send, so the typed draft
        // goes back in the field and stays there.
        capture.finishesOnStop = true
        start(existing: "A typed draft")
        session.stop { sent.append(text) }
        try await settle()
        #expect(session.phase == .idle)
        #expect(text == "A typed draft")
        #expect(sent == ["Who is Maren?"])

        // Nothing heard: the reader is told so, and nothing is sent.
        start()
        try await settle()
        capture.emit(.ready)
        try await settle()
        session.stop { sent.append(text) }
        try await settle()
        #expect(session.phase == .notice(AskAICopy.voiceDidntCatchThat))
        #expect(sent == ["Who is Maren?"])

        // A capture that fails after being asked to stop sends nothing either.
        capture.finishesOnStop = false
        start()
        try await settle()
        capture.emit(.ready)
        capture.emit(.transcript(finalized: "And then", volatile: ""))
        try await settle()
        session.stop { sent.append(text) }
        capture.emit(.failed(.audioUnavailable))
        capture.finish()
        try await settle()
        #expect(session.phase == .unavailable(.audioUnavailable))
        #expect(sent == ["Who is Maren?"])
    }

    @Test("cancel restores pre-existing typed draft and another sheet cannot interrupt active capture")
    @MainActor
    func cancelAndMultiWindowOwnership() async throws {
        let capture = ScriptedCapture()
        let session = AskVoiceSession(
            capture: capture,
            microphone: MicrophoneSession(driver: MockDriver()),
        )
        let sheetA = UUID(), sheetB = UUID()
        var text = "Original draft"
        session.start(
            bookUUID: "b1", sheetID: sheetA, target: .compose, existingText: text,
            pausing: nil,
        ) { text = $0 }
        try await Task.sleep(for: .milliseconds(30))
        capture.emit(.ready)
        capture.emit(.transcript(finalized: "extra words", volatile: ""))
        try await Task.sleep(for: .milliseconds(20))

        // Unrelated window closing must not cancel sheetA
        session.sheetClosed(bookUUID: "b2", sheetID: sheetB, resumingPlayback: true)
        #expect(session.phase == .listening)

        // Owner cancel restores original text
        session.cancel(forBookUUID: "b1", sheetID: sheetA, restoreText: true)
        #expect(session.phase == .idle)
        #expect(text == "Original draft")
    }

    @Test("a question asked while Ask by voice has narration paused is still bounded by the sentence it stopped on")
    @MainActor
    func voicePauseKeepsTheNarratedBoundary() async throws {
        let (model, directory) = try await SpreadPagingTests.opened(pagesShown: 1)
        defer { try? FileManager.default.removeItem(at: directory) }
        let readalong = try #require(model.readalong)
        let href = TestEPUB.href(of: TestEPUB.Chapter(id: "one", title: "", body: ""))
        await readalong.seek(toFragment: "a0", inDocument: href)
        readalong.player.play()
        defer { readalong.player.pause() }
        let heard = try #require(model.readingBoundary())
        #expect(heard.kind == .narratedSentence)

        // The reader's own pause hands the bound back to the page, which runs
        // on past the sentence the voice had reached.
        readalong.player.pause()
        let page = try #require(model.readingBoundary())
        #expect(page.kind == .pageEnd)
        #expect(page.charOffset > heard.charOffset)

        // The voice's pause does not: the reader has heard no more than before.
        readalong.player.play()
        let microphone = MicrophoneSession(driver: MockDriver())
        try await microphone.beginCapture(pausing: readalong.player)
        #expect(!readalong.player.isPlaying)
        #expect(model.readingBoundary() == heard)

        // And it ends with the hold: narration resumed is narration again.
        microphone.releasePlaybackHold(resuming: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(readalong.player.isPlaying)
        #expect(model.readingBoundary()?.kind == .narratedSentence)
    }

    @Test("denied microphone permission moves to .unavailable(.microphonePermissionDenied)")
    @MainActor
    func deniedPermission() async throws {
        let capture = ScriptedCapture()
        capture.hasRecordPermissionSync = false
        capture.grantPermission = false
        let session = AskVoiceSession(
            capture: capture,
            microphone: MicrophoneSession(driver: MockDriver()),
        )
        session.start(bookUUID: "b1", sheetID: UUID(), target: .compose, existingText: "", pausing: nil) { _ in }
        try await Task.sleep(for: .milliseconds(30))
        #expect(session.phase == .unavailable(.microphonePermissionDenied))
    }
}
#endif

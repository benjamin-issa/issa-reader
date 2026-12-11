#if !os(tvOS)
import AVFoundation
import CoreMedia
import Foundation
import IssaAsk
import IssaCore
import Speech

/// Reasons on-device voice capture cannot start or complete.
enum AskVoiceFailure: Equatable, Sendable {
    case microphonePermissionDenied
    case speechUnsupported
    case modelDownloadFailed
    case audioUnavailable

    @MainActor
    var message: String {
        switch self {
        case .microphonePermissionDenied: AskAICopy.voiceMicDenied
        case .speechUnsupported: AskAICopy.voiceUnsupported
        case .modelDownloadFailed: AskAICopy.voiceDownloadFailed
        case .audioUnavailable: AskAICopy.voiceAudioUnavailable
        }
    }
}

/// Live events emitted by `AskVoiceCapturing` during one capture turn. The
/// turn is over when the stream of them ends; there is no event to say so.
enum AskVoiceEvent: Equatable, Sendable {
    case downloading
    case ready
    case transcript(
        finalized: String,
        volatile: String,
        segmentAlternatives: AskVoiceAlternative.Segment? = nil,
    )
    case level(Float)
    case failed(AskVoiceFailure)
}

/// Handle for one active capture turn.
struct AskVoiceStream: Sendable {
    let events: AsyncStream<AskVoiceEvent>
    let stop: @Sendable () async -> Void
    let cancel: @Sendable () async -> Void
    /// Synchronously stops `AVAudioEngine` before restoring `.playback`.
    let stopEngineSync: @Sendable () -> Void
}

/// Abstraction over Apple's on-device Speech capture so `AskVoiceSession` can
/// be unit-tested deterministically without real microphone hardware.
protocol AskVoiceCapturing: Sendable {
    var hasRecordPermissionSync: Bool { get }
    func requestPermission() async -> Bool
    func start(
        locale: Locale,
        hintsProvider: (@Sendable () async -> [String])?,
    ) -> AskVoiceStream
}

/// Joins transcript segments cleanly without doubling spaces or putting a space
/// before standalone punctuation.
enum AskVoiceText {
    private static let leadingAttachPunctuation = ".,?!;:…)]}”’'"

    static func separator(between lhs: String, and rhs: String) -> String {
        guard !lhs.isEmpty, !rhs.isEmpty else { return "" }
        if let first = rhs.first, leadingAttachPunctuation.contains(first) {
            return ""
        }
        return " "
    }

    static func join(_ lhs: String, _ rhs: String) -> String {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return a + separator(between: a, and: b) + b
    }
}

/// Exact-range transcript accumulator matching `DictationTranscriber`'s real
/// stream contract: Apple emits finalized segments with their `CMTimeRange`
/// (re-emitting or revising overlapping ranges on close) and emits the current
/// unfinalized tail as `isFinal == false`.
///
/// Adjacent touching words (e.g. `[0.00, 0.14] "Who"` + `[0.14, 0.36] "is"`)
/// have 0.00 s overlap and can never delete one another; truly overlapping
/// revisions (`overlap > 20 ms`) replace cleanly without duplicating text.
struct ExactRangeTranscript: Sendable {
    private struct Segment: Sendable {
        let start: Double
        let end: Double
        let hasValidRange: Bool
        let text: String
    }

    private var finals: [Segment] = []
    private var volatile = ""

    mutating func ingest(text raw: String, range: CMTimeRange, isFinal: Bool) -> (finalized: String, volatile: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            if !text.isEmpty {
                let s = range.start.seconds
                let e = range.end.seconds
                let valid = range.isValid && !range.isIndefinite && s.isFinite && e.isFinite && e >= s
                if valid {
                    finals.removeAll { existing in
                        guard existing.hasValidRange else { return false }
                        let overlap = min(existing.end, e) - max(existing.start, s)
                        if overlap > 0.02 { return true }
                        return abs(existing.start - s) < 0.02 && abs(existing.end - e) < 0.02
                    }
                    finals.append(Segment(start: s, end: e, hasValidRange: true, text: text))
                    finals.sort { ($0.start, $0.end) < ($1.start, $1.end) }
                } else {
                    let fallback = (finals.last?.end ?? 0) + 0.001
                    finals.append(Segment(start: fallback, end: fallback, hasValidRange: false, text: text))
                }
            }
            volatile = ""
        } else {
            volatile = text
        }
        let stable = finals.reduce("") { AskVoiceText.join($0, $1.text) }
        return (stable, volatile)
    }
}

/// On-device speech recognizer built directly on Apple's iOS 26 / macOS 26
/// `SpeechAnalyzer` + `DictationTranscriber` with spoiler-bounded book hints.
struct AppleSpeechVoiceCapture: AskVoiceCapturing {
    var hasRecordPermissionSync: Bool {
        #if os(iOS)
        AVAudioApplication.shared.recordPermission == .granted
        #elseif os(macOS)
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        #else
        false
        #endif
    }

    func requestPermission() async -> Bool {
        #if os(iOS)
        switch AVAudioApplication.shared.recordPermission {
        case .granted: true
        case .denied: false
        case .undetermined: await AVAudioApplication.requestRecordPermission()
        @unknown default: false
        }
        #elseif os(macOS)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .denied, .restricted: false
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        @unknown default: false
        }
        #else
        false
        #endif
    }

    func start(
        locale: Locale,
        hintsProvider: (@Sendable () async -> [String])?,
    ) -> AskVoiceStream {
        let engineHandle = EngineHandle()
        let controller = CaptureController(engineHandle: engineHandle)
        let stream = AsyncStream<AskVoiceEvent> { continuation in
            let runTask = Task {
                await controller.start(
                    locale: locale,
                    hintsProvider: hintsProvider,
                    continuation: continuation,
                )
            }
            continuation.onTermination = { _ in
                runTask.cancel()
            }
        }
        return AskVoiceStream(
            events: stream,
            stop: { await controller.stop() },
            cancel: { await controller.cancel() },
            stopEngineSync: { engineHandle.stopAndDetach() },
        )
    }
}

/// Thread-safe handle synchronizing `AVAudioEngine` startup and synchronous
/// teardown before `.playback` audio-session restore.
private final class EngineHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var stopped = false

    func installAndStart(_ engine: AVAudioEngine) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if stopped {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            return false
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            throw error
        }
        self.engine = engine
        return true
    }

    func stopAndDetach() {
        lock.lock()
        stopped = true
        let current = engine
        engine = nil
        lock.unlock()
        guard let current else { return }
        current.inputNode.removeTap(onBus: 0)
        current.stop()
    }
}

/// Runs one `SpeechAnalyzer` + `DictationTranscriber` capture turn cleanly.
private actor CaptureController {
    private let engineHandle: EngineHandle
    private var isCancelled = false
    private var isStopped = false
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private var resultsTask: Task<Void, Never>?
    private var downloadProgress: Progress?
    private var observers: [NSObjectProtocol] = []

    init(engineHandle: EngineHandle) {
        self.engineHandle = engineHandle
    }

    func start(
        locale: Locale,
        hintsProvider: (@Sendable () async -> [String])?,
        continuation: AsyncStream<AskVoiceEvent>.Continuation,
    ) async {
        defer {
            stopAudio()
            downloadProgress = nil
            resultsTask?.cancel()
            resultsTask = nil
            analyzer = nil
            continuation.finish()
        }
        guard !isCancelled, !isStopped else { return }

        // 1. Resolve supported locale & ensure on-device asset is installed.
        guard let resolved = await resolveLocale(preferred: locale) else {
            if !isCancelled { continuation.yield(.failed(.speechUnsupported)) }
            return
        }
        let transcriber = DictationTranscriber(
            locale: resolved,
            contentHints: [.shortForm],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.volatileResults, .alternativeTranscriptions],
            attributeOptions: [],
        )
        let status = await AssetInventory.status(forModules: [transcriber])
        switch status {
        case .installed:
            break
        case .supported, .downloading:
            continuation.yield(.downloading)
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    downloadProgress = request.progress
                    try await request.downloadAndInstall()
                    downloadProgress = nil
                }
            } catch {
                downloadProgress = nil
                if !isCancelled {
                    IssaLog.info("ask voice asset install failed", ["kind": String(describing: type(of: error))])
                    continuation.yield(.failed(.modelDownloadFailed))
                }
                return
            }
        case .unsupported:
            if !isCancelled { continuation.yield(.failed(.speechUnsupported)) }
            return
        @unknown default:
            break
        }
        guard !isCancelled, !isStopped else { return }

        // 2. Kick off fast hint resolution concurrently while starting the mic
        //    engine immediately into the bounded `AnalyzerInput` stream so
        //    opening words are never dropped while hints or the analyzer warm.
        async let fetchedHints = hintsProvider?() ?? []

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.channelCount > 0, hwFormat.sampleRate > 0 else {
            if !isCancelled { continuation.yield(.failed(.audioUnavailable)) }
            return
        }
        let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber],
            considering: hwFormat,
        ) ?? hwFormat
        guard !isCancelled, !isStopped else { return }

        let (inputSequence, inputCont) = AsyncStream<AnalyzerInput>.makeStream(
            bufferingPolicy: .bufferingOldest(1024),
        )
        self.inputContinuation = inputCont

        let tapAdapter = TapAdapter(
            targetFormat: targetFormat,
            inputContinuation: inputCont,
            eventContinuation: continuation,
        )
        Self.installTap(on: inputNode, adapter: tapAdapter)
        installObservers(for: engine)

        do {
            let started = try engineHandle.installAndStart(engine)
            guard started else { return }
        } catch {
            if !isCancelled {
                IssaLog.info("ask voice engine start failed", ["kind": String(describing: type(of: error))])
                continuation.yield(.failed(.audioUnavailable))
            }
            return
        }

        // 3. Apply spoiler-bounded book hints and start SpeechAnalyzer on the
        //    already-buffering `inputSequence`.
        let hints = await fetchedHints
        guard !isCancelled else { return }

        let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
        let speechAnalyzer = SpeechAnalyzer(modules: [transcriber], options: options)
        self.analyzer = speechAnalyzer

        if !hints.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = hints
            do {
                try await speechAnalyzer.setContext(context)
            } catch {
                IssaLog.info("ask voice setContext failed", ["kind": String(describing: type(of: error))])
            }
        }

        do {
            try await speechAnalyzer.prepareToAnalyze(in: targetFormat)
        } catch {
            if !isCancelled {
                IssaLog.info("ask voice prepareToAnalyze failed", ["kind": String(describing: type(of: error))])
                continuation.yield(.failed(.audioUnavailable))
            }
            return
        }
        guard !isCancelled else { return }

        let consumer = Task { await self.consume(transcriber, continuation: continuation) }
        self.resultsTask = consumer

        do {
            try await speechAnalyzer.start(inputSequence: inputSequence)
        } catch {
            if !isCancelled {
                IssaLog.info("ask voice analyzer start failed", ["kind": String(describing: type(of: error))])
                continuation.yield(.failed(.audioUnavailable))
            }
            return
        }

        if isStopped {
            inputContinuation?.finish()
            inputContinuation = nil
            try? await speechAnalyzer.finalizeAndFinishThroughEndOfInput()
        } else {
            continuation.yield(.ready)
        }

        await consumer.value
    }

    func stop() async {
        guard !isCancelled, !isStopped else { return }
        isStopped = true
        stopAudio()
        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
    }

    func cancel() async {
        guard !isCancelled else { return }
        isCancelled = true
        downloadProgress?.cancel()
        downloadProgress = nil
        stopAudio()
        if let analyzer {
            await analyzer.cancelAndFinishNow()
        }
        resultsTask?.cancel()
        resultsTask = nil
        analyzer = nil
    }

    private func consume(
        _ transcriber: DictationTranscriber,
        continuation: AsyncStream<AskVoiceEvent>.Continuation,
    ) async {
        var transcript = ExactRangeTranscript()
        do {
            for try await result in transcriber.results {
                guard !isCancelled else { return }
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                let state = transcript.ingest(text: text, range: result.range, isFinal: result.isFinal)
                if result.isFinal {
                    let alts = result.alternatives
                        .map { String($0.characters).trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty && $0.caseInsensitiveCompare(text) != .orderedSame }
                    let seg = (!text.isEmpty && !alts.isEmpty)
                        ? AskVoiceAlternative.Segment(text: text, alternatives: alts)
                        : nil
                    continuation.yield(.transcript(finalized: state.finalized, volatile: state.volatile, segmentAlternatives: seg))
                } else {
                    continuation.yield(.transcript(finalized: state.finalized, volatile: state.volatile))
                }
            }
        } catch {
            guard !isCancelled else { return }
            IssaLog.info("ask voice results failed", ["kind": String(describing: type(of: error))])
            continuation.yield(.failed(.audioUnavailable))
        }
    }

    private func resolveLocale(preferred: Locale) async -> Locale? {
        var candidates = [preferred]
        for id in Locale.preferredLanguages {
            let loc = Locale(identifier: id)
            if !candidates.contains(where: { $0.identifier == loc.identifier }) {
                candidates.append(loc)
            }
        }
        for candidate in candidates {
            if let resolved = await DictationTranscriber.supportedLocale(equivalentTo: candidate) {
                return resolved
            }
        }
        return nil
    }

    private func stopAudio() {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        engineHandle.stopAndDetach()
        inputContinuation?.finish()
        inputContinuation = nil
    }

    private func installObservers(for engine: AVAudioEngine) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil,
        ) { [weak self] _ in
            Task { await self?.stop() }
        })
        #if os(iOS)
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: nil,
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            Task { await self?.stop() }
        })
        #endif
    }

    private nonisolated static func installTap(on node: AVAudioInputNode, adapter: TapAdapter) {
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            adapter.handle(buffer)
        }
    }
}

/// Converts live PCM buffers to `SpeechAnalyzer`'s format and emits throttled RMS levels.
private final class TapAdapter: @unchecked Sendable {
    private let targetFormat: AVAudioFormat
    private let inputContinuation: AsyncStream<AnalyzerInput>.Continuation
    private let eventContinuation: AsyncStream<AskVoiceEvent>.Continuation
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var lastFormat: AVAudioFormat?
    private var lastLevelEmit: ContinuousClock.Instant = .now - .seconds(1)

    init(
        targetFormat: AVAudioFormat,
        inputContinuation: AsyncStream<AnalyzerInput>.Continuation,
        eventContinuation: AsyncStream<AskVoiceEvent>.Continuation,
    ) {
        self.targetFormat = targetFormat
        self.inputContinuation = inputContinuation
        self.eventContinuation = eventContinuation
    }

    func handle(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return }
        emitLevelIfDue(buffer)
        guard let converted = convert(buffer) else { return }
        inputContinuation.yield(AnalyzerInput(buffer: converted))
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == targetFormat {
            return copy(buffer)
        }
        lock.lock()
        if converter == nil || lastFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
            lastFormat = buffer.format
        }
        let active = converter
        lock.unlock()
        guard let active else { return nil }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = max(AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16, 1)
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }
        var error: NSError?
        var provided = false
        let status = active.convert(to: output, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, output.frameLength > 0 else { return nil }
        return output
    }

    private func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        out.frameLength = buffer.frameLength
        let src = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let dst = UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList)
        guard src.count == dst.count else { return nil }
        for i in 0 ..< src.count {
            let bytes = min(Int(src[i].mDataByteSize), Int(dst[i].mDataByteSize))
            guard bytes > 0, let s = src[i].mData, let d = dst[i].mData else { continue }
            memcpy(d, s, bytes)
            dst[i].mDataByteSize = UInt32(bytes)
        }
        return out
    }

    private func emitLevelIfDue(_ buffer: AVAudioPCMBuffer) {
        let now = ContinuousClock.now
        lock.lock()
        let due = (now - lastLevelEmit) >= .milliseconds(50)
        if due { lastLevelEmit = now }
        lock.unlock()
        guard due else { return }
        eventContinuation.yield(.level(Self.normalizedRMS(buffer)))
    }

    static func normalizedRMS(_ buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        var sum: Float = 0
        if let ch = buffer.floatChannelData?[0] {
            let stride = buffer.format.isInterleaved ? max(Int(buffer.format.channelCount), 1) : 1
            for i in 0 ..< frames { let s = ch[i * stride]; sum += s * s }
        } else if let ch = buffer.int16ChannelData?[0] {
            let stride = buffer.format.isInterleaved ? max(Int(buffer.format.channelCount), 1) : 1
            let scale: Float = 1.0 / Float(Int16.max)
            for i in 0 ..< frames { let s = Float(ch[i * stride]) * scale; sum += s * s }
        } else {
            return 0
        }
        let rms = sqrt(sum / Float(frames))
        let db = 20 * log10(max(rms, 1e-5))
        return min(max((db + 50) / 45, 0), 1)
    }
}
#endif

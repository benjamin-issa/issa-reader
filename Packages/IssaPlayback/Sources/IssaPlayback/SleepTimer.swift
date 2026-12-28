import Foundation
import IssaCore
import Observation

/// Stops playback after a set time, or at the end of the current chapter.
///
/// Fades out over the last few seconds rather than cutting off mid-word, which
/// is the difference between falling asleep to a book and being jolted by
/// silence.
@Observable
@MainActor
public final class SleepTimer {
    public enum Mode: Hashable, Sendable {
        case off
        case duration(TimeInterval)
        /// Stop when the chapter being narrated finishes.
        case endOfChapter

        public var title: String {
            switch self {
            case .off: "Off"
            case let .duration(seconds): "\(Int(seconds / 60)) min"
            case .endOfChapter: "End of chapter"
            }
        }
    }

    public private(set) var mode: Mode = .off
    /// Seconds left, for the countdown a listener glances at.
    public private(set) var remaining: TimeInterval?

    public static let presets: [Mode] = [
        .duration(5 * 60), .duration(15 * 60), .duration(30 * 60),
        .duration(45 * 60), .duration(60 * 60), .endOfChapter,
    ]

    private var task: Task<Void, Never>?
    private let onExpire: @MainActor () -> Void
    private let fade: @MainActor (Float) -> Void

    /// - Parameters:
    ///   - onExpire: called when the timer runs out; pauses playback.
    ///   - fade: called with a 0...1 volume multiplier during the fade-out.
    public init(
        onExpire: @escaping @MainActor () -> Void,
        fade: @escaping @MainActor (Float) -> Void = { _ in },
    ) {
        self.onExpire = onExpire
        self.fade = fade
    }

    /// The last stretch is faded rather than cut.
    static let fadeDuration: TimeInterval = 8

    /// Told when the listener sets a timer. Not when one is carried from one
    /// engine to the next for the same book, which nobody set again.
    public var onChosen: (@MainActor (Mode) -> Void)?

    /// Sets the timer, by the listener's own hand.
    public func choose(_ mode: Mode) {
        start(mode)
        if mode != .off { onChosen?(mode) }
    }

    public func start(_ mode: Mode) {
        cancel()
        self.mode = mode
        // Said, with its cancelling and its fade below: a timer is the one
        // thing in the app that turns a book down on purpose, so a log that
        // is asked why a book went quiet has to be able to rule it in or out.
        if mode != .off { IssaLog.info("sleep timer set", ["mode": Self.describe(mode)]) }
        guard case let .duration(seconds) = mode else {
            // End-of-chapter is driven by the coordinator reaching a boundary,
            // not by a clock.
            remaining = nil
            return
        }

        remaining = seconds
        task = Task { [weak self] in
            let step: TimeInterval = 1
            var left = seconds
            var fading = false
            while left > 0, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(step))
                guard let self, !Task.isCancelled else { return }
                // Only while something is actually playing. This counted
                // wall-clock time regardless, so pausing to answer the door and
                // coming back twenty minutes later found the timer had run out,
                // faded the volume down, paused an already-paused player and
                // called `reset()` — which sets the mode to off. The moon icon
                // then read "not armed", and the listener pressed play believing
                // it still was.
                guard isPlaying?() ?? true else { continue }
                left -= step
                remaining = max(0, left)
                if left <= Self.fadeDuration {
                    if !fading {
                        fading = true
                        IssaLog.info("sleep timer fading", ["left": String(format: "%.0f", left)])
                    }
                    fade(Float(max(0, left / Self.fadeDuration)))
                }
            }
            guard let self, !Task.isCancelled else { return }
            fade(1)
            onExpire()
            reset()
        }
    }

    /// Whether audio is playing, so a paused book does not burn the timer.
    ///
    /// A closure rather than a coordinator reference: this type is deliberately
    /// ignorant of which kind of book it is timing, and `NowPlayingController`
    /// already holds whichever coordinator is live.
    public var isPlaying: (@MainActor () -> Bool)?

    /// Called when a chapter boundary is crossed, for the end-of-chapter mode.
    public func chapterDidEnd() {
        guard mode == .endOfChapter else { return }
        onExpire()
        reset()
    }

    public func cancel() {
        // Only for a timer that was set: `start` and `NowPlayingController`
        // both cancel as a matter of course, armed or not.
        if mode != .off { IssaLog.info("sleep timer cancelled", ["mode": Self.describe(mode)]) }
        task?.cancel()
        task = nil
        fade(1)
        reset()
    }

    /// A mode as the log names it.
    private static func describe(_ mode: Mode) -> String {
        switch mode {
        case .off: "off"
        case let .duration(seconds): String(format: "duration %.0f s", seconds)
        case .endOfChapter: "endOfChapter"
        }
    }

    private func reset() {
        mode = .off
        remaining = nil
    }

    /// "12:30" for a glance in the dark.
    public var remainingText: String? {
        guard let remaining else { return nil }
        let total = Int(remaining.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

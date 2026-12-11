import Foundation
import Synchronization

/// What the system said to one request for the Watch's long-form session.
public struct LongFormAnswer: Equatable, Sendable {
    public var activated: Bool
    /// The error's domain, where the system gave one with its answer.
    public var errorDomain: String?
    /// The error's code, where the system gave one with its answer.
    public var errorCode: Int?

    public init(activated: Bool, errorDomain: String? = nil, errorCode: Int? = nil) {
        self.activated = activated
        self.errorDomain = errorDomain
        self.errorCode = errorCode
    }

    /// The answer as the system's completion handler gives it.
    public init(activated: Bool, error: (any Error)?) {
        let ns = error.map { $0 as NSError }
        self.init(activated: activated, errorDomain: ns?.domain, errorCode: ns?.code)
    }
}

/// What came of asking for the Watch's long-form session: the answer that
/// counts, and the one before it where there were two.
public struct LongFormActivation: Equatable, Sendable {
    /// The answer that was used: the second request's, where there was one.
    public var answer: LongFormAnswer
    /// The first request's answer, where it was refused in the spoken-audio
    /// mode and the session was asked for again in the plain one.
    public var firstAnswer: LongFormAnswer?

    public init(answer: LongFormAnswer, firstAnswer: LongFormAnswer? = nil) {
        self.answer = answer
        self.firstAnswer = firstAnswer
    }

    public var activated: Bool { answer.activated }
}

/// Whether the Watch's long-form audio session is active, as far as this
/// process has been told.
///
/// On the iPhone a session is activated where the book is played: `play`
/// calls `setActive(true)` and has its answer on the spot. The Watch cannot
/// do that. Its long-form session is activated by a call that returns later,
/// possibly after the wearer has chosen headphones from a picker the system
/// put up, and `play` cannot wait. So the activation happens first, its
/// outcome is kept here, and `AudioPlayer.activateAudioSession()` answers
/// from it: a play that arrives before an activation has succeeded is
/// refused, and no player is started over a session the Watch does not have.
///
/// Compiled on every platform, though only watchOS uses it, so that the rule
/// is tested where the package's tests run.
final class LongFormSession: Sendable {
    private let active = Atomic<Bool>(false)
    private let plainModeGiven = Atomic<Bool>(false)
    /// Seconds on a clock that only goes forward. A test hands in its own.
    private let now: @Sendable () -> TimeInterval

    /// How soon a refusal in the spoken-audio mode has to come back to be
    /// asked again in the plain one.
    static let quickRefusal: TimeInterval = 1

    init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    /// Whether the last activation succeeded and nothing has ended the
    /// session since.
    var isActive: Bool { active.load(ordering: .relaxed) }

    /// Whether this process has had the spoken-audio mode refused and the
    /// plain one given. From then on the category is set in the plain mode
    /// wherever it is set: for every new player, and after the audio
    /// services reset and the engine is rebuilt.
    var needsPlainMode: Bool { plainModeGiven.load(ordering: .relaxed) }

    /// How a request for the session is made, and the one change of mode a
    /// refusal is allowed.
    struct Requests: Sendable {
        /// The system's asynchronous activation, and what it answered.
        var request: @Sendable () async -> LongFormAnswer
        /// Whether the category's mode is spoken audio now.
        var isSpokenAudio: @Sendable () -> Bool
        /// Sets the category again in the plain mode, with the same category,
        /// policy and options. False when the Watch would not take it.
        var useDefaultMode: @Sendable () -> Bool
    }

    /// Asks for the session and keeps the answer.
    ///
    /// A refusal while the mode is spoken audio is asked once more in the
    /// plain mode, which is how Apple's own Watch sample sets the category:
    /// a Watch refusing the one may give the other, and nothing the Watch
    /// says beforehand tells them apart. Once, so a press of Play is never
    /// more than two requests; and only a refusal that came back within a
    /// second. The system's list of outputs, dismissed, is refused too, and
    /// a person takes longer than that to dismiss it: asking again would put
    /// it straight back up. The plain mode, once given, is kept for the
    /// process (`needsPlainMode`), so later requests go straight to it.
    func activate(_ requests: Requests) async -> LongFormActivation {
        let askedAt = now()
        let first = await requests.request()
        var outcome = LongFormActivation(answer: first)
        if !first.activated, now() - askedAt < Self.quickRefusal,
           requests.isSpokenAudio(), requests.useDefaultMode() {
            outcome = LongFormActivation(answer: await requests.request(), firstAnswer: first)
            if outcome.activated { plainModeGiven.store(true, ordering: .relaxed) }
        }
        active.store(outcome.activated, ordering: .relaxed)
        return outcome
    }

    /// Asks for the session and keeps the answer, with no second request.
    ///
    /// - Parameter request: the system's asynchronous activation, reporting
    ///   whether it was given.
    /// - Returns: that report.
    func activate(using request: @escaping @Sendable () async -> Bool) async -> Bool {
        await activate(Requests(
            request: { LongFormAnswer(activated: await request()) },
            isSpokenAudio: { false },
            useDefaultMode: { false })).activated
    }

    /// The session is no longer this app's: it was given back, interrupted,
    /// or lost with its route.
    func ended() {
        active.store(false, ordering: .relaxed)
    }
}

import Foundation
import Testing

@testable import IssaPlayback

/// The Watch's audio session is activated by a call that answers later, and
/// `play` cannot wait for it. So the answer is kept, and a play is refused
/// until it is yes.
///
/// On watchOS `AudioPlayer.activateAudioSession()` reads a `LongFormSession`
/// and `activateLongFormSession()` fills it from the system. Neither runs on
/// the Mac these tests run on, which has no audio session to activate. What
/// runs here is the same `LongFormSession`, read by a player through the same
/// seam, with the system's answer supplied by the test.
@MainActor
@Suite("A play waits for the Watch's audio session")
struct LongFormSessionTests {
    init() { StartChecks.byHand() }

    /// A player with a file loaded, whose plays ask `session` as the Watch's do.
    private func player(asking session: LongFormSession) async -> AudioPlayer {
        let player = AudioPlayer()
        player.activateSession = { session.isActive }
        let outcome = await player.load(url: SilentAudio.url, href: "silence.wav")
        #expect(outcome == .loaded)
        return player
    }

    @Test("a session nobody has activated is not active")
    func startsInactive() {
        #expect(!LongFormSession().isActive)
    }

    @Test("the activation's answer is kept, and handed back")
    func keepsTheAnswer() async {
        let session = LongFormSession()
        let given = await session.activate { true }
        #expect(given)
        #expect(session.isActive)
        let refused = await session.activate { false }
        #expect(!refused)
        #expect(!session.isActive, "an activation the system refused left the session counted as active")
    }

    @Test("a play before the session is active starts nothing, and says the audio was not given")
    func playIsRefusedUntilActivated() async {
        let session = LongFormSession()
        let player = await player(asking: session)

        player.play()

        #expect(!player.isPlaying)
        #expect(player.engineRate == 0, "the player was started over a session the Watch does not have")
        #expect(player.startFailure == .audioBusy)
    }

    @Test("once the activation has succeeded the same play plays")
    func playAfterActivationPlays() async {
        let session = LongFormSession()
        let player = await player(asking: session)
        player.play()
        #expect(!player.isPlaying)

        _ = await session.activate { true }
        player.play()

        #expect(player.isPlaying)
    }

    /// The wearer dismissed the picker, or nothing can play: the activation
    /// answers no, and the play that follows is refused like the first.
    @Test("an activation the system refuses leaves the play refused")
    func refusedActivation() async {
        let session = LongFormSession()
        let player = await player(asking: session)

        _ = await session.activate { false }
        player.play()

        #expect(!player.isPlaying)
        #expect(player.engineRate == 0)
    }

    /// Interrupted, given back, or lost with its headphones: the session is
    /// no longer the app's, and a play needs a new activation. This is what
    /// keeps a book from carrying on out loud by itself after its headphones
    /// have gone.
    @Test("a session that has ended refuses the next play until it is activated again")
    func endedSessionRefusesAgain() async {
        let session = LongFormSession()
        let player = await player(asking: session)
        _ = await session.activate { true }
        player.play()
        #expect(player.isPlaying)

        player.pause(reason: .routeLoss)
        session.ended()
        player.play()
        #expect(!player.isPlaying)
        #expect(player.engineRate == 0)

        _ = await session.activate { true }
        player.play()
        #expect(player.isPlaying)
    }

    /// The narration running on into its next file is a play too. With the
    /// session still active it goes straight through, as it must: nothing is
    /// awaited between one file and the next.
    @Test("with the session active a later play needs no second activation")
    func activeSessionServesLaterPlays() async {
        let session = LongFormSession()
        let player = await player(asking: session)
        _ = await session.activate { true }
        player.play()
        player.pause()

        player.play(because: .nextFile)

        #expect(player.isPlaying)
    }

    // MARK: - Asking again in the plain mode

    static let insufficientPriority = LongFormAnswer(
        activated: false, errorDomain: NSOSStatusErrorDomain, errorCode: 561_017_449)

    @Test("refused in the spoken-audio mode, the session is asked for once more in the plain mode, and that answer is used")
    func refusedInSpokenAudioAsksAgain() async {
        let session = LongFormSession()
        let system = ScriptedAudioSystem(answers: [Self.insufficientPriority, LongFormAnswer(activated: true)])

        let outcome = await session.activate(system.requests)

        #expect(outcome.activated)
        #expect(outcome.answer == LongFormAnswer(activated: true))
        #expect(outcome.firstAnswer == Self.insufficientPriority, "the first refusal was not kept")
        #expect(system.requestCount == 2)
        #expect(system.modeChangeCount == 1)
        #expect(!system.isSpokenAudio, "the category was not set again in the plain mode")
        #expect(session.isActive, "the second answer was given, and the session not counted as active")
    }

    @Test("refused twice, a press is still only two requests, and the session is not active")
    func refusedTwiceIsTwoRequests() async {
        let session = LongFormSession()
        let system = ScriptedAudioSystem(answers: [Self.insufficientPriority, Self.insufficientPriority])

        let outcome = await session.activate(system.requests)

        #expect(!outcome.activated)
        #expect(outcome.firstAnswer == Self.insufficientPriority)
        #expect(system.requestCount == 2)
        #expect(!session.isActive)

        // The next press finds the plain mode already set, and asks once.
        let next = await session.activate(system.requests)
        #expect(next.firstAnswer == nil)
        #expect(system.requestCount == 3)
        #expect(system.modeChangeCount == 1)
    }

    @Test("given the first time, nothing is asked again and the mode is left alone")
    func givenFirstTime() async {
        let session = LongFormSession()
        let system = ScriptedAudioSystem(answers: [LongFormAnswer(activated: true)])

        let outcome = await session.activate(system.requests)

        #expect(outcome.activated)
        #expect(outcome.firstAnswer == nil)
        #expect(system.requestCount == 1)
        #expect(system.modeChangeCount == 0)
        #expect(system.isSpokenAudio)
    }

    @Test("refused in the plain mode already, nothing is asked again")
    func refusedInThePlainMode() async {
        let session = LongFormSession()
        let system = ScriptedAudioSystem(answers: [Self.insufficientPriority], spokenAudio: false)

        let outcome = await session.activate(system.requests)

        #expect(!outcome.activated)
        #expect(outcome.answer == Self.insufficientPriority, "the refusal's error was not kept")
        #expect(outcome.firstAnswer == nil)
        #expect(system.requestCount == 1)
        #expect(system.modeChangeCount == 0)
    }

    @Test("a category that will not take the plain mode leaves the first refusal as the answer")
    func plainModeNotTaken() async {
        let session = LongFormSession()
        let system = ScriptedAudioSystem(answers: [Self.insufficientPriority], takesDefaultMode: false)

        let outcome = await session.activate(system.requests)

        #expect(!outcome.activated)
        #expect(outcome.answer == Self.insufficientPriority)
        #expect(outcome.firstAnswer == nil)
        #expect(system.requestCount == 1, "asked again in a mode the Watch did not take")
    }

    /// The system's list of outputs, put up on a Watch with nothing to play
    /// through and dismissed, is a refusal too. Asked again, the list came
    /// straight back.
    @Test("a refusal that came back at once is asked again in the plain mode; one that took a person's time is not")
    func onlyAQuickRefusalAsksAgain() async {
        let quick = ScriptedAudioSystem(
            answers: [Self.insufficientPriority, LongFormAnswer(activated: true)], takes: [0.2, 0.2])
        let quickly = LongFormSession(now: { quick.time })
        let given = await quickly.activate(quick.requests)
        #expect(given.activated)
        #expect(quick.requestCount == 2)

        let dismissed = ScriptedAudioSystem(answers: [LongFormAnswer(activated: false)], takes: [3])
        let slowly = LongFormSession(now: { dismissed.time })
        let refused = await slowly.activate(dismissed.requests)
        #expect(!refused.activated)
        #expect(refused.firstAnswer == nil)
        #expect(dismissed.requestCount == 1, "a dismissed list was put straight back up")
        #expect(dismissed.modeChangeCount == 0)
        #expect(dismissed.isSpokenAudio, "the mode was changed for a refusal that was not asked again")
        #expect(!slowly.needsPlainMode)
    }

    /// A new player, the audio services resetting and the engine being
    /// rebuilt all set the category again. In spoken audio, every press
    /// after them was refused first.
    @Test("the plain mode, needed and given, is the mode every later setting of the category asks for")
    func thePlainModeIsKept() async {
        #expect(!LongFormSession().needsPlainMode, "a process starts in spoken audio")

        let given = ScriptedAudioSystem(answers: [Self.insufficientPriority, LongFormAnswer(activated: true)])
        let session = LongFormSession(now: { given.time })
        _ = await session.activate(given.requests)
        #expect(session.needsPlainMode)
        // Kept: whatever is asked after, and however it is answered.
        _ = await session.activate(given.requests)
        session.ended()
        #expect(session.needsPlainMode)

        // Refused in both, the plain mode was not shown to be needed.
        let refusedTwice = ScriptedAudioSystem(answers: [Self.insufficientPriority, Self.insufficientPriority])
        let other = LongFormSession(now: { refusedTwice.time })
        _ = await other.activate(refusedTwice.requests)
        #expect(!other.needsPlainMode)
        // Given in spoken audio, it was never needed.
        let first = ScriptedAudioSystem(answers: [LongFormAnswer(activated: true)])
        let plain = LongFormSession(now: { first.time })
        _ = await plain.activate(first.requests)
        #expect(!plain.needsPlainMode)
    }

    @Test("the system's error is kept as its domain and code")
    func errorAsDomainAndCode() {
        let error = NSError(domain: NSOSStatusErrorDomain, code: 561_017_449)
        #expect(LongFormAnswer(activated: false, error: error) == Self.insufficientPriority)
        #expect(LongFormAnswer(activated: true, error: nil) == LongFormAnswer(activated: true))
    }

    /// How the Watch resumes after an interruption: the activation is awaited
    /// and the play is the tail of a start. A pause made while it waited is
    /// the listener's last word.
    @Test("a resume that waits on the activation plays after it, unless the listener paused meanwhile")
    func resumeIsAStart() async {
        let session = LongFormSession()
        let player = await player(asking: session)

        let token = player.beginStart()
        _ = await session.activate { true }
        #expect(player.playAfterStart(token, because: .callEnded))
        #expect(player.isPlaying)

        player.pause()
        session.ended()
        let second = player.beginStart()
        player.pause()
        _ = await session.activate { true }
        #expect(!player.playAfterStart(second, because: .callEnded), "a pause made during the wait was undone")
        #expect(!player.isPlaying)
    }
}

/// The Watch's audio system as a script: what each request for the session
/// answers, in turn, how long it takes to, and whether the category takes
/// the plain mode when it is set again.
private final class ScriptedAudioSystem: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [LongFormAnswer]
    /// Seconds each answer takes, in turn; none for the rest.
    private var takes: [TimeInterval]
    private var spokenAudio: Bool
    private let takesDefaultMode: Bool
    private var requestsMade = 0
    private var modeChanges = 0
    private var clock: TimeInterval = 1_000

    init(
        answers: [LongFormAnswer], takes: [TimeInterval] = [], spokenAudio: Bool = true,
        takesDefaultMode: Bool = true,
    ) {
        self.answers = answers
        self.takes = takes
        self.spokenAudio = spokenAudio
        self.takesDefaultMode = takesDefaultMode
    }

    var isSpokenAudio: Bool { lock.withLock { spokenAudio } }
    var requestCount: Int { lock.withLock { requestsMade } }
    var modeChangeCount: Int { lock.withLock { modeChanges } }
    /// The script's own clock, which moves only as answers take their time.
    var time: TimeInterval { lock.withLock { clock } }

    var requests: LongFormSession.Requests {
        LongFormSession.Requests(
            request: { self.answer() },
            isSpokenAudio: { self.isSpokenAudio },
            useDefaultMode: { self.useDefaultMode() })
    }

    private func answer() -> LongFormAnswer {
        lock.withLock {
            requestsMade += 1
            if !takes.isEmpty { clock += takes.removeFirst() }
            return answers.isEmpty ? LongFormAnswer(activated: false) : answers.removeFirst()
        }
    }

    private func useDefaultMode() -> Bool {
        lock.withLock {
            modeChanges += 1
            if takesDefaultMode { spokenAudio = false }
            return takesDefaultMode
        }
    }
}

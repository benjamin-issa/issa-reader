import Foundation
import Testing

@testable import IssaWatchCore

/// A listening session is what remembers the answer to "Play on the Watch
/// speaker?", so when one ends is when the question comes back.
@Suite("A listening session")
struct ListeningSessionClockTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("nothing is remembered before anything is answered")
    func aNewClock() {
        let clock = ListeningSessionClock()
        #expect(!clock.isLive(at: Self.start))
        #expect(!clock.speakerIsAllowed(at: Self.start))
        #expect(!clock.speakerWasAnnounced(at: Self.start))
    }

    @Test("an answer given before the first play holds through it, and through a pause")
    func theAnswerStartsTheSession() {
        var clock = ListeningSessionClock()
        clock.allowSpeaker(at: Self.start)
        #expect(clock.speakerIsAllowed(at: Self.start))
        clock.playbackStarted(at: Self.start + 1)
        clock.playbackStopped(at: Self.start + 600)
        #expect(clock.speakerIsAllowed(at: Self.start + 601))
        #expect(clock.isLive(at: Self.start + 601))
    }

    @Test("the session ends at thirty minutes with nothing playing, not a second sooner")
    func theThirtyMinuteEdge() {
        var clock = ListeningSessionClock()
        clock.allowSpeaker(at: Self.start)
        clock.noteSpeakerAnnounced(at: Self.start)
        clock.playbackStarted(at: Self.start)
        clock.playbackStopped(at: Self.start + 100)

        let limit = ListeningSessionClock.idleLimit
        #expect(limit == 30 * 60)
        #expect(clock.speakerIsAllowed(at: Self.start + 100 + limit - 1))
        #expect(clock.speakerWasAnnounced(at: Self.start + 100 + limit - 1))
        #expect(clock.isLive(at: Self.start + 100 + limit - 1))
        #expect(!clock.speakerIsAllowed(at: Self.start + 100 + limit))
        #expect(!clock.speakerWasAnnounced(at: Self.start + 100 + limit))
        #expect(!clock.isLive(at: Self.start + 100 + limit))
    }

    @Test("however long a book plays, the session it plays in does not end")
    func playingIsNeverIdle() {
        var clock = ListeningSessionClock()
        clock.allowSpeaker(at: Self.start)
        clock.playbackStarted(at: Self.start)
        #expect(clock.speakerIsAllowed(at: Self.start + 6 * 3600))
        #expect(clock.isLive(at: Self.start + 6 * 3600))
    }

    @Test("a play after the session ended starts a new one, with the question unanswered")
    func aNewSessionForgets() {
        var clock = ListeningSessionClock()
        clock.allowSpeaker(at: Self.start)
        clock.playbackStarted(at: Self.start)
        clock.playbackStopped(at: Self.start + 10)
        let later = Self.start + 10 + ListeningSessionClock.idleLimit + 5
        clock.playbackStarted(at: later)
        #expect(!clock.speakerIsAllowed(at: later))
        // And an answer in the new one holds.
        clock.allowSpeaker(at: later)
        #expect(clock.speakerIsAllowed(at: later + 60))
    }

    @Test("a second stop does not move the moment the half hour counts from")
    func onlyTheFirstStopCounts() {
        var clock = ListeningSessionClock()
        clock.allowSpeaker(at: Self.start)
        clock.playbackStarted(at: Self.start)
        clock.playbackStopped(at: Self.start + 10)
        clock.playbackStopped(at: Self.start + 1_000)
        #expect(!clock.speakerIsAllowed(at: Self.start + 10 + ListeningSessionClock.idleLimit))
    }

    @Test("headphones coming out brings the question back in the same session")
    func forgettingTheSpeaker() {
        var clock = ListeningSessionClock()
        clock.allowSpeaker(at: Self.start)
        clock.noteSpeakerAnnounced(at: Self.start)
        clock.playbackStarted(at: Self.start)
        clock.forgetSpeaker()
        #expect(!clock.speakerIsAllowed(at: Self.start + 1))
        #expect(!clock.speakerWasAnnounced(at: Self.start + 1))
        #expect(clock.isLive(at: Self.start + 1))
    }

    /// Nothing is written down, so there is nothing for a relaunch to read:
    /// the clock a new process makes is a new session.
    @Test("a relaunch is a new session")
    func aRelaunch() {
        var before = ListeningSessionClock()
        before.allowSpeaker(at: Self.start)
        before.playbackStarted(at: Self.start)
        let after = ListeningSessionClock()
        #expect(!after.speakerIsAllowed(at: Self.start + 1))
        #expect(after != before)
    }
}

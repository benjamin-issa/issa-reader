import Foundation

/// How long the Watch's player waits before something on it changes by
/// itself. The design's numbers, in one place.
public enum WatchTimings {
    /// The bar that says the sound is on the speaker settles into the chip.
    public static let speakerBarSettles: TimeInterval = 4
    /// "Picked up from iPhone" fades.
    public static let pickedUpFades: TimeInterval = 8
    /// The volume bar fades after the Crown's last click.
    public static let volumeBarFades: TimeInterval = 2
    /// The place is saved this often while it moves.
    public static let placeIsSavedEvery: TimeInterval = 15
    /// Where the wearer last listened is told to the iPhone at most this
    /// often while a book plays, and whenever it stops.
    public static let lastListenIsPublishedEvery: TimeInterval = 60
    /// How long the server is given to say where the book was last left
    /// before the Watch opens it at its own place.
    public static let serverPlaceWait: TimeInterval = 3
    /// The Watch gave the audio and listed nowhere to send it: the outputs
    /// are looked at again this often, for the route to settle,
    public static let routeLookEvery: TimeInterval = 0.2
    /// for this long, before nowhere is believed. However often they are
    /// said to change: each change is a look, and not a part of the wait.
    public static let routeWait: TimeInterval = 2
    /// A screen asking for headphones tries by itself no sooner than this
    /// after the last try, the wearer's or its own, ended.
    public static let triesApart: TimeInterval = 1
    /// How many tries a screen asking for headphones may make by itself,
    /// on changes of outputs and returns to the app together, before only
    /// the wearer can ask again. A bound on a Watch whose outputs keep
    /// changing, or whose wearer keeps raising it, while another app holds
    /// the audio.
    public static let automaticTries = 3
}

/// One sitting with a book or several: from the first play until half an hour
/// has passed with nothing playing, or the app is closed.
///
/// It exists for one question, "Play on the Watch speaker?", which is asked
/// once in a listening session and not once for each book or each press of
/// Play. So the session is what remembers the answer.
///
/// A value with no clock of its own: the caller says what time it is, which
/// is what lets the thirty-minute edge be tested. And held in memory only.
/// A relaunch is a new session because nothing here was written down to
/// outlive the old one.
public struct ListeningSessionClock: Equatable, Sendable {
    /// A session ends after this long with nothing playing.
    public static let idleLimit: TimeInterval = 30 * 60

    /// Whether sound is playing now, as far as this has been told.
    private var isPlaying = false
    /// When the sound last stopped. Nil before anything has played, and
    /// while something is.
    private var stoppedAt: Date?
    /// Whether the wearer has said yes to the speaker in this session.
    private var allowed = false
    /// Whether this session has shown that the sound is on the speaker.
    private var announced = false

    public init() {}

    /// Sound began. Ends a session that had sat idle too long first, so that
    /// its answer does not ride into the new one.
    public mutating func playbackStarted(at now: Date) {
        endIfIdle(at: now)
        isPlaying = true
        stoppedAt = nil
    }

    /// Sound stopped, for whatever reason. The half hour counts from here.
    public mutating func playbackStopped(at now: Date) {
        guard isPlaying else { return }
        isPlaying = false
        stoppedAt = now
    }

    /// Whether the session that was under way is still the one: something is
    /// playing, or stopped less than half an hour ago. A clock that has
    /// never played has no session to be in.
    public func isLive(at now: Date) -> Bool {
        if isPlaying { return true }
        guard let stoppedAt else { return false }
        return now.timeIntervalSince(stoppedAt) < Self.idleLimit
    }

    /// Whether the wearer has already said the speaker may be used, in the
    /// session `now` falls in.
    public func speakerIsAllowed(at now: Date) -> Bool {
        allowed && !hasLapsed(at: now)
    }

    /// Whether the wearer has already been shown, in this session, that the
    /// sound is on the speaker.
    public func speakerWasAnnounced(at now: Date) -> Bool {
        announced && !hasLapsed(at: now)
    }

    /// "Play on speaker". The answer is the start of a session if none was
    /// under way: the book plays next, and a pause straight after must not
    /// bring the question back.
    public mutating func allowSpeaker(at now: Date) {
        endIfIdle(at: now)
        allowed = true
    }

    /// The bar saying where the sound is going has been shown.
    public mutating func noteSpeakerAnnounced(at now: Date) {
        endIfIdle(at: now)
        announced = true
    }

    /// The headphones went away, or the wearer asked for headphones instead.
    /// The next play asks about the speaker again, and says so again.
    public mutating func forgetSpeaker() {
        allowed = false
        announced = false
    }

    /// Whether what this remembers belongs to a session that has ended: it
    /// stopped half an hour ago or more. An answer given before anything has
    /// played is not old; it is the first thing in its session.
    private func hasLapsed(at now: Date) -> Bool {
        guard !isPlaying, let stoppedAt else { return false }
        return now.timeIntervalSince(stoppedAt) >= Self.idleLimit
    }

    private mutating func endIfIdle(at now: Date) {
        guard hasLapsed(at: now) else { return }
        allowed = false
        announced = false
        stoppedAt = nil
    }
}

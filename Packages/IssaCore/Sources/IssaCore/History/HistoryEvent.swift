import Foundation

/// A place in a book, kept well enough to go back to and to name.
///
/// The locator and the audio file with its offset are what the app already
/// opens a book by, so going back asks nothing new of either engine. The rest
/// is what the reader is shown, taken down at the time: a chapter's name and
/// how far into it need the open book, which a list of old places has not got.
public struct HistoryPlace: Codable, Hashable, Sendable {
    public var locator: ReadiumLocator
    public var audioHref: String?
    public var audioOffset: Double?
    /// The chapter's name, as the reader saw it.
    public var chapter: String?
    /// Seconds into that chapter, or into the book when no chapter is known.
    /// For a place that was heard.
    public var clock: Double?
    /// The page's number as the reader saw it, for a place that was read.
    public var page: String?
    /// How far through the book, 0 to 1, on the locator's own scale.
    public var progress: Double?

    public init(
        locator: ReadiumLocator, audioHref: String? = nil, audioOffset: Double? = nil,
        chapter: String? = nil, clock: Double? = nil, page: String? = nil, progress: Double? = nil,
    ) {
        self.locator = locator
        self.audioHref = audioHref
        self.audioOffset = audioOffset
        self.chapter = chapter
        self.clock = clock
        self.page = page
        self.progress = progress
    }

    /// The exact point in the audio, stamped as written `now`, in seconds, so
    /// that nothing older overrules it.
    public func anchor(now: Double) -> AudioAnchor? {
        guard let audioHref, let audioOffset else { return nil }
        return AudioAnchor(audioHref: audioHref, offset: audioOffset, writtenAt: now)
    }
}

/// Where a moment happened, as far as this device can tell.
public enum HistorySource: String, Codable, Sendable {
    /// On this device, by its own screen, headphones or lock screen.
    case device
    /// On this device, driven from the car.
    case car
    /// The reader's watch, listening by itself.
    case watch
    /// Anything else signed in to the same server, which does not say what.
    case other
}

/// What the reader was doing with the book.
public enum HistoryMode: String, Codable, Sendable {
    case reading
    case listening
    /// The narration, with the page open in front of the reader.
    case readingAlong
}

/// One line of a book's sync history: something happened, here.
///
/// Kept on the device and never sent. See `HistoryRecorder` for what makes one
/// and `HistorySessions` for how they are shown.
public struct HistoryEvent: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case started, paused, opened, closed
        /// The place left by a skip.
        case beforeSkip
        /// The place left by a jump: a chapter, a page, a scrub, a search result.
        case beforeMove
        case sleepSet, sleepEnded
        /// Where the book had got to, five minutes on from the last line.
        case tick
        /// The server's place took over from the one here.
        case serverPlace
        /// The place here that it took over from.
        case placeBefore
        /// The server's place was older, and this device kept its own.
        case keptPlace
        /// The older place the server had.
        case serverOlder
        /// The reader went back to a place in this list, and this is where
        /// they left from.
        case wentBack
    }

    public var bookUUID: String
    /// When, in milliseconds since 1970.
    public var at: Double
    public var kind: Kind
    public var place: HistoryPlace
    public var mode: HistoryMode
    public var source: HistorySource
    /// How far a skip went, negative for back; how long a sleep timer was set
    /// for, nil for the end of the chapter.
    public var seconds: Double?
    /// Where a jump was going, to follow "Before going to".
    public var name: String?
    /// The row it is kept in; 0 until it has been.
    public var id: Int64

    public init(
        bookUUID: String, at: Double, kind: Kind, place: HistoryPlace,
        mode: HistoryMode = .reading, source: HistorySource = .device,
        seconds: Double? = nil, name: String? = nil, id: Int64 = 0,
    ) {
        self.bookUUID = bookUUID
        self.at = at
        self.kind = kind
        self.place = place
        self.mode = mode
        self.source = source
        self.seconds = seconds
        self.name = name
        self.id = id
    }
}

/// What the reader has chosen to have kept. All of it, until they say otherwise.
public struct HistoryKeeping: Equatable, Sendable {
    public var keeps: Bool
    public var starts: Bool
    public var moves: Bool
    public var sleepTimer: Bool
    public var ticks: Bool

    public init(keeps: Bool = true, starts: Bool = true, moves: Bool = true, sleepTimer: Bool = true, ticks: Bool = true) {
        self.keeps = keeps
        self.starts = starts
        self.moves = moves
        self.sleepTimer = sleepTimer
        self.ticks = ticks
    }

    public func keeps(_ kind: HistoryEvent.Kind) -> Bool {
        guard keeps else { return false }
        return switch kind {
        case .started, .paused, .opened, .closed: starts
        case .beforeSkip, .beforeMove: moves
        case .sleepSet, .sleepEnded: sleepTimer
        case .tick: ticks
        // What another device did to this one's place, and the way back from
        // a way back, are what the page is for.
        case .serverPlace, .placeBefore, .keptPlace, .serverOlder, .wentBack: true
        }
    }
}

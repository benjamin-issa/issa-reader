import Foundation
import IssaPlayback

/// What the Now Playing page says, worked out from where the book is.
///
/// A value, so the page itself only draws: the chapter's number and title,
/// the bar across the chapter with a clock at each end, and the time left in
/// the book. And so the dimmed page, shown while the wrist is down, is the
/// same value asked a different way rather than a second screen: the same
/// lines, said to the minute so that nothing on them moves every second.
public struct NowPlayingPresentation: Equatable, Sendable {
    /// Where the book is, as the player's engine reports it.
    public struct State: Equatable, Sendable {
        public var bookTitle: String
        /// Which chapter, from zero.
        public var chapterIndex: Int
        public var chapterCount: Int
        public var chapterTitle: String
        /// Seconds into the book.
        public var bookTime: TimeInterval
        public var totalDuration: TimeInterval
        /// Where the chapter starts on the book's clock, and how long it is.
        public var chapterStart: TimeInterval?
        public var chapterDuration: TimeInterval?
        public var isPlaying: Bool

        public init(
            bookTitle: String, chapterIndex: Int, chapterCount: Int, chapterTitle: String,
            bookTime: TimeInterval, totalDuration: TimeInterval,
            chapterStart: TimeInterval? = nil, chapterDuration: TimeInterval? = nil,
            isPlaying: Bool,
        ) {
            self.bookTitle = bookTitle
            self.chapterIndex = chapterIndex
            self.chapterCount = chapterCount
            self.chapterTitle = chapterTitle
            self.bookTime = bookTime
            self.totalDuration = totalDuration
            self.chapterStart = chapterStart
            self.chapterDuration = chapterDuration
            self.isPlaying = isPlaying
        }
    }

    /// "CHAPTER 12". Nil for a book that is one chapter, which has no
    /// number worth saying.
    public var chapterLabel: String?
    /// The chapter's own title, where it adds to its number.
    public var chapterTitle: String?
    public var bookTitle: String
    /// How far along the bar, 0...1.
    public var fraction: Double
    /// "6:20".
    public var elapsed: String
    /// "−12:20".
    public var remaining: String
    /// "4h 12m left in the book".
    public var leftInBook: String
    public var isPlaying: Bool

    /// - Parameter isDimmed: whether the wrist is down. The clocks are then
    ///   said to the minute, and the bar moves a minute at a time with them.
    public init(_ state: State, isDimmed: Bool = false) {
        let number = state.chapterIndex + 1
        chapterLabel = state.chapterCount > 1 ? WatchPlayerText.chapterLabel(number: number) : nil
        chapterTitle = WatchPlayerText.chapterTitle(state.chapterTitle, number: number)
        bookTitle = state.bookTitle
        isPlaying = state.isPlaying

        let total = state.totalDuration.isFinite ? max(state.totalDuration, 0) : 0
        let time = state.bookTime.isFinite ? min(max(state.bookTime, 0), total) : 0
        // The bar is the chapter's. Where a chapter cannot be described (a
        // book that is one chapter, a length not yet known) it is the whole
        // book's: a coarse bar is right, and dividing by nothing is not.
        var spanStart: TimeInterval = 0
        var spanDuration = total
        if let start = state.chapterStart, let duration = state.chapterDuration,
           start.isFinite, duration.isFinite, duration > 0, total > 0 {
            spanStart = min(max(start, 0), total)
            spanDuration = min(duration, total - spanStart)
        }
        let into = min(max(time - spanStart, 0), spanDuration)

        if isDimmed {
            // Whole minutes of the chapter gone, so the bar and both clocks
            // change together and only as a minute passes.
            let minutes = (into / 60).rounded(.down) * 60
            fraction = spanDuration > 0 ? minutes / spanDuration : 0
            elapsed = WatchPlayerText.dimmedClock(minutes)
            remaining = WatchPlayerText.dimmedRemainingClock(max(spanDuration - minutes, 0))
        } else {
            fraction = spanDuration > 0 ? into / spanDuration : 0
            elapsed = WatchPlayerText.clock(into)
            remaining = WatchPlayerText.remainingClock(max(spanDuration - into, 0))
        }
        leftInBook = WatchPlayerText.leftInBook(max(total - time, 0))
    }
}

/// What the More page's rows say.
public struct MorePresentation: Equatable, Sendable {
    /// The row that says where the sound is going.
    public enum Output: Equatable, Sendable {
        case headphones(name: String)
        case speaker
        /// Nothing has said yet: the book has not been played since it was
        /// opened.
        case unknown

        public var label: String {
            switch self {
            case let .headphones(name): name
            case .speaker: WatchPlayerText.watchSpeaker
            case .unknown: WatchPlayerText.soundRow
            }
        }
    }

    /// "1.0×".
    public var speed: String
    /// "12 of 38". Nil for a book with no chapters to choose between.
    public var chapters: String?
    /// "Off", "End of chapter", or the time a running timer has left.
    public var sleepTimer: String
    public var output: Output

    /// - Parameter sleepRemaining: a running timer's own countdown, "12:30",
    ///   where it has one.
    public init(
        speed: Double, chapterIndex: Int, chapterCount: Int,
        sleepTimer: SleepTimer.Mode, sleepRemaining: String?, route: SoundRoute?,
    ) {
        self.speed = WatchPlayerText.speed(speed)
        chapters = chapterCount > 1
            ? WatchPlayerText.chapters(number: chapterIndex + 1, of: chapterCount) : nil
        self.sleepTimer = sleepRemaining ?? Self.title(of: sleepTimer)
        output = switch route {
        case let .headphones(name): .headphones(name: name)
        case .speaker: .speaker
        case .nowhere, nil: .unknown
        }
    }

    /// A sleep timer's setting as a row says it.
    public static func title(of mode: SleepTimer.Mode) -> String {
        switch mode {
        case .off: WatchPlayerText.sleepTimerOff
        case let .duration(seconds): WatchPlayerText.sleepTimerChoice(minutes: Int(seconds / 60))
        case .endOfChapter: WatchPlayerText.sleepTimerEndOfChapter
        }
    }

    /// The sleep timer's choices, in the order the list shows them.
    public static let sleepChoices: [SleepTimer.Mode] = {
        let lengths = [5, 15, 30, 45, 60].map { SleepTimer.Mode.duration(TimeInterval($0) * 60) }
        return [.off] + lengths + [.endOfChapter]
    }()
}

/// How the Now Playing page is arranged.
public enum NowPlayingArrangement: Equatable, Sendable {
    /// The three controls: back fifteen, play or pause, forward thirty.
    case controls
    /// Opened from a complication or the Smart Stack, and not yet played:
    /// one Play button, the biggest thing on the screen.
    case playFirst
}

/// The sizes the Now Playing page is built from, in points on a 46 mm Watch.
public enum WatchPlayerMetrics {
    /// The cover's side, largest first. The page takes the largest that
    /// leaves everything else whole: on a shorter screen, or with a chip or
    /// a bar above the controls, the cover is what gives way and the words
    /// keep their size.
    public static let coverSides: [Double] = [71, 58, 47, 36]
    public static let coverCorner: Double = 9
    /// Between the cover and the words beside it.
    public static let coverGap: Double = 7
    /// The least width those words are left: room for "CHAPTER 112" on one
    /// line.
    public static let wordsWidth: Double = 88
    public static let progressBarHeight: Double = 5
    public static let playButton: Double = 47
    public static let playGlyph: Double = 23
    public static let skipGlyph: Double = 25
    /// The one Play button of a player opened paused.
    public static let playFirstHeight: Double = 44
    public static let cardCorner: Double = 15
    public static let rowGap: Double = 4
    /// What the Now Playing page takes out of each of the four gaps between
    /// its lines before it leaves the line about the book out. watchOS 27.3
    /// puts more space than 27.0 did above and below small text, which left a
    /// 42 mm Watch about nine points short.
    public static let gapTaken: Double = 3
    /// From the Now Playing page's controls to the bottom of the screen.
    public static let bottomMargin: Double = 9
    /// How much of the gap the system leaves under the title bar the Now
    /// Playing page takes for itself.
    public static let titleGapTaken: Double = 4
    /// The round badge over a confirmation: a bookmark, the iPhone.
    public static let badge: Double = 42
    public static let promptGlyph: Double = 32
}

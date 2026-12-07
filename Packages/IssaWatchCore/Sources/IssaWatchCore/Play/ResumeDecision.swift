import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback

/// Where this Watch last left a book, as the Watch itself keeps it.
///
/// Kept by the Watch and for the Watch, apart from the library: a downloaded
/// book plays with no sign-in and no network, so its place cannot live only
/// in a catalogue that needs both. And kept when the book's files are
/// removed, which is what "Your place is kept" promises.
public struct WatchPlace: Codable, Equatable, Sendable {
    /// The chunk that was playing and how far into it: the one way of saying
    /// a place that means the same on every device and however a book's
    /// lengths were measured.
    public var anchor: AudioAnchor
    /// Seconds into the book, on the clock the Watch had at the time.
    public var bookTime: TimeInterval
    /// The book's length on that clock.
    public var totalDuration: TimeInterval
    /// Which chapter, counted from one, where the book has chapters.
    public var chapterNumber: Int?
    public var chapterTitle: String?
    /// The same place as the library is told it: what is sent, and sent again
    /// unchanged if the first sending had nobody to go to.
    public var locator: ReadiumLocator
    /// The timestamp the position was written with, in milliseconds since
    /// 1970: when it was, and which of the server's positions it is.
    public var timestamp: Double
    /// Whether the position was handed to the queue that sends it. False for
    /// a place saved while the Watch was signed out, which is sent when the
    /// sign-in comes back.
    public var wasQueued: Bool

    public init(
        anchor: AudioAnchor, bookTime: TimeInterval, totalDuration: TimeInterval,
        chapterNumber: Int? = nil, chapterTitle: String? = nil,
        locator: ReadiumLocator, timestamp: Double, wasQueued: Bool = false,
    ) {
        self.anchor = anchor
        self.locator = locator
        self.bookTime = bookTime.isFinite ? max(0, bookTime) : 0
        self.totalDuration = totalDuration.isFinite ? max(0, totalDuration) : 0
        self.chapterNumber = chapterNumber
        self.chapterTitle = chapterTitle
        self.timestamp = timestamp
        self.wasQueued = wasQueued
    }
}

/// Where to open a book: at the Watch's own place or at the one another
/// device left, whichever was heard last.
///
/// Most recent wins, not furthest. The two only disagree when somebody went
/// back on purpose, to hear a chapter again, and that is exactly when
/// "furthest" would drag them forward. Because the newer place can still be
/// the wrong guess, the other one is remembered: the player offers it for a
/// few seconds as "Back to 4h 12m".
///
/// A pure function of what the Watch holds, what the server holds, and the
/// book, so every case can be stated: the Watch ahead, the iPhone ahead, a
/// place written by a reader with no narration playing, a place nothing here
/// can find.
public struct ResumeDecision: Equatable, Sendable {
    /// Seconds into the book to open at. Nil for the beginning.
    public let bookTime: TimeInterval?
    /// Whether the place found is one the Watch may go on to save.
    ///
    /// False when the book has a stored place that could not be found
    /// exactly. The book still opens, at the best place there is, but the
    /// clock arriving somewhere from there is not written over a place this
    /// Watch could not read. Only the wearer naming a place releases it.
    public let isTrusted: Bool
    /// Set when the place came from another device and the Watch had one of
    /// its own to go back to.
    public let pickedUp: PickedUp?

    public struct PickedUp: Equatable, Sendable {
        public enum Source: Equatable, Sendable {
            case phone
            case anotherDevice
        }

        public let source: Source
        /// The Watch's own place: where "Back to" goes.
        public let wayBack: TimeInterval

        public init(source: Source, wayBack: TimeInterval) {
            self.source = source
            self.wayBack = wayBack
        }
    }

    public init(bookTime: TimeInterval?, isTrusted: Bool, pickedUp: PickedUp? = nil) {
        self.bookTime = bookTime
        self.isTrusted = isTrusted
        self.pickedUp = pickedUp
    }

    /// Two places closer than this are one place: the bar is not shown for a
    /// difference its own button could not say, since a place is named to the
    /// minute.
    public static let smallestDifferenceWorthSaying: TimeInterval = 60

    /// - Parameters:
    ///   - local: the Watch's own place, if it has played this book.
    ///   - server: the position the library holds, fresh where the server
    ///     could be asked and the cached one where it could not.
    ///   - phoneWrites: the timestamps of the positions the iPhone has said
    ///     it wrote. A position names no device, so this is the only way to
    ///     know the newer place was the iPhone's.
    public static func resolve(
        bookID: String,
        local: WatchPlace?,
        server: StoredPosition?,
        manifest: AudiobookManifest,
        timeline: SMILTimeline?,
        phoneWrites: PhoneWritesHistory,
    ) -> ResumeDecision {
        let own = local.flatMap { place(of: $0, in: manifest) }
        let theirs = server.flatMap { place(of: $0, in: manifest, timeline: timeline) }
        // Newer than anything this Watch wrote. Its own position read back
        // from the server carries its own timestamp, and is not news.
        let serverIsNewer = server.map { stored in
            local.map { stored.timestamp > $0.timestamp } ?? true
        } ?? false

        if serverIsNewer, let theirs, let server {
            var pickedUp: PickedUp?
            if let own, abs(theirs.time - own.time) >= smallestDifferenceWorthSaying {
                pickedUp = PickedUp(
                    source: PositionAttribution.source(
                        of: server.timestamp, bookID: bookID, phoneWrites: phoneWrites),
                    wayBack: own.time)
            }
            return ResumeDecision(bookTime: theirs.time, isTrusted: theirs.isExact, pickedUp: pickedUp)
        }
        if let own {
            // The Watch's own place, unless the server holds a newer one this
            // Watch could not read: then it is only the best place there is.
            return ResumeDecision(bookTime: own.time, isTrusted: own.isExact && !serverIsNewer)
        }
        // Nowhere to go but the beginning. That is the truth for a book
        // nobody has opened, and a guess for one with a place on record.
        return ResumeDecision(bookTime: nil, isTrusted: server == nil && local == nil)
    }

    /// Where the Watch's own place falls on this track list.
    ///
    /// By the chunk and the offset, which is exact. A place whose chunk this
    /// track list does not have (the book was downloaded again, cut another
    /// way) is carried over as the same fraction of the book: near enough to
    /// open at, and not exact.
    static func place(
        of local: WatchPlace, in manifest: AudiobookManifest,
    ) -> (time: TimeInterval, isExact: Bool)? {
        if let time = manifest.bookTime(for: local.anchor) { return (time, true) }
        guard local.totalDuration > 0, manifest.totalDuration > 0,
              let fraction = (local.bookTime / local.totalDuration).asProgression
        else { return nil }
        return (manifest.totalDuration * fraction, false)
    }

    /// Where a stored position falls on this track list, and whether that is
    /// the place it names or only near it.
    static func place(
        of stored: StoredPosition, in manifest: AudiobookManifest, timeline: SMILTimeline?,
    ) -> (time: TimeInterval, isExact: Bool)? {
        let locator = stored.locator
        // A listening position over these same chunks: the chunk and the
        // fraction of it. Not the fraction of the whole book, which the
        // iPhone took against lengths it has measured and the Watch may still
        // be estimating; the two totals differ by every chunk's trailing
        // silence, and one chunk's cannot.
        if locator.isAudioScaled,
           let index = manifest.trackIndex(matching: locator.href),
           let within = locator.locations?.progression?.asProgression,
           let length = manifest.playableTracks[index].duration, length > 0 {
            return (manifest.startTime(ofTrackAt: index) + within * length, true)
        }
        // Everything else is the iPhone's own ladder: a reading position
        // through the overlay, which is exact, or a listening position from
        // another cut of the narration, which is not.
        let resolved = ListeningResume.resolve(
            anchor: nil, stored: stored, timeline: timeline, manifest: manifest)
        return resolved.bookTime.map { ($0, resolved.reason.isExact) }
    }
}

/// Which device wrote a position.
///
/// A position on the server carries no word of where it came from. Each
/// device publishes the timestamps of the positions it wrote, so a position
/// whose timestamp the iPhone published is the iPhone's, and one it did not
/// is somebody else's: the web player, a tablet, another phone. Saying
/// "iPhone" for those would be a guess.
public enum PositionAttribution {
    public static func source(
        of timestamp: Double, bookID: String, phoneWrites: PhoneWritesHistory,
    ) -> ResumeDecision.PickedUp.Source {
        phoneWrites.wrote(timestamp, for: bookID) ? .phone : .anotherDevice
    }

    /// The words for it.
    public static func text(for source: ResumeDecision.PickedUp.Source) -> String {
        switch source {
        case .phone: WatchPlayerText.pickedUpFromPhone
        case .anotherDevice: WatchPlayerText.pickedUpFromAnotherDevice
        }
    }
}

/// The timestamps the iPhone has said it wrote, the last few for each book.
///
/// The iPhone publishes one timestamp a book, its newest. If it writes twice
/// between two looks at the server, the position the Watch then finds there
/// may be the earlier of the two, and against the newest alone it would read
/// as somebody else's. So each timestamp the Watch sees the iPhone publish is
/// kept, a few a book, and a place is the iPhone's if it matches any of them.
/// The iPhone keeps the Watch's the same way.
///
/// Small and bounded: a handful of numbers for each of the books the iPhone
/// itself keeps track of.
public struct PhoneWritesHistory: Codable, Equatable, Sendable {
    /// How many timestamps are kept for a book.
    public static let perBook = 4
    /// How many books are kept: as many as the iPhone publishes.
    public static let bookLimit = 32

    /// By book, oldest first.
    public private(set) var timestamps: [String: [Double]]

    public init(_ writes: PositionWrites = PositionWrites()) {
        timestamps = writes.timestamps.mapValues { [$0] }
    }

    /// Takes in what the iPhone publishes now.
    ///
    /// - Returns: whether anything new was learnt.
    @discardableResult
    public mutating func remember(_ writes: PositionWrites) -> Bool {
        var changed = false
        for (bookID, timestamp) in writes.timestamps where timestamps[bookID]?.contains(timestamp) != true {
            timestamps[bookID] = Array((timestamps[bookID, default: []] + [timestamp]).suffix(Self.perBook))
            changed = true
        }
        // The books heard of longest ago go first.
        if timestamps.count > Self.bookLimit {
            let stale = timestamps
                .sorted { ($0.value.max() ?? 0) < ($1.value.max() ?? 0) }
                .prefix(timestamps.count - Self.bookLimit)
            for (bookID, _) in stale { timestamps[bookID] = nil }
        }
        return changed
    }

    /// Whether the iPhone wrote the position with this timestamp.
    public func wrote(_ timestamp: Double, for bookID: String) -> Bool {
        timestamps[bookID]?.contains(timestamp) ?? false
    }
}

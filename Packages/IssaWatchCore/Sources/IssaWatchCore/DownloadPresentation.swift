import Foundation
import IssaCore

/// What a book's download looks like on the Watch.
///
/// The design's four states, the same four whatever else changes:
/// Downloading, Waiting, Ready offline and Not enough room. Beside them are
/// the two that the buttons on those screens lead to: Paused, which is where
/// "Pause" leaves a download, and a failure the wearer can try again.
///
/// **Waiting and slow are inferred.** The system carries a background
/// transfer on its own terms and says nothing when it is holding one back:
/// the callback that would say so is never made for a background session.
/// So each is shown only where it is sufficient to explain the silence.
/// "Waiting for Wi-Fi": the Watch is off Wi-Fi, which these downloads
/// require, or has not yet heard whether it is on it. "Downloading slowly":
/// nothing has arrived for twenty seconds and the Watch is not charging,
/// which is when the system gives a transfer the least of its time. Neither
/// download waits for the charger now, so off it a book still arrives, only
/// more slowly.
public enum DownloadPresentation: Equatable, Sendable {
    /// The ring, the percentage, "270 of 640 MB", and Pause.
    case downloading(fraction: Double, writtenBytes: Int64, totalBytes: Int64)
    /// The same, with "Downloading slowly" and `slowText` under it.
    case slow(fraction: Double, writtenBytes: Int64, totalBytes: Int64)
    /// "Waiting for Wi-Fi", and Pause.
    case waiting
    /// The ring where it stopped, and Resume.
    case paused(fraction: Double)
    /// "Ready offline", and Listen.
    case readyOffline
    /// "Not enough room", "Manage storage" and "Not now".
    case notEnoughRoom(needed: Int64, free: Int64)
    /// It stopped, and why. "Try again".
    case failed(String)

    /// What the Watch can see of why a transfer might be held back.
    public struct Conditions: Equatable, Sendable {
        /// Nil until the Watch has heard where it stands: a Watch woken in
        /// the background is asked before the network has said.
        public var isOnWiFi: Bool?
        public var isCharging: Bool
        /// How long since a byte arrived, or since the download was asked
        /// for if none has. Nil where nobody was watching.
        public var idle: TimeInterval?

        public init(isOnWiFi: Bool?, isCharging: Bool, idle: TimeInterval?) {
            self.isOnWiFi = isOnWiFi
            self.isCharging = isCharging
            self.idle = idle
        }
    }

    /// How long without a byte, off the charger, before a download is said
    /// to be slow.
    public static let stallAfter: TimeInterval = 20

    /// What the slow download's screen says under the ring: the heading,
    /// then the line under it. Only ever read with the app open, so the
    /// advice is to keep it so.
    public static let slowHeading = "Downloading slowly"
    public static let slowText = "It will finish on its own. Keep Issa Reader open to hurry it along."

    /// - Parameters:
    ///   - state: the download manager's word on the job, or nil when it has
    ///     none.
    ///   - isOnWatch: the book's archive is in place.
    ///   - expectedBytes: the size the catalogue gave, for a transfer that
    ///     has not yet learnt its own.
    ///   - stall: why the book is on the stalled list, if it is. A download
    ///     that stopped for want of room shows "Not enough room" whether it
    ///     was refused before it began or ran out part-way, and whether or
    ///     not the download manager still remembers it.
    /// - Returns: nil when there is nothing to show: no download, no book.
    public static func make(
        state: DownloadManager.State?, isOnWatch: Bool, expectedBytes: Int64?,
        stall: StalledDownloads.Reason? = nil, conditions: Conditions,
    ) -> DownloadPresentation? {
        if isOnWatch { return .readyOffline }
        switch state {
        case .finished:
            return .readyOffline
        case let .paused(fraction):
            return .paused(fraction: fraction)
        case .queued:
            return active(fraction: 0, written: 0, total: expectedBytes ?? 0, conditions)
        case let .downloading(fraction, written, total):
            return active(
                fraction: fraction, written: written, total: total > 0 ? total : expectedBytes ?? 0, conditions)
        case let .failed(reason):
            if case let .noRoom(needed, free) = stall { return .notEnoughRoom(needed: needed, free: free) }
            return .failed(reason)
        case nil:
            switch stall {
            case let .noRoom(needed, free): return .notEnoughRoom(needed: needed, free: free)
            case let .failed(reason): return .failed(reason)
            case nil: return nil
            }
        }
    }

    private static func active(
        fraction: Double, written: Int64, total: Int64, _ conditions: Conditions,
    ) -> DownloadPresentation {
        // Not known to be on Wi-Fi is not known to be downloading.
        guard conditions.isOnWiFi == true else { return .waiting }
        let stalled = (conditions.idle ?? 0) >= stallAfter && !conditions.isCharging
        if stalled { return .slow(fraction: fraction, writtenBytes: written, totalBytes: total) }
        return .downloading(fraction: fraction, writtenBytes: written, totalBytes: total)
    }

    /// Whether a transfer is in hand: fetching, waiting or paused.
    public var isInFlight: Bool {
        switch self {
        case .downloading, .slow, .waiting, .paused: true
        case .readyOffline, .notEnoughRoom, .failed: false
        }
    }

    /// Whether the book is wanted and will not arrive until the wearer does
    /// something: what the iPhone is told as `needsAttention`.
    public var needsAttention: Bool {
        switch self {
        case .notEnoughRoom, .failed: true
        case .downloading, .slow, .waiting, .paused, .readyOffline: false
        }
    }
}

/// When each download last made progress.
///
/// The download manager says how many bytes have arrived, not when. This
/// remembers the moment the number last moved, which is all "no bytes for
/// twenty seconds" needs.
public struct DownloadStallClock: Equatable, Sendable {
    private var marks: [String: Mark] = [:]

    private struct Mark: Equatable, Sendable {
        var bytes: Int64
        var at: Date
    }

    public init() {}

    /// Notes how much of a book has arrived, as of `now`.
    public mutating func observe(_ bookID: String, bytes: Int64, at now: Date) {
        if let mark = marks[bookID], mark.bytes == bytes { return }
        marks[bookID] = Mark(bytes: bytes, at: now)
    }

    /// How long since that book's count last moved, or nil if it was never
    /// noted.
    public func idle(_ bookID: String, at now: Date) -> TimeInterval? {
        marks[bookID].map { max(0, now.timeIntervalSince($0.at)) }
    }

    /// The download is over, one way or another.
    public mutating func forget(_ bookID: String) {
        marks[bookID] = nil
    }
}
